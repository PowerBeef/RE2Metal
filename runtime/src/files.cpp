#include "files.h"

#include <dirent.h>
#include <strings.h>
#include <sys/stat.h>

#include <map>

#include "guest.h"

namespace files {

// The game believes it is installed here; the save folder is mounted inside it.
static const std::string kRoot = "C:\\RE2", kSaves = "C:\\RE2\\Saves";
std::string cwd = kRoot;

std::string absolute(const std::string &in) {
    std::string p = in;
    for (char &c : p) if (c == '/') c = '\\';
    if (p.size() >= 2 && p[1] == ':') {}
    else if (!p.empty() && p[0] == '\\') p = "C:" + p;
    else p = cwd + "\\" + p;
    std::vector<std::string> parts;
    size_t i = 0;
    while (i <= p.size()) {
        size_t j = p.find('\\', i);
        if (j == std::string::npos) j = p.size();
        std::string s = p.substr(i, j - i);
        if (s == "..") { if (parts.size() > 1) parts.pop_back(); }
        else if (!s.empty() && s != ".") parts.push_back(s);
        i = j + 1;
    }
    std::string out;
    for (auto &s : parts) out += (out.empty() ? "" : "\\") + s;
    return out;
}

static bool under(const std::string &p, const std::string &root, std::string &rest) {
    if (strncasecmp(p.c_str(), root.c_str(), root.size()) != 0) return false;
    if (p.size() > root.size() && p[root.size()] != '\\') return false;
    rest = p.size() > root.size() ? p.substr(root.size() + 1) : "";
    return true;
}

// Case-insensitive lookup, one cached directory listing at a time: iOS volumes
// are case sensitive and the game's own spelling is inconsistent.
static std::string find_in(const std::string &dir, const std::string &name) {
    static std::map<std::string, std::map<std::string, std::string>> cache;
    auto lower = [](std::string s) { for (char &c : s) c = (char)tolower(c); return s; };
    bool cacheable = dir.compare(0, rt::config.data_dir.size(), rt::config.data_dir) == 0;
    std::map<std::string, std::string> fresh, *names = &fresh;
    if (cacheable) {
        auto it = cache.find(dir);
        if (it != cache.end()) names = &it->second;
    }
    if (names->empty()) {
        if (DIR *d = opendir(dir.c_str())) {
            while (dirent *e = readdir(d)) fresh[lower(e->d_name)] = e->d_name;
            closedir(d);
        }
        if (cacheable) names = &(cache[dir] = fresh);
    }
    auto it = names->find(lower(name));
    return it == names->end() ? "" : dir + "/" + it->second;
}

static std::string walk(std::string dir, const std::string &rest, bool create) {
    size_t i = 0;
    while (i < rest.size()) {
        size_t j = rest.find('\\', i);
        if (j == std::string::npos) j = rest.size();
        std::string part = rest.substr(i, j - i), hit = find_in(dir, part);
        if (hit.empty()) {
            if (!create) return "";
            hit = dir + "/" + part;
            if (j < rest.size()) mkdir(hit.c_str(), 0755);
        }
        dir = hit;
        i = j + 1;
    }
    return dir;
}

std::string resolve(const std::string &win, bool write) {
    std::string p = absolute(win), rest;
    if (under(p, kSaves, rest)) return walk(rt::config.save_dir, rest, write);
    if (!under(p, kRoot, rest)) return "";
    // Writes outside the save folder are redirected into it, never into the game data.
    if (write) return walk(rt::config.save_dir, rest, true);
    std::string hit = walk(rt::config.data_dir, rest, false);
    return hit.empty() ? walk(rt::config.save_dir, rest, false) : hit;
}

std::vector<Entry> list(const std::string &win) {
    std::vector<Entry> out;
    std::string p = absolute(win);
    if (strcasecmp(p.c_str(), "C:") == 0) return {{"RE2", true, 0, 0}};
    std::string host = resolve(p, false);
    if (host.empty()) return out;
    out.push_back({".", true, 0, 0});
    out.push_back({"..", true, 0, 0});
    if (strcasecmp(p.c_str(), kRoot.c_str()) == 0) out.push_back({"Saves", true, 0, 0});
    if (DIR *d = opendir(host.c_str())) {
        while (dirent *e = readdir(d)) {
            struct stat st;
            if (e->d_name[0] == '.' || stat((host + "/" + e->d_name).c_str(), &st)) continue;
            out.push_back({e->d_name, S_ISDIR(st.st_mode), (uint32_t)st.st_size, (int64_t)st.st_mtime});
        }
        closedir(d);
    }
    return out;
}

bool is_directory(const std::string &win) {
    std::string p = absolute(win);
    if (strcasecmp(p.c_str(), "C:") == 0) return true;
    std::string h = resolve(p, false);
    struct stat st;
    return !h.empty() && stat(h.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}
}  // namespace files
