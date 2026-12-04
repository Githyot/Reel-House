#!/usr/bin/env python3
"""Makes the Core ML model of the iPhone app's manga page upscaler (ios-swift/Models/RealESRGANAnime2x.mlpackage).

The network is Real-ESRGAN "anime video v3" (SRVGGNetCompact, BSD 3-Clause, Xintao Wang), the same one the desktop
and Android builds run through ncnn (qt/models/realesr-animevideov3-x2.*). It is a 4x network; like ncnn's x2
model, a bicubic half-size step closes it (written as a fixed 4x4 stride-2 filter, which Core ML runs anywhere) so a
page comes out at twice its size. The input is a fixed 256 x 256 tile (RGB,
0..1), which the Neural Engine runs best; the app cuts the page into tiles with 10 px of overlap
(ios-swift/Sources/Manga/PageUpscaler.swift).

    pip install torch coremltools numpy
    python3 ios-swift/tools/convert_upscaler.py realesr-animevideov3.pth ios-swift/Models/RealESRGANAnime2x.mlpackage

The weights: https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-animevideov3.pth
"""
import sys

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

TILE = 256


class SRVGGNetCompact(nn.Module):
    def __init__(self, num_feat=64, num_conv=16, upscale=4):
        super().__init__()
        self.upscale = upscale
        body = [nn.Conv2d(3, num_feat, 3, 1, 1), nn.PReLU(num_parameters=num_feat)]
        for _ in range(num_conv):
            body += [nn.Conv2d(num_feat, num_feat, 3, 1, 1), nn.PReLU(num_parameters=num_feat)]
        body += [nn.Conv2d(num_feat, 3 * upscale * upscale, 3, 1, 1)]
        self.body = nn.ModuleList(body)
        self.upsampler = nn.PixelShuffle(upscale)

    def forward(self, x):
        out = x
        for m in self.body:
            out = m(out)
        out = self.upsampler(out)
        return out + F.interpolate(x, scale_factor=self.upscale, mode="nearest")


class Half(nn.Module):
    """The 4x network brought back to 2x like ncnn's x2 model (bicubic, a = -0.75, half-pixel centres), 0..1."""

    def __init__(self, net):
        super().__init__()
        self.net = net
        t = torch.tensor([-0.09375, 0.59375, 0.59375, -0.09375])
        k = torch.outer(t, t)
        self.register_buffer("k", k.expand(3, 1, 4, 4).clone())

    def forward(self, x):
        y = F.pad(self.net(x), (1, 1, 1, 1), mode="replicate")
        return torch.clamp(F.conv2d(y, self.k, stride=2, groups=3), 0.0, 1.0)


def build(weights):
    net = SRVGGNetCompact()
    sd = torch.load(weights, map_location="cpu")
    sd = sd.get("params", sd.get("params_ema", sd))
    net.load_state_dict(sd, strict=True)
    return Half(net).eval()


def main():
    weights, out = sys.argv[1], sys.argv[2]
    import coremltools as ct

    model = build(weights)
    example = torch.rand(1, 3, TILE, TILE)
    traced = torch.jit.trace(model, example)
    ml = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input", shape=(1, 3, TILE, TILE), dtype=np.float32)],
        outputs=[ct.TensorType(name="output", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS16,
    )
    ml.author = "Real-ESRGAN (Xintao Wang), BSD 3-Clause"
    ml.short_description = "Real-ESRGAN anime video v3, 2x, 256 px tiles (ReelHouse manga page upscaler)"
    ml.save(out)
    print("saved", out)


if __name__ == "__main__":
    main()
