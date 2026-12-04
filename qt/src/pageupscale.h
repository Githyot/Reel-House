#pragma once
// Upscaling of manga pages inside the app (ncnn + Real-ESRGAN), for Android and iOS. See pageupscale.cpp.
#include <functional>
#include <string>
#include <vector>

namespace pageupscale {
// Gives the .param (text) and .bin (weights) of `model` at `scale`; false when the app has no such model.
using ModelLoader = std::function<bool(const std::string &model, int scale, std::vector<unsigned char> &param, std::vector<unsigned char> &bin)>;
void setModelLoader(ModelLoader loader);
// rgb: w x h pixels, 3 bytes each, `stride` bytes per row. out: (w*scale) x (h*scale) RGB. `how` says where it ran.
bool upscaleRgb(const unsigned char *rgb, int w, int h, int stride, const std::string &model, int scale, int tile,
                std::vector<unsigned char> &out, int &outW, int &outH, std::string &err, std::string *how = nullptr);
} // namespace pageupscale

#ifndef PAGEUPSCALE_NO_QT
#include "bridge.h" // rh_set_page_upscaler
// Called by main.cpp in builds that carry ncnn (REELHOUSE_NCNN).
void registerPageUpscaler();
#endif
