#pragma once
namespace audio {
void set_volume(float v);
float volume();  // 0 while output is silent
void set_paused(bool p);
// For tests: mixes at the pace of the game clock without touching the audio
// hardware. `record` may name a file for the raw stereo float samples.
void use_silent_output(const char *record);
}
