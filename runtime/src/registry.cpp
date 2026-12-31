// ADVAPI32: the game keeps its settings under one registry key. They live in
// memory and are saved to settings.txt next to the save games.
#include <stdio.h>

#include <map>

#include "guest.h"

using namespace rt;

namespace {
struct Value { u32 type; std::vector<u8> data; };
std::map<std::string, Value> values;
std::string loaded_from;
bool all_read;
enum { REG_SZ = 1, REG_BINARY = 3, REG_DWORD = 4 };

std::string lower(std::string s) { for (char &c : s) c = (char)tolower(c); return s; }
Value dword(u32 v) { Value r{REG_DWORD, std::vector<u8>(4)}; memcpy(r.data.data(), &v, 4); return r; }
Value text(const std::string &s) { return {REG_SZ, std::vector<u8>(s.c_str(), s.c_str() + s.size() + 1)}; }
Value hex(const char *s) {
    Value r{REG_BINARY, {}};
    for (unsigned b; sscanf(s, "%2x", &b) == 1; s += 2) r.data.push_back((u8)b);
    return r;
}

std::string path() { return config.save_dir + "/settings.txt"; }

void load() {
    if (loaded_from == config.save_dir) return;
    loaded_from = config.save_dir;
    values.clear();
    // Same defaults as a fresh GOG installation: hardware rendering, everything unlocked
    // that the installer marks as installed, original keyboard and joystick layout.
    values["save path"] = text("C:\\RE2\\Saves\\");
    values["install path"] = text("C:\\RE2\\");
    values["key def"] = hex("686264660056004100005843115a0000000000000000000000262825270d201b");
    values["install flag"] = dword(0x64640380);
    values["special"] = dword(0xF);
    values["others"] = dword(0xF);
    values["display mode"] = dword(1);
    values["display driver"] = dword(0x13);
    values["option"] = dword(0x07970797);
    if (FILE *f = fopen(path().c_str(), "r")) {
        char line[2048], name[128], data[1700];
        unsigned type;
        while (fgets(line, sizeof line, f))
            if (sscanf(line, "%127[^=]=%u:%1699s", name, &type, data) == 3) { values[name] = hex(data); values[name].type = type; }
        fclose(f);
    }
}
void store() {
    // Written beside the old file first: an app can be ended at any moment.
    std::string part = path() + ".new";
    FILE *f = fopen(part.c_str(), "w");
    if (!f) return;
    for (auto &[k, v] : values) {
        fprintf(f, "%s=%u:", k.c_str(), v.type);
        for (u8 b : v.data) fprintf(f, "%02x", b);
        fprintf(f, "\n");
    }
    bool good = !ferror(f);
    if (fclose(f) == 0 && good) rename(part.c_str(), path().c_str());
}
struct Reset { Reset() { on_reset([] { all_read = false; }); } } reset_;
}  // namespace

bool rt::settings_read() { return all_read; }

static u32 open_key(u32 name, u32 out) {
    load();
    std::string k = lower(str(name));
    if (k.find("resident evil2") == std::string::npos) { LOG("registry key not present: %s", str(name)); return 2; }
    w32(out) = 0x77;
    return 0;
}
API(ADVAPI32, RegOpenKeyExA, 5) { return open_key(a[1], a[4]); }
API(ADVAPI32, RegCreateKeyExA, 9) { if (a[8]) w32(a[8]) = 2; return open_key(a[1], a[7]); }
API(ADVAPI32, RegCloseKey, 1) { return 0; }
API(ADVAPI32, RegQueryValueExA, 6) {
    auto it = values.find(lower(str(a[1])));
    if (lower(str(a[1])) == "gallery5") all_read = true;  // the last one it asks for
    if (it == values.end()) { LOG("registry value not set: %s", str(a[1])); return 2; }
    const Value &v = it->second;
    if (a[3]) w32(a[3]) = v.type;
    u32 cap = a[5] ? w32(a[5]) : 0, n = (u32)v.data.size();
    if (a[5]) w32(a[5]) = n;
    if (!a[4]) return 0;
    if (a[5] && cap < n) return 234;  // ERROR_MORE_DATA
    memcpy(ptr(a[4]), v.data.data(), n);
    return 0;
}
API(ADVAPI32, RegSetValueExA, 6) {
    Value v{a[3], {}};
    if (a[4]) v.data.assign(ptr(a[4]), ptr(a[4]) + a[5]);
    Value &old = values[lower(str(a[1]))];
    if (old.type == v.type && old.data == v.data) return 0;
    old = v;
    store();
    return 0;
}
