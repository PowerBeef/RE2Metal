#pragma once
#include "gfx.h"

u32 to_argb(const Surface *s, u32 px);
void from_argb_rows(Surface *s, const u32 *argb);  // whole surface
const Palette *palette_of(const Surface *s);
void put_format(u32 at, const PixelFormat &f, bool depth);
void touched(Surface *s);
const std::vector<Surface *> &render_targets();
u32 texture_interface(Surface *s);
u32 direct3d_interface();
// GDI text drawing on surfaces
u32 gdi_open(Surface *s);
bool gdi_close(u32 dc);  // true if anything was drawn
