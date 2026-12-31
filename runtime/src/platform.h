// What the runtime needs from the application around it.
#pragma once
#include <stdint.h>

#include <vector>

namespace plat {
struct Message { uint32_t msg, wparam, lparam; };

// Thread-safe; written by the UI thread, read by the game thread.
void post(Message m);
bool next(Message &m, bool remove);
void set_key(uint8_t vk, bool down);
bool key(uint8_t vk);
bool toggled(uint8_t vk);  // changes with every press, as Caps Lock does
void request_quit();
void set_active(bool active);  // app switched away: the game pauses itself
bool active();

uint32_t milliseconds();
void set_speed(double factor);  // for tests: 1 is real time, 0 stops the clock
// Stops the game where it is: its clock, its thread and any movie. Unlike
// set_active the game itself notices nothing.
void set_paused(bool paused);
void idle();            // called when the game polls with nothing to do
void frame_presented();  // resets idle detection
}  // namespace plat
