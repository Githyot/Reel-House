# Upscaling model of the phone builds

`realesr-animevideov3-x2.param` / `.bin`: the Real-ESRGAN "anime video v3" network (x2), in ncnn format, as shipped
in the realesrgan-ncnn-vulkan release v0.2.5.0 (https://github.com/xinntao/Real-ESRGAN). Real-ESRGAN is under the
BSD 3-Clause license, Copyright (c) 2021, Xintao Wang.

Android and iOS builds pack these files as Qt resources (`:/upscale/...`) and run them with ncnn
(https://github.com/Tencent/ncnn, BSD 3-Clause) in `qt/src/pageupscale.cpp`. Desktop builds keep using the
realesrgan-ncnn-vulkan program, which the app downloads.
