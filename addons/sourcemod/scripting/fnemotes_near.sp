#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <colors>
#include <fnemotes>
#include <soundduration>
#undef REQUIRE_PLUGIN
#include <adminmenu>
#include <left4dhooks>

#pragma semicolon 1
#pragma newdecls required

#define PLUGIN_VERSION "3.2.0"
public Plugin myinfo =
{
    name = "[L4D1/L4D2] Fortnite Emotes & Dances",
    author = "Kodua, Franc1sco franug, TheBO$$, Aleexxx, Foxhound, nearly civilized, Ferks-FK, gvazdas",
    description = "Emotes and dances for players, common infected and witches.",
    version = PLUGIN_VERSION,
    url = "https://github.com/Ferks-FK/Fortnite-Emotes-Extended"
};

#define EF_NODRAW                      32
#define EF_BONEMERGE                (1 << 0)
#define EF_BONEMERGE_FASTCULL       (1 << 7)
#define EF_PARENT_ANIMATES          (1 << 9)
#define EF_NOSHADOW                 (1 << 4)
#define EF_NORECEIVESHADOW          (1 << 6)

#define HIDEHUD_CROSSHAIR           (1 << 8)

// Buttons that can be pressed and emote/dance will continue (players only)
#define ALLOWEDBUTTONS (IN_BACK|IN_FORWARD|IN_LEFT|IN_RIGHT|IN_MOVELEFT|IN_MOVERIGHT|IN_RUN|IN_WALK|IN_SPEED|IN_SCORE|IN_ZOOM)

#define SOUND_BASE_PATH "kodua/fortnite_emotes/"
#define SOUND_BASE_FULL "sound/kodua/fortnite_emotes/"

// Fake model to make witches stop rendering
#define FILE_MODEL_FAKE "models/infected/anim_common.mdl"

#define MAXENTITIES 2048 // For static arrays
#define MAXDANCERS  MAXPLAYERS

// Enum for relevant classnames. >=0 values can emote/dance
#define EMOTECLASS_ELEVATOR -2 // func_elevator, func_movelinear, func_door, etc...
#define EMOTECLASS_INVALID  -1
#define EMOTECLASS_PLAYER    0 // player
#define EMOTECLASS_INFECTED  1 // infected
#define EMOTECLASS_WITCH     2 // witch

#define LONGEST_SOUND 75.0 // emote_macaroon_music
#define ANIM_RESTART_GUARD 0.1

#define ENTRY_SIZE 64
enum struct EmoteData
{
    char name[ENTRY_SIZE];
    char intro[ENTRY_SIZE];
    char loop[ENTRY_SIZE];
    char sound[ENTRY_SIZE];       // loop sound
    char sound_intro[ENTRY_SIZE]; // intro sound, does not loop
    bool driver_animation;        // if true, sound restarts when animation restarts. otherwise, animation restarts when sound restarts
}

// You can call ArrayList block with these indices to avoid loading the whole enum struct.
#define POS_NAME        EmoteData::name
#define POS_SOUND       EmoteData::sound
#define POS_SOUND_INTRO EmoteData::sound_intro

// ============================================================
// Globals
// ============================================================

ArrayList g_Emotes;
ArrayList g_Dances;
int numEmotes,numDances,numTotal;

TopMenu hTopMenu;

ConVar  g_cvHidePlayers, // Players only
        g_cvFlagEmotesMenu, // This gates menu only, all clients can always emote/dance no matter what this is set to
        g_cvFlagDancesMenu, // This gates menu only, all clients can always emote/dance no matter what this is set to
        g_cvCooldown,
        g_cvSpeed,
        g_cvSounds,
        g_cvSoundVolume, // Sound volume
        g_cvSoundLevel,  // Sound fadeoff with distance
        g_cvSoundLoop,
        g_cvHideWeapons, // Players only
        g_cvTeleportBack, // Not applied to infected and witches
        g_cvProbabilityWitch,
        g_cvProbabilityInfected,
        g_cvMissionLost, // Witch+Common dance on mission_lost
        g_cvMaxDancers, // Maximum dancing entities on server
        g_cvFastCull, // BONEMERGE_FASTCULL
        g_cvSafety, // Guard entity limit
        g_cvTeleportFix, // Players only
        g_cvDamageStop, // Players only
        g_cvVelocity,   // Players only
        g_cvLoud;  // Sets SNDCHAN for emote sounds

Handle  g_EmoteForward,
        g_EmoteForward_Pre;

int   g_iWeaponHandEnt[MAXPLAYERS+1] = {INVALID_ENT_REFERENCE,...};
int   g_EmotesTarget[MAXPLAYERS+1];
int   g_iModelIndexFake; // model index for fake model for infected/witch dances

bool  g_bHooked[MAXPLAYERS+1],
      g_bSoundsCached,
      g_bL4D2,
      g_bL4DD,           // l4dhooks check. LibraryExists() is expensive
      g_bMapStarted,     // prevent emotes if map is not ready
      g_bSurvivorsLost,  // infected and witch dance without interruption
      g_bFinale,         // disable infected dances
      g_bLate,           // late plugin start, for reading Finale state
      g_bRoundEnd,       // stop Survivors from emoting to not lose items
      g_bAnyPointPush,   // does not fire any Touch hooks
      g_bModelFail,      // Dances model not on server
      g_bDataFail;       // fnemotes_near.cfg failed to read

int g_iFrameNoDancers;   // Last tick when all dancers were busy

float  g_fLastAngles[MAXPLAYERS+1][3],
       g_fLastPosition[MAXPLAYERS+1][3],
       g_fGroundPos[MAXPLAYERS+1][3],
       g_fLastDance[MAXPLAYERS+1], // Last dance GameTime. Restrict movetype restore only to clients who danced recently
       vOOB[3], // Vector position outside of playable bounds, for cleanup
       g_fCooldown[MAXENTITIES+1]; // "Cooldown until" timestamp

char  g_sModelBase[PLATFORM_MAX_PATH]; // base path
char  g_sModelPath[PLATFORM_MAX_PATH]; // path to .mdl

enum struct Dancer
{
    int ent;                // Dancing entity. <=0 if slot is fully free and cleanup is complete (emote entref is invalid)
    int emoteRef;           // Invisible prop_dynamic that does the dancing. Clients and commentary_dummy bonemerge to it
    int skinRef;            // commentary_dummy. Not always used
    int modelIndex;         // ent -> model in modelprecache stringtable
    int amount;             // 0-based emote/dance index, 0<=amount<numTotal is guaranteed
    float tSoundEnd;        // GameTime() sound context: <0.0 no sound, otherwise expected sound end time
    MoveType movetype;      // ent -> restore movetype when emote is finished
    int sequence;           // ent -> animation sequence restoration
    bool firstCycle;        // emoteRef -> don't reset dance until at least one cycle has completed
    float cycle;            // emoteRef -> set firstCycle to false when m_flCycle jumps backwards
    bool sync;              // emoteRef -> animation and sound sync. not always needed
    char anim[ENTRY_SIZE];  // emoteRef -> looping animation name
    bool driver_animation;  // emoteRef -> sync -> animation is the main driver, otherwise sound is the main driver (default)
    bool intro;             // emoteRef -> is emote/dance in intro? -> affects firstCycle
    int SNDCHAN;            // ent -> sound channel where sound is playing
    bool hasIntro;          // emoteRef -> sync -> fire CreateEmote() if emote/dance has intro separate from loop
    float tAnimStart;       // emoteRef -> GetGameTime() of the last animation restart (by plugin or engine)
    int groundRef;          // emoteRef -> what it was parented to (func_elevator, func_movelinear, func_door, etc.)
}

Dancer g_Dancers[MAXDANCERS];
int g_iDancers[MAXENTITIES+1] = {-1,...}; // entity index -> g_Dancers map. SM 1.13+: use IntMap and GetMaxEntities()

StringMap g_SoundDuration; // sound file durations

// First thing that fires in the entire plugin lifecycle.
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    switch (GetEngineVersion())
    {
        case Engine_Left4Dead2: g_bL4D2 = true;
        case Engine_Left4Dead:  g_bL4D2 = false;
        default:
        {
            strcopy(error,err_max,"Plugin only supports L4D1 and L4D2.");
		    return APLRes_Failure;
        }
    }
    RegPluginLibrary("fnemotes");
    CreateNative("fnemotes_IsClientEmoting", Native_IsClientEmoting);
    CreateNative("fnemotes_IsEntityEmoting", Native_IsEntityEmoting);
    CreateNative("fnemotes_StopEmote", Native_StopEmote);
    CreateNative("fnemotes_EmoteEntity", Native_EmoteEntity);
    g_bLate = late;
    if (late) g_bMapStarted = true;
    return APLRes_Success;
}

public void OnPluginStart()
{
    LoadTranslations("common.phrases");
    LoadTranslations("fnemotes_near.phrases");

    RegAdminCmd("sm_setemotes",         Command_Admin_Emotes,       ADMFLAG_GENERIC, "sm_setemotes <#userid|name> [Emote ID]");
    RegAdminCmd("sm_setemote",          Command_Admin_Emotes,       ADMFLAG_GENERIC, "sm_setemote  <#userid|name> [Emote ID]");
    RegAdminCmd("sm_setdances",         Command_Admin_Emotes,       ADMFLAG_GENERIC, "sm_setdances <#userid|name> [Emote ID]");
    RegAdminCmd("sm_setdance",          Command_Admin_Emotes,       ADMFLAG_GENERIC, "sm_setdance  <#userid|name> [Emote ID]");
    RegAdminCmd("sm_danceall",          Command_Force_Emote,        ADMFLAG_GENERIC, "Force random dance on all players. If any extra argument is supplied, include witches and common infected.");
    RegAdminCmd("sm_emoteactive",       Command_Active_Emotes,      ADMFLAG_GENERIC, "Count active emotes.");
    RegAdminCmd("sm_dance_infected",    Command_Dance_Infected,     ADMFLAG_GENERIC, "[Emote ID] All non-busy common infected dance");
    RegAdminCmd("sm_dance_witch",       Command_Dance_Witch,        ADMFLAG_GENERIC, "[Emote ID] All non-busy witches dance");
    RegAdminCmd("sm_dance_aim",         Command_Dance_Aim,          ADMFLAG_GENERIC, "[Emote ID] Entity client is looking at will dance (if not busy)");
    RegAdminCmd("sm_dance_entity",      Command_Dance_Entity,       ADMFLAG_GENERIC, "[Emote ID] Entity index will dance (if not busy)");
    RegAdminCmd("sm_emote_debugtarget", Command_Debug_Target,       ADMFLAG_GENERIC, "Print emote entity properties for self or target");
    
    RegConsoleCmd("sm_rdance",          Command_Random_Emote,       "Performs a random dance or emote");
    RegConsoleCmd("sm_emotes",          Command_Menu,               "Open menu, or provide Emote ID");
    RegConsoleCmd("sm_emote",           Command_Menu,               "Open menu, or provide Emote ID");
    RegConsoleCmd("sm_dances",          Command_Menu,               "Open menu, or provide Emote ID");
    RegConsoleCmd("sm_dance",           Command_Menu,               "Open menu, or provide Emote ID");
    RegConsoleCmd("sm_doemote",         Command_Do_Emotes,          "sm_doemote [Emote ID]");
    RegConsoleCmd("sm_dodance",         Command_Do_Emotes,          "sm_dodance [Emote ID]");
    RegConsoleCmd("sm_stopemote",       Command_Stop,               "Stop emoting. If admin, targets can be provided.");
    RegConsoleCmd("sm_stopdance",       Command_Stop,               "Stop emoting. If admin, targets can be provided.");
    RegConsoleCmd("sm_emoteids",        Command_List_Emotes,        "Print all possible 1-based Emote ID values to console. Subtract 1 to convert to 0-based ID.");

    HookEvent("entity_shoved",              Event_entityid,         EventHookMode_Pre); // entityid
    
    HookEvent("witch_harasser_set",         Event_witchid,          EventHookMode_Pre); // witchid
    HookEvent("witch_spawn",                Event_witchid,          EventHookMode_Pre); // witchid
    HookEvent("witch_killed",               Event_witchid,          EventHookMode_Pre); // witchid

    HookEvent("drag_begin",                 Event_PlayerSubject,    EventHookMode_Pre);

    HookEvent("tongue_grab",                Event_PlayerVictim,     EventHookMode_Pre);
    HookEvent("choke_start",                Event_PlayerVictim,     EventHookMode_Pre);
    HookEvent("lunge_shove",                Event_PlayerVictim,     EventHookMode_Pre);
    HookEvent("lunge_pounce",               Event_PlayerVictim,     EventHookMode_Pre);
    if (g_bL4D2)
    {
    HookEvent("jockey_ride",                Event_PlayerVictim,     EventHookMode_Pre);
    HookEvent("charger_carry_start",        Event_PlayerVictim,     EventHookMode_Pre);
    HookEvent("charger_impact",             Event_PlayerVictim,     EventHookMode_Pre);
    HookEvent("charger_pummel_start",       Event_PlayerVictim,     EventHookMode_Pre);
    }

    HookEvent("player_death",               Event_PlayerDeath,      EventHookMode_Pre); // Fires for players and common infected

    HookEvent("player_spawn",               Event_PlayerUserid,     EventHookMode_Pre);
    HookEvent("ability_use",                Event_PlayerUserid,     EventHookMode_Pre);
    HookEvent("player_incapacitated",       Event_PlayerUserid,     EventHookMode_Pre);
    HookEvent("player_incapacitated_start", Event_PlayerUserid,     EventHookMode_Pre);
    HookEvent("player_shoved",              Event_PlayerShoved,     EventHookMode_Pre);
    HookEvent("player_now_it",              Event_PlayerUserid,     EventHookMode_Pre);
    HookEvent("player_blind",               Event_PlayerUserid,     EventHookMode_Pre);
    HookEvent("player_ledge_grab",          Event_PlayerUserid,     EventHookMode_Pre);
    
    HookEvent("player_team",                Event_PlayerTeam,       EventHookMode_Pre);
    HookEvent("player_bot_replace",         Event_BotReplacePlayer, EventHookMode_Pre);
    HookEvent("bot_player_replace",         Event_BotReplacePlayer, EventHookMode_Pre);
    HookEvent("round_start",                Event_RoundStart);
    HookEvent("round_end",                  Event_RoundEnd);
	HookEvent("mission_lost", 			    Event_Lost,		        EventHookMode_Pre); // survivors wiped out

    HookEvent("map_transition",             Event_Transition,       EventHookMode_Pre);

    HookEvent("finale_start", 			    Event_FinaleStart,      EventHookMode_PostNoCopy); // some finale maps won't trigger
    HookEvent("finale_radio_start", 	    Event_FinaleStart,      EventHookMode_PostNoCopy); // all finale maps trigger
    if (g_bL4D2)
        HookEvent("gauntlet_finale_start", 	Event_FinaleStart,      EventHookMode_PostNoCopy);

    g_cvSounds  =       CreateConVar("sm_emotes_sounds",           "1",    "Sounds for 1:player,2:player+witch,3:all. Will activate on next map.", FCVAR_NOTIFY);
    g_cvSounds.AddChangeHook(Changed_SNDCHAN);
    g_cvLoud = CreateConVar("sm_emotes_loud", "-1",
    "Sound channel used by emote music. Use sm_emotes_soundvol to change the volume.\n-1 = Automatic (recommended).\n0 = Item channel. Using the flashlight cuts the music off.\n1 = Weapon channel. Can be VERY LOUD if sounds stack!",
    FCVAR_NOTIFY);
    g_cvLoud.AddChangeHook(Changed_SNDCHAN);

    g_cvSoundVolume  =  CreateConVar("sm_emotes_soundvol",         "1.0",  "Sound volume [0.0,1.0]. Sets maximum loudness.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvSoundLevel  =   CreateConVar("sm_emotes_soundlvl",         "90",   "Sound level in dB [0,180]. Sets how quickly sound fades off.", FCVAR_NOTIFY, true, 0.0, true, 180.0);
    g_cvSoundLoop  =    CreateConVar("sm_emotes_soundloop",        "1",    "Sounds will loop.", FCVAR_NOTIFY);
    g_cvCooldown      = CreateConVar("sm_emotes_cooldown",         "1.0",  "Cooldown for emotes in seconds. -1 or 0 = no cooldown.", FCVAR_NOTIFY);
    g_cvFlagEmotesMenu= CreateConVar("sm_emotes_admin_flag_menu",  "",     "admin flag for emotes (empty for all players)");
    g_cvFlagDancesMenu= CreateConVar("sm_dances_admin_flag_menu",  "",     "admin flag for dances (empty for all players)");
    g_cvHideWeapons   = CreateConVar("sm_emotes_hide_weapons",     "1",    "(Players) Hide weapons when dancing", FCVAR_NOTIFY);
    g_cvHidePlayers   = CreateConVar("sm_emotes_hide_enemies",     "0",    "(Players) Hide enemy players when dancing", FCVAR_NOTIFY);
    g_cvTeleportBack  = CreateConVar("sm_emotes_teleportonend",    "1",    "(Players) Teleport back to position where dance started.", FCVAR_NOTIFY);
    g_cvSpeed         = CreateConVar("sm_emotes_speed",            "0.84", "Sets the playback speed of the animation.", FCVAR_PROTECTED);
    g_cvFastCull =      CreateConVar("sm_emotes_fastcull",         "1",    "Fastcull bonemerge. Shadows tend to cut off more but don't jump around sporadically.", FCVAR_NOTIFY);
    g_cvTeleportFix =   CreateConVar("sm_emotes_teleportfix",      "1",    "(Players) Stop emote if player teleports.", FCVAR_NOTIFY);
    g_cvSafety =        CreateConVar("sm_emotes_crashguard",       "1",    "Prevents entities from being created close to MaxEntities.", FCVAR_NOTIFY);

    g_cvVelocity = CreateConVar("sm_emotes_velocity", "250.0",
    "(Players) When a player emotes, their velocity is zeroed out. This cvar sets the maximum velocity for which emotes are allowed. 0 for no limit.",
    FCVAR_NOTIFY, true, 0.0, true, 1000000.0);
    
    g_cvDamageStop = CreateConVar("sm_emotes_damagestop", "2",
    "(Players) Which damage stops a player's emote.\n0 = None.\n1 = Enemy team only, including common infected and witches.\n2 = Any damage, including friendly fire.",
    FCVAR_NOTIFY, true, 0.0, true, 2.0);

    g_cvProbabilityWitch = CreateConVar("sm_emotes_pwitch", "0.00",
    "Probability for Witches to do a random dance on spawn. 0 to disable.",
    FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cvProbabilityInfected = CreateConVar("sm_emotes_pcommon", "0.00",
    "Probability for Common Infected to do a random dance on spawn. 0 to disable.",
    FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cvMissionLost = CreateConVar("sm_emotes_lost", "0",
    "Common Infected and Witches flex on survivors if they lost.",
    FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cvMaxDancers = CreateConVar("sm_emotes_max", "50",
    "Maximum entities emoting/dancing simultaneously.",
    FCVAR_NOTIFY, true, 0.0, true, MAXDANCERS*1.0);

    TopMenu topmenu;
    if (LibraryExists("adminmenu") && ((topmenu = GetAdminTopMenu()) != null))
        OnAdminMenuReady(topmenu);

    g_EmoteForward     = CreateGlobalForward("fnemotes_OnEmote",     ET_Ignore, Param_Cell);
    g_EmoteForward_Pre = CreateGlobalForward("fnemotes_OnEmote_Pre", ET_Event,  Param_Cell);

    AutoExecConfig(true, "fortnite_emotes_nearlycivilized");

    // Initialize dancers
    for (int i = 0; i < MAXDANCERS; i++)
    {
        g_Dancers[i].tSoundEnd =   -1.0;
        g_Dancers[i].emoteRef =    INVALID_ENT_REFERENCE;
        g_Dancers[i].skinRef =     INVALID_ENT_REFERENCE;
        g_Dancers[i].groundRef =   INVALID_ENT_REFERENCE;
    }

    g_bDataFail = !ReadData();

    AnyPointPush();
}

// Read sourcemod/data/fnemotes_near.cfg
bool ReadData()
{
    g_Emotes = new ArrayList(sizeof(EmoteData));
    g_Dances = new ArrayList(sizeof(EmoteData));
    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), "data/fnemotes_near.cfg");
    KeyValues kv = new KeyValues("fnemotes");
    if (!kv.ImportFromFile(path))
    {
        LogError("Failed to load %s", path);
        delete kv;
        return false;
    }
    if (!ReadEmoteModel(kv))
    {
        delete kv;
        return false;
    }
    ReadEmoteSection(kv, "Emotes", g_Emotes);
    ReadEmoteSection(kv, "Dances", g_Dances);
    delete kv;
    numEmotes = g_Emotes.Length;
    numDances = g_Dances.Length;
    numTotal  = numEmotes+numDances;
    return true;
}

bool ReadEmoteModel(KeyValues kv)
{
    kv.Rewind();
    if (!kv.JumpToKey("Model"))
    {
        LogError("Failed to read data/fnemotes_near.cfg Model");
        return false;
    }
    switch (g_bL4D2)
    {
        case true:  kv.GetString("l4d2", g_sModelBase, PLATFORM_MAX_PATH);
        case false: kv.GetString("l4d1", g_sModelBase, PLATFORM_MAX_PATH);
    }
    TrimString(g_sModelBase);
    if (!g_sModelBase[0])
    {
        LogError("Failed to read data/fnemotes_near.cfg Model");
        return false;
    }
    return true;
}

void ReadEmoteSection(KeyValues kv, const char[] section, ArrayList list)
{
    kv.Rewind();
    if (!kv.JumpToKey(section) || !kv.GotoFirstSubKey()) return;
    EmoteData data;
    do
    {
        bool loop_exists = kv.GetDataType("loop") != KvData_None; // is there a loop keyvalue? even if it's empty.
        kv.GetString("name", data.name, ENTRY_SIZE);
        kv.GetString("intro", data.intro, ENTRY_SIZE);
        kv.GetString("loop", data.loop, ENTRY_SIZE);
        kv.GetString("sound", data.sound, ENTRY_SIZE);
        kv.GetString("sound_intro", data.sound_intro, ENTRY_SIZE);
        data.driver_animation = kv.GetNum("driver_animation", 0) != 0;
        TrimString(data.name);
        TrimString(data.intro);
        TrimString(data.loop);
        TrimString(data.sound);
        TrimString(data.sound_intro);
        if (!data.name[0] || !data.intro[0])
        {
            static char key[ENTRY_SIZE];
            kv.GetSectionName(key, ENTRY_SIZE);
            LogError("Missing name or intro in %s/%s", section, key);
            continue;
        }
        if (!data.loop[0] && loop_exists) strcopy(data.loop, ENTRY_SIZE, data.intro); // autofill loop with intro value
        list.PushArray(data, sizeof(data));
    }
    while (kv.GotoNextKey());
}

public void OnEntityCreated(int entity, const char[] classname)
{
    switch (classname[0])
    {
        case 'i':
        {
            if (strcmp(classname,"infected",false)==0)
            {
                TerminateEmote(entity);
                if (g_cvProbabilityInfected.FloatValue>0.0)
                    SDKHook(entity,SDKHook_SpawnPost,SpawnPost);
            }
        }
        case 'w':
        {
            if (strcmp(classname,"witch",false)==0)
            {
                TerminateEmote(entity);
                if (g_cvProbabilityWitch.FloatValue>0.0)
                    SDKHook(entity,SDKHook_SpawnPost,SpawnPost);
            }
        }
        case 'p':
        {
            if (!g_bAnyPointPush && strcmp(classname,"point_push",false)==0) g_bAnyPointPush = true;
        }
    }
    if (0<entity<=MAXENTITIES) g_iDancers[entity] = -1;
}

void SpawnPost(int entity)
{
    int EmoteClass = GetEmoteClass(entity);
    switch (EmoteClass)
    {
        case EMOTECLASS_INFECTED:
        {
            if (g_cvProbabilityInfected.FloatValue>=1.0 || g_cvProbabilityInfected.FloatValue>GetRandomFloat())
            {
                CreateTimer(GetRandomFloat(0.5,1.0),Timer_RandomDance,EntIndexToEntRef(entity),TIMER_FLAG_NO_MAPCHANGE);
            }
        }
        case EMOTECLASS_WITCH:
        {
            if (g_cvProbabilityWitch.FloatValue>=1.0 || g_cvProbabilityWitch.FloatValue>GetRandomFloat())
            {
                CreateTimer(GetRandomFloat(0.5,1.0),Timer_RandomDance,EntIndexToEntRef(entity),TIMER_FLAG_NO_MAPCHANGE);
            }
        }
    }
}

Action Timer_RandomDance(Handle timer, int entref)
{
    int ent = EntRefToEntIndex(entref);
    if (ent<=0 || !IsValidEntity(ent)) return Plugin_Stop;
    PerformEmote(0,ent,PERFORM_RANDOM_DANCE);
    return Plugin_Stop;
}

public void OnEntityDestroyed(int entity)
{
    if (entity<0 || entity>MAXENTITIES)
    {
        entity = EntRefToEntIndex(entity); // could be a reference
        if (entity<0 || entity>MAXENTITIES) return;
    }
    int dancer = g_iDancers[entity];
    if (dancer<0) return;
    if (GetEmoteClass(entity)==EMOTECLASS_ELEVATOR)
    {
        for (int i = 0; i < MAXDANCERS; i++)
        {
            if (g_Dancers[i].ent<=0) continue;
            if (g_Dancers[i].groundRef==INVALID_ENT_REFERENCE) continue;
            int ground = EntRefToEntIndex(g_Dancers[i].groundRef);
            if (ground<=0 || ground==entity) StopDancer(i);
        }
    }
    else
    {
        if (g_Dancers[dancer].ent==entity)                              TerminateEmote(entity);
        else if (g_Dancers[dancer].emoteRef==EntIndexToEntRef(entity))  StopDancer(dancer);
        else if (g_Dancers[dancer].skinRef==EntIndexToEntRef(entity))   StopDancer(dancer);
    }
    g_iDancers[entity] = -1;
}

public void OnPluginEnd()
{
    for (int i = 0; i < MAXDANCERS; i++)
        StopDancer(i);
    g_iFrameNoDancers = 0;
}

public void OnAllPluginsLoaded()
{
    g_bL4DD = LibraryExists("left4dhooks");
    if (!g_bL4DD) LogMessage("https://github.com/SilvDev/Left4DHooks is not installed. Some features are disabled.");
    if (!g_bLate) return; // Check if Finale is active on late plugin start
    g_bLate = false;
    if (g_bFinale || !g_bL4DD) return;
    if (!L4D_HasMapStarted()) return;
    g_bMapStarted = true;
    if (!L4D_IsFinaleActive()) return;
    int finale = FindEntityByClassname(-1, "trigger_finale");
    g_bFinale = finale>0 && IsValidEntity(finale); // ignore "fake" VScript finales
}

public void OnLibraryAdded(const char[] name)
{
    if (strcmp(name,"left4dhooks",false)==0) g_bL4DD = true;
}

public void OnLibraryRemoved(const char[] name)
{
    if (StrEqual(name,"adminmenu",false))         hTopMenu = null;
    else if (strcmp(name,"left4dhooks",false)==0) g_bL4DD = false;
}

int Native_IsClientEmoting(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (client<1 || client>MaxClients) return ThrowNativeError(SP_ERROR_NATIVE, "Invalid client index %d", client);
    return IsEntityDancing(client);
}

int Native_IsEntityEmoting(Handle plugin, int numParams)
{
    int ent = GetNativeCell(1);
    if (ent<1 || ent>MAXENTITIES) return ThrowNativeError(SP_ERROR_NATIVE, "Invalid entity index %d", ent);
    return IsEntityDancing(ent);
}

int Native_StopEmote(Handle plugin, int numParams)
{
    int ent = GetNativeCell(1);
    if (ent<1 || ent>MAXENTITIES) return ThrowNativeError(SP_ERROR_NATIVE, "Invalid entity index %d", ent);
    bool wasEmoting = IsEntityDancing(ent);
    StopEmote(ent);
    return wasEmoting;
}

int Native_EmoteEntity(Handle plugin, int numParams)
{
    int ent = GetNativeCell(1);
    if (ent<1 || ent>MAXENTITIES) return ThrowNativeError(SP_ERROR_NATIVE, "Invalid entity index %d", ent);
    int amount = (numParams>1) ? GetNativeCell(2) : PERFORM_RANDOM_ALL;
    if (amount<PERFORM_RANDOM_ALL || amount>=numTotal) return false; // Invalid ID would leave the current emote running
    PerformEmote(0,ent,amount);
    return IsEntityDancing(ent);
}

public void OnMapStart()
{    
    if (g_bDataFail) return;

    FormatEx(g_sModelPath, PLATFORM_MAX_PATH, "%s.mdl", g_sModelBase);
    g_bModelFail = PrecacheModel(g_sModelPath, true)<=0;
    if (g_bModelFail)
    {
        LogError("Emote model not found: %s", g_sModelPath);
        return;
    }
    AddFileToDownloadsTable(g_sModelPath);

    char path[PLATFORM_MAX_PATH];
    FormatEx(path, PLATFORM_MAX_PATH, "%s.vvd", g_sModelBase);
    AddFileToDownloadsTable(path);
    FormatEx(path, PLATFORM_MAX_PATH, "%s.dx90.vtx", g_sModelBase);
    AddFileToDownloadsTable(path);

    g_iModelIndexFake = PrecacheModel(FILE_MODEL_FAKE, true);
    g_bSoundsCached = false;
    g_bMapStarted = true;
    g_iFrameNoDancers = 0;
    RequestFrame(GetMapBounds);
}

public void OnMapEnd()
{
    g_bMapStarted = false;
    g_bFinale = false;
    g_bRoundEnd = true;
    g_bSoundsCached = false;
    OnPluginEnd();
}

public void OnConfigsExecuted()
{
    g_bSoundsCached = false;
    if (!g_cvSounds.BoolValue || g_bDataFail || g_bModelFail) return;
    StringMap precached = new StringMap(); // precache all unique sounds once
    PrecacheEmoteSoundList(g_Emotes, precached);
    PrecacheEmoteSoundList(g_Dances, precached);
    g_bSoundsCached = precached.Size>0;
    delete precached;
    Check_SNDCHAN();
}

// Precache ArrayList of EmoteData sound files
void PrecacheEmoteSoundList(ArrayList list, StringMap precached)
{
    EmoteData data;
    int size = sizeof(EmoteData);
    for (int i = 0; i < list.Length; i++)
    {
        list.GetArray(i, data, size);
        PrecacheEmoteSounds(data.sound,       precached);
        PrecacheEmoteSounds(data.sound_intro, precached);
    }
}

// Precache all comma-separated sounds
void PrecacheEmoteSounds(const char[] sound, StringMap precached)
{
    char entry[ENTRY_SIZE];
    int offset, next;
    while (sound[offset]!=0)
    {
        next = SplitString(sound[offset], ",", entry, ENTRY_SIZE);
        if (next == -1) strcopy(entry, ENTRY_SIZE, sound[offset]);
        ReplaceString(entry, ENTRY_SIZE, ",", "");
        TrimString(entry);
        if (entry[0] && !precached.ContainsKey(entry) && PrecacheEmoteSound(entry)) precached.SetValue(entry,1);
        if (next == -1) break;
        offset += next;
    }
}

// Precache a single emote sound, skipping missing/bad files.
bool PrecacheEmoteSound(const char[] soundName)
{
    static char fullPath[PLATFORM_MAX_PATH];
    FormatEx(fullPath, PLATFORM_MAX_PATH, "%s%s.mp3", SOUND_BASE_FULL, soundName);
    if (!FileExists(fullPath, true))
    {
        LogError("Emote sound not found: %s", fullPath);
        return false;
    }
    char precachePath[PLATFORM_MAX_PATH];
    FormatEx(precachePath, sizeof(precachePath), "%s%s.mp3", SOUND_BASE_PATH, soundName);
    if (!PrecacheSound(precachePath))
    {
        LogError("Emote sound precache failed: %s", precachePath);
        return false;
    }
    StoreSoundDuration(fullPath, precachePath);
    AddFileToDownloadsTable(fullPath);
    return true;
}

void StoreSoundDuration(const char[] fullPath, const char[] precachePath)
{
    float duration = GetSoundFileDuration(fullPath);
    if (duration<=0.0)
    {
        LogError("Could not read sound duration: %s", fullPath);
        return;
    }
    if (g_SoundDuration==null) g_SoundDuration = new StringMap();
    g_SoundDuration.SetValue(precachePath,duration);
}

public void OnClientPutInServer(int client)
{
    TerminateEmote(client);
    if (IsValidClient(client)) g_iWeaponHandEnt[client] = INVALID_ENT_REFERENCE;
    if (!EmotedRecently(client)) return;
    ResetCam(client);
    CreateTimer(0.1, Timer_CheckMoveType, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public void OnClientDisconnect(int client)
{
    TerminateEmote(client);
    if (0<client<=MaxClients) g_bHooked[client] = false;
    if (!EmotedRecently(client)) return;
    ResetCam(client);
    CreateTimer(0.1, Timer_CheckMoveType, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

// ============================================================
// Events
// ============================================================

public Action L4D_OnIncapacitated(int client, int &inflictor, int &attacker, float &damage, int &damagetype, int &weapon)
{
    StopEmote(client);
    return Plugin_Continue;
}

public void L4D_OnIncapacitated_Post(int client, int inflictor, int attacker, float damage, int damagetype, int weapon)
{
    StopEmote(client);
}

public void L4D2_OnHitByVomitJar_Post(int victim, int attacker)
{
    StopEmote(victim);
}

public void L4D2_Infected_HitByVomitJar_Post(int victim, int attacker)
{
    StopEmote(victim);
}

public void L4D2_OnStagger_Post(int client, int source)
{
    StopEmote(client);
}

public void L4D_OnMaterializeFromGhost(int client)
{
    StopEmote(client);
}

public void L4D2_OnPlayerFling_Post(int client, int attacker, const float vecDir[3])
{
    StopEmote(client);
}

public void L4D2_OnPounceOrLeapStumble_Post(int victim, int attacker)
{
    StopEmote(victim);
}

public void L4D_OnKnockedDown_Post(int client, int reason)
{
    StopEmote(client);
}

public void L4D2_OnThrowImpactedSurvivor_Post(int attacker, int victim)
{
    StopEmote(victim);
}

public void L4D_OnFalling(int client)
{
    StopEmote(client);
}

void Event_BotReplacePlayer(Event event, const char[] name, bool dontBroadcast)
{
    int playerid = event.GetInt("player");
    int botid = event.GetInt("bot");
    int player = GetClientOfUserId(playerid);
    int bot    = GetClientOfUserId(botid);
    StopEmote(player);
    StopEmote(bot);
    if (EmotedRecently(player) || EmotedRecently(bot))
    {
        if (botid>0)    CreateTimer(0.1, Timer_CheckMoveType, botid,    TIMER_FLAG_NO_MAPCHANGE);
        if (playerid>0) CreateTimer(0.1, Timer_CheckMoveType, playerid, TIMER_FLAG_NO_MAPCHANGE);
    }
}

void Event_PlayerVictim(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("victim"));
    StopEmote(victim);
}

void Event_entityid(Event event, const char[] name, bool dontBroadcast)
{
    int ent = event.GetInt("entityid");
    StopEmote(ent);
}

void Event_witchid(Event event, const char[] name, bool dontBroadcast)
{
    int ent = event.GetInt("witchid");
    StopEmote(ent);
}

void Event_PlayerSubject(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("subject"));
    StopEmote(victim);
}

// player or infected died
void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int victim = event.GetInt("entityid");
    if (victim>0)
    {
        StopEmote(victim);
        return;
    }
    victim = GetClientOfUserId(event.GetInt("userid"));
    StopEmote(victim);
}

void Event_PlayerUserid(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("userid"));
    StopEmote(victim);
}

// Teammates can shove a dancing player without stopping the emote.
void Event_PlayerShoved(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("userid"));
    int attacker = GetClientOfUserId(event.GetInt("attacker"));
    if (IsValidClient(victim) && IsValidClient(attacker) && GetClientTeam(victim) == GetClientTeam(attacker))
        return;
    StopEmote(victim);
}

void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int userid = event.GetInt("userid");
    int client = GetClientOfUserId(userid);
    StopEmote(client);
    if (!EmotedRecently(client)) return;
    CreateTimer(0.1, Timer_CheckMoveType, userid, TIMER_FLAG_NO_MAPCHANGE);
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_bSurvivorsLost = false;
    g_bFinale = false;
    g_bRoundEnd = false;
    g_bMapStarted = true; // Versus halves restart the round without OnMapStart
    OnPluginEnd();
}

void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    g_bRoundEnd = true;
    bool lost = true;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsValidClient(i)) continue;
        L4DTeam team = view_as<L4DTeam>(GetClientTeam(i));
        if (team == L4DTeam_Survivor)
        {
            if (lost && IsPlayerAlive(i) && !bIsPlayerIncapped(i)) lost = false;
            StopEmote(i); // Otherwise dancing survivors will lose their items into next round
            continue;
        }
        if (IsFakeClient(i) && team == L4DTeam_Infected) CreateTimer(0.25, BotTaunt, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
    }
    if (g_bSurvivorsLost!=lost)
    {
        g_bSurvivorsLost = lost;
        if (g_bSurvivorsLost) Survivors_Lost();
    }
}

void Event_Lost(Event event, const char[] name, bool dontBroadcast)
{
    bool lost = true;
    g_bRoundEnd = true;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsValidClient(i)) continue;
        L4DTeam team = view_as<L4DTeam>(GetClientTeam(i));
        if (team == L4DTeam_Survivor)
        {
            StopEmote(i); // Otherwise dancing survivors will lose their items into next round
            continue;
        }
        if (IsFakeClient(i) && team==L4DTeam_Infected) PerformEmote(0,i,PERFORM_RANDOM_ALL);
    }
    if (g_bSurvivorsLost!=lost)
    {
        g_bSurvivorsLost = lost;
        if (g_bSurvivorsLost) Survivors_Lost();
    }
}

void Survivors_Lost()
{
    if (!g_cvMissionLost.BoolValue) return;
    Dance_Witch(0,PERFORM_RANDOM_ALL);
    Dance_Infected(0,PERFORM_RANDOM_ALL);
}

void Event_FinaleStart(Event event, const char[] name, bool dontBroadcast)
{
    g_bFinale = true;
}

// Probably a good idea to avoid passing entities into the next level.
void Event_Transition(Event event, const char[] name, bool dontBroadcast)
{
    g_bMapStarted = false;
    g_bRoundEnd = true;
    OnPluginEnd();
}
public Action L4D1_OnSavingEntities(int info_changelevel, Address Kv)
{
    g_bMapStarted = false;
    g_bRoundEnd = true;
    OnPluginEnd();
    return Plugin_Continue;
}
public Action L4D2_OnSavingEntities(int info_changelevel)
{
    g_bMapStarted = false;
    g_bRoundEnd = true;
    OnPluginEnd();
    return Plugin_Continue;
}

Action BotTaunt(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!IsValidClient(client)) return Plugin_Continue;
    PerformEmote(0, client, PERFORM_RANDOM_DANCE);
    return Plugin_Continue;
}

// ============================================================
// Commands
// ============================================================

// Stop dance/emote on self, or if admin or server, stop emote on targets
Action Command_Stop(int client, int args)
{
    if ( client==0 || (IsValidClient(client) && CheckCommandAccess(client,"is_a_sm_admin",ADMFLAG_GENERIC,true)) )
    {
        if (args>0)
        {
            char arg[65];
            GetCmdArg(1, arg, sizeof(arg));
            char targetName[MAX_TARGET_LENGTH];
            int targetList[MAXPLAYERS];
            int targetCount;
            bool tnIsMl;
            if ( (targetCount = ProcessTargetString(arg,client,targetList,MAXPLAYERS,COMMAND_FILTER_ALIVE,targetName,sizeof(targetName),tnIsMl)) > 0 )
            {
                for (int i = 0; i < targetCount; i++)
                    StopEmote(targetList[i]);
                return Plugin_Handled;
            }
            if (GetCmdArgIntEx(1,targetCount))
            {
                if (client>0 && 0<targetCount<=MaxClients)
                {
                    if (!IsValidClient(targetCount) || !CanUserTarget(client,targetCount)) return Plugin_Handled;
                }
                StopEmote(targetCount);
                return Plugin_Handled;
            }
        }
    }
    if (client<=0) return Plugin_Handled;
    StopEmote(client);
    return Plugin_Handled;
}

// Print 1-based Emote IDs
Action Command_List_Emotes(int client, int args)
{
    ReplyToCommand(client,"--- fnemotes_near %s ---", PLUGIN_VERSION);
    ReplyToCommand(client,"%d -> random", PERFORM_RANDOM_ALL+1);
    ReplyToCommand(client,"%d -> random emote", PERFORM_RANDOM_EMOTE+1);
    ReplyToCommand(client,"%d -> random dance", PERFORM_RANDOM_DANCE+1);
    ReplyToCommand(client,"%d -> stop", PERFORM_STOP+1);
    char buffer[ENTRY_SIZE];
    for (int i = 0; i < numTotal; i++)
    {
        if (i<numEmotes)
        {
            g_Emotes.GetString(i,buffer,ENTRY_SIZE,POS_NAME);
            ReplyToCommand(client,"%d -> %s (emote)", i+1, buffer);
        }
        else
        {
            g_Dances.GetString(i-numEmotes,buffer,ENTRY_SIZE,POS_NAME);
            ReplyToCommand(client,"%d -> %s (dance)", i+1, buffer);
        }
    }
    return Plugin_Handled;
}

// Count number of active dancing entities
Action Command_Active_Emotes(int client, int args)
{
    int total, player, infected, witch;
    for (int i=0;i<MAXDANCERS;i++)
    {
        if (g_Dancers[i].ent<=0 || g_iDancers[g_Dancers[i].ent] != i) continue;
        if (!IsEntityDancing(g_Dancers[i].ent)) continue;
        total += 1;
        switch (GetEmoteClass(g_Dancers[i].ent))
        {
            case EMOTECLASS_PLAYER:   player   += 1;
            case EMOTECLASS_INFECTED: infected += 1;
            case EMOTECLASS_WITCH:    witch    += 1;
        }
    }
    ReplyToCommand(client,"[SM] Player+Common+Witch=Total/Max | %d+%d+%d=%d/%d", player,infected,witch,total,GetMaxDancers());
    return Plugin_Handled;
}

// Command all non-busy infected to dance
Action Command_Dance_Infected(int client, int args)
{
    int amount = PERFORM_RANDOM_DANCE;
    if (args>0)
    {
        char arg[8];
        GetCmdArg(1,arg,8);
        int value;
        if (strcmp(arg,"stop",false)==0)  amount = PERFORM_STOP;
        else if (GetCmdArgIntEx(1,value)) amount = value - 1;
    }
    Dance_Infected(client,amount);
    return Plugin_Handled;
}

// All infected entities dance
void Dance_Infected(int client, int amount)
{
    int entity = -1;
    while ( ((entity = FindEntityByClassname(entity, "infected")) != -1) )
        PerformEmote(client, entity, amount);
}

// Command all non-busy witches to dance
Action Command_Dance_Witch(int client, int args)
{
    int amount = PERFORM_RANDOM_DANCE;
    if (args>0)
    {
        char arg[8];
        GetCmdArg(1,arg,8);
        int value;
        if (strcmp(arg,"stop",false)==0)  amount = PERFORM_STOP;
        else if (GetCmdArgIntEx(1,value)) amount = value - 1;
    }
    Dance_Witch(client,amount);
    return Plugin_Handled;
}

// All witch entities dance
void Dance_Witch(int client, int amount)
{
    int entity = -1;
    while ( ((entity = FindEntityByClassname(entity, "witch")) != -1) )
        PerformEmote(client, entity, amount);
}

// Command non-busy aim target to dance
Action Command_Dance_Aim(int client, int args)
{
    if (!IsValidClient(client)) return Plugin_Handled;
    int target = GetClientAimTarget(client,false);
    if (target<=0 || target==client) return Plugin_Handled;
    if (target<=MaxClients && !CanUserTarget(client,target))
    {
        ReplyToCommand(client, "[SM] %t", "Unable to target");
        return Plugin_Handled;
    }
    int amount = PERFORM_RANDOM_DANCE;
    if (args>0)
    {
        char arg[8];
        GetCmdArg(1,arg,8);
        int value;
        if (strcmp(arg,"stop",false)==0)  amount = PERFORM_STOP;
        else if (GetCmdArgIntEx(1,value)) amount = value - 1;
    }
    PerformEmote(client, target, amount);
    return Plugin_Handled;
}

// Check dancer properties
Action Command_Debug_Target(int client, int args)
{
    if (!IsValidClient(client)) return Plugin_Handled;
    int target = GetClientAimTarget(client,false);
    if (target<=0) target = client;
    if (!IsEntityDancing(target))
    {
        ReplyToCommand(client,"%d is not dancing", target);
        return Plugin_Handled;
    }
    int dancer = g_iDancers[target];
    float pose_rig = GetEntPropFloat(g_Dancers[dancer].emoteRef, Prop_Send, "m_flPoseParameter", 0);
    float pose_x = GetEntPropFloat(g_Dancers[dancer].emoteRef, Prop_Send, "m_flPoseParameter", 1);
    float pose_y = GetEntPropFloat(g_Dancers[dancer].emoteRef, Prop_Send, "m_flPoseParameter", 2);
    int seq = GetEntProp(g_Dancers[dancer].emoteRef, Prop_Send, "m_nSequence");
    float cycle = GetEntPropFloat(g_Dancers[dancer].emoteRef, Prop_Send, "m_flCycle");
    float rate = GetEntPropFloat(g_Dancers[dancer].emoteRef, Prop_Send, "m_flPlaybackRate");
    int clientside = GetEntProp(g_Dancers[dancer].emoteRef, Prop_Send, "m_bClientSideAnimation");
    ReplyToCommand(client,"%d amount %d seq %d cycle %.2f rate %.2f clientside %d poses %.2f %.2f %.2f", target, g_Dancers[dancer].amount, seq, cycle, rate, clientside, pose_rig,pose_x,pose_y);
    return Plugin_Handled;
}

// Command non-busy entity index to dance
Action Command_Dance_Entity(int client, int args)
{
    if (args<=0) return Plugin_Handled;
    int target;
    if (!GetCmdArgIntEx(1,target)) return Plugin_Handled;
    if (target<=0 || target>MAXENTITIES) return Plugin_Handled;
    if (client>0 && target<=MaxClients && (!IsValidClient(target) || !CanUserTarget(client,target)))
    {
        ReplyToCommand(client, "[SM] %t", "Unable to target");
        return Plugin_Handled;
    }
    int amount = PERFORM_RANDOM_DANCE;
    if (args>1)
    {
        char arg[8];
        GetCmdArg(2,arg,8);
        int value;
        if (strcmp(arg,"stop",false)==0) amount = PERFORM_STOP;
        else if (GetCmdArgIntEx(2,value)) amount = value - 1;
    }
    Dance_Entity(client, target, amount);
    return Plugin_Handled;
}

// Entity index dances
void Dance_Entity(int client, int target, int amount)
{
    if (target<=0 || target>MAXENTITIES) return;
    PerformEmote(client, target, amount);
}

Action Command_Menu(int client, int args)
{
    if (!IsValidClient(client) || IsFakeClient(client)) return Plugin_Handled;
    if (args>0)
    {
        bool valid;
        int amount;
        char arg[8];
        GetCmdArg(1,arg,8);
        if (strcmp(arg,"stop",false)==0)
        {
            amount = PERFORM_STOP;
            valid = true;
        }
        else if (GetCmdArgIntEx(1,amount))
        {
            amount -= 1; // convert 1-based to 0-based Emote ID
            valid = PERFORM_RANDOM_ALL<=amount<numTotal;
        }
        if (valid)
        {
            PerformEmote(client,client,amount);
            return Plugin_Handled;
        }
    }
    Menu_Dance(client);
    return Plugin_Handled;
}

// Force all players to dance. If args>0, include common infected and witches.
Action Command_Force_Emote(int client, int args)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsValidClient(i)) continue;
        if (client>0 && !CanUserTarget(client,i)) continue;
        PerformEmote(client, i, PERFORM_RANDOM_DANCE);
    }
    if (args>0)
    {
        Command_Dance_Infected(client,0);
        Command_Dance_Witch(client,0);
    }
    return Plugin_Handled;
}

Action Command_Do_Emotes(int client, int args)
{
    int amount = PERFORM_RANDOM_ALL;
    if (args>0)
    {
        char arg[8];
        GetCmdArg(1,arg,8);
        int value;
        if (strcmp(arg,"stop",false)==0)  amount = PERFORM_STOP;
        else if (GetCmdArgIntEx(1,value)) amount = value - 1;
    }
    PerformEmote(client, client, amount);
    return Plugin_Handled;
}

Action Command_Random_Emote(int client, int args)
{
    PerformEmote(client, client, PERFORM_RANDOM_ALL);
    return Plugin_Handled;
}

Action Command_Admin_Emotes(int client, int args)
{
    if (args < 1)
    {
        CReplyToCommand(client, "[SM] %t <#userid|name>", "AMIN_1_INVALID");
        return Plugin_Handled;
    }
    char arg[65];
    GetCmdArg(1, arg, sizeof(arg));
    int amount = PERFORM_RANDOM_ALL;
    if (args>1)
    {
        char arg2[8];
        GetCmdArg(2,arg2,8);
        if (strcmp(arg2,"stop",false)==0) amount = PERFORM_STOP;
        else
        {
            int value;
            if (!GetCmdArgIntEx(2, value))
            {
                CReplyToCommand(client, "%t", "INVALID_EMOTE_ID", 1, numTotal);
                return Plugin_Handled;
            }
            amount = value - 1; // convert 1-based to 0-based
            if (amount<PERFORM_RANDOM_ALL || amount>=numTotal)
            {
                CReplyToCommand(client, "%t", "INVALID_EMOTE_ID", 1, numTotal);
                return Plugin_Handled;
            }
        }
    }
    char target_name[MAX_TARGET_LENGTH];
    int target_list[MAXPLAYERS], target_count;
    bool tn_is_ml;
    if ((target_count = ProcessTargetString(arg, client, target_list, MAXPLAYERS,COMMAND_FILTER_ALIVE, target_name, sizeof(target_name), tn_is_ml)) <= 0)
    {
        ReplyToTargetError(client, target_count);
        return Plugin_Handled;
    }
    for (int i = 0; i < target_count; i++)
        PerformEmote(client, target_list[i], amount);
    return Plugin_Handled;
}

// ============================================================
// Core: PerformEmote — single dispatch point
// ============================================================

static int lastWarnTick[MAXPLAYERS+1]; // Prevent client buffer overflow

void PerformEmote(int client, int target, int amount0)
{
    if (amount0 == PERFORM_STOP)
    {
        StopEmote(target);
        return;
    }
    int amount = GetAmount(amount0); // Rolls random emote/dance if needed
    if (amount<0 || amount>=numTotal)
    {
        if (IsValidClient(client))
        {
            int tick = GetGameTickCount();
            if (lastWarnTick[client]!=tick)
            {
                CPrintToChat(client, "%t", "INVALID_EMOTE_ID", 1, numTotal);
                lastWarnTick[client] = tick;
            }
        }
        return;
    }
    CreateEmote(target, amount, client);
}

// ============================================================
// Helpers
// ============================================================

stock void SetVisibility(int ent, bool visible)
{
    int r,g,b,a;
    GetEntityRenderColor(ent,r,g,b,a);
    int effects = GetEntProp(ent, Prop_Send, "m_fEffects");
    if (visible)
    {
        SetEntityRenderFx(ent,RENDERFX_NONE);
        SetEntityRenderColor(ent,r,g,b,255);
        effects &= ~EF_NODRAW;
    }
    else
    {
        StopAttachedParticles(ent);
        SetEntityRenderFx(ent,RENDERFX_FADE_FAST);
        SetEntityRenderColor(ent,r,g,b,0);
        effects |= EF_NODRAW;
    }
    SetEntProp(ent, Prop_Send, "m_fEffects", effects);
    ChangeEdictState(ent);
}

// Returns number of non-reserved free edict slots (<num if there aren't enough).
// Scans edict list from the top. All calls within a tick share one scan, and a successful call claims num slots.
stock int GetSafeFreeEdicts(int num = 1, int reserve = 100)
{
    if (!g_cvSafety.BoolValue) return num;
    static int tick = -1, curr, free;
    if (tick!=GetGameTickCount())
    {
        tick = GetGameTickCount();
        curr = GetEntityCount(); // this is somewhat stale, lowers only on map change
        free = GetMaxEntities()-reserve-curr; // negative when close to the limit
    }
    while (free<num && curr>(MaxClients+1))
    {
        curr -= 1;
        if (!IsValidEdict(curr)) free += 1;
    }
    if (free<num) return free;
    free -= num; // the caller is about to use these
    return num;
}

// Remove GameTime() cooldown. Fires only when entities are created/destroyed
stock void ResetCooldown(int ent)
{
    g_fCooldown[ent] = 0.0;
}

// Is cooldown active?
stock float CooldownRemaining(int ent)
{
    float max = g_cvCooldown.FloatValue;
    if (max<=0.0) return 0.0;
    float remain = g_fCooldown[ent] - GetGameTime();
    if (remain>max) return max;
    return remain;
}

// Activate gametime cooldown
stock void ApplyCooldown(int ent)
{
    if (g_cvCooldown.FloatValue<=0.0) return;
    g_fCooldown[ent] = GetGameTime() + g_cvCooldown.FloatValue;
}

// For deleting witch eye glow
stock void StopAttachedParticles(int ent)
{
    if (!g_bL4DD) return;
    TE_SetupStopAllParticles(ent);
    TE_SendToAll();
}

// Did client start/stop/terminate emote/dance within the last 0.1 seconds?
stock bool EmotedRecently(int client)
{
    if (client<=0 || client>MaxClients) return false;
    return 0.0<=(GetGameTime()-g_fLastDance[client])<=0.1;
}

// Stop dancer, if owner entity is not assigned to another dancer
stock void StopDancer(int i)
{
    if (i<0 || i>=MAXDANCERS) return;
    int ent = g_Dancers[i].ent;
    if (ent<=0) return;
    if (g_iDancers[ent]>=0 && g_iDancers[ent]!=i) return;
    StopEmote(ent);
}

stock int GetMaxDancers()
{
    int max = g_cvMaxDancers.IntValue;
    if (max<0) return 0;
    if (max>MAXDANCERS) return MAXDANCERS;
    return max;
}

// Find unoccupied dancer index. Respects dancers that are still cleaning up.
stock int GetFreeDancer()
{
    int max = GetMaxDancers();
    if (max<=0) return -1;
    int emote,skin;
    for (int i=0;i<max;i++)
    {
        if (g_Dancers[i].ent<=0) return i; // Slot is fully free
        emote = EntRefToEntIndex(g_Dancers[i].emoteRef);
        skin = EntRefToEntIndex(g_Dancers[i].skinRef);
        if (emote<=0 && skin<=0)
        {
            StopDancer(i);
            g_Dancers[i].ent = -1; // Mark as fully free slot
            return i;
        }
    }
    g_iFrameNoDancers = GetGameTickCount();
    return -1;
}

stock void GetMapBounds()
{
    if (!IsValidEntity(0))
    {
        RequestFrame(GetMapBounds);
        return;
    }
    GetEntPropVector(0,Prop_Data,"m_WorldMaxs",vOOB);
    AddVectors(vOOB,{100.0,100.0,100.0},vOOB);
}

// Convert 0-based amount value to random emote/dance ID
stock int GetAmount(int amount)
{
    switch (amount)
    {
        case PERFORM_RANDOM_ALL:   return numTotal>0  ? GetRandomInt(0,numTotal-1)              : PERFORM_STOP;
        case PERFORM_RANDOM_EMOTE: return numEmotes>0 ? GetRandomInt(0,numEmotes-1)             : PERFORM_STOP;
        case PERFORM_RANDOM_DANCE: return numDances>0 ? numEmotes + GetRandomInt(0,numDances-1) : PERFORM_STOP;
    }
    return amount;
}

// MENU ONLY
void RandomEmote(int ent)
{
    char sBuffer[32];
    g_cvFlagEmotesMenu.GetString(sBuffer, sizeof(sBuffer));
    if (IsValidClient(ent) && !CheckAdminFlags(ent, ReadFlagString(sBuffer)))
    {
        CPrintToChat(ent, "%t", "NO_EMOTES_ACCESS_FLAG");
        return;
    }
    PerformEmote(ent, ent, PERFORM_RANDOM_EMOTE);
}

// MENU ONLY
void RandomDance(int ent)
{
    char sBuffer[32];
    g_cvFlagDancesMenu.GetString(sBuffer, sizeof(sBuffer));
    if (IsValidClient(ent) && !CheckAdminFlags(ent, ReadFlagString(sBuffer)))
    {
        CPrintToChat(ent, "%t", "NO_DANCES_ACCESS_FLAG");
        return;
    }
    PerformEmote(ent, ent, PERFORM_RANDOM_DANCE);
}

void PopulateEmotesMenu(Menu menu, int client)
{
    static char info[8], name[ENTRY_SIZE], label[128];
    for (int i = 0; i < numEmotes; i++)
    {
        IntToString(i, info, sizeof(info));
        g_Emotes.GetString(i,name,ENTRY_SIZE,POS_NAME);
        if (TranslationPhraseExists(name)) FormatEx(label, sizeof(label), "[%d] %T", i + 1, name, client);
        else                               FormatEx(label, sizeof(label), "[%d] %s", i + 1, name);
        menu.AddItem(info, label);
    }
}

void PopulateDancesMenu(Menu menu, int client, int infoOffset = 0, int idOffset = 1)
{
    static char info[8], name[ENTRY_SIZE], label[128];
    for (int i = 0; i < numDances; i++)
    {
        IntToString(infoOffset + i, info, sizeof(info));
        g_Dances.GetString(i,name,ENTRY_SIZE,POS_NAME);
        if (TranslationPhraseExists(name)) FormatEx(label, sizeof(label), "[%d] %T", idOffset + i, name, client);
        else                               FormatEx(label, sizeof(label), "[%d] %s", idOffset + i, name);
        menu.AddItem(info, label);
    }
}

// Called from MenuAction_Select for both Emotes and Dances menus.
// baseOffset: 0 for emotes, numEmotes for dances (so PerformEmote gets the right index).
bool HandleEmoteMenuSelect(Menu menu, int client, int param2, int baseOffset)
{
    if (!IsClientInGame(client)) return false;
    bool displayed = menu.DisplayAt(client, GetMenuSelectionPosition(), MENU_TIME_FOREVER);
    char info[8];
    if (menu.GetItem(param2, info, sizeof(info)))
    {
        int idx = StringToInt(info);
        PerformEmote(client, client, baseOffset + idx);
    }
    return displayed;
}

// ============================================================
// Main menu
// ============================================================

Action Menu_Dance(int client)
{
    Menu menu = new Menu(MenuHandler1);

    char title[65];
    FormatEx(title, sizeof(title), "%T:", "TITLE_MAIM_MENU", client);
    menu.SetTitle(title);

    AddTranslatedMenuItem(menu, "", "RANDOM_EMOTE",  client);
    AddTranslatedMenuItem(menu, "", "RANDOM_DANCE",  client);
    AddTranslatedMenuItem(menu, "", "EMOTES_LIST",   client);
    AddTranslatedMenuItem(menu, "", "DANCES_LIST",   client);

    menu.ExitButton     = true;
    menu.ExitBackButton = false;
    menu.Display(client, MENU_TIME_FOREVER);

    return Plugin_Handled;
}

int MenuHandler1(Menu menu, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            switch (param2)
            {
                case 0: { RandomEmote(param1); Menu_Dance(param1); }
                case 1: { RandomDance(param1); Menu_Dance(param1); }
                case 2: EmotesMenu(param1);
                case 3: DancesMenu(param1);
            }
        }
        case MenuAction_End: delete menu;
    }
    return 0;
}

// ============================================================
// Emotes menu
// ============================================================

Action EmotesMenu(int client)
{
    char sBuffer[32];
    g_cvFlagEmotesMenu.GetString(sBuffer, sizeof(sBuffer));
    if (!CheckAdminFlags(client, ReadFlagString(sBuffer)))
    {
        CPrintToChat(client, "%t", "NO_EMOTES_ACCESS_FLAG");
        return Plugin_Handled;
    }

    Menu menu = new Menu(MenuHandlerEmotes);

    char title[65];
    FormatEx(title, sizeof(title), "%T:", "TITLE_EMOTES_MENU", client);
    menu.SetTitle(title);

    PopulateEmotesMenu(menu, client);

    menu.ExitButton     = true;
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);

    return Plugin_Handled;
}

int MenuHandlerEmotes(Menu menu, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End:
        {
            if (param1!=MenuEnd_Selected && menu) delete menu;
        }
        case MenuAction_Select:
        {
            if (!HandleEmoteMenuSelect(menu, param1, param2, 0) && menu) delete menu;
        }
        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack) Menu_Dance(param1);
        }
    }
    return 0;
}

// ============================================================
// Dances menu
// ============================================================

Action DancesMenu(int client)
{
    char sBuffer[32];
    g_cvFlagDancesMenu.GetString(sBuffer, sizeof(sBuffer));
    if (!CheckAdminFlags(client, ReadFlagString(sBuffer)))
    {
        CPrintToChat(client, "%t", "NO_DANCES_ACCESS_FLAG");
        return Plugin_Handled;
    }

    Menu menu = new Menu(MenuHandlerDances);

    char title[65];
    FormatEx(title, sizeof(title), "%T:", "TITLE_DANCES_MENU", client);
    menu.SetTitle(title);

    PopulateDancesMenu(menu, client, 0, numEmotes + 1);

    menu.ExitButton     = true;
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);

    return Plugin_Handled;
}

int MenuHandlerDances(Menu menu, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End:
        {
            if (param1!=MenuEnd_Selected && menu) delete menu;
        }
        case MenuAction_Select:
        {
            if (!HandleEmoteMenuSelect(menu, param1, param2, numEmotes) && menu) delete menu;
        }
        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack) Menu_Dance(param1);
        }
    }
    return 0;
}

static int amount_cached = -1;
static int inPreForward = -1;

// Make ent dance using 0-based EmoteID amount. client is who ordered CreateEmote (for feedback information)
Action CreateEmote(int ent, int amount, int client = 0)
{
    if (inPreForward!=-1 && inPreForward==GetGameTickCount()) return Plugin_Handled; // Dealing with recursion
    
    if (!g_bMapStarted || g_bDataFail || g_bModelFail || amount<0 || amount>=numTotal)
    {
        StopEmote(ent);
        if (ent==client && IsValidClient(client)) CPrintToChat(ent, "%t", "CANNOT_USE_NOW");
        return Plugin_Handled;
    }
    
    int EmoteClass = GetEmoteClass(ent);
    if (EmoteClass<=EMOTECLASS_INVALID)
    {
        StopEmote(ent);
        return Plugin_Handled;
    }
    
    bool IsClient = EmoteClass==EMOTECLASS_PLAYER;
    bool IsDancing = IsEntityDancing(ent); // this verifies emoteRef as well
    bool IsAdmin = client==0 || ( IsValidClient(client) && CheckCommandAccess(client,"is_a_sm_admin",ADMFLAG_GENERIC,true) );

    bool IgnoreCooldown = IsDancing && IsAdmin; // Ignore cooldown if entity is already dancing and admin/server forced another dance
    if (!IgnoreCooldown)
    {
        float remaining = CooldownRemaining(ent);
        if (remaining>0.0)
        {
            if (IsClient && ent==client) CPrintToChat(ent, "%t (%.2f s)", "COOLDOWN_EMOTES", remaining);
            return Plugin_Handled;
        }
    }

    L4DTeam team = IsClient ? view_as<L4DTeam>(GetClientTeam(ent)) : L4DTeam_Infected;

    int ground = -1;

    if (!IsDancing)
    {
        if (g_iFrameNoDancers!=0 && GetGameTickCount()==g_iFrameNoDancers)
        {
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_DANCER_LIMIT");
            return Plugin_Handled;
        }
        switch (EmoteClass)
        {
            case EMOTECLASS_PLAYER:
            {
                if (!IsPlayerAlive(ent))
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "MUST_BE_ALIVE");
                    return Plugin_Handled;
                }
                if (g_bRoundEnd && team==L4DTeam_Survivor)
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_ROUND_END");
                    return Plugin_Handled;
                }
                if (bIsPlayerIncapped(client))
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_INCAPPED");
                    return Plugin_Handled;
                }
                int buttons = GetClientButtons(client);
                if (buttons && (buttons&~ALLOWEDBUTTONS)>0)
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_BUTTONS");
                    return Plugin_Handled;
                }
                if (GetEntPropEnt(ent, Prop_Send, "moveparent")>0)
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_ATTACHED");
                    return Plugin_Handled;
                }
                if (GetEntityMoveType(ent)==MOVETYPE_LADDER)
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "STAY_ON_GROUND");
                    return Plugin_Handled;
                }
                if (!g_bRoundEnd)
                {
                    float speedLim = g_cvVelocity.FloatValue;
                    if (speedLim>0.0)
                    {
                        float speed = SquareRoot(ClientSpeedSq(ent));
                        if (speed>speedLim)
                        {
                            if (IsClient && ent==client) CPrintToChat(ent, "%t (%.1f>%.1f)", "MUST_STAND_STILL", speed, speedLim);
                            return Plugin_Handled;
                        }
                    }
                }
                if (g_bL4DD && L4D_IsPlayerStaggering(client))
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_STAGGER");
                    return Plugin_Handled;
                }
                ground = GetPlayerGroundEnt(ent);
                if (ground<0)
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "STAY_ON_GROUND");
                    return Plugin_Handled;
                }
                if (IsThrowingRock(ent))
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_ROCK");
                    return Plugin_Handled;
                }
                if (IsPlayerDominated(ent,team))
                {
                    if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_DOMINATED");
                    return Plugin_Handled;
                }
            }
            case EMOTECLASS_INFECTED:
            {
                if (!CanInfectedDance(ent)) return Plugin_Handled;
            }
            case EMOTECLASS_WITCH:
            {
                if (!CanWitchDance(ent)) return Plugin_Handled;
            }
        }
    }

    static EmoteData data; // This is cached and stale for performance. Do not modify data, only read from it.
    if (amount_cached!=amount)
    {
        PopulateEmoteData(amount,data);
        amount_cached = amount;
    }

    if (!data.intro[0])
    {
        StopEmote(ent);
        if (IsClient && ent==client) CPrintToChat(ent, "%t", "AMIN_1_INVALID");
        return Plugin_Handled;
    }

    int EmoteEnt = -1;
    int skin = -1;
    int dancer = -1;

    if (IsDancing)
    {
        dancer = g_iDancers[ent];
        EmoteEnt = EntRefToEntIndex(g_Dancers[dancer].emoteRef);
        skin = EntRefToEntIndex(g_Dancers[dancer].skinRef);
        if (skin<=0 || !IsValidEntity(skin)) skin = -1;
    }
    else
    {
        dancer = GetFreeDancer();
        if (dancer<0)
        {
            StopEmote(ent);
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_DANCER_LIMIT");
            return Plugin_Handled;
        }
    }

    bool ghost; // player is ghost on infected team
    bool self_visible; // player is able to see their own model in third person. Only survivors in L4D2.
    if (IsClient)
    {
        switch (team)
        {
            case L4DTeam_Infected: ghost = GetEntProp(ent, Prop_Send, "m_isGhost")>0;
            case L4DTeam_Survivor: self_visible = g_bL4D2;
        }
    }

    bool need_skin = !IsClient || (!self_visible && !IsFakeClient(ent));

    static char model[PLATFORM_MAX_PATH];
    
    int need_edicts;
    if (EmoteEnt<=0) need_edicts += 1;
    if (need_skin && skin<=0) need_edicts += 1;
    if (need_edicts)
    {
        if (GetSafeFreeEdicts(need_edicts)<need_edicts)
        {
            StopEmote(ent);
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_ENTITY_ERROR");
            return Plugin_Handled;
        }
        if (IsClient) GetClientModel(ent, model, PLATFORM_MAX_PATH);
        else          GetEntPropString(ent, Prop_Data, "m_ModelName", model, PLATFORM_MAX_PATH);
    }

    if (g_EmoteForward_Pre != null)
    {
        Action res = Plugin_Continue;
        inPreForward = GetGameTickCount();
        Call_StartForward(g_EmoteForward_Pre);
        Call_PushCell(ent);
        int error = Call_Finish(res); // this can throw an exception in SM 1.12 https://github.com/alliedmodders/sourcemod/pull/2510
        inPreForward = -1;
        // External plugin could have done anything, so we need to be careful at this point. Resorting to cheap checks.
        if (res == Plugin_Continue)
        {
            if (error != SP_ERROR_NONE)                                                     res = Plugin_Stop; // Error
            else if (IsDancing && (g_iDancers[ent]!=dancer || g_Dancers[dancer].ent!=ent))  res = Plugin_Stop; // Stopped emote
            else if (!IsValidEntity(ent))                                                   res = Plugin_Stop; // Entity was killed
        }
        if (res != Plugin_Continue)
        {
            StopEmote(ent);
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_DENIED");
            return Plugin_Handled;
        }
    }

    if (EmoteEnt<=0)
    {
        
        StopEmote(ent);
        if (GetEntityMoveType(ent)==MOVETYPE_NONE)
        {
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_FROZEN");
            return Plugin_Handled;
        }
        if ( IsClient && !DropCarryable(ent) )
        {
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_CARRYABLE");
            return Plugin_Handled;
        }

        EmoteEnt = CreateEntityByName("prop_dynamic_override");
        if (EmoteEnt<=0 || !IsValidEntity(EmoteEnt))
        {
            StopEmote(ent);
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_ENTITY_ERROR");
            return Plugin_Handled;
        }
        DispatchKeyValue(EmoteEnt, "targetname",            "emote");
        DispatchKeyValue(EmoteEnt, "model",                 g_sModelPath);
        DispatchKeyValue(EmoteEnt, "solid",                 "0");
        DispatchKeyValue(EmoteEnt, "rendermode",            "10"); // Don't Render
        DispatchKeyValue(EmoteEnt, "disableshadows",        "1");
        DispatchKeyValue(EmoteEnt, "disablereceiveshadows", "1");
        DispatchKeyValue(EmoteEnt, "DisableBoneFollowers",  "1"); // Save edicts
        DispatchKeyValueInt(EmoteEnt, "teamnumber",         team);
        ActivateEntity(EmoteEnt);
        DispatchSpawn(EmoteEnt);
        SetEntPropEnt(EmoteEnt, Prop_Send, "m_hOwnerEntity", ent);

        g_iDancers[ent] = dancer;
        if (EmoteEnt<=MAXENTITIES) g_iDancers[EmoteEnt] = dancer;
        g_Dancers[dancer].ent = ent;
        g_Dancers[dancer].emoteRef =   EntIndexToEntRef(EmoteEnt);
        g_Dancers[dancer].modelIndex = GetEntProp(ent, Prop_Send, "m_nModelIndex");
        g_Dancers[dancer].movetype =   GetEntityMoveType(ent);
        g_Dancers[dancer].sequence =   GetEntProp(ent, Prop_Send, "m_nSequence");
        g_Dancers[dancer].groundRef =  INVALID_ENT_REFERENCE;

        float vec[3], ang[3];
        if (IsClient)
        {
            SetEntityMoveType(ent, MOVETYPE_NONE);
            WeaponBlock(ent);
            GetClientAbsOrigin(ent, vec);
            GetClientAbsAngles(ent, ang);
            g_fLastPosition[ent] = vec;
            g_fLastAngles[ent]   = ang;
        }
        else
        {
            GetEntPropVector(ent, Prop_Send, "m_vecOrigin", vec);
            GetEntPropVector(ent, Prop_Send, "m_angRotation", ang);
        }
        
        ang[0] = 0.0; // prevent up-down rotation

        switch (EmoteClass)
        {
            case EMOTECLASS_PLAYER:
            {
                TeleportEntity(ent, NULL_VECTOR, NULL_VECTOR, {0.0,0.0,0.0}); // fix camera bob
                TeleportEntity(EmoteEnt, vec, ang, NULL_VECTOR);
                if (ground>0 && IsValidEntity(ground))
                {
                    g_Dancers[dancer].groundRef = EntIndexToEntRef(ground);
                    GetEntPropVector(ground, Prop_Data, "m_vecAbsOrigin", g_fGroundPos[ent]);
                    if (GetEmoteClass(ground)==EMOTECLASS_ELEVATOR) // parent to elevator
                    {
                        SetVariantString("!activator");
                        AcceptEntityInput(EmoteEnt, "SetParent", ground);
                        if (ground<=MAXENTITIES) g_iDancers[ground] = dancer;
                        SET_TRANSMIT_ALWAYS(ground);
                    }
                }
                SetVariantString("!activator");
                AcceptEntityInput(ent, "SetParent", EmoteEnt);
                TeleportEntity(ent, {0.0,0.0,0.0}, {0.0,0.0,0.0}, {0.0,0.0,0.0});
                SetCam(ent, team);
            }
            case EMOTECLASS_WITCH:
            {
                // Real witch will disappear with model swap to kill glowing eyes. Parent emote to witch.
                StopAttachedParticles(ent);
                if (g_iModelIndexFake>0) SetEntProp(ent, Prop_Send, "m_nModelIndex", g_iModelIndexFake);
                else                     SetVisibility(ent,false); // fallback (glowing eyes won't disappear)
                SetVariantString("!activator");
                AcceptEntityInput(EmoteEnt, "SetParent", ent);
                TeleportEntity(EmoteEnt,{0.0,0.0,0.0},{0.0,0.0,0.0},{0.0,0.0,0.0});
                SDKUnhook(ent,SDKHook_Think,ThinkWitch);
                SDKHook(ent,SDKHook_Think,ThinkWitch);
            }
            case EMOTECLASS_INFECTED:
            {
                // Infected will disappear with renderfx. Emote follows entity without parenting to preserve shadows.
                SetVisibility(ent,false);
                TeleportEntity(EmoteEnt, vec, ang, NULL_VECTOR);
                SDKUnhook(ent,SDKHook_Think,ThinkInfected);
                SDKHook(ent,SDKHook_Think,ThinkInfected);
            }
        }

        SET_TRANSMIT_ALWAYS(EmoteEnt);

        SDKUnhook(ent, SDKHook_TraceAttack,  DancerTraceAttack);
        SDKUnhook(ent, SDKHook_OnTakeDamage, DancerTakeDamage);
        SDKUnhook(ent, SDKHook_StartTouch,   DancerTouch);
        SDKUnhook(ent, SDKHook_EndTouch,     DancerTouch);
        SDKUnhook(ent, SDKHook_Touch,        DancerTouch);

        SDKHook(ent, SDKHook_TraceAttack,  DancerTraceAttack);
        SDKHook(ent, SDKHook_OnTakeDamage, DancerTakeDamage);
        if (IsClient)
        {
            SDKHook(ent, SDKHook_StartTouch,   DancerTouch);
            SDKHook(ent, SDKHook_EndTouch,     DancerTouch);
            SDKHook(ent, SDKHook_Touch,        DancerTouch);
        }

        float pose_rig,pose_x,pose_y;
        FillPoseParams(model,pose_rig,pose_x,pose_y);
        SetEntPropFloat(EmoteEnt, Prop_Send, "m_flPoseParameter", pose_rig, 0); // infected_rig -> Spitter and Jockey only
        SetEntPropFloat(EmoteEnt, Prop_Send, "m_flPoseParameter", pose_x,   1); // body_profile_x
        SetEntPropFloat(EmoteEnt, Prop_Send, "m_flPoseParameter", pose_y,   2); // body_profile_y
    }
    else
    {
        UnhookSingleEntityOutput(EmoteEnt, "OnAnimationDone", EndAnimation);
        UnhookSingleEntityOutput(EmoteEnt, "OnAnimationDone", StartLoopAnimation);
    }

    if (IsClient && g_cvHidePlayers.BoolValue)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!g_bHooked[i] && IsClientInGame(i))
            {
                SDKHook(i, SDKHook_SetTransmit, SetTransmit);
                g_bHooked[i] = true;
            }
        }
    }

    int effects;

    if (need_skin && skin<=0)
    {
        RemoveSkin(ent);
        skin = CreateEntityByName("commentary_dummy");
        if (skin<=0 || !IsValidEntity(skin))
        {
            StopEmote(ent);
            if (IsClient && ent==client) CPrintToChat(ent, "%t", "CANNOT_ENTITY_ERROR");
            return Plugin_Handled;
        }
        if (skin<=MAXENTITIES) g_iDancers[skin] = dancer;
        DispatchKeyValue(skin, "targetname",            "emote_skin");
        DispatchKeyValue(skin, "model",                 model);
        DispatchKeyValue(skin, "solid",                 "0");
        if (IsClient)
        {
            DispatchKeyValue(skin, "disableshadows",        "1");
            DispatchKeyValue(skin, "disablereceiveshadows", "1");
        }
        DispatchKeyValue(skin, "DisableBoneFollowers",  "1"); // Save edicts
        DispatchKeyValueInt(skin, "teamnumber",         team);
        DispatchSpawn(skin);
        SetEntPropEnt(skin, Prop_Send, "m_hOwnerEntity", ent);
        SetVariantString("!activator");
        AcceptEntityInput(skin, "SetParent", EmoteEnt);
        TeleportEntity(skin,{0.0,0.0,0.0},{0.0,0.0,0.0},{0.0,0.0,0.0});
        SetEntityMoveType(skin, MOVETYPE_NONE);
        SetEntityRenderMode(skin, RENDER_TRANSALPHA);
        if (ghost) SetEntityRenderColor(skin, 255, 255, 255, 100);
        if (IsClient) SDKHook(skin, SDKHook_SetTransmit, SetTransmitOwner);
        
        // Set skin effects
        effects = GetEntProp(skin,Prop_Send,"m_fEffects")|EF_BONEMERGE|EF_PARENT_ANIMATES;
        if (IsClient) effects |= EF_NOSHADOW|EF_NORECEIVESHADOW;
        if (g_cvFastCull.BoolValue) effects |= EF_BONEMERGE_FASTCULL;
        else                        effects &= ~EF_BONEMERGE_FASTCULL;
        SetEntProp(skin,Prop_Send,"m_fEffects",effects);

        g_Dancers[dancer].skinRef = EntIndexToEntRef(skin);

        // Clone color, skin, body
        if (!ghost)
        {
            int r, g, b, a;
            GetEntityRenderColor(ent,r,g,b,a);
            SetEntityRenderColor(skin,r,g,b, a<=0 ? 255 : a);
        }
        SetEntProp(skin, Prop_Send, "m_nBody", GetEntProp(ent, Prop_Send, "m_nBody"));
        SetEntProp(skin, Prop_Send, "m_nSkin", GetEntProp(ent, Prop_Send, "m_nSkin"));
        
    }
    else if (!need_skin)
    {
        RemoveSkin(ent);
        skin = -1;
    }

    // Set entity effects
    if (IsClient)
    {
        g_fLastDance[ent] = GetGameTime();
        effects = GetEntProp(ent,Prop_Send,"m_fEffects");
        effects |= EF_BONEMERGE|EF_PARENT_ANIMATES|EF_BONEMERGE_FASTCULL; // need fastcull here or camera will shake
        SetEntProp(ent,Prop_Send,"m_fEffects",effects);
    }

    SetVariantString(data.intro);
    AcceptEntityInput(EmoteEnt, "SetAnimation");
    SetEntPropFloat(EmoteEnt, Prop_Send, "m_flCycle", 0.0);
    SetEntPropFloat(EmoteEnt, Prop_Send, "m_flPlaybackRate", g_cvSpeed.FloatValue);
    g_Dancers[dancer].firstCycle = true;
    g_Dancers[dancer].cycle = 0.0;
    g_Dancers[dancer].tAnimStart = GetGameTime();

    // Check if animation will loop automatically
    bool IsLooping = GetEntProp(EmoteEnt, Prop_Data,"m_bSequenceLoops")>0;

    if (data.loop[0])
    {
        // Start the loop ourselves, otherwise the dance switches to DanceMoves after the intro.
        HookSingleEntityOutput(EmoteEnt, "OnAnimationDone", StartLoopAnimation);
        IsLooping = true;
        strcopy(g_Dancers[dancer].anim,ENTRY_SIZE,data.loop);
        g_Dancers[dancer].intro = strcmp(data.loop,data.intro,false)!=0;
    }
    else
    {
        strcopy(g_Dancers[dancer].anim,ENTRY_SIZE,data.intro);
        g_Dancers[dancer].intro = false;
    }

    g_Dancers[dancer].hasIntro = g_Dancers[dancer].intro;

    if (!IsLooping) HookSingleEntityOutput(EmoteEnt, "OnAnimationDone", EndAnimation, true);

    // Check if we are going to sync looping audio and animation
    if (!CreateEmoteSound(ent,EmoteClass,ghost,data.sound))
    {
        g_Dancers[dancer].sync = false;
        StopEmoteSound(ent);
    }
    else
    {
        g_Dancers[dancer].sync = IsLooping && g_cvSoundLoop.BoolValue;
    }

    // Process intro sounds
    if (!CreateEmoteSound(ent,EmoteClass,ghost,data.sound_intro,true)) StopEmoteSound(ent,true);
    
    g_Dancers[dancer].amount = amount;
    g_Dancers[dancer].driver_animation = data.driver_animation;
    ApplyCooldown(ent); // Only once the emote is running, refused attempts must not trigger it

    if (g_EmoteForward != null)
    {
        Call_StartForward(g_EmoteForward);
        Call_PushCell(ent);
        Call_Finish();
    }
    
    return Plugin_Handled;
}

Action DancerTraceAttack(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &ammotype, int hitbox, int hitgroup)
{
    if (damage<=0.0 || !DamageStopsEmote(victim,attacker)) return Plugin_Continue;
    SDKUnhook(victim,SDKHook_TraceAttack,DancerTraceAttack);
    if (IsEntityDancing(victim)) StopEmote(victim);
    return Plugin_Continue;
}

Action DancerTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
    if (damage<=0.0) return Plugin_Continue;
    if (IsEntityDancing(victim))
    {
        int ground = EntRefToEntIndex(g_Dancers[g_iDancers[victim]].groundRef);
        if (GetEmoteClass(ground)==EMOTECLASS_ELEVATOR)
        {
            // Stop crush damage from elevator, allow damage from player,witch,infected,etc.
            if (damagetype&DMG_CRUSH && GetEmoteClass(attacker)<=EMOTECLASS_INVALID) return Plugin_Handled;
            // char class[64] = "none";
            // if (inflictor>=0 && IsValidEntity(inflictor)) GetEntityClassname(inflictor, class, sizeof(class));
            // LogMessage("DancerTakeDamage: ground %d inflictor %d (%s) attacker %d damage %f type %d", ground, inflictor, class, attacker, damage, damagetype);
        }
        if (!DamageStopsEmote(victim,attacker)) return Plugin_Continue;
        SDKUnhook(victim,SDKHook_OnTakeDamage,DancerTakeDamage);
        StopEmote(victim);
        return Plugin_Continue;
    }
    SDKUnhook(victim,SDKHook_OnTakeDamage,DancerTakeDamage);
    return Plugin_Continue;
}

// Does damage from attacker stop the emote of victim? Common infected and witches always stop.
bool DamageStopsEmote(int victim, int attacker)
{
    if (victim>MaxClients || g_cvDamageStop.IntValue==2) return true;
    if (g_cvDamageStop.IntValue==0) return false;
    int EmoteClass = GetEmoteClass(attacker);
    if (EmoteClass==EMOTECLASS_INVALID) return false; // World damage has no team
    bool infected = EmoteClass!=EMOTECLASS_PLAYER || view_as<L4DTeam>(GetClientTeam(attacker))==L4DTeam_Infected;
    return infected != (view_as<L4DTeam>(GetClientTeam(victim))==L4DTeam_Infected);
}

// Transmit skin only to its owner
Action SetTransmitOwner(int skin, int viewer)
{
    if (GetEntPropEnt(skin,Prop_Send,"m_hOwnerEntity")==viewer) return Plugin_Continue;
    return Plugin_Handled;
}

// ============================================================
// Check if entity can dance
// ============================================================

stock bool IsPlayerDominated(const int client, L4DTeam team)
{
    if (team==L4DTeam_Survivor)
    {
        if (GetEntPropEnt(client, Prop_Send, "m_pounceAttacker")>0) return true;
        if (GetEntPropEnt(client, Prop_Send, "m_tongueOwner")>0) return true;
        if (g_bL4D2)
        {
            if (GetEntPropEnt(client, Prop_Send, "m_pummelAttacker")>0) return true;
            if (GetEntPropEnt(client, Prop_Send, "m_carryAttacker")>0) return true;
            if (GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker")>0) return true;
        }
    }
    return false;
}

stock float ClientSpeedSq(int client)
{
    float vel[3];
    GetEntPropVector(client, Prop_Data , "m_vecVelocity", vel);
    return GetVectorLength(vel,true);
}

stock bool CanInfectedDance(int ent)
{
    if (GetEntProp(ent,Prop_Data,"m_iHealth")<=0) return false;
    if (g_bL4D2) // Avoiding floating organs and stuff
    {
        if (GetEntProp(ent,Prop_Send,"m_iRequestedWound1")>=0) return false;
        if (GetEntProp(ent,Prop_Send,"m_iRequestedWound2")>=0) return false;
    }
    if (g_bSurvivorsLost) return true;
    if (g_bFinale) return false;
    if (g_bL4DD && L4D_IsSurvivalMode()) return false;
    if (GetEntProp(ent,Prop_Send,"m_clientLookatTarget")>0) return false;
    if (GetEntProp(ent,Prop_Send,"m_mobRush")>0) return false;
    return true;
}

stock bool CanWitchDance(int ent)
{
    if (GetEntProp(ent,Prop_Data,"m_iHealth")<=0) return false;
    if (g_bSurvivorsLost) return true;
    if (GetEntProp(ent,Prop_Send,"m_mobRush")>0) return false;
    if (GetEntPropFloat(ent,Prop_Send,"m_rage")>0.0) return false;
    if (g_bL4D2 && GetEntPropFloat(ent,Prop_Send,"m_wanderrage")>0.0) return false;
    return true;
}

// ============================================================
// Animation end
// ============================================================

void EndAnimation(const char[] output, int caller, int activator, float delay)
{
    if (caller<=0) return;
    int ent = GetEmoteActivator(EntIndexToEntRef(caller));
    if (ent<=0) return;
    int d = g_iDancers[ent];
    if (d<0) return;
    StopEmote(ent);
}

void StartLoopAnimation(const char[] output, int caller, int activator, float delay)
{
    int ent = GetEmoteActivator(EntIndexToEntRef(caller));
    if (ent<=0) return;
    int d = g_iDancers[ent];
    if (d<0) return;
    SetVariantString(g_Dancers[d].anim);
    AcceptEntityInput(caller, "SetDefaultAnimation");
    SetEntPropFloat(g_Dancers[d].emoteRef, Prop_Send, "m_flCycle", 0.0);
    SetEntPropFloat(g_Dancers[d].emoteRef, Prop_Send, "m_flPlaybackRate", g_cvSpeed.FloatValue);
    g_Dancers[d].firstCycle = g_Dancers[d].intro;
    g_Dancers[d].intro = false;
    g_Dancers[d].cycle = 0.0;
    g_Dancers[d].tAnimStart = GetGameTime(); // the engine restarts the animation right after this output
}

// Return -1 on failure, entity index otherwise
int GetEmoteActivator(int iEntRefDancer)
{
    if (iEntRefDancer == INVALID_ENT_REFERENCE) return -1;
    int owner = GetEntPropEnt(iEntRefDancer, Prop_Send, "m_hOwnerEntity");
    if (IsEntityDancing(owner) && g_Dancers[g_iDancers[owner]].emoteRef==iEntRefDancer)
        return owner;
    return -1;
}

// ============================================================
// Stop / Terminate emote
// ============================================================

// Full cleanup
void StopEmote(int ent)
{
    if (ent<=0 || ent>MAXENTITIES) return;
    
    int dancer = g_iDancers[ent];
    if (dancer<0) return;
    ApplyCooldown(ent);
    if (0<ent<=MaxClients) g_fLastDance[ent] = GetGameTime();
    if (g_Dancers[dancer].ent!=ent) return;

    int modelIndex = g_Dancers[dancer].modelIndex;
    int EmoteClass = GetEmoteClass(ent);
    bool valid_ent = EmoteClass!=EMOTECLASS_INVALID;
    bool valid_client = EmoteClass==EMOTECLASS_PLAYER;

    int iEmoteEnt = EntRefToEntIndex(g_Dancers[dancer].emoteRef);
    if (0<iEmoteEnt<=MAXENTITIES) g_iDancers[iEmoteEnt] = -1;
    int parent =    valid_ent ? GetEntPropEnt(ent, Prop_Send, "moveparent") : -1;

    int seq;
    float cycle;
    if (valid_ent)
    {
        seq = GetEntProp(ent, Prop_Send, "m_nSequence");
        if (seq==0) seq = g_Dancers[dancer].sequence;
        cycle = GetEntPropFloat(ent, Prop_Send, "m_flCycle");
    }

    // Clear parent, unless the parent is not what we expected (maybe from another plugin?)
    if ( valid_client && (parent<=0 || parent==iEmoteEnt) )
    {
        float pos[3];
        pos = g_fLastPosition[ent];
        if (parent>0) TeleportEntity(ent, {0.0,0.0,0.0}, NULL_VECTOR, NULL_VECTOR); // remove any offset added by an elevator
        if (parent<=0 || g_Dancers[dancer].groundRef!=INVALID_ENT_REFERENCE) GetClientAbsOrigin(ent, pos);
        if (parent>0)
        {
            bool still = ClientSpeedSq(ent)<1.0;
            AcceptEntityInput(ent, "ClearParent");
            if (still) TeleportEntity(ent, NULL_VECTOR, NULL_VECTOR, {0.0,0.0,0.0}); // cancel any speed from ground entity
        }
        if (g_cvTeleportBack.BoolValue)
        {
            TeleportEntity(ent, pos, g_fLastAngles[ent], NULL_VECTOR);
        }
        else if (g_Dancers[dancer].groundRef!=INVALID_ENT_REFERENCE)
        {
            TeleportEntity(ent, pos, NULL_VECTOR, NULL_VECTOR);
        }
        int effects = GetEntProp(ent, Prop_Send, "m_fEffects");
        effects &= ~(EF_BONEMERGE|EF_BONEMERGE_FASTCULL|EF_PARENT_ANIMATES);
        SetEntProp(ent, Prop_Send, "m_fEffects", effects);
    }

    if (valid_ent)
    {
        SDKUnhook(ent, SDKHook_Think,        ThinkWitch);
        SDKUnhook(ent, SDKHook_Think,        ThinkInfected);
        SDKUnhook(ent, SDKHook_TraceAttack,  DancerTraceAttack);
        SDKUnhook(ent, SDKHook_OnTakeDamage, DancerTakeDamage);
        SDKUnhook(ent, SDKHook_StartTouch,   DancerTouch);
        SDKUnhook(ent, SDKHook_EndTouch,     DancerTouch);
        SDKUnhook(ent, SDKHook_Touch,        DancerTouch);
        StopEmoteSound(ent,false);
        StopEmoteSound(ent,true);
    }
    else
    {
        g_Dancers[dancer].tSoundEnd = -1.0;
    }

    RemoveSkin(ent);
    g_iDancers[ent] = -1;

    if (iEmoteEnt>0 && IsValidEntity(iEmoteEnt))
    {
        AcceptEntityInput(iEmoteEnt, "ClearParent");
        UnhookSingleEntityOutput(iEmoteEnt, "OnAnimationDone", EndAnimation);
        UnhookSingleEntityOutput(iEmoteEnt, "OnAnimationDone", StartLoopAnimation);
        CleanRemoveEntity(iEmoteEnt);
    }

    switch (EmoteClass)
    {
        case EMOTECLASS_PLAYER:
        {
            ResetCam(ent);
            WeaponUnblock(ent);
            if ( GetEntityMoveType(ent)==MOVETYPE_NONE && g_Dancers[dancer].movetype!=MOVETYPE_NONE && IsPlayerAlive(ent) && !bIsPlayerIncapped(ent) )
                SetEntityMoveType(ent, g_Dancers[dancer].movetype);
            else
                CreateTimer(0.1, Timer_CheckMoveType, GetClientUserId(ent), TIMER_FLAG_NO_MAPCHANGE);
        }
        case EMOTECLASS_WITCH:
        {
            SetEntProp(ent, Prop_Send, "m_nModelIndex", modelIndex);
            if (g_iModelIndexFake<=0) SetVisibility(ent,true); // if fake model index method failed
        }
        case EMOTECLASS_INFECTED:
        {
            SetVisibility(ent,true);
        }
    }

    if (valid_ent) // Trying to fix T-posing, A-posing models, Spitter A-posing sideways, etc.
    {
        SetEntProp(ent, Prop_Send, "m_nSequence", seq);
        SetEntPropFloat(ent, Prop_Send, "m_flCycle", cycle);
        ChangeEdictState(ent);
    }
}

// Less cleanup. Fires only when entities are created or destroyed
void TerminateEmote(int ent)
{
    if (ent<=0 || ent>MAXENTITIES) return;
    ResetCooldown(ent);
    if (g_iDancers[ent]<0) return;
    if (0<ent<=MaxClients) g_fLastDance[ent] = GetGameTime();
    if (g_Dancers[g_iDancers[ent]].ent!=ent) return;

    int EmoteClass = GetEmoteClass(ent);
    bool valid_ent = EmoteClass!=EMOTECLASS_INVALID;
    bool valid_client = EmoteClass==EMOTECLASS_PLAYER;

    int iEmoteEnt = EntRefToEntIndex(g_Dancers[g_iDancers[ent]].emoteRef);
    if (0<iEmoteEnt<=MAXENTITIES) g_iDancers[iEmoteEnt] = -1;
    int parent =    valid_ent ? GetEntPropEnt(ent, Prop_Send, "moveparent") : -1;

    // Clear parent, unless the parent is not what we expected (maybe from another plugin?)
    if ( valid_client && (parent<=0 || parent==iEmoteEnt) )
    {
        float pos[3];
        pos = g_fLastPosition[ent];
        if (parent>0) TeleportEntity(ent, {0.0,0.0,0.0}, NULL_VECTOR, NULL_VECTOR); // remove any offset added by an elevator
        if (parent<=0 || g_Dancers[g_iDancers[ent]].groundRef!=INVALID_ENT_REFERENCE) GetClientAbsOrigin(ent, pos);
        if (parent>0) AcceptEntityInput(ent, "ClearParent");
        if (g_cvTeleportBack.BoolValue)
        {
            TeleportEntity(ent, pos, g_fLastAngles[ent], NULL_VECTOR);
        }
        else if (g_Dancers[g_iDancers[ent]].groundRef!=INVALID_ENT_REFERENCE)
        {
            TeleportEntity(ent, pos, NULL_VECTOR, NULL_VECTOR);
        }
        int effects = GetEntProp(ent, Prop_Send, "m_fEffects");
        effects &= ~(EF_BONEMERGE|EF_BONEMERGE_FASTCULL|EF_PARENT_ANIMATES); // Remove bonemerge flags, hopefully that fixes the shadow issue
        SetEntProp(ent, Prop_Send, "m_fEffects", effects);
    }
    
    if (valid_ent)
    {
        StopEmoteSound(ent,false);
        StopEmoteSound(ent,true);
    }
    else g_Dancers[g_iDancers[ent]].tSoundEnd = -1.0;
    
    RemoveSkin(ent);
    g_iDancers[ent] = -1;

    if (iEmoteEnt>0 && IsValidEntity(iEmoteEnt))
    {
        AcceptEntityInput(iEmoteEnt, "ClearParent");
        UnhookSingleEntityOutput(iEmoteEnt, "OnAnimationDone", EndAnimation);
        UnhookSingleEntityOutput(iEmoteEnt, "OnAnimationDone", StartLoopAnimation);
        CleanRemoveEntity(iEmoteEnt);
    }

    if (valid_client) ReleaseTransmitHooks();
}

// ============================================================
// Sounds/music
// ============================================================

// Channel gets assigned automatically
#define SNDCHAN_INTRO SNDCHAN_AUTO

stock int GetChan()
{
    int chan = g_cvLoud.IntValue;
    if (chan<0)       return SNDCHAN_AUTO;   // Automatic channel, no audio stacking, sounds fail to play sometimes
    else if (chan==0) return SNDCHAN_ITEM;   // Flashlight cuts off audio, no audio stacking
    else              return SNDCHAN_WEAPON; // Audio stacking
}

// return true if sound was emitted, otherwise false.
stock bool CreateEmoteSound(int ent, int EmoteClass, bool ghost, const char[] sound, bool intro = false)
{
    if (!sound[0]) return false;
    if (!g_bSoundsCached) return false;
    if (g_iDancers[ent]<0) return false;
    if (!g_cvSounds.BoolValue) return false;
    if (g_cvSoundVolume.FloatValue<=0.0) return false;
    if (g_cvSoundLevel.IntValue<=0) return false;
    switch (EmoteClass)
    {
        case EMOTECLASS_WITCH:
        {
            if (g_cvSounds.IntValue<2) return false;
        }
        case EMOTECLASS_INFECTED:
        {
            if (g_cvSounds.IntValue<3) return false;
        }
    }
    static char relSoundPath[PLATFORM_MAX_PATH];
    GetEmoteRandomSoundPath(sound,relSoundPath,PLATFORM_MAX_PATH);
    if (!relSoundPath[0]) return false;
    int source = ent;
    //int source = EntRefToEntIndex(g_Dancers[g_iDancers[ent]].emoteRef);
    //if (source<=0) return false;
    int chan = intro ? SNDCHAN_INTRO : GetChan();
    if (!intro)
    {
        // Only stop a sound that is still playing: a stop sent together with the restart can arrive late and mute the new sound
        if (GetGameTime()<g_Dancers[g_iDancers[ent]].tSoundEnd && (chan==SNDCHAN_AUTO || g_Dancers[g_iDancers[ent]].SNDCHAN!=chan)) StopEmoteSound(ent);
        g_Dancers[g_iDancers[ent]].tSoundEnd = GetGameTime() + GetEmoteSoundDuration(relSoundPath);
        g_Dancers[g_iDancers[ent]].SNDCHAN = chan;
    }
    else if (chan==SNDCHAN_AUTO)
    {
        StopEmoteSound(ent,intro);
    }
    if (ghost) // If ghost, emit sound selectively.
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i)) continue;
            if (view_as<L4DTeam>(GetClientTeam(i))==L4DTeam_Survivor) continue;
            EmitSoundToClient(i,relSoundPath,source,chan,g_cvSoundLevel.IntValue,_,g_cvSoundVolume.FloatValue);
        }
    }
    else
    {
        EmitSoundToAll(relSoundPath,source,chan,g_cvSoundLevel.IntValue,_,g_cvSoundVolume.FloatValue);
    }
    return true;
}

stock float GetEmoteSoundDuration(const char[] relSoundPath)
{
    if (!g_cvSoundLoop.BoolValue || g_SoundDuration==null || g_SoundDuration.Size<=0) return LONGEST_SOUND;
    float duration;
    if (!g_SoundDuration.GetValue(relSoundPath,duration)) return LONGEST_SOUND;
    return duration;
}

static ArrayList soundList;

// For given sound label with multiple sounds separated by commas, load a random one into buffer.
// buffer is relative to sounds folder.
stock void GetEmoteRandomSoundPath(const char[] sound, char[] buffer, int maxlen)
{
    if (!sound[0])
    {
        buffer[0]=0;
        return;
    }
    static char soundNameBuffer[ENTRY_SIZE];
    if (StrContains(sound, ",") != -1)
    {
        if (soundList == null) soundList = new ArrayList(ByteCountToCells(ENTRY_SIZE));
        else                   soundList.Clear();
        int offset, next;
        while (sound[offset])
        {
            next = SplitString(sound[offset], ",", soundNameBuffer, ENTRY_SIZE);
            if (next == -1) strcopy(soundNameBuffer, ENTRY_SIZE, sound[offset]);
            ReplaceString(soundNameBuffer, ENTRY_SIZE, ",", "");
            TrimString(soundNameBuffer);
            if (soundNameBuffer[0]) soundList.PushString(soundNameBuffer);
            if (next == -1) break;
            offset += next;
        }
        int count = soundList.Length;
        if (count)
            soundList.GetString(count>1 ? GetRandomInt(0,count-1) : 0, soundNameBuffer, ENTRY_SIZE);
        else
        {
            buffer[0] = 0;
            return;
        }
    }
    else
    {
        strcopy(soundNameBuffer, ENTRY_SIZE, sound);
    }
    TrimString(soundNameBuffer);
    if (!soundNameBuffer[0])
    {
        buffer[0]=0;
        return;
    }
    FormatEx(buffer, maxlen, "%s%s.mp3", SOUND_BASE_PATH, soundNameBuffer);
}

// Stop all possible sounds associated with emote/dance
void StopEmoteSound(int ent, bool intro = false)
{
    if (g_iDancers[ent]<0) return;
    if (!intro)
    {
        if (g_Dancers[g_iDancers[ent]].tSoundEnd<0.0) return; // no sound was played
        g_Dancers[g_iDancers[ent]].tSoundEnd = -1.0; // mark sound as stopped
    }
    static char sound[ENTRY_SIZE];
    int amount = g_Dancers[g_iDancers[ent]].amount;
    if (amount>=numEmotes) g_Dances.GetString(amount-numEmotes,sound,ENTRY_SIZE,intro ? POS_SOUND_INTRO : POS_SOUND);
    else                      g_Emotes.GetString(amount             ,sound,ENTRY_SIZE,intro ? POS_SOUND_INTRO : POS_SOUND);
    if (!sound[0]) return;
    static char entry[ENTRY_SIZE];
    int offset, next;
    while (sound[offset]!=0)
    {
        next = SplitString(sound[offset], ",", entry, ENTRY_SIZE);
        if (next == -1) strcopy(entry, ENTRY_SIZE, sound[offset]);
        ReplaceString(entry, ENTRY_SIZE, ",", "");
        TrimString(entry);
        if (entry[0]) StopEmoteSoundSpecific(ent,entry,intro ? SNDCHAN_INTRO : g_Dancers[g_iDancers[ent]].SNDCHAN);
        if (next == -1) break;
        offset += next;
    }
}

void StopEmoteSoundSpecific(int ent, const char[] sound, int chan)
{
    static char relSoundPath[PLATFORM_MAX_PATH];
    FormatEx(relSoundPath, PLATFORM_MAX_PATH, "%s%s.mp3", SOUND_BASE_PATH, sound);
    int source = ent;
    //int source = EntRefToEntIndex(g_Dancers[g_iDancers[ent]].emoteRef);
    //if (source<=0) return;
    StopSound(source, chan, relSoundPath);
}

// Check if sound and animation need to be synchronized
stock void CheckSync(int ent)
{
    int d = g_iDancers[ent];
    if (!g_Dancers[d].sync) return; // Disabled
    if (g_Dancers[d].tSoundEnd<0.0)  // No sound
    {
        g_Dancers[d].sync = false;
        return;
    }
    if (g_Dancers[d].firstCycle)
    {
        float cycle = GetEntPropFloat(g_Dancers[d].emoteRef, Prop_Send, "m_flCycle");
        if (cycle<g_Dancers[d].cycle || (cycle>=1.0 && !g_Dancers[d].intro)) g_Dancers[d].firstCycle = false;
        g_Dancers[d].cycle = cycle;
    }
    bool ReplaySound;
    bool ReplayAnim;
    if (g_Dancers[d].driver_animation)
    {
        // Animation drives, sound follows.
        if (!g_Dancers[d].firstCycle)
        {
            ReplaySound = true;
            ReplayAnim = true;
        }
    }
    else
    {
        // Sound drives, animation follows.
        if (GetGameTime()>=g_Dancers[d].tSoundEnd)
        {
            // Sound ended
            ReplaySound = true;
            if (!g_Dancers[d].firstCycle || g_Dancers[d].cycle<=0.01 || g_Dancers[d].cycle>=0.99)
                ReplayAnim = true; // animation cycled at least once or we're close to animation start/end
        }
    }
    if (ReplayAnim && (GetGameTime()-g_Dancers[d].tAnimStart)<ANIM_RESTART_GUARD)
    {
        // The animation restarted moments ago, usually by the engine at the end of the loop.
        // A second restart inside one network update cancels the first on clients and freezes the dance.
        if (g_Dancers[d].hasIntro)
        {
            g_Dancers[d].firstCycle = false; // keep the intro replay pending until the guard window passes
            return;
        }
        ReplayAnim = false;              // the loop already restarted, only restart the sound
        g_Dancers[d].firstCycle = true;
        g_Dancers[d].cycle = 0.0;        // the restart just happened, avoid a false cycle drop next tick
    }
    if (ReplaySound && ReplayAnim && g_Dancers[d].hasIntro)
    {
        CreateEmote(ent,g_Dancers[d].amount);
        return;
    }
    if (ReplaySound)
    {
        int EmoteClass = GetEmoteClass(ent);
        int amount = g_Dancers[d].amount;
        char sound[ENTRY_SIZE];
        if (amount>=numEmotes) g_Dances.GetString(amount-numEmotes,sound,ENTRY_SIZE,POS_SOUND);
        else                   g_Emotes.GetString(amount          ,sound,ENTRY_SIZE,POS_SOUND);
        bool ghost;
        if (EmoteClass==EMOTECLASS_PLAYER && view_as<L4DTeam>(GetClientTeam(ent)) == L4DTeam_Infected)
            ghost = GetEntProp(ent, Prop_Send, "m_isGhost")>0;
        if (!CreateEmoteSound(ent,EmoteClass,ghost,sound))
        {
            StopEmoteSound(ent);
            g_Dancers[d].sync = false;
        }
    }
    if (ReplayAnim)
    {
        SetVariantString(g_Dancers[d].anim);
        AcceptEntityInput(g_Dancers[d].emoteRef, "SetAnimation");
        SetEntPropFloat(g_Dancers[d].emoteRef, Prop_Send, "m_flCycle", 0.0);
        SetEntPropFloat(g_Dancers[d].emoteRef, Prop_Send, "m_flPlaybackRate", g_cvSpeed.FloatValue);
        g_Dancers[d].tAnimStart = GetGameTime();
        g_Dancers[d].firstCycle = true;
        g_Dancers[d].cycle = 0.0;
    }
}

// The engine resets playback rate to 1.0 whenever it restarts the animation itself
stock void KeepPlaybackRate(int ent)
{
    int d = g_iDancers[ent];
    if (d<0) return;
    float rate = g_cvSpeed.FloatValue;
    if (GetEntPropFloat(g_Dancers[d].emoteRef, Prop_Send, "m_flPlaybackRate") != rate)
        SetEntPropFloat(g_Dancers[d].emoteRef, Prop_Send, "m_flPlaybackRate", rate);
}

void Changed_SNDCHAN(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (strcmp(oldValue,newValue,false)==0) return;
    Check_SNDCHAN();
}

void Check_SNDCHAN()
{
    static bool hooked;
    bool should_hook = !g_bDataFail && !g_bModelFail && g_cvSounds.BoolValue && g_bSoundsCached && GetChan()!=SNDCHAN_AUTO;
    if (should_hook==hooked) return;
    if (should_hook) AddNormalSoundHook(DancerSound); // Prevent static channel sound from being overriden when entity is dancing
    else             RemoveNormalSoundHook(DancerSound);
    hooked = should_hook;
}

// Protect static channel sound from being overriden when entity is dancing
Action DancerSound(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH],
                   int &entity, int &channel, float &volume, int &level, int &pitch, int &flags,
                   char soundEntry[PLATFORM_MAX_PATH], int &seed)
{
    if (flags&SND_STOP) return Plugin_Continue; // Always let through stop sound commands
    switch (channel)
    {
        case SNDCHAN_ITEM,SNDCHAN_WEAPON:
        {
            if (!IsEntityDancing(entity)) return Plugin_Continue; // Not dancing
            if (channel != g_Dancers[g_iDancers[entity]].SNDCHAN) return Plugin_Continue; // Channel is OK
            if (g_Dancers[g_iDancers[entity]].tSoundEnd<0.0) return Plugin_Continue; // Nothing to protect
            if (strncmp(sample,"kodua",5,false)==0) return Plugin_Continue; // Sound is whitelisted
            return Plugin_Stop;
        }
        default:
        {
            return Plugin_Continue; // Channel is OK
        }
    }
}

// ============================================================
// Weapon block / unblock
// ============================================================

void WeaponBlock(int client)
{
    SDKHook(client, SDKHook_WeaponCanUse,  WeaponCanUseSwitch);
    SDKHook(client, SDKHook_WeaponSwitch,  WeaponCanUseSwitch);
    if (g_cvHideWeapons.BoolValue) SDKHook(client, SDKHook_PostThinkPost, OnPostThinkPost);
    g_iWeaponHandEnt[client] = INVALID_ENT_REFERENCE;
    int iEnt = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    if (iEnt>0 && IsValidEntity(iEnt))
    {
        g_iWeaponHandEnt[client] = EntIndexToEntRef(iEnt);
        SetEntPropEnt(client, Prop_Send, "m_hActiveWeapon", -1);
    }
}

// Carryables (propane, gascan, gnome...) can't be held while emoting.
bool DropCarryable(int client)
{
    int iCarry = GetPlayerWeaponSlot(client, 5);
    if (iCarry<=0 || GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon") != iCarry) return true;
    static char sClass[64];
    for (int slot = 0; slot <= 4; slot++)
    {
        int iWeapon = GetPlayerWeaponSlot(client, slot);
        if (iWeapon<=0) continue;
        if (!GetEntityClassname(iWeapon, sClass, sizeof(sClass))) continue;
        FakeClientCommand(client, "use %s", sClass);
        break;
    }
    return GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon") != iCarry;
}

void WeaponUnblock(int client)
{
    SDKUnhook(client, SDKHook_WeaponCanUse,  WeaponCanUseSwitch);
    SDKUnhook(client, SDKHook_WeaponSwitch,  WeaponCanUseSwitch);
    SDKUnhook(client, SDKHook_PostThinkPost, OnPostThinkPost);
    ReleaseTransmitHooks();
    if (g_iWeaponHandEnt[client] != INVALID_ENT_REFERENCE && IsPlayerAlive(client))
    {
        // Only restore a weapon the player still owns, otherwise the game picks the next one.
        int iEnt = EntRefToEntIndex(g_iWeaponHandEnt[client]);
        if (iEnt>0 && IsValidEntity(iEnt) && GetEntPropEnt(iEnt, Prop_Send, "m_hOwner") == client)
            SetEntPropEnt(client, Prop_Send, "m_hActiveWeapon", iEnt);
    }
    g_iWeaponHandEnt[client] = INVALID_ENT_REFERENCE;
}

void ReleaseTransmitHooks()
{
    if (GetEmotePeople() > 0) return;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_bHooked[i] && IsClientInGame(i)) SDKUnhook(i, SDKHook_SetTransmit, SetTransmit);
        g_bHooked[i] = false;
    }
}

Action WeaponCanUseSwitch(int client, int weapon)
{
    return Plugin_Stop;
}

void OnPostThinkPost(int client)
{
    SetEntProp(client, Prop_Send, "m_iAddonBits", 0);
}

Action SetTransmit(int entity, int client)
{
    if (IsEntityDancing(client) && IsPlayerAlive(client) && GetClientTeam(client) != GetClientTeam(entity))
        return Plugin_Handled;
    return Plugin_Continue;
}

// ============================================================
// THINK - These fire every frame for all dancing entities
// ============================================================

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse)
{
    if (!IsEntityDancing(client)) return Plugin_Continue;
    if (GetEntPropEnt(client, Prop_Send, "moveparent")!=EntRefToEntIndex(g_Dancers[g_iDancers[client]].emoteRef))
    {
        StopEmote(client); // Bad client parent, emote entity probably got destroyed or another plugin is interfering.
        return Plugin_Continue;
    }
    if (g_cvTeleportFix.BoolValue) // check if admin used sm_bring etc. to teleport dancing player
    {
        float pos[3];
        GetEntPropVector(client, Prop_Send, "m_vecOrigin", pos); // should always be {0.0,0.0,0.0} while parented to EmoteEnt. L4D1 elevators can shift this slightly.
        if (GetVectorLength(pos,true)>=50000.0)
        {
            float ang[3];
            GetClientAbsAngles(client,ang);
            StopEmote(client);
            TeleportEntity(client,TR_PointOutsideWorld(pos) ? NULL_VECTOR : pos,ang,{0.0,0.0,0.0});
            return Plugin_Continue;
        }
    }
    if (g_Dancers[g_iDancers[client]].modelIndex!=GetEntProp(client, Prop_Send, "m_nModelIndex"))
    {
        StopEmote(client); // Player model changed
        return Plugin_Continue;
    }
    if (buttons && (buttons&~ALLOWEDBUTTONS)>0)
    {
        // Stop Emote and block non-allowed buttons this frame.
        StopEmote(client);
        buttons &= ALLOWEDBUTTONS;
        int weapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
        if (weapon>0 && IsValidEntity(weapon)) // Prevent bullets going nowhere but ammo being used. Achieved with Sourse
        {
            float next = GetGameTime() + 0.1;
            if (GetEntPropFloat(weapon, Prop_Send, "m_flNextPrimaryAttack")<next)   SetEntPropFloat(weapon, Prop_Send, "m_flNextPrimaryAttack", next);
            if (GetEntPropFloat(weapon, Prop_Send, "m_flNextSecondaryAttack")<next) SetEntPropFloat(weapon, Prop_Send, "m_flNextSecondaryAttack", next);
        }
        return Plugin_Continue;
    }
    if (ClientSpeedSq(client)>1.0)
    {
        StopEmote(client);
        return Plugin_Continue;
    }
    if (!IsDancerGrounded(client))
    {
        StopEmote(client);
        return Plugin_Continue;
    }
    if (IsDancerStuck(client))
    {
        StopEmote(client);
        TeleportEntity(client, g_fLastPosition[client], NULL_VECTOR, {0.0,0.0,0.0}); // last free position
        return Plugin_Continue;
    }
    if (InsidePointPush(client))
    {
        StopEmote(client);
        return Plugin_Continue;
    }
    int seq = GetEntProp(client, Prop_Send, "m_nSequence");
    if (seq != 0) g_Dancers[g_iDancers[client]].sequence = seq;
    KeepPlaybackRate(client);
    CheckSync(client);
    return Plugin_Continue;
}

void ThinkInfected(int ent)
{
    if (!IsEntityDancing(ent) || !CanInfectedDance(ent))
    {
        SDKUnhook(ent,SDKHook_Think,ThinkInfected);
        StopEmote(ent);
        return;
    }
    static float vec[3], ang[3];
    GetEntPropVector(ent, Prop_Send, "m_vecOrigin", vec);
    GetEntPropVector(ent, Prop_Send, "m_angRotation", ang);
    if (g_bL4DD)
    {
        SetAbsOrigin(g_Dancers[g_iDancers[ent]].emoteRef,vec);
        SetAbsAngles(g_Dancers[g_iDancers[ent]].emoteRef,ang);
    }
    else
    {
        TeleportEntity(g_Dancers[g_iDancers[ent]].emoteRef,vec,ang,NULL_VECTOR);
    }
    KeepPlaybackRate(ent);
    CheckSync(ent);
}

void ThinkWitch(int ent)
{
    if (!IsEntityDancing(ent) || !CanWitchDance(ent))
    {
        SDKUnhook(ent,SDKHook_Think,ThinkWitch);
        StopEmote(ent);
        return;
    }
    int seq = GetEntProp(ent, Prop_Send, "m_nSequence");
    if (seq != 0) g_Dancers[g_iDancers[ent]].sequence = seq;
    KeepPlaybackRate(ent);
    CheckSync(ent);
}

// ============================================================
// Camera
// ============================================================

void SetCam(int client, L4DTeam team)
{
    if (g_bL4D2 && team!=L4DTeam_Infected) SetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView", 99999.3);
    else if (!IsPinning(client,team))
    {
        // L4D1 has no third-person view, and L4D2 infected ignore it.
        SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", client);
        SetEntProp(client, Prop_Send, "m_iObserverMode", 1);
    }
    SetEntProp(client, Prop_Send, "m_iHideHUD", GetEntProp(client, Prop_Send, "m_iHideHUD") | HIDEHUD_CROSSHAIR);
}

// The game already shows a Hunter/Smoker/Charger/Jockey in third person while pinning someone.
// Shamelessly stolen from lef4dhooks_silver.inc
bool IsPinning(int client, L4DTeam team)
{
    if (team!=L4DTeam_Infected) return false;
    if (!IsPlayerAlive(client)) return false;
    if (GetEntProp(client,Prop_Send,"m_isGhost")) return false;
    int class = GetEntProp(client, Prop_Send, "m_zombieClass");
	int victim;
	if(g_bL4D2)
	{
		switch(class)
		{
			case 1:		victim = GetEntPropEnt(client, Prop_Send, "m_tongueVictim");
			case 3:		victim = GetEntPropEnt(client, Prop_Send, "m_pounceVictim");
			case 5:		victim = GetEntPropEnt(client, Prop_Send, "m_jockeyVictim");
			case 6:
			{
				        victim = GetEntPropEnt(client, Prop_Send, "m_pummelVictim");
		   if(victim<1) victim = GetEntPropEnt(client, Prop_Send, "m_carryVictim");
			}
		}
	}
	else
	{
		switch(class)
		{
			case 1:		victim = GetEntPropEnt(client, Prop_Send, "m_tongueVictim");
			case 3:		victim = GetEntPropEnt(client, Prop_Send, "m_pounceVictim");
		}
	}
	if(victim>0) return true;
    return false;
}

// Emoting during a throw sends the rock in the wrong direction.
bool IsThrowingRock(int client)
{
    char cls[32];
    int ability = GetEntPropEnt(client, Prop_Send, "m_customAbility");
    if (ability <= MaxClients || !IsValidEntity(ability)
        || !GetEntityClassname(ability, cls, sizeof(cls)) || !StrEqual(cls, "ability_throw"))
        return false;

    // The rock only appears halfway through the throw, so also check when the throw started.
    static int timer = -2;
    if (timer == -2)
        timer = FindSendPropInfo("CThrow", "m_nextActivationTimer");
    if (timer > 0 && GetGameTime() - (GetEntDataFloat(ability, timer + 8) - GetEntDataFloat(ability, timer + 4)) < 1.5)
        return true;

    // Rock still in the Tank's hand.
    int rock = -1;
    float vel[3];
    while ((rock = FindEntityByClassname(rock, "tank_rock")) != -1)
    {
        GetEntPropVector(rock, Prop_Data, "m_vecAbsVelocity", vel);
        if (GetEntPropEnt(rock, Prop_Send, "m_hOwnerEntity") == client && GetVectorLength(vel) < 100.0)
            return true;
    }
    return false;
}

void ResetCam(int client)
{
    if (g_bL4D2) SetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView", 0.0);
    if ( IsPlayerAlive(client) && GetEntProp(client, Prop_Send, "m_iObserverMode")==1 )
    {
        // Don't touch the camera of a player who died during the emote.
        SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", -1);
        SetEntProp(client, Prop_Send, "m_iObserverMode", 0);
    }
    SetEntProp(client, Prop_Send, "m_iHideHUD", GetEntProp(client, Prop_Send, "m_iHideHUD") & ~HIDEHUD_CROSSHAIR);
}

void RemoveSkin(int ent)
{
    int d = g_iDancers[ent];
    if (d<0) return;
    if (g_Dancers[d].ent!=ent) return;
    int skin = EntRefToEntIndex(g_Dancers[d].skinRef);
    if (skin>0 && IsValidEntity(skin))
    {
        if (skin<=MAXENTITIES) g_iDancers[skin] = -1;
        AcceptEntityInput(skin, "ClearParent");
        TeleportEntity(skin,vOOB,NULL_VECTOR,{0.0,0.0,0.0});
        CleanRemoveEntity(skin);
    }
}

// ============================================================
// Admin top menu
// ============================================================

public void OnAdminMenuReady(Handle aTopMenu)
{
    TopMenu topmenu = TopMenu.FromHandle(aTopMenu);
    if (topmenu == hTopMenu) return;
    hTopMenu = topmenu;
    TopMenuObject player_commands = hTopMenu.FindCategory(ADMINMENU_PLAYERCOMMANDS);
    if (player_commands != INVALID_TOPMENUOBJECT)
        hTopMenu.AddItem("sm_setemotes", AdminMenu_Emotes, player_commands, "sm_setemotes", ADMFLAG_SLAY);
}

void AdminMenu_Emotes(TopMenu topmenu, TopMenuAction action, TopMenuObject object_id, int param, char[] buffer, int maxlength)
{
    switch (action)
    {
        case TopMenuAction_DisplayOption: FormatEx(buffer, maxlength, "%T", "EMOTE_PLAYER", param);
        case TopMenuAction_SelectOption:  DisplayEmotePlayersMenu(param);
    }
}

void DisplayEmotePlayersMenu(int client)
{
    Menu menu = new Menu(MenuHandler_EmotePlayers);

    char title[65];
    FormatEx(title, sizeof(title), "%T:", "EMOTE_PLAYER", client);
    menu.SetTitle(title);
    menu.ExitBackButton = true;

    AddTargetsToMenu(menu, client, true, true);
    menu.Display(client, MENU_TIME_FOREVER);
}

int MenuHandler_EmotePlayers(Menu menu, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End: delete menu;
        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack && hTopMenu) hTopMenu.Display(param1, TopMenuPosition_LastCategory);
        }
        case MenuAction_Select:
        {
            char info[32];
            int userid, target;
            menu.GetItem(param2, info, sizeof(info));
            userid = StringToInt(info);
            if ((target = GetClientOfUserId(userid)) == 0) CPrintToChat(param1, "[SM] %t", "Player no longer available");
            else if (!CanUserTarget(param1, target))       CPrintToChat(param1, "[SM] %t", "Unable to target");
            else
            {
                g_EmotesTarget[param1] = userid;
                DisplayEmotesAmountMenu(param1);
                return 0;
            }
            if (IsClientInGame(param1) && !IsClientInKickQueue(param1)) DisplayEmotePlayersMenu(param1);
        }
    }
    return 0;
}

void DisplayEmotesAmountMenu(int client)
{
    Menu menu = new Menu(MenuHandler_EmotesAmount);

    char title[65];
    FormatEx(title, sizeof(title), "%T: %N", "SELECT_EMOTE", client, GetClientOfUserId(g_EmotesTarget[client]));
    menu.SetTitle(title);
    menu.ExitBackButton = true;

    // Emotes (IDs 1..N) then dances (IDs N+1..N+M)
    // Info value encodes the global PerformEmote index (0-based)
    PopulateEmotesMenu(menu, client);

    // Dances: info encodes global PerformEmote index (numEmotes+i), IDs start at numEmotes+1
    PopulateDancesMenu(menu, client, numEmotes, numEmotes + 1);

    menu.Display(client, MENU_TIME_FOREVER);
}

int MenuHandler_EmotesAmount(Menu menu, MenuAction action, int param1, int param2)
{
    switch (action)
    {
        case MenuAction_End: delete menu;
        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack && hTopMenu)
                hTopMenu.Display(param1, TopMenuPosition_LastCategory);
        }
        case MenuAction_Select:
        {
            char info[32];
            int amount, target;
            menu.GetItem(param2, info, sizeof(info));
            amount = StringToInt(info);
            if ((target = GetClientOfUserId(g_EmotesTarget[param1])) == 0)  CPrintToChat(param1, "[SM] %t", "Player no longer available");
            else if (!CanUserTarget(param1, target))                        CPrintToChat(param1, "[SM] %t", "Unable to target");
            else                                                            PerformEmote(param1, target, amount);
            if (IsClientInGame(param1) && !IsClientInKickQueue(param1)) DisplayEmotePlayersMenu(param1);
        }
    }
    return 0;
}

// ============================================================
// Triggers
// ============================================================

#define SF_PUSH_PLAYERS     (1 << 3) // 8

// point_push
stock bool CanPointPushTargetClient(int pushEnt, int client)
{
    if (!GetEntProp(pushEnt, Prop_Data, "m_bEnabled")) return false;
    int spawnflags = GetEntProp(pushEnt, Prop_Data, "m_spawnflags");
    if (!(spawnflags & SF_PUSH_PLAYERS)) return false;
    if (GetEntPropFloat(pushEnt, Prop_Data, "m_flMagnitude")==0.0) return false;
    float radius = GetEntPropFloat(pushEnt, Prop_Data, "m_flRadius");
    if (radius<=0.0) return false;
    float pushPos[3], clientPos[3];
    GetEntPropVector(pushEnt, Prop_Data, "m_vecAbsOrigin", pushPos);
    if (g_bL4DD)
    {
        L4D_GetEntityWorldSpaceCenter(client,clientPos);
    }
    else
    {
        GetEntPropVector(client, Prop_Data, "m_vecAbsOrigin", clientPos);
        clientPos[2] += 36.0;
    }
    float dist = GetVectorDistance(pushPos,clientPos)-36.0;
    return dist<radius;
}

// point_push
stock bool InsidePointPush(int client)
{
    if (!g_bAnyPointPush) return false;
    int entity = -1;
    bool found;
    while ((entity = FindEntityByClassname(entity, "point_push")) != -1)
   	{	
        found = true;
        if (CanPointPushTargetClient(entity,client)) return true;
   	}
    g_bAnyPointPush = found;
    return false;
}

// point_push
stock bool AnyPointPush()
{
    g_bAnyPointPush = FindEntityByClassname(-1, "point_push")!=-1;
    return g_bAnyPointPush;
}

#define MAX_CLASSNAME_TOUCH 32

public Action DancerTouch(int client, int other)
{
    if (!IsEntityDancing(client))
    {
        SDKUnhook(client, SDKHook_StartTouch, DancerTouch);
        SDKUnhook(client, SDKHook_EndTouch,   DancerTouch);
        SDKUnhook(client, SDKHook_Touch,      DancerTouch);
        StopEmote(client);
        return Plugin_Continue;
    }
    static char class[MAX_CLASSNAME_TOUCH];
    if (!GetEntityClassname(other, class, MAX_CLASSNAME_TOUCH)) return Plugin_Continue;
    if (StrEqual(class,"script_trigger_push",false) || StrEqual(class,"trigger_push",false))
    {
        if (CanTriggerTargetClient(other, client)) StopEmote(client);
    }
    return Plugin_Continue;
}

#define SF_TRIGGER_ALLOW_CLIENTS                (1 << 0)  // 1
#define SF_TRIGGER_ALLOW_ALL                    (1 << 6)  // 64
#define SF_TRIGGER_DISALLOW_BOTS                (1 << 12) // 4096

// trigger_push
stock bool CanTriggerTargetClient(int trigger, int client)
{
    if (GetEntProp(trigger,Prop_Data,"m_bDisabled")>0) return false;
    int spawnflags = GetEntProp(trigger, Prop_Data, "m_spawnflags");
    if (!(spawnflags & (SF_TRIGGER_ALLOW_CLIENTS|SF_TRIGGER_ALLOW_ALL))) return false;
    if ((spawnflags & SF_TRIGGER_DISALLOW_BOTS) && IsFakeClient(client)) return false;
    return true;
}

// ============================================================
// Utilities
// ============================================================

// Make sure client does not have MOVETYPE_NONE if they are not dancing
Action Timer_CheckMoveType(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!IsValidClient(client)) return Plugin_Stop;
    if (IsEntityDancing(client)) return Plugin_Stop;
    if (GetEntityMoveType(client)!=MOVETYPE_NONE) return Plugin_Stop;
    if (!IsPlayerAlive(client)) return Plugin_Stop;
    if (bIsPlayerIncapped(client)) return Plugin_Stop;
    SetEntityMoveType(client, MOVETYPE_WALK);
    return Plugin_Stop;
}

// Fills EmoteData, don't use this unless you need the whole enum struct.
stock void PopulateEmoteData(int amount, EmoteData data)
{
    if (amount>=numEmotes) g_Dances.GetArray(amount-numEmotes,data,sizeof(EmoteData));
    else                   g_Emotes.GetArray(amount          ,data,sizeof(EmoteData));
}

// Check if entity is dancing, and verify.
stock bool IsEntityDancing(const int ent)
{
    if (ent<=0 || ent>MAXENTITIES) return false;
    int d = g_iDancers[ent];
    if (d<0) return false;
    if (g_Dancers[d].ent!=ent) return false;
    if (EntRefToEntIndex(g_Dancers[d].emoteRef)<=0)
    {
        StopEmote(ent);
        g_iDancers[ent] = -1;
        return false;
    }
    return true;
}

// Check if entity can dance, or is an elevator
stock int GetEmoteClass(const int ent)
{
    if (0<ent<=MaxClients)
    {
        if (!IsValidClient(ent)) return EMOTECLASS_INVALID;
        return EMOTECLASS_PLAYER;
    }
    if (ent<=0 || ent>MAXENTITIES || !IsValidEntity(ent) || !IsValidEdict(ent))
        return EMOTECLASS_INVALID;
    #define MAX_CLASSNAME 16
    char class[MAX_CLASSNAME];
    if (!GetEntityClassname(ent,class,MAX_CLASSNAME))       return EMOTECLASS_INVALID;
    switch (class[0])
    {
        case 'w':
        {
            if (strcmp(class,"witch",false)==0)             return EMOTECLASS_WITCH;
        }
        case 'i':
        {
            if (strcmp(class,"infected",false)==0)          return EMOTECLASS_INFECTED;
        }
        case 'f':
        {
            if (strcmp(class,"func_elevator",false)==0)     return EMOTECLASS_ELEVATOR;
            if (strcmp(class,"func_movelinear",false)==0)   return EMOTECLASS_ELEVATOR;
            if (strcmp(class,"func_tracktrain",false)==0)   return EMOTECLASS_ELEVATOR;
            if (strcmp(class,"func_door",false)==0)         return EMOTECLASS_ELEVATOR;
        }
    }
    return EMOTECLASS_INVALID;
}

// Check what client is standing on. Return entity index of root parent in hierarchy if ground is OK for emoting.
stock int GetPlayerGroundEnt(int client)
{
    int ground = GetEntPropEnt(client, Prop_Send, "m_hGroundEntity");
    if (ground<0)
    {
        float start[3], end[3];
        GetClientAbsOrigin(client, start);
        end = start;
        end[2] -= 5.0;
        TR_TraceHullFilter(start,end,{-16.0,-16.0,0.0},{16.0,16.0,1.0},MASK_PLAYERSOLID,TraceFilter_PlayerGround);
        if (TR_DidHit()) ground = TR_GetEntityIndex();
    }
    if (ground<=0) return ground;
    while (ground>0) // Use parent at top of hierarchy
    {
        int parent = GetEntPropEnt(ground, Prop_Send, "moveparent");
        if (parent<=0) break;
        ground = parent;
    }
    if (GetEmoteClass(ground)>EMOTECLASS_INVALID) return -1; // entities that can dance are not valid ground
    return ground;
}

public bool TraceFilter_PlayerGround(int entity, int contentsMask)
{
    if (entity==0) return true;
    return GetEmoteClass(entity)<=EMOTECLASS_INVALID; // entities that can dance are not valid ground
}

// Is the player still standing on the same, unmoved ground as when the dance started?
bool IsDancerGrounded(int client)
{
    int d = g_iDancers[client];

    int start; // ground entity when player started to emote
    if (g_Dancers[d].groundRef!=INVALID_ENT_REFERENCE)
    {
        start = EntRefToEntIndex(g_Dancers[d].groundRef);
        if (start<=0) return false; // original ground entity was killed
    }

    // Emote must be attached to the EMOTECLASS_ELEVATOR it started on, or to nothing otherwise.
    bool mover = GetEmoteClass(start)==EMOTECLASS_ELEVATOR;
    int parent = GetEntPropEnt(g_Dancers[d].emoteRef, Prop_Send, "moveparent");
    if (parent!=(mover ? start : -1)) return false;

    // No ground, or something else is under the player.
    // Some elevators can report no ground (-1), allow that.
    int ground = GetPlayerGroundEnt(client);
    if (ground!=start)
    {
        if (!mover || ground>=0) return false;
    }

    // Non-elevator ground can't carry the player (these can be used to warp through the map)
    if (ground>0 && !mover)
    {
        float pos[3];
        GetEntPropVector(ground, Prop_Data, "m_vecAbsOrigin", pos);
        if (GetVectorDistance(pos,g_fGroundPos[client],true)>=1.0) return false;
    }

    return true;
}

// Is EMOTECLASS_ELEVATOR carrying the player into a solid?
bool IsDancerStuck(int client)
{
    int ground = EntRefToEntIndex(g_Dancers[g_iDancers[client]].groundRef);
    if (GetEmoteClass(ground)!=EMOTECLASS_ELEVATOR) return false;

    float pos[3], mins[3], maxs[3];
    GetClientAbsOrigin(client, pos);
    if (GetVectorDistance(pos,g_fLastPosition[client],true)<0.01) return false; // did not move since last check

    GetClientMins(client, mins);
    GetClientMaxs(client, maxs);
    mins[2] += 18.0; // ignore the floor and anything low enough to step onto
    TR_TraceHullFilter(pos, pos, mins, maxs, MASK_PLAYERSOLID, TraceFilter_Stuck, ground);
    if (TR_DidHit()) return true;

    g_fLastPosition[client] = pos; // remember the last free position
    return false;
}

public bool TraceFilter_Stuck(int entity, int contentsMask, int ground)
{
    return entity==0 || (entity!=ground && GetEmoteClass(entity)==EMOTECLASS_ELEVATOR);
}

void AddTranslatedMenuItem(Menu menu, const char[] opt, const char[] phrase, int client)
{
    static char buffer[128];
    FormatEx(buffer, sizeof(buffer), "%T", phrase, client);
    menu.AddItem(opt, buffer);
}

bool CheckAdminFlags(int client, int iFlag)
{
    int iUserFlags = GetUserFlagBits(client);
    return (iUserFlags & ADMFLAG_ROOT || (iUserFlags & iFlag) == iFlag);
}

int GetEmotePeople()
{
    int count;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsEntityDancing(i)) count++;
    }
    return count;
}

stock bool bIsPlayerIncapped(int client)
{
    return view_as<bool>(GetEntProp(client, Prop_Send, "m_isIncapacitated", 1)) || view_as<bool>(GetEntProp(client, Prop_Send, "m_isHangingFromLedge", 1));
}

stock bool IsValidClient(int client, bool replaycheck = true)
{
    if (client<=0 || client>MaxClients || !IsClientInGame(client)) return false;
    if (replaycheck && (IsClientSourceTV(client) || IsClientReplay(client))) return false;
    return true;
}

// infected_rig body_profile_x body_profile_y
stock void FillPoseParams(const char[] model, float &pose_rig, float &pose_x, float &pose_y)
{
    if (StrContains(model, "infected", false) != -1)
    {
        if (StrContains(model, "common", false) != -1)
            {  pose_x = 2.0/3.0; pose_y=1.0/3.0;  return;    }
        if (StrContains(model, "hunter", false) != -1)
            {  pose_x = 2.0/3.0; pose_y=2.0/3.0;  return;    }
        if (StrContains(model, "boome", false) != -1)
            {  pose_x = 1.0/3.0; pose_y=2.0/3.0;  return;    }
        if (StrContains(model, "smoker", false) != -1)
            { pose_y = 2.0/3.0; return;    }
        if (StrContains(model, "witch", false) != -1)
            {  pose_x = 1.0; pose_y=1.0/3.0;  return;    }
        if (StrContains(model, "hulk", false) != -1)
            {  
                if (!g_bL4D2) pose_rig = 0.5; // l4d1 fix tank hands
                pose_x = 1.0;
                pose_y=  2.0/3.0; 
                return;
            }
        if (g_bL4D2)
        {
            if (StrContains(model, "charger", false) != -1)
                { pose_y = 1.0; return;    }
            if (StrContains(model, "spitter", false) != -1)
                { pose_x = 1.0/3.0; pose_y = 1.0; pose_rig = 0.5; return;    }
            if (StrContains(model, "jockey", false) != -1)
                { pose_x = 2.0/3.0; pose_y = 1.0; pose_rig = 1.0; return;    }
        }
        return;
    }
    if (StrContains(model, "manager", false) != -1)     // Louis
        {    return;    }
    if (StrContains(model, "biker", false) != -1)       // Francis
        {    return;    }
    if (StrContains(model, "teenangst", false) != -1)   // Zoey
        { pose_y=1.0/3.0;   return;    }
    if (StrContains(model, "namvet", false) != -1)      // Bill
        { pose_x=2.0/3.0;   return;    }
    if (g_bL4D2)
    {
        if (StrContains(model, "coach", false) != -1)    // Coach
            {    return;    }
        if (StrContains(model, "gambler", false) != -1)  // Nick
            { pose_x=1.0/3.0;   return;    }
        if (StrContains(model, "mechanic", false) != -1) // Ellis
            { pose_x=1.0;   return;    }
        if (StrContains(model, "producer", false) != -1) // Rochelle
            {  pose_x = 1.0/3.0; pose_y=1.0/3.0;  return;    }
    }
}

// Entity,Input,Parameter,Delay,OnlyOnce
#define KILLCOMMAND "!self,Kill,,0.1,-1"

// Stop drawing entity, send packets to all clients, then kill 0.1 seconds later.
stock void CleanRemoveEntity(const int entity)
{
    SetEntProp(entity,Prop_Send,"m_fEffects", GetEntProp(entity,Prop_Send,"m_fEffects")|EF_NODRAW|EF_NOSHADOW|EF_NORECEIVESHADOW);
    SetEntityRenderMode(entity, view_as<RenderMode>(RENDER_NONE));
    SET_TRANSMIT_ALWAYS(entity);
    DispatchKeyValue(entity, "OnUser1", KILLCOMMAND);
    AcceptEntityInput(entity, "FireUser1");
    CreateTimer(0.1,Timer_Kill,EntIndexToEntRef(entity),TIMER_FLAG_NO_MAPCHANGE);
    if (g_bRoundEnd || !g_bMapStarted) AcceptEntityInput(entity,"Kill"); // Kill ASAP to prevent level transition transfer
}

// Kill
stock Action Timer_Kill(Handle timer, const int entref)
{
    NextFrame_Kill(entref);
    return Plugin_Stop;
}

// Kill
stock void NextFrame_Kill(const int entref)
{
    int entity = EntRefToEntIndex(entref);
    if (entity<=0 || !IsValidEntity(entity)) return;
    AcceptEntityInput(entity,"Kill");
}

// Transmit to all clients always. Skips SetTransmit completely.
stock void SET_TRANSMIT_ALWAYS(int entity)
{
    SetEdictFlags(entity, GetEdictFlags(entity)|FL_EDICT_ALWAYS);
}
