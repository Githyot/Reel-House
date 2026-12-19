#!/usr/bin/env python3
"""Draws the app icon of ReelHouse: Arara, the blue macaw mascot (tools/mascot.py), smiling and eating popcorn from a
striped cinema bucket, and writes every size and format the platforms want.

    python3 tools/app_icon.py              # SVG sources + every PNG/ICO (needs rsvg-convert and ImageMagick)
    python3 tools/app_icon.py --svg-only   # only the SVG sources in qt/icon/

Outputs
  qt/icon/reelhouse-app.svg            the icon on its rounded square (Windows, Linux, the window icon)
  qt/icon/reelhouse-app-macos.svg      the same inside Apple's grid (a squircle with a margin and a soft shadow)
  qt/icon/reelhouse-foreground.svg     the macaw alone on a 108 dp canvas (Android adaptive foreground)
  qt/icon/reelhouse-background.svg     the background alone (Android adaptive background)
  qt/icon/reelhouse-round.svg          the icon on a disc (Android round icon, the loading screens)
  qt/icon/reelhouse-icon.png, reelhouse.ico, themes/reelhouse-<theme>-<256|512>.png and .svg
  qt/android/res/mipmap-*/ic_launcher*.png, drawable-*/splash_logo.png,
  drawable-xhdpi/banner.png (Android TV), drawable/icon.png (legacy)
  packaging/macos/reelhouse.iconset/*.png (16 to 1024 px, for iconutil)
  qt/ios/ and apple/Assets.xcassets/AppIcon.appiconset/reelhouse-ios-1024{,-dark,-tinted}.png (no alpha)
  apple/Assets.xcassets/AppLogo.imageset (the disc, light + dark) and LaunchBackground.colorset
  *-dark.svg / *-dark-*.png and Android mipmap-night-*, drawable-night-*: the night versions for dark mode

Plain SVG only (paths, circles, gradients, no filters, masks or clip paths), like the mascot, so QtSvg draws it too.
"""
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mascot as m  # noqa: E402

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
ICON = os.path.join(ROOT, "qt", "icon")
ANDROID_RES = os.path.join(ROOT, "qt", "android", "res")

f = m.f
INK = m.INK
RED = "#ef3b4a"
RED_DARK = "#c42536"
CREAM = "#fff7e0"
CREAM_SHADE = "#f6dfa6"
BUTTER = "#ffc93c"
BG_TOP = "#ffd84d"       # a sunny yellow, the colour that makes the blue macaw and the red bucket pop
BG_BOTTOM = "#ff9d2e"
BG_DARK = "#1b1530"      # the app's own window colour (splash background)
# the night version (dark mode, HP 2026-12-19): a cinema at night, a deep indigo sky, a golden spotlight behind the
# macaw and a few stars; the macaw and the bucket stay the same, so the two read as one logo
NIGHT_TOP = "#33246a"
NIGHT_BOTTOM = "#120b26"
SPOT = "#ffcf5a"
STAR = "#fff3c4"


def icon_defs():
    return f"""<defs>
  <linearGradient id="gIconBg" x1="0" y1="0" x2="0.35" y2="1">
    <stop offset="0" stop-color="{BG_TOP}"/><stop offset="1" stop-color="{BG_BOTTOM}"/>
  </linearGradient>
  <radialGradient id="gIconGlow" cx="0.5" cy="0.42" r="0.55">
    <stop offset="0" stop-color="#fff6c8" stop-opacity="0.95"/><stop offset="1" stop-color="#fff6c8" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="gIconBgDark" x1="0" y1="0" x2="0.35" y2="1">
    <stop offset="0" stop-color="{NIGHT_TOP}"/><stop offset="1" stop-color="{NIGHT_BOTTOM}"/>
  </linearGradient>
  <radialGradient id="gIconGlowDark" cx="0.5" cy="0.46" r="0.5">
    <stop offset="0" stop-color="{SPOT}" stop-opacity="0.62"/><stop offset="0.55" stop-color="{SPOT}" stop-opacity="0.18"/>
    <stop offset="1" stop-color="{SPOT}" stop-opacity="0"/>
  </radialGradient>
  <radialGradient id="gRays" gradientUnits="userSpaceOnUse" cx="128" cy="130" r="118">
    <stop offset="0" stop-color="#ffffff" stop-opacity="0.55"/><stop offset="1" stop-color="#ffffff" stop-opacity="0"/>
  </radialGradient>
  <radialGradient id="gRaysDark" gradientUnits="userSpaceOnUse" cx="128" cy="130" r="118">
    <stop offset="0" stop-color="{SPOT}" stop-opacity="0.38"/><stop offset="1" stop-color="{SPOT}" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="gBucketRed" x1="0" y1="0" x2="1" y2="0">
    <stop offset="0" stop-color="{RED_DARK}"/><stop offset="0.35" stop-color="{RED}"/><stop offset="1" stop-color="{RED_DARK}"/>
  </linearGradient>
  <linearGradient id="gBucketWhite" x1="0" y1="0" x2="1" y2="0">
    <stop offset="0" stop-color="#e9e3f0"/><stop offset="0.35" stop-color="#ffffff"/><stop offset="1" stop-color="#ddd6e6"/>
  </linearGradient>
</defs>"""


# ---------------------------------------------------------------- popcorn

def puff(x, y, s=1.0, rot=0):
    """One popped kernel: four bumps merged into one cloud (the outline is drawn under the fill, so the bumps join),
    a shade at the bottom and a dab of butter."""
    bumps = [(-6, 1, 7.5), (5, -3, 8), (1, -10, 6.5), (7, 6, 6), (-3, 8, 6)]
    outline = "".join(f'<circle cx="{f(bx)}" cy="{f(by)}" r="{f(r + 1.9)}" fill="{INK}"/>' for bx, by, r in bumps)
    fill = "".join(f'<circle cx="{f(bx)}" cy="{f(by)}" r="{f(r)}" fill="{CREAM}"/>' for bx, by, r in bumps)
    shade = (f'<path d="M-9 6 Q-2 13 9 9" fill="none" stroke="{CREAM_SHADE}" stroke-width="4" stroke-linecap="round"/>'
             f'<ellipse cx="2" cy="-4" rx="3.2" ry="2.4" fill="{BUTTER}" opacity="0.9"/>')
    return f'<g transform="translate({f(x)} {f(y)}) rotate({f(rot)}) scale({f(s)})">{outline}{fill}{shade}</g>'


def bucket(cx=128, top=196, bottom=262, wt=118, wb=88, stripes=5):
    """The striped cinema bucket (red and white), its rim and the heap of popcorn spilling over the top."""
    out = []
    heap = [(-44, 0, 1.0, -20), (-26, -10, 1.1, 10), (-6, -16, 1.15, -5), (16, -12, 1.1, 25), (36, -4, 1.05, -10),
            (48, 6, 0.95, 15), (-50, 10, 0.9, 30), (-16, -2, 1.1, 40), (6, -2, 1.1, -30), (28, 2, 1.05, 5)]
    out += [puff(cx + dx, top + dy, s, r) for dx, dy, s, r in heap]
    # the body of the bucket, cut into vertical stripes that follow the taper
    def at(t, y):
        w = wt + (wb - wt) * (y - top) / (bottom - top)
        return cx - w / 2 + t * w
    out.append(f'<path d="M{f(at(0, top))} {top} L{f(at(1, top))} {top} L{f(at(1, bottom))} {f(bottom - 6)} '
               f'Q{f(at(1, bottom))} {bottom} {f(at(1, bottom) - 6)} {bottom} L{f(at(0, bottom) + 6)} {bottom} '
               f'Q{f(at(0, bottom))} {bottom} {f(at(0, bottom))} {f(bottom - 6)} Z" fill="url(#gBucketWhite)"/>')
    n = stripes * 2 - 1
    for i in range(0, n, 2):
        t0, t1 = i / n, (i + 1) / n
        out.append(f'<path d="M{f(at(t0, top))} {top} L{f(at(t1, top))} {top} L{f(at(t1, bottom))} {bottom} '
                   f'L{f(at(t0, bottom))} {bottom} Z" fill="url(#gBucketRed)"/>')
    out.append(f'<path d="M{f(at(0, top))} {top} L{f(at(1, top))} {top} L{f(at(1, bottom))} {f(bottom - 6)} '
               f'Q{f(at(1, bottom))} {bottom} {f(at(1, bottom) - 6)} {bottom} L{f(at(0, bottom) + 6)} {bottom} '
               f'Q{f(at(0, bottom))} {bottom} {f(at(0, bottom))} {f(bottom - 6)} Z" fill="none" stroke="{INK}" '
               f'stroke-width="{m.W}" stroke-linejoin="round"/>')
    # the rim
    rx = wt / 2 + 5
    out.append(f'<rect x="{f(cx - rx)}" y="{top - 5}" width="{f(rx * 2)}" height="12" rx="6" fill="{RED}" '
               f'stroke="{INK}" stroke-width="{m.W - 0.5}"/>')
    out.append(f'<path d="M{f(cx - rx + 8)} {top - 1} L{f(cx + rx - 30)} {top - 1}" stroke="#ff8a95" stroke-width="3" '
               f'stroke-linecap="round"/>')
    # a little star on the front, a hint of the medal
    out.append(m.sparkle(cx, top + 34, 11, m.YELLOW))
    return "".join(out)


def macaw():
    """The macaw from the chest up, wings round the bucket, beaming, a kernel in the beak, kernels flying about.
    In the mascot's own 256 x 256 space."""
    eyes = (m.eye(*m.EYE_L, "happy", side=-1), m.eye(*m.EYE_R, "happy", side=1))
    head = m.head(eyes, brow="up", mouth="open", tilt=-5, hat_tilt=16, blush=True)
    # the kernel the bird is munching, at the tip of the open beak
    munch = puff(152, 156, 0.72, 18)
    flying = puff(48, 70, 0.75, -25) + puff(214, 96, 0.68, 30) + puff(30, 128, 0.55, 10)
    sparkles = m.sparkle(206, 40, 9) + m.sparkle(56, 30, 7) + m.sparkle(226, 150, 6)
    parts = [
        m.wing(-1, -22, pivot=(84, 168)),
        m.wing(1, -22, pivot=(172, 168)),
        m.body(),
        m.ribbon(),
        head,
        bucket(),
        m.wing_hand(76, 208, angle=-70),
        f'<g transform="translate(180 208) scale(-1 1)">{m.wing_hand(0, 0, angle=-70)}</g>',
        munch,
        flying,
        sparkles,
    ]
    return "".join(parts)


def svg(content, size=256, title="ReelHouse"):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {size} {size}" width="{size}" height="{size}">\n'
            f'<title>{title}</title>\n{m.defs()}\n{icon_defs()}\n{content}\n</svg>\n')


def rays(dark=False, n=14, cx=128, cy=130, length=118):
    """Cinema light rays from behind the macaw: thin wedges that fade out before the edge (a radial gradient in the
    canvas' own units), so they stay inside the rounded square and the disc without a clip path."""
    import math
    out = []
    for i in range(n):
        a0 = (i / n) * 2 * math.pi + 0.08
        a1 = a0 + math.pi / n * 0.9
        x0, y0 = cx + length * math.cos(a0), cy + length * math.sin(a0)
        x1, y1 = cx + length * math.cos(a1), cy + length * math.sin(a1)
        out.append(f'M{f(cx)} {f(cy)} L{f(x0)} {f(y0)} L{f(x1)} {f(y1)} Z')
    return f'<path d="{" ".join(out)}" fill="url(#{"gRaysDark" if dark else "gRays"})"/>'


def stars():
    """A few stars in the night sky, kept in the corners (away from the macaw); small ones are plain dots."""
    big = [(46, 40, 7), (214, 54, 6), (36, 198, 5), (222, 206, 5.5)]
    dots = [(76, 24, 1.8), (182, 28, 1.6), (236, 120, 1.7), (20, 120, 1.5), (60, 230, 1.6), (196, 236, 1.5),
            (150, 18, 1.3), (24, 76, 1.4)]
    out = "".join(f'<path d="M{x} {y-s} Q{f(x+s*0.2)} {f(y-s*0.2)} {x+s} {y} Q{f(x+s*0.2)} {f(y+s*0.2)} {x} {y+s} '
                  f'Q{f(x-s*0.2)} {f(y+s*0.2)} {x-s} {y} Q{f(x-s*0.2)} {f(y-s*0.2)} {x} {y-s} Z" fill="{STAR}"/>'
                  for x, y, s in big)
    out += "".join(f'<circle cx="{x}" cy="{y}" r="{r}" fill="{STAR}" opacity="0.8"/>' for x, y, r in dots)
    return out


def background(x, y, w, h, r, dark=False):
    """The sunny yellow (light) or the night sky (dark), the glow behind the macaw and the rays (and, at night, stars)."""
    bg, glow = ("gIconBgDark", "gIconGlowDark") if dark else ("gIconBg", "gIconGlow")
    return (f'<rect x="{f(x)}" y="{f(y)}" width="{f(w)}" height="{f(h)}" rx="{f(r)}" fill="url(#{bg})"/>'
            f'<rect x="{f(x)}" y="{f(y)}" width="{f(w)}" height="{f(h)}" rx="{f(r)}" fill="url(#{glow})"/>'
            + rays(dark) + (stars() if dark else ""))


def placed(scale, cx=128, cy=134):
    # the drawing spans y 8 (hat) .. 262 (bucket); 135 is its middle
    """The macaw scaled round its middle and centred on (cx, cy)."""
    return f'<g transform="translate({f(cx)} {f(cy)}) scale({f(scale)}) translate(-128 -135)">{macaw()}</g>'


def app_icon(dark=False):
    """Full-bleed rounded square (Windows, Linux, the window icon)."""
    return svg(background(4, 4, 248, 248, 56, dark) + placed(0.9, 128, 130), title="ReelHouse")


def macos_icon(dark=False):
    """Apple's grid: the shape is 824/1024 of the canvas, centred, with a soft drop shadow under it."""
    s = 256 * 824 / 1024
    o = (256 - s) / 2
    shadow = "".join(f'<rect x="{f(o - k)}" y="{f(o + 3 + k * 0.6)}" width="{f(s + 2 * k)}" height="{f(s + 2 * k)}" '
                     f'rx="{f(s * 0.225 + k)}" fill="#000" opacity="0.05"/>' for k in (0, 1.5, 3))
    return svg(shadow + background(o, o, s, s, s * 0.225, dark) + placed(0.76, 128, 130), title="ReelHouse")


def foreground():
    """Android adaptive foreground: 108 dp canvas; what matters must sit inside the 66 dp circle in the middle."""
    return svg(placed(0.64, 128, 128), title="ReelHouse foreground")


def background_only(dark=False):
    return svg(background(0, 0, 256, 256, 0, dark), title="ReelHouse background")


def round_icon(dark=False):
    """The icon on a disc: Android's legacy round icon and the loading screens (Android 12+ shows the launcher icon in
    a circle while the app starts, so the app's own splash and loading screen use the same disc and the switch from
    one to the next does not show)."""
    bg, glow = ("gIconBgDark", "gIconGlowDark") if dark else ("gIconBg", "gIconGlow")
    disc = (f'<circle cx="128" cy="128" r="122" fill="url(#{bg})"/>'
            f'<circle cx="128" cy="128" r="122" fill="url(#{glow})"/>' + rays(dark, length=112))
    if dark:
        # a golden ring, so the night disc stands out on the dark loading screen too
        disc += f'<circle cx="128" cy="128" r="119" fill="none" stroke="{SPOT}" stroke-width="4" opacity="0.9"/>'
    return svg(disc + placed(0.86, 128, 130), title="ReelHouse")


def ios_icon(dark=False):
    """iOS: full bleed, no transparency; iOS draws its own rounded mask."""
    return svg(background(0, 0, 256, 256, 0, dark) + placed(0.94, 128, 132))


def ios_tinted():
    """iOS 18 tinted icon: the macaw alone on black; iOS turns the grey levels into the tint the user picked."""
    return svg('<rect x="0" y="0" width="256" height="256" fill="#000"/>' + placed(0.94, 128, 132))


def tv_banner():
    """Android TV home-screen banner (320 x 180 dp at xhdpi): the macaw on the left, the name on the right."""
    content = (background(0, 0, 640, 360, 0) +
               f'<g transform="translate(146 184) scale(1.12) translate(-128 -135)">{macaw()}</g>'
               f'<text x="282" y="204" font-family="Inter Display, Inter, DejaVu Sans, sans-serif" font-weight="800" '
               f'font-size="62" fill="{INK}" letter-spacing="-1">ReelHouse</text>')
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 360" width="640" height="360">\n'
            f'<title>ReelHouse</title>\n{m.defs()}\n{icon_defs()}\n{content}\n</svg>\n')


# ---------------------------------------------------------------- rasterising

def monochrome(src_png, dst_png):
    """Android 13 themed icon: the system paints one colour through the alpha, so the dark outlines become see-through
    lines inside a solid silhouette (that keeps the eyes, the beak and the bucket readable)."""
    subprocess.run(["convert", src_png, "(", "+clone", "-colorspace", "gray", "-level", "8%,45%", ")",
                    "(", "-clone", "0", "-alpha", "extract", ")", "-delete", "0", "-compose", "multiply", "-composite",
                    "-background", "black", "-alpha", "shape", dst_png], check=True)


def png(src, dst, size, bg=None):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    cmd = ["rsvg-convert", "-w", str(size), "-h", str(size)]
    if bg:
        cmd += ["-b", bg]
    subprocess.run(cmd + [src, "-o", dst], check=True)


IOS_CONTENTS = """{
  "_comment" : "The app icon: the macaw with popcorn, 1024x1024 without transparency (iOS rounds the corners itself), in the light, dark and tinted looks of iOS 18 (the Home Screen picks one with the system's appearance). Made by tools/app_icon.py.",
  "images" : [
    { "filename" : "reelhouse-ios-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
      "filename" : "reelhouse-ios-1024-dark.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ],
      "filename" : "reelhouse-ios-1024-tinted.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""

LOGO_CONTENTS = """{
  "_comment" : "The app's logo inside the app (launch screen, About): the macaw on its disc, sunny by day and a night sky with a golden ring in dark mode. Made by tools/app_icon.py.",
  "images" : [
    { "filename" : "logo@1x.png", "idiom" : "universal", "scale" : "1x" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ], "filename" : "logo-dark@1x.png", "idiom" : "universal", "scale" : "1x" },
    { "filename" : "logo@2x.png", "idiom" : "universal", "scale" : "2x" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ], "filename" : "logo-dark@2x.png", "idiom" : "universal", "scale" : "2x" },
    { "filename" : "logo@3x.png", "idiom" : "universal", "scale" : "3x" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ], "filename" : "logo-dark@3x.png", "idiom" : "universal", "scale" : "3x" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""

LAUNCH_BG_CONTENTS = """{
  "_comment" : "The launch screen colour behind AppLogo: cream by day, the app's night colour in dark mode. Made by tools/app_icon.py.",
  "colors" : [
    { "color" : { "color-space" : "srgb", "components" : { "red" : "0xFF", "green" : "0xF4", "blue" : "0xD9", "alpha" : "1.000" } }, "idiom" : "universal" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
      "color" : { "color-space" : "srgb", "components" : { "red" : "0x1B", "green" : "0x15", "blue" : "0x30", "alpha" : "1.000" } }, "idiom" : "universal" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"""


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)


def ios_set(appiconset):
    """The three iOS icons (light, dark, tinted) and their Contents.json into one .appiconset."""
    with tempfile.TemporaryDirectory() as tmp:
        for name, text, bg in (("", ios_icon(), BG_TOP), ("-dark", ios_icon(True), NIGHT_BOTTOM),
                               ("-tinted", ios_tinted(), "#000000")):
            src = os.path.join(tmp, f"ios{name}.svg")
            write(src, text)
            out = os.path.join(appiconset, f"reelhouse-ios-1024{name}.png")
            png(src, out, 1024, bg=bg)
            cmd = ["convert", out, "-alpha", "off"] + (["-colorspace", "gray"] if name == "-tinted" else []) + [out]
            subprocess.run(cmd, check=True)
    write(os.path.join(appiconset, "Contents.json"), IOS_CONTENTS)


def main():
    files = {
        "reelhouse-app.svg": app_icon(),
        "reelhouse-app-dark.svg": app_icon(True),
        "reelhouse-app-macos.svg": macos_icon(),
        "reelhouse-foreground.svg": foreground(),
        "reelhouse-background.svg": background_only(),
        "reelhouse-background-dark.svg": background_only(True),
        "reelhouse-round.svg": round_icon(),
        "reelhouse-round-dark.svg": round_icon(True),
    }
    for name, text in files.items():
        write(os.path.join(ICON, name), text)
    print("wrote", len(files), "SVG files to", ICON)
    if "--svg-only" in sys.argv:
        return

    app = os.path.join(ICON, "reelhouse-app.svg")
    app_dark = os.path.join(ICON, "reelhouse-app-dark.svg")
    mac = os.path.join(ICON, "reelhouse-app-macos.svg")
    fg = os.path.join(ICON, "reelhouse-foreground.svg")
    bgs = os.path.join(ICON, "reelhouse-background.svg")
    bgs_dark = os.path.join(ICON, "reelhouse-background-dark.svg")
    rnd = os.path.join(ICON, "reelhouse-round.svg")
    rnd_dark = os.path.join(ICON, "reelhouse-round-dark.svg")

    # the window icon and the per-theme copies; ThemeManager::applyAppIcon takes the -dark ones in dark mode
    png(app, os.path.join(ICON, "reelhouse-icon.png"), 256)
    png(app_dark, os.path.join(ICON, "reelhouse-icon-dark.png"), 256)
    # the disc of the loading screen inside the app (LoadingScreen.qml), by day and at night
    png(rnd, os.path.join(ICON, "reelhouse-round-512.png"), 512)
    png(rnd_dark, os.path.join(ICON, "reelhouse-round-dark-512.png"), 512)
    with tempfile.TemporaryDirectory() as tmp:
        mac_dark = os.path.join(tmp, "mac-dark.svg")
        write(mac_dark, macos_icon(True))
        for theme in ("windows", "gnome", "android", "apple"):
            for suffix, src in (("", mac if theme == "apple" else app), ("-dark", mac_dark if theme == "apple" else app_dark)):
                shutil.copyfile(src, os.path.join(ICON, "themes", f"reelhouse-{theme}{suffix}.svg"))
                for size in (256, 512):
                    png(src, os.path.join(ICON, "themes", f"reelhouse-{theme}{suffix}-{size}.png"), size)

    # macOS: the iconset iconutil turns into reelhouse.icns (.github/workflows/macos.yml), every size drawn from the SVG
    iconset = os.path.join(ROOT, "packaging", "macos", "reelhouse.iconset")
    for size in (16, 32, 128, 256, 512):
        png(mac, os.path.join(iconset, f"icon_{size}x{size}.png"), size)
        png(mac, os.path.join(iconset, f"icon_{size}x{size}@2x.png"), size * 2)

    # Windows .ico: every size Explorer and the taskbar ask for (one file, Windows does not switch it with the theme)
    with tempfile.TemporaryDirectory() as tmp:
        sizes = (16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
        pngs = []
        for s in sizes:
            p = os.path.join(tmp, f"{s}.png")
            png(app, p, s)
            pngs.append(p)
        subprocess.run(["convert", *pngs, os.path.join(ICON, "reelhouse.ico")], check=True)

    # iOS: light, dark and tinted, for the Qt iPhone build and the Swift app (apple/)
    ios_set(os.path.join(ROOT, "qt", "ios", "Assets.xcassets", "AppIcon.appiconset"))
    apple = os.path.join(ROOT, "apple", "Assets.xcassets")
    if os.path.isdir(apple):
        ios_set(os.path.join(apple, "AppIcon.appiconset"))
        logo = os.path.join(apple, "AppLogo.imageset")
        for k in (1, 2, 3):   # 160 pt, the size of the Android splash disc
            png(rnd, os.path.join(logo, f"logo@{k}x.png"), 160 * k)
            png(rnd_dark, os.path.join(logo, f"logo-dark@{k}x.png"), 160 * k)
        write(os.path.join(logo, "Contents.json"), LOGO_CONTENTS)
        write(os.path.join(apple, "LaunchBackground.colorset", "Contents.json"), LAUNCH_BG_CONTENTS)

    # Android: adaptive layers (108 dp) + legacy square and round icons (48 dp) per density; the -night folders hold
    # the night versions (the system takes them in dark mode; the foreground and the themed monochrome are shared)
    dens = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}
    with tempfile.TemporaryDirectory() as tmp:
        ban = os.path.join(tmp, "banner.svg")
        write(ban, tv_banner())
        os.makedirs(os.path.join(ANDROID_RES, "drawable-xhdpi"), exist_ok=True)
        subprocess.run(["rsvg-convert", "-w", "320", "-h", "180", ban, "-o",
                        os.path.join(ANDROID_RES, "drawable-xhdpi", "banner.png")], check=True)
        for d, k in dens.items():
            mip = os.path.join(ANDROID_RES, f"mipmap-{d}")
            night = os.path.join(ANDROID_RES, f"mipmap-night-{d}")
            png(fg, os.path.join(mip, "ic_launcher_foreground.png"), round(108 * k))
            png(bgs, os.path.join(mip, "ic_launcher_background.png"), round(108 * k))
            png(bgs_dark, os.path.join(night, "ic_launcher_background.png"), round(108 * k))
            monochrome(os.path.join(mip, "ic_launcher_foreground.png"), os.path.join(mip, "ic_launcher_monochrome.png"))
            png(app, os.path.join(mip, "ic_launcher.png"), round(48 * k))
            png(app_dark, os.path.join(night, "ic_launcher.png"), round(48 * k))
            png(rnd, os.path.join(mip, "ic_launcher_round.png"), round(48 * k))
            png(rnd_dark, os.path.join(night, "ic_launcher_round.png"), round(48 * k))
            # the splash logo: 160 dp, drawn at its own size in the middle of the screen (never stretched)
            png(rnd, os.path.join(ANDROID_RES, f"drawable-{d}", "splash_logo.png"), round(160 * k))
            png(rnd_dark, os.path.join(ANDROID_RES, f"drawable-night-{d}", "splash_logo.png"), round(160 * k))
    # the old drawable stays for the TV banner and anything that still names @drawable/icon
    png(app, os.path.join(ANDROID_RES, "drawable", "icon.png"), 512)
    print("wrote the PNG, ICO, iOS and Android files")


if __name__ == "__main__":
    main()
