// DSOUND: software mixer behind IDirectSound, played through AVAudioEngine.
#import <AVFAudio/AVFAudio.h>
#include <os/lock.h>
#include <unistd.h>

#include <thread>

#include "audio.h"
#include "guest.h"
#include "platform.h"

using namespace rt;

constexpr u32 DSERR_GENERIC = 0x80004005;
constexpr double kRate = 48000;
#define M(name) [](const Args &a) -> u32
#define SELF(T) T *self = as<T>(a[0]); if (!self) { ERR("%s: bad object %08X", __func__, a[0]); return DSERR_GENERIC; }

namespace {
struct Pcm { u32 data = 0, bytes = 0; int refs = 1; };  // shared by duplicated buffers

struct Buffer : Object {
    const char *kind() const override { return "sound buffer"; }
    ~Buffer() override;
    Pcm *pcm = nullptr;
    bool primary = false;
    u32 rate = 22050, channels = 1, bits = 16, base_rate = 22050;
    i32 volume = 0, pan = 0;
    // Shared with the audio thread, guarded by the mixer lock.
    bool playing = false, loop = false;
    double pos = 0;  // in frames
    float gain_l = 1, gain_r = 1, cur_l = 1, cur_r = 1;
    u32 frame_bytes() const { return channels * bits / 8; }
    u32 frames() const { return pcm && frame_bytes() ? pcm->bytes / frame_bytes() : 0; }
};

os_unfair_lock mix_lock = OS_UNFAIR_LOCK_INIT;
std::vector<Buffer *> voices;
struct Guard { Guard() { os_unfair_lock_lock(&mix_lock); } ~Guard() { os_unfair_lock_unlock(&mix_lock); } };
std::atomic<float> master{1.f};
std::atomic<bool> paused{false};

Buffer::~Buffer() {
    { Guard g; std::erase(voices, this); }
    if (pcm && --pcm->refs == 0) { rt::free(pcm->data); delete pcm; }
}

inline float sample(const Buffer *b, u32 frame, u32 ch) {
    u32 at = b->pcm->data + frame * b->frame_bytes() + ch * b->bits / 8;
    return b->bits == 8 ? ((int)w8(at) - 128) / 128.f : (i16)w16(at) / 32768.f;
}

// Four-point Hermite interpolation: noticeably cleaner than the linear
// resampling of the period on the game's 11 and 22 kHz effects.
void mix(float *l, float *r, u32 n) {
    memset(l, 0, n * 4);
    memset(r, 0, n * 4);
    if (paused) return;
    Guard g;
    for (Buffer *b : voices) {
        u32 total = b->frames();
        if (!b->playing || !total) continue;
        double step = b->rate / kRate;
        for (u32 i = 0; i < n; i++) {
            if (b->pos >= total) {
                if (!b->loop) { b->playing = false; b->pos = 0; break; }
                b->pos = fmod(b->pos, total);
            }
            u32 p = (u32)b->pos;
            float t = (float)(b->pos - p), out[2];
            auto at = [&](i32 k) -> u32 {
                i64 q = (i64)p + k;
                if (b->loop) return (u32)((q + total) % total);
                return (u32)std::clamp<i64>(q, 0, total - 1);
            };
            u32 f0 = at(-1), f1 = p, f2 = at(1), f3 = at(2);
            for (u32 c = 0; c < b->channels; c++) {
                float y0 = sample(b, f0, c), y1 = sample(b, f1, c), y2 = sample(b, f2, c), y3 = sample(b, f3, c);
                float c1 = .5f * (y2 - y0), c2 = y0 - 2.5f * y1 + 2 * y2 - .5f * y3, c3 = .5f * (y3 - y0) + 1.5f * (y1 - y2);
                out[c] = ((c3 * t + c2) * t + c1) * t + y1;
            }
            if (b->channels == 1) out[1] = out[0];
            b->cur_l += (b->gain_l - b->cur_l) * .01f;  // smooth volume steps
            b->cur_r += (b->gain_r - b->cur_r) * .01f;
            l[i] += out[0] * b->cur_l;
            r[i] += out[1] * b->cur_r;
            b->pos += step;
        }
    }
    float m = master;
    for (u32 i = 0; i < n; i++) {
        // Soft limiter: transparent below about -3 dB.
        auto lim = [](float x) { float y = fabsf(x); return y < .7f ? x : copysignf(.7f + .3f * tanhf((y - .7f) / .3f), x); };
        l[i] = lim(l[i] * m);
        r[i] = lim(r[i] * m);
    }
}

bool silent;
std::string record_path;
void run_silent_output() {
    FILE *out = record_path.empty() ? nullptr : fopen(record_path.c_str(), "wb");
    std::vector<float> l, r, both;
    for (u32 last = plat::milliseconds();; usleep(5000)) {
        u32 now = plat::milliseconds(), n = std::min(now - last, 1000u) * 48;
        last = now;
        if (!n) continue;
        l.resize(n); r.resize(n); both.resize(n * 2);
        mix(l.data(), r.data(), n);
        for (u32 i = 0; i < n; i++) { both[2 * i] = l[i]; both[2 * i + 1] = r[i]; }
        if (out) { fwrite(both.data(), 8, n, out); fflush(out); }
    }
}

AVAudioEngine *engine;
void start_engine() {
    if (silent) {
        static bool started = (std::thread(run_silent_output).detach(), true);
        (void)started;
        return;
    }
    if (engine) { if (!engine.isRunning) [engine startAndReturnError:nil]; return; }
    engine = [AVAudioEngine new];
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:kRate channels:2];
    AVAudioSourceNode *src = [[AVAudioSourceNode alloc] initWithFormat:fmt renderBlock:^OSStatus(BOOL *, const AudioTimeStamp *, AVAudioFrameCount n, AudioBufferList *abl) {
        mix((float *)abl->mBuffers[0].mData, (float *)abl->mBuffers[1].mData, n);
        return noErr;
    }];
    [engine attachNode:src];
    NSError *err;
    if (![engine connect:src to:engine.mainMixerNode format:fmt error:&err]) ERR("audio graph: %s", err.localizedDescription.UTF8String);
    [NSNotificationCenter.defaultCenter addObserverForName:AVAudioEngineConfigurationChangeNotification object:engine queue:nil
        usingBlock:^(NSNotification *) { [engine startAndReturnError:nil]; }];
    if (![engine startAndReturnError:&err]) ERR("audio engine: %s", err.localizedDescription.UTF8String);
}

void update_gain(Buffer *b) {
    auto db = [](i32 v) { return v <= -10000 ? 0.f : powf(10.f, (float)v / 2000.f); };
    float v = db(b->volume);
    Guard g;
    b->gain_l = v * (b->pan > 0 ? db(-b->pan) : 1.f);
    b->gain_r = v * (b->pan < 0 ? db(b->pan) : 1.f);
    if (!b->playing) { b->cur_l = b->gain_l; b->cur_r = b->gain_r; }
}
}  // namespace

namespace audio {
void set_volume(float v) { master = v; }
float volume() { return silent ? 0.f : master.load(); }
void use_silent_output(const char *record) { silent = true; if (record) record_path = record; }
void set_paused(bool p) { paused = p; if (!p && engine) start_engine(); }
}  // namespace audio

static u32 com_addref(const Args &a) { Object *o = object(a[0]); return o ? (u32)++o->refs : 0; }
static u32 com_release(const Args &a) { return release(object(a[0])); }
static u32 com_ok(const Args &) { return 0; }
static u32 com_unsupported(const Args &a) { LOG_ONCE("unsupported DirectSound method called from %08X", w32(a.esp)); return DSERR_GENERIC; }

static void set_format(Buffer *b, u32 f) {
    b->channels = w16(f + 2);
    b->rate = b->base_rate = w32(f + 4);
    b->bits = w16(f + 14);
}
static const Method buffer_methods[] = {
    {"SoundBuffer::QueryInterface", 3, com_unsupported}, {"SoundBuffer::AddRef", 1, com_addref}, {"SoundBuffer::Release", 1, com_release},
    {"SoundBuffer::GetCaps", 2, M() { SELF(Buffer) w32(a[1] + 4) = 0xE8; w32(a[1] + 8) = self->pcm ? self->pcm->bytes : 0; return 0; }},
    {"SoundBuffer::GetCurrentPosition", 3, M() {
        SELF(Buffer)
        u32 total = self->frames(), p = 0, w = 0;
        bool on;
        { Guard g; p = (u32)self->pos; on = self->playing; }
        if (total) { p %= total; w = on ? (p + self->rate / 66) % total : p; }
        if (a[1]) w32(a[1]) = p * self->frame_bytes();
        if (a[2]) w32(a[2]) = w * self->frame_bytes();
        return 0;
    }},
    {"SoundBuffer::GetFormat", 4, M() {
        SELF(Buffer)
        if (u32 f = a[1]) {
            w16(f) = 1; w16(f + 2) = (u16)self->channels; w32(f + 4) = self->base_rate; w32(f + 8) = self->base_rate * self->frame_bytes();
            w16(f + 12) = (u16)self->frame_bytes(); w16(f + 14) = (u16)self->bits; if (a[2] >= 18) w16(f + 16) = 0;
        }
        if (a[3]) w32(a[3]) = 18;
        return 0;
    }},
    {"SoundBuffer::GetVolume", 2, M() { SELF(Buffer) w32(a[1]) = (u32)self->volume; return 0; }},
    {"SoundBuffer::GetPan", 2, M() { SELF(Buffer) w32(a[1]) = (u32)self->pan; return 0; }},
    {"SoundBuffer::GetFrequency", 2, M() { SELF(Buffer) w32(a[1]) = self->rate; return 0; }},
    {"SoundBuffer::GetStatus", 2, M() { SELF(Buffer) Guard g; w32(a[1]) = self->playing ? 1 | (self->loop ? 4 : 0) : 0; return 0; }},
    {"SoundBuffer::Initialize", 3, com_ok},
    {"SoundBuffer::Lock", 8, M() {
        SELF(Buffer)
        if (!self->pcm) return DSERR_GENERIC;
        u32 off = a[1], n = a[2], size = self->pcm->bytes;
        if (a[7] & 1) { Guard g; off = ((u32)self->pos + self->rate / 66) % std::max(self->frames(), 1u) * self->frame_bytes(); }
        if (a[7] & 2) n = size;
        if (off >= size) return 0x80070057;
        n = std::min(n, size);
        u32 first = std::min(n, size - off);
        w32(a[3]) = self->pcm->data + off;
        w32(a[4]) = first;
        if (a[5]) w32(a[5]) = n > first ? self->pcm->data : 0;
        if (a[6]) w32(a[6]) = n - first;
        return 0;
    }},
    {"SoundBuffer::Play", 4, M() {
        SELF(Buffer)
        if (self->primary) return 0;
        Guard g;
        if (self->pos >= self->frames()) self->pos = 0;
        self->loop = a[3] & 1;
        self->playing = true;
        return 0;
    }},
    {"SoundBuffer::SetCurrentPosition", 2, M() { SELF(Buffer) Guard g; self->pos = a[1] / std::max(self->frame_bytes(), 1u); return 0; }},
    {"SoundBuffer::SetFormat", 2, com_ok},
    {"SoundBuffer::SetVolume", 2, M() { SELF(Buffer) self->volume = (i32)a[1]; update_gain(self); return 0; }},
    {"SoundBuffer::SetPan", 2, M() { SELF(Buffer) self->pan = (i32)a[1]; update_gain(self); return 0; }},
    {"SoundBuffer::SetFrequency", 2, M() { SELF(Buffer) Guard g; self->rate = a[1] ? a[1] : self->base_rate; return 0; }},
    {"SoundBuffer::Stop", 1, M() { SELF(Buffer) Guard g; self->playing = false; return 0; }},
    {"SoundBuffer::Unlock", 5, com_ok}, {"SoundBuffer::Restore", 1, com_ok},
};

struct DirectSound : Object { const char *kind() const override { return "dsound"; } };
static const Method sound_methods[] = {
    {"DirectSound::QueryInterface", 3, com_unsupported}, {"DirectSound::AddRef", 1, com_addref}, {"DirectSound::Release", 1, com_release},
    {"DirectSound::CreateSoundBuffer", 4, M() {
        u32 d = a[1], f = w32(d + 16);
        auto *b = new Buffer;
        b->primary = w32(d + 4) & 1;
        if (f) set_format(b, f);
        if (f && !b->primary && w16(f) != 1) { delete b; LOG_ONCE("sound buffer with format tag %u", (u32)w16(f)); return 0x88780064; }
        if (!b->primary) {
            u32 n = w32(d + 8);
            b->pcm = new Pcm{alloc(n), n};
            if (b->bits == 8) memset(ptr(b->pcm->data), 128, n);
            Guard g;
            voices.push_back(b);
        }
        w32(a[2]) = COM_TABLE(b, buffer_methods);
        return 0;
    }},
    {"DirectSound::GetCaps", 2, M() {
        u32 size = w32(a[1]);
        memset(ptr(a[1]), 0, std::min(size, 96u));
        w32(a[1]) = size;
        w32(a[1] + 4) = 0xF5F;
        w32(a[1] + 8) = 100; w32(a[1] + 12) = 100000;
        return 0;
    }},
    {"DirectSound::DuplicateSoundBuffer", 3, M() {
        auto *s = as<Buffer>(a[1]);
        if (!s || !s->pcm) return DSERR_GENERIC;
        auto *b = new Buffer;
        b->pcm = s->pcm;
        b->pcm->refs++;
        b->rate = b->base_rate = s->base_rate; b->channels = s->channels; b->bits = s->bits;
        b->volume = s->volume; b->pan = s->pan;
        update_gain(b);
        { Guard g; voices.push_back(b); }
        w32(a[2]) = COM_TABLE(b, buffer_methods);
        return 0;
    }},
    {"DirectSound::SetCooperativeLevel", 3, com_ok}, {"DirectSound::Compact", 1, com_ok},
    {"DirectSound::GetSpeakerConfig", 2, M() { w32(a[1]) = 4; return 0; }}, {"DirectSound::SetSpeakerConfig", 2, com_ok},
    {"DirectSound::Initialize", 2, com_ok},
};
API(DSOUND, ord1, 3) {  // DirectSoundCreate
    start_engine();
    w32(a[1]) = COM_TABLE(new DirectSound, sound_methods);
    return 0;
}
