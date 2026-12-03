#version 440
// A cover cut to a rounded rectangle in one pass (RoundedPicture.qml on the iPhone): the picture is read straight from
// the Image's own texture and the corners are cut with a signed distance field, so no offscreen layer and no mask
// texture are made for every poster (two per cover before, created again for each row that scrolled in).
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;      // frame size in pixels
    float radius;   // corner radius in pixels
    vec2 crop;      // the part of the texture shown (PreserveAspectCrop, then the zoom)
    float fade;     // the picture's own fade-in
};
layout(binding = 1) uniform sampler2D source;

void main() {
    vec2 uv = vec2(0.5) + (qt_TexCoord0 - vec2(0.5)) * crop;
    vec4 c = texture(source, uv);
    vec2 p = (qt_TexCoord0 - vec2(0.5)) * size;
    vec2 q = abs(p) - (size * 0.5 - vec2(radius));
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float a = clamp(0.5 - d, 0.0, 1.0);
    fragColor = c * (a * fade * qt_Opacity);
}
