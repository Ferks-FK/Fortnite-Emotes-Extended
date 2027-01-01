# Fortnite Emotes Extended - L4D1/L4D2

https://github.com/user-attachments/assets/575828a3-cf74-4236-af24-37968cfe239a

https://github.com/user-attachments/assets/925d5e99-c339-4dc7-99e2-d7e639367a19

This plugin allows survivors, special infected, common/uncommon infected and witches to perform emotes and dances in Left 4 Dead 1 and Left 4 Dead 2.

> [!IMPORTANT]  
> The modifications in this plugin are based on [this](https://forums.alliedmods.net/showpost.php?p=2836162&postcount=276) version, which is specifically designed for L4D1/2.
The plugin only loads on L4D1 and L4D2.

**Original Version:** https://forums.alliedmods.net/showthread.php?t=318981

## Installation
Download the package for your game from the [releases](https://github.com/Ferks-FK/Fortnite-Emotes-Extended/releases): `...-l4d2-<version>.tar.gz` or `...-l4d1-<version>.tar.gz`, and extract it into `left4dead2/` or `left4dead/`.
The plugin is the same in both; only the emote model differs.

[Left 4 DHooks](https://forums.alliedmods.net/showthread.php?t=321696) is optional but highly recommended to fix a few exploits.

## Commands
- **`sm_emoteids`** - List all Emote ID values. These are also displayed in the emotes/dances menus.
- **`sm_emote` or `sm_dance`** - Open main menu, or supply Emote ID to do a specific emote/dance.
- **`sm_rdance`** - Do a random dance.
- **`sm_doemote` or `sm_dodance`** - Supply Emote ID to do a specific emote/dance.
- **`sm_stopemote`** or **`sm_stopdance`** - Stop emoting/dancing.

Emote ID `0` or `stop` stops the current dance/emote.

## Admin Commands
- **`sm_setemote` or `sm_setdance` `<#userid|name> [Emote ID]`** - Make targets (for example, @all) perform Emote ID.
- **`sm_stopemote`** or **`sm_stopdance`** - Supply <#userid|name> to make targets stop emoting/dancing.
- **`sm_danceall`** - Force all players to do random dances. Add any extra argument to include common infected and witches.
- **`sm_dance_infected`** - Make all common infected do random dances, or supply emote ID.
- **`sm_dance_witch`** - Make all witches do random dances, or supply Emote ID.
- **`sm_dance_aim`** - Force the entity you are looking at to do a random dance, or supply Emote ID.
- **`sm_dance_entity`** - Force entity index to do a random dance, or supply Emote ID.

## Changelog

V3.2.0 (01/01/2027)
- Players can dance on elevators. Emote entity is parented to it.
- v4 emote model. Fixed ground offset of some model/emote combinations resulting in dancers feet going below ground.
- New cvar `sm_emotes_velocity` added to fix velocity cancellation exploit. If player velocity is higher than the cvar allows, they are not allowed to emote.
- Added more translations replacing "You cannot use emotes right now" to help understand why you cannot emote.
- Optimized crashguard. It will no longer give up early if there are enough free edict slots.

V3.1.0 (25/12/2026)
- New cvar `sm_emotes_damagestop`: which damage stops a player's emote (`0` none, `1` enemy only, `2` any).
- Fixed emotes staying disabled in the second half of versus after survivors reached the saferoom.
- The reason an emote is refused now also shows in chat when picking it from the menu.
- The cooldown no longer starts when an emote is refused.
- Menu sounds are back.
- Added Brazilian Portuguese translation.

V3.0.0 (22/12/2026)
- All Special Infected can emote.
- Common Infected and Witches can emote. See new cvars: `sm_emotes_pwitch` `sm_emotes_pcommon` `sm_emotes_lost`. They will stop emoting when disturbed to preserve gameplay, so if you want to see it in action, try to be stealthy!
- New `sm_emotes_sounds` cvar behavior: Sounds for 1:player,2:player+witch,3:all.
- New cvars: `sm_emotes_loud`, `sm_emotes_soundvol`, `sm_emotes_soundlvl`, `sm_emotes_soundloop`, `sm_emotes_teleportfix`, `sm_emotes_crashguard`, `sm_emotes_max`.
- v3 model is controlled with poseparameters to adjust the skeleton of the invisible dancing entity. Very short survivors like Rochelle and Zoey no longer look like stick figures when emoting. This also means survivors in L4D1 finally scale correctly to their body proportions.
- Added data/fnemotes_near.cfg. Server admins can remove emotes/dances, make any emote/dance loop, remove/replace/add sounds, move dances to emote category and vice versa, and more.
- Numerous bug and exploit fixes.
- Emote entities are now reused instead of being deleted and created on the same frame every time a user performs a new emote or dance. This significantly reduces the footprint of the plugin and improves stability.
- Numerous performance optimizations. Most importantly, spammy events like player_hurt that fire for all players on the server are no longer used. Now we hook to damage detection only on the entities that need it. Also, triggers no longer fire for all entities, instead they are hooked to the dancing entities when needed as well.
- Fixed players not being able to emote inside trigger_multiple.
- Emote ID -1 no longer stops the emote, it now plays a random dance. Use 0 or "stop" to stop emoting.

V2.5.0 (21/11/2026)

- The player's own model now plays the dance, so other players see it with its skin and attachments.
- Emotes now stop when the player is pinned by a special infected, incapacitated, hangs from a ledge, gets vomited on, steps in spit, takes fall damage, leaves the ground, is shoved by an enemy or changes model.
- Pressing a button other than movement stops the emote.
- Added `sm_stopemote` / `sm_stopdance`, and Emote ID `-1` stops the emote.
- Added the `fnemotes_StopEmote` native.
- Fixed entities attached to a dancing player warping to the map origin.
- Thanks to gvazdas ([PR](https://github.com/Ferks-FK/Fortnite-Emotes-Extended/pull/15)).

V2.4.1 (14/11/2026)

- Infected can now use emotes on L4D2. Spitter, Jockey and Charger can't dance, so they are blocked by default (`sm_emotes_block_nonhumanoid`). Survivors can't see a ghost infected dancing.
- Hunters and Smokers keep the game camera while pinning someone.
- Tanks can't start an emote while throwing a rock, since it sent the rock in the wrong direction.
- Removed an unused sound entity created on every emote; the emote sound now always stops when the emote ends ([#8](https://github.com/Ferks-FK/Fortnite-Emotes-Extended/issues/8)). Thanks to gvazdas.

V2.4.0 (11/11/2026)

- Added L4D1 support: third-person camera, survivor model that follows the dance, and an L4D1 copy of the emote model without the limb distortion ([#6](https://github.com/Ferks-FK/Fortnite-Emotes-Extended/issues/6)). Based on foxhound's L4D1/2 version, with help from gvazdas.
- The plugin now refuses to load on games other than L4D1/L4D2.
- Releases now have one package per game.
- Fixed dances with an intro and a loop switching to another dance after the intro.
- Hide the emote entity before it is removed, to avoid stuck shadows ([#5](https://github.com/Ferks-FK/Fortnite-Emotes-Extended/issues/5)). Thanks to gvazdas.
- Fixed possible errors when a player/bot leaves during an emote. Thanks to gvazdas.
- Emote entity names no longer use random numbers, which could collide between players.

V2.3.0 (09/10/2026)

- Sounds are no longer downloaded/precached when `sm_emotes_sounds` is disabled, and a missing sound file now only skips that file instead of disabling all sounds. Thanks to gvazdas ([PR](https://github.com/Ferks-FK/Fortnite-Emotes-Extended/pull/1)).
- Fixed players ending up with no usable weapon after an emote while holding a carryable (propane tank, gas can, gnome...). The item is now dropped before the emote and can still be picked up or explode.
- Fixed players being left frozen and unable to switch weapons if the emote was interrupted unexpectedly.
- Weapons are only restored after an emote if the player still owns them.

V2.2.2 (19/06/2026)

- Add emote Walky Walk.
- Add emote Epic Sax Guy.
- Add taunt Quagmire.
- Animations by [Actmod](https://steamcommunity.com/sharedfiles/filedetails/?id=2538387266)

V2.2.1 (15/06/2026)

- Add emote Kung Fu Cat [Original](https://steamcommunity.com/sharedfiles/filedetails/?id=3612367206)
- Add emote Groove Battle [Original](https://steamcommunity.com/sharedfiles/filedetails/?id=2842271007)

V2.2.0 (13/06/2026)

- Add new emote (Dr Livesey Walk).

V2.1.0 (01/06/2026)

- Fix the issue where the incapacitated bot dies when switching teams.

V2.0.0 (19/05/2026)

- Removed dependencies of “LiquidHelpers” and “AutoExecConfig” includes.
- Fixed a bug where taking control of a BOT that was dancing (`sm_danceall`) would leave the player frozen and unable to move.

v1.9.0 (11/05/2026)

- The way emotes/dances, sound precaching, and menu usage have been completely revamped, instead of checking each sound or each emote/dance individually, simply loop through their respective arrays.
- Removed the emote IDs from the translations; now the plugin automatically adds them based on the emote/dance index in the array.
- Removed unused parameter of the music loop.
- Support for more than one sound per emote/dance (Hack for the “ninja_dance_01” and “dance_soldier_03” sounds has been removed).
- Fixed a server crash that occurred when interacting with the menus.
- Added the dance “California Girls” with a Spanish-language audio version.
