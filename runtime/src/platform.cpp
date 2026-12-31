#include "platform.h"

#include <mach/mach_time.h>
#include <unistd.h>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <mutex>

#include "guest.h"
#include "movie.h"

extern "C" void *objc_autoreleasePoolPush(void);
extern "C" void objc_autoreleasePoolPop(void *);

namespace plat {
static std::mutex lock;
static std::deque<Message> queue;
static std::atomic<bool> keys[256], toggles[256];
static std::atomic<bool> is_active{true};
static std::atomic<int> polls{0};

void post(Message m) { std::lock_guard g(lock); queue.push_back(m); }
bool next(Message &m, bool remove) {
    std::lock_guard g(lock);
    if (queue.empty()) return false;
    m = queue.front();
    if (remove) queue.pop_front();
    return true;
}
void set_key(uint8_t vk, bool down) {
    if (keys[vk].exchange(down) == down) return;
    if (down) toggles[vk] = !toggles[vk];
    post({down ? 0x100u : 0x101u, vk, down ? 1u : 0xC0000001u});
}
bool key(uint8_t vk) { return keys[vk]; }
bool toggled(uint8_t vk) { return toggles[vk]; }
void request_quit() { post({0x10, 0, 0}); }
void set_active(bool a) {
    if (is_active.exchange(a) == a) return;
    if (!a) for (int i = 0; i < 256; i++) set_key((uint8_t)i, false);
    post({0x1C, a ? 1u : 0u, 0});
}
bool active() { return is_active; }

// The game clock normally follows real time; tests can speed it up or stop it.
static std::mutex clock_lock;
static std::condition_variable resumed;
static bool paused;
static double clock_speed = 1, clock_ms = 60000;
static double host_ms() {
    static mach_timebase_info_data_t tb = [] { mach_timebase_info_data_t t; mach_timebase_info(&t); return t; }();
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}
uint32_t milliseconds() {
    static double last = host_ms();
    std::lock_guard g(clock_lock);
    double now = host_ms();
    if (!paused) clock_ms += (now - last) * clock_speed;
    last = now;
    return (uint32_t)(uint64_t)clock_ms;
}
void set_speed(double factor) {
    milliseconds();
    std::lock_guard g(clock_lock);
    clock_speed = factor;
}

void set_paused(bool p) {
    milliseconds();
    { std::lock_guard g(clock_lock); paused = p; }
    if (!p) resumed.notify_all();
}

// The main loop spins on PeekMessage and timeGetTime until the next frame is
// due. Yield once it has clearly started waiting.
void idle() {
    if (std::unique_lock g(clock_lock); paused) {
        movie::set_paused(true);
        resumed.wait(g, [] { return !paused; });
        movie::set_paused(false);
    }
    if (++polls > 2) usleep(400);
}
void frame_presented() {
    polls = 0;
    // The game's thread has no run loop, so its temporary Objective-C objects would
    // pile up until the game ends. Between two pictures none of them is in use.
    static thread_local void *pool;
    if (pool) objc_autoreleasePoolPop(pool);
    pool = objc_autoreleasePoolPush();
}

static struct Reset { Reset() { rt::on_reset([] {
    std::lock_guard g(lock);
    queue.clear();
    for (auto &k : keys) k = false;
}); } } reset_;
}  // namespace plat
