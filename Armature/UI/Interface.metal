#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float hash(float2 v) { v = fract(v * float2(123.34, 456.21)); v += dot(v, v + 45.32); return fract(v.x * v.y); }
static float value(float2 v) {
    float2 i = floor(v), f = fract(v); f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1), f.x), f.y);
}
static float cloud(float2 v) { float s = 0, a = 0.5; for (int i = 0; i < 4; i++) { s += a * value(v); v = v * 2.1 + 13.1; a *= 0.5; } return s; }

/// The well: a dark centre that stays where it is, a tilted disc of dust around it, and starlight bent past its edge.
/// `lean` is where the pointer pulls the disc, -1...1 each way. `light` is 1 in light mode.
[[ stitchable ]] half4 gravityWell(float2 pos, half4 color, float2 size, float time, float2 lean, float light) {
    float unit = min(size.x, size.y);
    float2 p = (pos - size * float2(0.5, 0.42)) / unit;
    float r = length(p), hole = 0.105;

    // Light passing close to the centre is bent towards it, so the dust behind shows above and below.
    float bend = hole * hole / max(r * r, 0.0004);
    float2 q = p * (1 - bend * 0.55);

    float spin = lean.x * 0.55 + 0.28, c = cos(spin), s = sin(spin);
    float2 d = float2(c * q.x + s * q.y, -s * q.x + c * q.y);
    float tilt = clamp(0.3 + lean.y * 0.13, 0.14, 0.5);
    d.y /= tilt;
    float dr = length(d), a = atan2(d.y, d.x);

    // Inner dust runs faster than outer dust.
    float speed = time * 0.34 / pow(max(dr, 0.08), 1.5) * 0.1;
    float2 ring = float2(cos(a - speed * 2), sin(a - speed * 2)) * dr;
    float dust = cloud(ring * 7 + 4) * 0.65 + cloud(float2(dr * 34, a * 1.2 - speed * 2)) * 0.55;
    float body = smoothstep(hole * 1.25, hole * 2.1, dr) * exp(-dr * 3.1);
    float side = 1 + 0.65 * cos(a - 0.5);
    float disc = body * dust * dust * side * 2.6;

    // Separate grains, each on its own orbit.
    float grains = 0;
    for (int k = 0; k < 3; k++) {
        float lane = floor(dr * (26 + k * 13)), n = hash(float2(lane, k + 1));
        float turn = a / 6.2832 * (18 + k * 9) - time * (0.25 + n * 0.5) / max(0.2, dr * 3);
        float g = hash(float2(floor(turn), lane + k * 31));
        float2 f = float2(fract(turn) - 0.5, fract(dr * (26 + k * 13)) - 0.5);
        grains += step(0.93, g) * smoothstep(0.32, 0.0, length(f)) * body * 1.7;
    }
    float rim = smoothstep(0.012, 0.0, abs(r - hole * 1.04)) * 0.55 + smoothstep(0.05, 0.0, abs(r - hole * 1.1)) * 0.12;
    float2 sg = floor((q + lean * 0.02) * 150);
    float stars = step(0.9965, hash(sg)) * (0.35 + 0.65 * hash(sg + 3)) * (0.75 + 0.25 * sin(time * 1.3 + hash(sg) * 60)) * smoothstep(hole, hole * 2.2, r);

    float shade = smoothstep(hole * 0.96, hole * 1.03, r);
    float amount = (disc + grains) * mix(0.35, 1.0, shade) + rim;
    if (light > 0.5) {
        // On the light table the same thing is drawn in graphite.
        float3 paper = float3(0.79, 0.805, 0.812);
        float ink = clamp(amount * 0.42 + stars * 0.16 + (1 - shade) * 0.86, 0.0, 0.9);
        return half4(half3(mix(paper, float3(0.1, 0.105, 0.11), ink)), 1);
    }
    float3 warm = mix(float3(0.62, 0.65, 0.68), float3(1.0, 0.86, 0.5), clamp(disc * 0.9 + rim * 0.3, 0.0, 1.0));
    float3 ground = float3(0.052, 0.055, 0.058) * (0.8 + 0.4 * cloud(p * 2 + time * 0.01));
    float3 o = ground * shade + warm * amount * 0.62 + stars * 0.55;
    o += (hash(pos + fract(time)) - 0.5) * 0.012;
    return half4(half3(o), 1);
}

/// Light that follows the pointer. It only brightens what is already there, so text never loses contrast.
[[ stitchable ]] half4 lamp(float2 pos, half4 color, float2 at, float radius, float strength) {
    float k = exp(-pow(distance(pos, at) / max(radius, 1.0), 2.0) * 2.2) * strength;
    return half4(color.rgb + half3(k) * (color.a - color.rgb) * 0.16h + color.rgb * half(k * 0.22), color.a);
}

/// A band of light crossing letters. It bends with the letters' own edges, because it only shows where there is ink.
[[ stitchable ]] half4 glint(float2 pos, half4 color, float2 size, float phase, float strength) {
    float x = (pos.x + pos.y * 0.6 + sin(pos.y * 0.09 + phase * 5) * 5) / (size.x + size.y * 0.6);
    float b = exp(-pow((x - (phase * 1.7 - 0.35)) / 0.085, 2.0)), halo = exp(-pow((x - (phase * 1.7 - 0.35)) / 0.24, 2.0));
    half k = half((b * 0.95 + halo * 0.3) * strength);
    return half4(mix(color.rgb, half3(1.0h, 0.97h, 0.86h) * color.a, k), color.a);
}

/// Bends a panel like a sheet being pulled in from one side.
[[ stitchable ]] float2 sheet(float2 pos, float2 size, float amount) {
    float y = pos.y / max(size.y, 1.0);
    return float2(pos.x, pos.y + sin(pos.x / max(size.x, 1.0) * 3.14159) * amount * 34 * (1 - y));
}
