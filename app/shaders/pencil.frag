#version 460 core

// Graphite grain for pencil entries: modulates the ink colour with two
// octaves of value noise so strokes look slightly uneven, like pencil on
// paper. Applied as the text foreground shader, so glyph coverage masks it.

#include <flutter/runtime_effect.glsl>

uniform vec4 uColor;   // straight (non-premultiplied) RGBA
uniform float uScale;  // grain size in logical pixels
uniform float uSeed;   // per-cell variation

out vec4 fragColor;

float hash(vec2 p) {
    p = fract(p * vec2(123.34, 456.21) + uSeed);
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
               mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

void main() {
    vec2 p = FlutterFragCoord().xy / max(uScale, 0.5);
    float grain = 0.6 * noise(p) + 0.4 * noise(p * 2.7 + 17.0);
    // Mostly solid with lighter speckles, plus faint diagonal paper tooth.
    float tooth = 0.08 * sin((p.x + p.y) * 2.1);
    float alpha = uColor.a * clamp(0.55 + 0.55 * grain + tooth, 0.35, 1.0);
    fragColor = vec4(uColor.rgb * alpha, alpha);
}
