// The iOS Simulator has no Metal 4. There the game runs without a picture, which
// still exercises its logic, files, sound and controls. Use a device, or the
// iPhone app running on a Mac, to see it.
#include <TargetConditionals.h>
#if TARGET_OS_SIMULATOR
#include "gfx.h"
#include "movie.h"
#import "renderer.h"

namespace gfx {
void draw(Surface *, Prim, const Vertex *, u32, const State &) {}
void clear(Surface *, const PxRect *, u32, bool, u32, bool, float) {}
void blit(Surface *, PxRect, Surface *, PxRect, bool) {}
void read_back(Surface *) {}
void present(Surface *) {}
void copy_target(Surface *, Surface *) {}
void forget(Surface *) {}
void end_scene() {}
}  // namespace gfx

namespace movie {
void show(CVPixelBufferRef) {}
void finished() {}
}  // namespace movie

namespace renderer {
bool init(CAMetalLayer *, id<MTLLibrary>, CGSize) { return true; }
id<MTLDevice> device() { return nil; }
void set_options(const Options &) {}
void resize(double, double) {}
void screenshot(const std::string &) {}
void set_suspended(bool) {}
double frame_rate() { return 0; }
}  // namespace renderer
#endif
