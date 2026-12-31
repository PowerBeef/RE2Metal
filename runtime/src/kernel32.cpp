// KERNEL32: files, heap, and what the Visual C++ runtime start-up needs.
#include <fcntl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <map>

#include "files.h"
#include "guest.h"
#include "platform.h"

using namespace rt;

static u32 last_error;
enum { ERROR_FILE_NOT_FOUND = 2, ERROR_INVALID_HANDLE = 6, ERROR_NO_MORE_FILES = 18 };

// ---------------------------------------------------------------- heap
API(KERNEL32, HeapCreate, 3) { return 0x00500000; }
API(KERNEL32, HeapDestroy, 1) { return 1; }
API(KERNEL32, HeapAlloc, 3) { return alloc(a[2]); }
API(KERNEL32, HeapFree, 3) { rt::free(a[2]); return 1; }
API(KERNEL32, HeapSize, 3) { return alloc_size(a[2]); }
API(KERNEL32, HeapReAlloc, 4) {
    u32 old = a[2], n = a[3], sz = alloc_size(old);
    if (sz == 0xFFFFFFFF) return 0;
    if (a[1] & 0x10) return n <= sz ? old : 0;  // HEAP_REALLOC_IN_PLACE_ONLY
    u32 p = alloc(n);
    if (p) { memcpy(ptr(p), ptr(old), std::min(sz, n)); rt::free(old); }
    return p;
}
API(KERNEL32, VirtualAlloc, 4) { return a[0] && (a[2] & 0x1000) ? a[0] : alloc(a[1], true, 0x10000); }
API(KERNEL32, VirtualFree, 3) { if (a[2] & 0x8000) rt::free(a[0]); return 1; }
API(KERNEL32, GlobalAlloc, 2) { return alloc(a[1]); }
API(KERNEL32, GlobalFree, 1) { if (a[0]) rt::free(a[0]); return 0; }
API(KERNEL32, GlobalLock, 1) { return a[0]; }
API(KERNEL32, GlobalUnlock, 1) { return 0; }
API(KERNEL32, GlobalHandle, 1) { return a[0]; }

// ---------------------------------------------------------------- files
namespace {
struct File { int fd; std::string path; };
struct Find { std::vector<files::Entry> hits; size_t next = 0; };
std::map<u32, File> open_files;
std::map<u32, Find> finds;
u32 next_handle = 0x100;

constexpr i64 kEpoch = 11644473600ll;
void put_filetime(u32 at, i64 t) {
    u64 v = (u64)(t + kEpoch) * 10000000ull;
    if (at) { w32(at) = (u32)v; w32(at + 4) = (u32)(v >> 32); }
}
void put_find(u32 at, const files::Entry &e) {
    memset(ptr(at), 0, 320);
    w32(at) = e.dir ? 0x10 : 0x80;
    for (u32 o : {4u, 12u, 20u}) put_filetime(at + o, e.mtime);
    w32(at + 32) = e.size;
    strlcpy((char *)ptr(at + 44), e.name.c_str(), 260);
}
bool wildcard(const char *p, const char *s) {
    if (!strcmp(p, "*.*")) return true;
    for (; *p; p++, s++) {
        if (*p == '*') {
            while (*p == '*') p++;
            if (!*p) return true;
            for (; *s; s++) if (wildcard(p, s)) return true;
            return false;
        }
        if (!*s || (*p != '?' && tolower(*p) != tolower(*s))) return false;
    }
    return !*s;
}
struct Reset { Reset() { on_reset([] {
    for (auto &f : open_files) close(f.second.fd);
    open_files.clear();
    finds.clear();
    next_handle = 0x100;
    last_error = 0;
    files::cwd = "C:\\RE2";
}); } } reset_;
}  // namespace

API(KERNEL32, CreateFileA, 7) {
    std::string name = str(a[0]);
    bool write = a[1] & 0x40000000;
    u32 how = a[4];  // 1 new, 2 always, 3 existing, 4 open always, 5 truncate
    std::string host = files::resolve(name, write);
    int fl = write ? O_RDWR : O_RDONLY;
    if (how == 1) fl |= O_CREAT | O_EXCL;
    if (how == 2) fl |= O_CREAT | O_TRUNC;
    if (how == 4) fl |= O_CREAT;
    if (how == 5) fl |= O_TRUNC;
    int fd = host.empty() ? -1 : open(host.c_str(), fl, 0644);
    struct stat st;
    if (fd >= 0 && fstat(fd, &st) == 0 && S_ISDIR(st.st_mode)) { close(fd); fd = -1; }
    if (fd < 0) {
        LOG("file not found: %s", name.c_str());
        last_error = ERROR_FILE_NOT_FOUND;
        return 0xFFFFFFFF;
    }
    logf(2, "open %s", host.c_str());
    u32 h = next_handle += 4;
    open_files[h] = {fd, host};
    return h;
}
API(KERNEL32, CloseHandle, 1) {
    auto it = open_files.find(a[0]);
    if (it != open_files.end()) { close(it->second.fd); open_files.erase(it); }
    return 1;
}
API(KERNEL32, ReadFile, 5) {
    auto it = open_files.find(a[0]);
    if (it == open_files.end()) { last_error = ERROR_INVALID_HANDLE; return 0; }
    ssize_t n = read(it->second.fd, ptr(a[1]), a[2]);
    if (a[3]) w32(a[3]) = n < 0 ? 0 : (u32)n;
    return n >= 0;
}
API(KERNEL32, WriteFile, 5) {
    if (a[0] == 1 || a[0] == 2) {
        LOG("guest output: %.*s", (int)a[2], str(a[1]));
        if (a[3]) w32(a[3]) = a[2];
        return 1;
    }
    auto it = open_files.find(a[0]);
    if (it == open_files.end()) { last_error = ERROR_INVALID_HANDLE; return 0; }
    ssize_t n = write(it->second.fd, ptr(a[1]), a[2]);
    if (a[3]) w32(a[3]) = n < 0 ? 0 : (u32)n;
    return n == (ssize_t)a[2];
}
API(KERNEL32, SetFilePointer, 4) {
    auto it = open_files.find(a[0]);
    if (it == open_files.end()) { last_error = ERROR_INVALID_HANDLE; return 0xFFFFFFFF; }
    off_t p = lseek(it->second.fd, (i32)a[1], a[3] == 0 ? SEEK_SET : a[3] == 1 ? SEEK_CUR : SEEK_END);
    if (a[2]) w32(a[2]) = 0;
    return p < 0 ? 0xFFFFFFFF : (u32)p;
}
API(KERNEL32, GetFileSize, 2) {
    auto it = open_files.find(a[0]);
    struct stat st;
    if (a[1]) w32(a[1]) = 0;
    return it != open_files.end() && fstat(it->second.fd, &st) == 0 ? (u32)st.st_size : 0xFFFFFFFF;
}
API(KERNEL32, GetFileTime, 4) {
    auto it = open_files.find(a[0]);
    struct stat st;
    if (it == open_files.end() || fstat(it->second.fd, &st)) return 0;
    for (int i = 1; i < 4; i++) put_filetime(a[i], st.st_mtime);
    return 1;
}
API(KERNEL32, SetEndOfFile, 1) {
    auto it = open_files.find(a[0]);
    return it != open_files.end() && ftruncate(it->second.fd, lseek(it->second.fd, 0, SEEK_CUR)) == 0;
}
API(KERNEL32, FlushFileBuffers, 1) { return 1; }
API(KERNEL32, DeleteFileA, 1) {
    std::string h = files::resolve(str(a[0]), false);
    // Only ever inside the save folder.
    if (h.compare(0, config.save_dir.size(), config.save_dir) != 0) return 0;
    return unlink(h.c_str()) == 0;
}
API(KERNEL32, CreateDirectoryA, 2) {
    std::string h = files::resolve(str(a[0]), true);
    return !h.empty() && (mkdir(h.c_str(), 0755) == 0 || errno == EEXIST);
}
API(KERNEL32, FindFirstFileA, 2) {
    std::string p = files::absolute(str(a[0])), pat;
    size_t s = p.rfind('\\');
    if (s == std::string::npos) return 0xFFFFFFFF;
    pat = p.substr(s + 1);
    Find f;
    for (auto &e : files::list(p.substr(0, s))) if (wildcard(pat.c_str(), e.name.c_str())) f.hits.push_back(e);
    if (f.hits.empty()) { last_error = ERROR_FILE_NOT_FOUND; return 0xFFFFFFFF; }
    put_find(a[1], f.hits[0]);
    f.next = 1;
    u32 h = next_handle += 4;
    finds[h] = f;
    return h;
}
API(KERNEL32, FindNextFileA, 2) {
    auto it = finds.find(a[0]);
    if (it == finds.end() || it->second.next >= it->second.hits.size()) { last_error = ERROR_NO_MORE_FILES; return 0; }
    put_find(a[1], it->second.hits[it->second.next++]);
    return 1;
}
API(KERNEL32, FindClose, 1) { finds.erase(a[0]); return 1; }
API(KERNEL32, GetCurrentDirectoryA, 2) {
    if (a[0] > files::cwd.size()) strcpy((char *)ptr(a[1]), files::cwd.c_str());
    return (u32)files::cwd.size();
}
API(KERNEL32, SetCurrentDirectoryA, 1) {
    std::string p = files::absolute(str(a[0]));
    if (!files::is_directory(p)) return 0;
    files::cwd = p;
    return 1;
}
API(KERNEL32, GetWindowsDirectoryA, 2) { strlcpy((char *)ptr(a[0]), "C:\\WINDOWS", a[1]); return 10; }
API(KERNEL32, GetModuleFileNameA, 3) {
    std::string n = std::string("C:\\RE2\\") + (!strcmp(cpu.mod->name, "leon") ? "LeonU.exe" : "ClaireU.exe");
    strlcpy((char *)ptr(a[1]), n.c_str(), a[2]);
    return (u32)n.size();
}
API(KERNEL32, GetDriveTypeA, 1) { return toupper(*str(a[0])) == 'C' ? 3 : 1; }
API(KERNEL32, GetLogicalDriveStringsA, 2) { if (a[0] >= 5) memcpy(ptr(a[1]), "C:\\\0", 5); return 4; }
API(KERNEL32, GetDiskFreeSpaceA, 5) {
    if (a[1]) w32(a[1]) = 8;
    if (a[2]) w32(a[2]) = 512;
    if (a[3]) w32(a[3]) = 200000;
    if (a[4]) w32(a[4]) = 400000;
    return 1;
}

// ---------------------------------------------------------------- process
API(KERNEL32, GetLastError, 0) { return last_error; }
API(KERNEL32, GetVersion, 0) { return 0xC0000A04; }  // Windows 98, the platform the game targeted
API(KERNEL32, GetCommandLineA, 0) {
    static u32 p;
    static const Module *owner;
    if (owner != cpu.mod || strcmp(str(p), "RE2")) { owner = cpu.mod; p = alloc(8); strcpy((char *)ptr(p), "RE2"); }
    return p;
}
API(KERNEL32, GetEnvironmentStrings, 0) { return alloc(4); }
API(KERNEL32, GetEnvironmentStringsW, 0) { return 0; }
API(KERNEL32, FreeEnvironmentStringsA, 1) { rt::free(a[0]); return 1; }
API(KERNEL32, FreeEnvironmentStringsW, 1) { return 1; }
API(KERNEL32, SetEnvironmentVariableA, 2) { return 1; }
API(KERNEL32, GetStartupInfoA, 1) { memset(ptr(a[0]), 0, 68); w32(a[0]) = 68; return 0; }
API(KERNEL32, GetModuleHandleA, 1) { return a[0] ? 0 : cpu.mod->image_base; }
API(KERNEL32, LoadLibraryA, 1) { return 0; }
API(KERNEL32, GetProcAddress, 2) { return 0; }
API(KERNEL32, GetStdHandle, 1) { return a[0] == 0xFFFFFFF6 ? 0xFFFFFFFF : a[0] == 0xFFFFFFF5 ? 1 : 2; }
API(KERNEL32, SetStdHandle, 2) { return 1; }
API(KERNEL32, SetHandleCount, 1) { return a[0]; }
API(KERNEL32, GetFileType, 1) { return open_files.count(a[0]) ? 1 : a[0] <= 2 ? 2 : 0; }
API(KERNEL32, GetCurrentProcess, 0) { return 0xFFFFFFFF; }
API(KERNEL32, ExitProcess, 1) { exit_guest((int)a[0]); }
API(KERNEL32, TerminateProcess, 2) { exit_guest((int)a[1]); }
API(KERNEL32, CreateMutexA, 3) { return next_handle += 4; }
API(KERNEL32, OpenMutexA, 3) { return 0; }
API(KERNEL32, IsBadReadPtr, 2) { return a[0] < 0x1000 || a[0] >= kHeapEnd; }
API(KERNEL32, IsBadWritePtr, 2) { return a[0] < 0x1000 || a[0] >= kHeapEnd; }
API(KERNEL32, IsBadCodePtr, 1) { return a[0] < cpu.mod->text_start; }
API(KERNEL32, SetUnhandledExceptionFilter, 1) { return 0; }
API(KERNEL32, UnhandledExceptionFilter, 1) { dump_state("unhandled guest exception"); exit_guest(-5); }
API(KERNEL32, RaiseException, 4) { ERR("guest raised exception %08X", a[0]); dump_state("exception"); exit_guest(-5); }
API(KERNEL32, RtlUnwind, 4) { dump_state("guest exception unwind"); exit_guest(-5); }
API(KERNEL32, MulDiv, 3) {
    i64 n = (i64)(i32)a[0] * (i32)a[1], d = (i32)a[2];
    if (!d) return 0xFFFFFFFF;
    return (u32)((n + ((n < 0) == (d < 0) ? d / 2 : -d / 2)) / d);
}

// ---------------------------------------------------------------- time
static void put_systemtime(u32 at, const tm &t) {
    u16 v[8] = {(u16)(t.tm_year + 1900), (u16)(t.tm_mon + 1), (u16)t.tm_wday, (u16)t.tm_mday,
                (u16)t.tm_hour, (u16)t.tm_min, (u16)t.tm_sec, 0};
    memcpy(ptr(at), v, 16);
}
API(KERNEL32, GetLocalTime, 1) { time_t n = time(nullptr); tm t; localtime_r(&n, &t); put_systemtime(a[0], t); return 0; }
API(KERNEL32, GetSystemTime, 1) { time_t n = time(nullptr); tm t; gmtime_r(&n, &t); put_systemtime(a[0], t); return 0; }
API(KERNEL32, GetTimeZoneInformation, 1) {
    time_t n = time(nullptr);
    tm t;
    localtime_r(&n, &t);
    memset(ptr(a[0]), 0, 172);
    w32(a[0]) = (u32)(-t.tm_gmtoff / 60);
    return 0;
}

// ---------------------------------------------------------------- strings
API(KERNEL32, lstrcpynA, 3) { if (a[2]) strlcpy((char *)ptr(a[0]), str(a[1]), a[2]); return a[0]; }
API(KERNEL32, GetACP, 0) { return 1252; }
API(KERNEL32, GetOEMCP, 0) { return 437; }
API(KERNEL32, GetCPInfo, 2) { memset(ptr(a[1]), 0, 20); w32(a[1]) = 1; w8(a[1] + 4) = '?'; return 1; }
static u16 char_type(u32 c) {
    u16 t = 0;
    if (c >= 'A' && c <= 'Z') t |= 0x101;
    if (c >= 'a' && c <= 'z') t |= 0x102;
    if (c >= '0' && c <= '9') t |= 0x04;
    if (c == ' ' || (c >= 9 && c <= 13)) t |= 0x08;
    if ((c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)) t |= 0x10;
    if (c < 32 || c == 127) t |= 0x20;
    if (c == ' ' || c == 9) t |= 0x40;
    if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f')) t |= 0x80;
    return t;
}
API(KERNEL32, GetStringTypeA, 5) {
    u32 n = a[3] == 0xFFFFFFFF ? (u32)strlen(str(a[2])) + 1 : a[3];
    for (u32 i = 0; i < n; i++) w16(a[4] + 2 * i) = char_type(w8(a[2] + i));
    return 1;
}
API(KERNEL32, GetStringTypeW, 4) {
    u32 n = a[2];
    if (n == 0xFFFFFFFF) for (n = 0; w16(a[1] + 2 * n++););
    for (u32 i = 0; i < n; i++) w16(a[3] + 2 * i) = char_type(w16(a[1] + 2 * i));
    return 1;
}
static u32 map_case(u32 flags, u32 c) {
    if (flags & 0x100) return c >= 'A' && c <= 'Z' ? c + 32 : c;
    if (flags & 0x200) return c >= 'a' && c <= 'z' ? c - 32 : c;
    return c;
}
API(KERNEL32, LCMapStringA, 6) {
    u32 n = a[3] == 0xFFFFFFFF ? (u32)strlen(str(a[2])) + 1 : a[3];
    if (!a[5]) return n;
    for (u32 i = 0; i < n && i < a[5]; i++) w8(a[4] + i) = (u8)map_case(a[1], w8(a[2] + i));
    return n;
}
API(KERNEL32, LCMapStringW, 6) {
    u32 n = a[3];
    if (n == 0xFFFFFFFF) for (n = 0; w16(a[2] + 2 * n++););
    if (!a[5]) return n;
    for (u32 i = 0; i < n && i < a[5]; i++) w16(a[4] + 2 * i) = (u16)map_case(a[1], w16(a[2] + 2 * i));
    return n;
}
API(KERNEL32, MultiByteToWideChar, 6) {
    u32 n = a[3] == 0xFFFFFFFF ? (u32)strlen(str(a[2])) + 1 : a[3];
    if (!a[5]) return n;
    n = std::min(n, a[5]);
    for (u32 i = 0; i < n; i++) w16(a[4] + 2 * i) = w8(a[2] + i);
    return n;
}
API(KERNEL32, WideCharToMultiByte, 8) {
    u32 n = a[3];
    if (n == 0xFFFFFFFF) for (n = 0; w16(a[2] + 2 * n++););
    if (!a[5]) return n;
    n = std::min(n, a[5]);
    for (u32 i = 0; i < n; i++) { u32 c = w16(a[2] + 2 * i); w8(a[4] + i) = c < 256 ? (u8)c : '?'; }
    return n;
}
static u32 compare(u32 flags, std::string x, std::string y) {
    if (flags & 1) { for (char &c : x) c = (char)tolower(c); for (char &c : y) c = (char)tolower(c); }
    int r = x.compare(y);
    return r < 0 ? 1 : r == 0 ? 2 : 3;
}
API(KERNEL32, CompareStringA, 6) {
    auto get = [](u32 p, u32 n) { return n == 0xFFFFFFFF ? std::string(str(p)) : std::string(str(p), strnlen(str(p), n)); };
    return compare(a[1], get(a[2], a[3]), get(a[4], a[5]));
}
API(KERNEL32, CompareStringW, 6) {
    auto get = [](u32 p, u32 n) { std::string s; for (u32 i = 0; i < n && w16(p + 2 * i); i++) s += (char)w16(p + 2 * i); return s; };
    return compare(a[1], get(a[2], a[3]), get(a[4], a[5]));
}
