// Maps the game's Windows paths onto the read-only game data and the writable save folder.
#pragma once
#include <string>
#include <vector>

namespace files {
extern std::string cwd;  // Windows style, no trailing backslash
std::string absolute(const std::string &win);          // "C:\RE2\..." normalised
std::string resolve(const std::string &win, bool write);  // host path, or "" when it does not exist
struct Entry { std::string name; bool dir; uint32_t size; int64_t mtime; };
std::vector<Entry> list(const std::string &win_dir);
bool is_directory(const std::string &win);
}  // namespace files
