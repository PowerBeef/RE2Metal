// Setup of the Metal renderer by the application that hosts it.
#pragma once
#include <string>

#ifdef __OBJC__
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

namespace renderer {
// `layer` may be nil: frames are then only drawn into an offscreen image of the
// given size. `library` is the compiled shaders/game.metal.
bool init(CAMetalLayer *layer, id<MTLLibrary> library, CGSize size);
id<MTLDevice> device();
}
#endif

namespace renderer {
// All of these may be called from any thread.
struct Options {
    int scale = 0;            // multiple of 320x240 to draw at; 0 = match the output
    bool smooth = true;       // filter textures
    bool stretch = false;     // fill the output instead of keeping 4:3
    float brightness = 1.0f;  // gamma; 1 = as the game intended
};
void set_options(const Options &o);
void resize(double width, double height);  // output size in pixels
void screenshot(const std::string &path);  // saves the next frame as PNG
// While suspended nothing is sent to the GPU, as iOS demands of background apps.
void set_suspended(bool on);
double frame_rate();
}  // namespace renderer
