#if defined _soundduration_included
 #endinput
#endif
#define _soundduration_included

#include <files>

/**
 * Reads the duration of a .mp3 or .wav file from its headers, without any extension.
 * The format is detected from the content, not from the file extension.
 * Opens the file every time, so call it once (on map start, for example) and store the result.
 *
 * @param path      Path relative to the game folder, including "sound/". Files inside VPKs also work.
 * @return          Duration in seconds, or 0.0 if the file can't be read.
 */
stock float GetSoundFileDuration(const char[] path)
{
    File file = OpenFile(path, "rb", true);
    if (file == null) return 0.0;

    int tag[12];
    bool isWav = file.Read(tag, 12, 1) == 12
        && tag[0]=='R' && tag[1]=='I' && tag[2]=='F' && tag[3]=='F'
        && tag[8]=='W' && tag[9]=='A' && tag[10]=='V' && tag[11]=='E';
    float duration = isWav ? GetWavDuration(file) : GetMP3Duration(file);
    delete file;
    return duration;
}

// WAV files are a list of chunks. "fmt " has the bytes per second and "data" has the audio.
static stock float GetWavDuration(File file)
{
    int chunk[8], bytes[4], bytesPerSecond;
    int pos = 12; // the first chunk comes after the RIFF header
    while (pos > 0 && file.Seek(pos, SEEK_SET) && file.Read(chunk, 8, 1) == 8)
    {
        int size = chunk[4] | chunk[5]<<8 | chunk[6]<<16 | chunk[7]<<24;
        if (size < 0) break;
        if (chunk[0]=='f' && chunk[1]=='m' && chunk[2]=='t')
        {
            if (!file.Seek(pos + 16, SEEK_SET) || file.Read(bytes, 4, 1) != 4) break;
            bytesPerSecond = bytes[0] | bytes[1]<<8 | bytes[2]<<16 | bytes[3]<<24;
        }
        else if (chunk[0]=='d' && chunk[1]=='a' && chunk[2]=='t' && chunk[3]=='a')
        {
            return bytesPerSecond > 0 ? float(size) / bytesPerSecond : 0.0;
        }
        pos += 8 + size + (size & 1); // chunks are padded to an even size
    }
    return 0.0;
}

// MP3 files are a sequence of short audio frames, each starting with a 4-byte header.
enum struct MP3Frame
{
    int size;       // bytes until the next frame
    int samples;    // audio samples in this frame
    int sampleRate; // samples per second
    int infoOffset; // where the optional Xing/Info tag is, relative to the frame start
}

static stock float GetMP3Duration(File file)
{
    float duration;
    MP3Frame frame;
    int pos = GetMP3AudioStart(file);
    if (ReadMP3Frame(file, pos, frame))
    {
        int count = ReadMP3FrameCount(file, pos + frame.infoOffset);
        if (count > 0) duration = float(count) * frame.samples / frame.sampleRate;
        else
        {
            // The file doesn't say how many frames it has, so add them up
            // shortcut: stops at the first invalid frame, re-export the MP3 if its loop restarts too early
            do
            {
                duration += float(frame.samples) / frame.sampleRate;
                pos += frame.size;
            }
            while (ReadMP3Frame(file, pos, frame));
        }
    }
    return duration;
}

// Skip the ID3 tag (title, artist, cover) at the start of the file, if there is one.
static stock int GetMP3AudioStart(File file)
{
    int tag[10];
    if (!file.Seek(0, SEEK_SET) || file.Read(tag, 10, 1) != 10 || tag[0]!='I' || tag[1]!='D' || tag[2]!='3') return 0;
    return 10 + (tag[6]<<21 | tag[7]<<14 | tag[8]<<7 | tag[9]);
}

// Total number of frames, from the Xing/Info tag most encoders write. 0 if missing.
static stock int ReadMP3FrameCount(File file, int pos)
{
    int tag[12];
    if (!file.Seek(pos, SEEK_SET) || file.Read(tag, 12, 1) != 12) return 0;
    bool isXing = tag[0]=='X' && tag[1]=='i' && tag[2]=='n' && tag[3]=='g';
    bool isInfo = tag[0]=='I' && tag[1]=='n' && tag[2]=='f' && tag[3]=='o';
    bool hasCount = (tag[7] & 1) != 0;
    if ((!isXing && !isInfo) || !hasCount) return 0;
    return tag[8]<<24 | tag[9]<<16 | tag[10]<<8 | tag[11];
}

// Decode the frame header at pos. False if there is no valid Layer III frame there.
static stock bool ReadMP3Frame(File file, int pos, MP3Frame frame)
{
    static const int kbpsMpeg1[] = {0,32,40,48,56,64,80,96,112,128,160,192,224,256,320};
    static const int kbpsMpeg2[] = {0,8,16,24,32,40,48,56,64,80,96,112,128,144,160};
    static const int sampleRates[] = {44100,48000,32000};

    int header[4];
    if (!file.Seek(pos, SEEK_SET) || file.Read(header, 4, 1) != 4) return false;

    bool isLayer3    = header[0]==0xFF && (header[1] & 0xE6)==0xE2;
    int  version     = (header[1]>>3) & 3; // 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5, 1 = invalid
    int  bitrateIdx  = header[2]>>4;
    int  rateIdx     = (header[2]>>2) & 3;
    int  padding     = (header[2]>>1) & 1;
    bool isMono      = (header[3]>>6)==3;
    if (!isLayer3 || version==1 || bitrateIdx==0 || bitrateIdx==15 || rateIdx==3) return false;

    int kbps;
    frame.sampleRate = sampleRates[rateIdx];
    if (version==3)
    {
        kbps = kbpsMpeg1[bitrateIdx];
        frame.samples = 1152;
        frame.infoOffset = isMono ? 21 : 36;
    }
    else
    {
        kbps = kbpsMpeg2[bitrateIdx];
        frame.samples = 576;
        frame.infoOffset = isMono ? 13 : 21;
        frame.sampleRate /= version==2 ? 2 : 4;
    }
    frame.size = frame.samples/8 * kbps*1000 / frame.sampleRate + padding;
    return true;
}
