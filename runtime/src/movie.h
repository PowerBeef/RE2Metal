#pragma once
#include <CoreVideo/CoreVideo.h>
namespace movie {
bool playing();
void set_paused(bool paused);       // called by the game thread
void update();                     // called by the game thread: shows the frame that is due
void show(CVPixelBufferRef frame);  // implemented by the renderer
void finished();                   // implemented by the renderer
}  // namespace movie
