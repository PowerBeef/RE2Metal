// WINMM RIFF file access and MSACM32 (Microsoft ADPCM to PCM).
#include <fcntl.h>
#include <unistd.h>

#include <map>

#include "files.h"
#include "guest.h"

using namespace rt;

// ---------------------------------------------------------------- mmio
namespace {
struct Mmio { std::vector<u8> own; u32 guest = 0, size = 0, pos = 0;
              const u8 *data() const { return guest ? ptr(guest) : own.data(); } };
std::map<u32, Mmio> streams;
struct Stream { u32 src_rate, src_ch, src_align, spb, dst_bits, tag; };
std::map<u32, Stream> converters;
u32 next_id = 0x3000;
struct Reset { Reset() { on_reset([] { streams.clear(); converters.clear(); }); } } reset_;
}  // namespace

API(WINMM, mmioOpenA, 3) {
    Mmio s;
    u32 info = a[1];
    if (!a[0] && info && w32(info + 24)) {  // memory file
        s.guest = w32(info + 24);
        s.size = w32(info + 20);
    } else {
        std::string host = files::resolve(str(a[0]), false);
        int fd = host.empty() ? -1 : open(host.c_str(), O_RDONLY);
        if (fd < 0) { LOG("mmio file not found: %s", str(a[0])); return 0; }
        s.own.resize((size_t)lseek(fd, 0, SEEK_END));
        lseek(fd, 0, SEEK_SET);
        ssize_t n = read(fd, s.own.data(), s.own.size());
        close(fd);
        s.size = n < 0 ? 0 : (u32)n;
    }
    streams[++next_id] = std::move(s);
    return next_id;
}
API(WINMM, mmioClose, 2) { streams.erase(a[0]); return 0; }
API(WINMM, mmioRead, 3) {
    auto it = streams.find(a[0]);
    if (it == streams.end()) return 0xFFFFFFFF;
    Mmio &s = it->second;
    u32 n = std::min(a[2], s.size > s.pos ? s.size - s.pos : 0);
    memcpy(ptr(a[1]), s.data() + s.pos, n);
    s.pos += n;
    return n;
}
API(WINMM, mmioDescend, 4) {
    auto it = streams.find(a[0]);
    if (it == streams.end()) return 1;
    Mmio &s = it->second;
    u32 ck = a[1], parent = a[2], flags = a[3], want = w32(ck), type = w32(ck + 8);
    u32 end = parent ? w32(parent + 12) + w32(parent + 4) : s.size;
    end = std::min(end, s.size);
    constexpr u32 RIFF = 0x46464952, LIST = 0x5453494C;
    while (s.pos + 8 <= end) {
        u32 id, size, form = 0, at = s.pos;
        memcpy(&id, s.data() + at, 4);
        memcpy(&size, s.data() + at + 4, 4);
        bool group = id == RIFF || id == LIST;
        if (group && at + 12 <= s.size) memcpy(&form, s.data() + at + 8, 4);
        bool hit = flags & 0x10 ? id == want                         // MMIO_FINDCHUNK
                 : flags & 0x20 ? id == RIFF && form == type         // MMIO_FINDRIFF
                 : flags & 0x40 ? id == LIST && form == type : true;  // MMIO_FINDLIST
        if (hit) {
            w32(ck) = id; w32(ck + 4) = size; w32(ck + 8) = form; w32(ck + 12) = at + 8; w32(ck + 16) = 0;
            s.pos = at + (group ? 12 : 8);
            return 0;
        }
        s.pos = at + 8 + size + (size & 1);
    }
    return 265;  // MMIOERR_CHUNKNOTFOUND
}
API(WINMM, mmioAscend, 3) {
    auto it = streams.find(a[0]);
    if (it == streams.end()) return 1;
    u32 size = w32(a[1] + 4);
    it->second.pos = w32(a[1] + 12) + size + (size & 1);
    return 0;
}

// ---------------------------------------------------------------- acm
static u32 adpcm_decode(const Stream &s, const u8 *in, u32 in_len, u8 *out, u32 cap, u32 *used) {
    static const int A[16] = {230, 230, 230, 230, 307, 409, 512, 614, 768, 614, 512, 409, 307, 230, 230, 230};
    static const int C1[7] = {256, 512, 0, 192, 240, 460, 392}, C2[7] = {0, -256, 0, 64, 0, -208, -232};
    u32 done = 0, bytes = s.dst_bits / 8, ch = s.src_ch;
    *used = 0;
    while (*used < in_len) {
        const u8 *b = in + *used;
        u32 len = std::min(s.src_align, in_len - *used);
        if (len < 7 * ch) { *used = in_len; break; }
        u32 frames = 2 + (len - 7 * ch) * 2 / ch;
        if (s.spb) frames = std::min(frames, s.spb);
        if (done + frames * ch * bytes > cap) break;
        int c1[2], c2[2], delta[2], s1[2], s2[2];
        const u8 *p = b;
        auto s16 = [&] { int v = (i16)(p[0] | p[1] << 8); p += 2; return v; };
        for (u32 c = 0; c < ch; c++) { u32 k = std::min<u32>(*p++, 6); c1[c] = C1[k]; c2[c] = C2[k]; }
        for (u32 c = 0; c < ch; c++) delta[c] = s16();
        for (u32 c = 0; c < ch; c++) s1[c] = s16();
        for (u32 c = 0; c < ch; c++) s2[c] = s16();
        auto put = [&](int v) {
            if (bytes == 2) { i16 x = (i16)v; memcpy(out + done, &x, 2); } else out[done] = (u8)((v >> 8) + 128);
            done += bytes;
        };
        for (u32 c = 0; c < ch; c++) put(s2[c]);
        for (u32 c = 0; c < ch; c++) put(s1[c]);
        bool high = true;
        for (u32 i = 2; i < frames; i++)
            for (u32 c = 0; c < ch; c++) {
                int n = high ? *p >> 4 : *p++ & 15;
                high = !high;
                int sn = n >= 8 ? n - 16 : n;
                int v = std::clamp(((s1[c] * c1[c] + s2[c] * c2[c]) >> 8) + sn * delta[c], -32768, 32767);
                s2[c] = s1[c]; s1[c] = v;
                delta[c] = std::max(16, (A[n] * delta[c]) >> 8);
                put(v);
            }
        *used += len;
    }
    return done;
}
static bool open_stream(u32 src, Stream &s) {
    s = {w32(src + 4), w16(src + 2), w16(src + 12), 0, 16, w16(src)};
    if (s.tag == 2 && w16(src + 16) >= 2) s.spb = w16(src + 18);
    return s.tag == 1 || s.tag == 2;
}
API(MSACM32, acmStreamOpen, 8) {
    Stream s;
    if (!open_stream(a[2], s)) { ERR("unsupported wave format %u", (u32)w16(a[2])); return 512; }
    s.dst_bits = w16(a[3] + 14);
    if (a[0]) { converters[++next_id] = s; w32(a[0]) = next_id; }
    return 0;
}
API(MSACM32, acmStreamClose, 2) { converters.erase(a[0]); return 0; }
API(MSACM32, acmStreamSize, 4) {
    const Stream &s = converters[a[0]];
    if (s.tag == 1) { w32(a[2]) = a[1]; return 0; }
    u32 align = std::max(s.src_align, 1u), spb = s.spb ? s.spb : 2 + (align - 7 * s.src_ch) * 2 / s.src_ch;
    u32 frame = spb * s.src_ch * s.dst_bits / 8;
    // ACM_STREAMSIZEF_DESTINATION asks the reverse question.
    w32(a[2]) = a[3] & 1 ? a[1] / frame * align : (a[1] + align - 1) / align * frame;
    return 0;
}
API(MSACM32, acmStreamPrepareHeader, 3) { w32(a[1] + 4) = 0x20000; return 0; }
API(MSACM32, acmStreamUnprepareHeader, 3) { w32(a[1] + 4) = 0; return 0; }
API(MSACM32, acmStreamConvert, 3) {
    const Stream &s = converters[a[0]];
    u32 h = a[1], used = 0, n;
    if (s.tag == 1) {
        n = used = std::min(w32(h + 16), w32(h + 32));
        memcpy(ptr(w32(h + 28)), ptr(w32(h + 12)), n);
    } else {
        n = adpcm_decode(s, ptr(w32(h + 12)), w32(h + 16), ptr(w32(h + 28)), w32(h + 32), &used);
    }
    w32(h + 20) = used;
    w32(h + 36) = n;
    w32(h + 4) = w32(h + 4) | 0x10000;  // ACMSTREAMHEADER_STATUSF_DONE
    return 0;
}
API(MSACM32, acmFormatSuggest, 5) {
    u32 s = a[1], d = a[2];
    w16(d) = 1; w16(d + 2) = w16(s + 2); w32(d + 4) = w32(s + 4); w16(d + 14) = 16;
    w16(d + 12) = (u16)(w16(d + 2) * 2);
    w32(d + 8) = w32(d + 4) * w16(d + 12);
    return 0;
}
API(MSACM32, acmMetrics, 3) { if (a[2]) w32(a[2]) = 64; return 0; }
API(MSACM32, acmDriverEnum, 3) { return 0; }
API(MSACM32, acmDriverOpen, 3) { return 0; }
API(MSACM32, acmDriverClose, 2) { return 0; }
API(MSACM32, acmDriverDetailsA, 3) { return 0; }
