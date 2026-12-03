#version 440
// Liquid Glass (iOS 26 look) for Glass.qml: a rounded slab of glass over the blurred backdrop.
// - The edge is a rounded bevel (signed distance field of the rounded rectangle): near the edge the glass bends the
//   light, so the backdrop is pulled in from further out (a lens), flat in the middle.
// - The bend splits the colours a little (dispersion: red bends less, blue more).
// - A thin rim catches the light from the top left (and weaker from the bottom right), like the edge of a lens.
// - The tint of the material lies over it; the corners are cut with anti-aliasing.
// `source` is the blurred backdrop with `pad` pixels more on every side, so the edge can read past the panel.
// Ideas from falsecloud/aura (MIT), OverShifted/LiquidGlass (MIT) and shayann07/liquidglass (Apache-2.0); own code.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;          // panel size in pixels
    float radius;       // corner radius
    float pad;          // extra backdrop around the panel inside `source`
    float bevel;        // width of the curved edge
    float strength;     // how far (pixels) the edge pulls the backdrop in
    float dispersion;   // 0..0.3: how much the colours split at the edge
    float rimLight;     // 0..1: brightness of the lit rim
    float saturation;   // 1 = as is, more = livelier colours under the glass
    float dark;         // 1 in the dark scheme
    vec4 tint;          // rgb + amount of the material's tint
    vec4 valid;         // the part of `source` that holds the backdrop (uv: x0, y0, x1, y1)
};
layout(binding = 1) uniform sampler2D source;

float sdRound(vec2 p, vec2 b, float r)
{
    vec2 q = abs(p) - b + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

vec3 sampleAt(vec2 px, vec2 full)
{
    vec2 uv = clamp(px / full, valid.xy, valid.zw);
    return texture(source, uv).rgb;
}

void main()
{
    vec2 hb = size * 0.5;
    vec2 p = qt_TexCoord0 * size - hb;
    float r = min(radius, min(hb.x, hb.y));
    float d = sdRound(p, hb, r);
    float cover = clamp(0.5 - d, 0.0, 1.0);
    if (cover <= 0.0) {
        fragColor = vec4(0.0);
        return;
    }

    // outward normal of the edge (gradient of the distance field)
    const float e = 0.75;
    vec2 g = vec2(sdRound(p + vec2(e, 0.0), hb, r) - sdRound(p - vec2(e, 0.0), hb, r),
                  sdRound(p + vec2(0.0, e), hb, r) - sdRound(p - vec2(0.0, e), hb, r));
    vec2 n = length(g) > 1e-4 ? normalize(g) : vec2(0.0, -1.0);

    // the bevel: a quarter circle, flat in the middle and steepest at the very edge
    float inside = -d;
    float w = max(bevel, 1.0);
    float t = clamp(inside / w, 0.0, 1.0);
    float u = 1.0 - t;
    float slope = 1.0 - sqrt(max(0.0, 1.0 - u * u));
    float bend = strength * slope;

    vec2 full = size + 2.0 * pad;
    vec2 at = p + hb + pad;
    vec2 off = -n * bend;
    vec3 col;
    col.r = sampleAt(at + off * (1.0 - dispersion), full).r;
    col.g = sampleAt(at + off, full).g;
    col.b = sampleAt(at + off * (1.0 + dispersion), full).b;

    // livelier colours, then the material's tint
    float l = dot(col, vec3(0.2126, 0.7152, 0.0722));
    col = mix(vec3(l), col, saturation);
    col = mix(col, tint.rgb, tint.a);

    // light: a soft glow along the curved edge, and a thin rim lit from the top left (weaker from the bottom right)
    vec2 L = normalize(vec2(-0.55, -0.85));
    float facing = dot(n, L);
    float glow = slope * (0.06 + 0.10 * max(facing, 0.0));
    float rim = 1.0 - smoothstep(0.0, 1.6, inside);
    float rimSoft = 1.0 - smoothstep(0.0, 4.0, inside);
    float lit = pow(max(facing, 0.0), 1.5) + 0.45 * pow(max(-facing, 0.0), 1.5);
    float shine = (rim * (0.35 + 0.65 * lit) + rimSoft * 0.25 * lit) * rimLight;
    float lift = mix(1.0, 0.55, dark);
    col += vec3(glow + shine) * lift;
    // a faint shade at the foot of the slab
    col *= 1.0 - 0.06 * smoothstep(0.2, 1.0, qt_TexCoord0.y) * (1.0 - dark * 0.5);

    fragColor = vec4(clamp(col, 0.0, 1.0), 1.0) * cover * qt_Opacity;
}
