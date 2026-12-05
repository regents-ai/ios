#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace regent {

constant float tau = 6.2831853;

// Ground at 0, then ramp stops 1 to 8 at 10, 24, 38, 48, 58, 72, 88 and 100%.
half3 rampColor(float value, half3 ground, device const half4 *ramp, int count) {
    const float stops[9] = {0.0, 0.10, 0.24, 0.38, 0.48, 0.58, 0.72, 0.88, 1.0};
    float v = saturate(value);
    half3 lower = ground;
    for (int i = 1; i < 9; ++i) {
        half3 upper = ramp[min(i - 1, count - 1)].rgb;
        if (v <= stops[i]) {
            float t = (v - stops[i - 1]) / (stops[i] - stops[i - 1]);
            return mix(lower, upper, half(t));
        }
        lower = upper;
    }
    return lower;
}

// Art lives in the top quarter and the bottom third; from 29% to 69% of the height the page is ground.
float edgeMask(float y, float height) {
    float top = 1.0 - smoothstep(0.18 * height, 0.29 * height, y);
    float bottom = smoothstep(0.69 * height, 0.80 * height, y);
    return max(top, bottom);
}

// A wide ridge crossing the top and a soft disc rising from the bottom-right corner; bands contract.
float ringsField(float2 p, float2 size, float time) {
    float w = size.x;
    float h = size.y;
    float phase = time / 5.4;

    float2 ringCentre = float2(0.62 * w, -1.6 * w);
    float ringRadius = 1.6 * w - 0.02 * h;
    float ridgeDistance = abs(length(p - ringCentre) - ringRadius);
    float ridge = exp(-(ridgeDistance * ridgeDistance) / (2.0 * 58.0 * 58.0));
    ridge *= 0.86 + 0.14 * cos(tau * (ridgeDistance / 72.0 + phase));

    float2 discCentre = float2(1.05 * w, h + 0.12 * w - 14.0 * sin(tau * phase));
    float discDistance = length(p - discCentre);
    float disc = 1.0 - smoothstep(0.0, 0.85 * w, discDistance);
    disc *= 0.86 + 0.14 * cos(tau * (discDistance / 72.0 + phase));

    float haze = 0.16 * (1.0 - smoothstep(0.0, 0.55 * w, length(p - float2(0.0, h))))
               + 0.12 * (1.0 - smoothstep(0.0, 0.5 * w, length(p)));
    return max(max(ridge, disc), haze);
}

// Concentric ripples born at the top and bottom edges, drifting toward the middle and fading.
float arcsField(float2 p, float2 size, float time) {
    float w = size.x;
    float h = size.y;
    float phase = time / 5.4;

    float topDistance = length(p - float2(0.5 * w, -0.6 * w)) - 0.6 * w;
    float bottomDistance = length(p - float2(0.5 * w, h + 0.6 * w)) - 0.6 * w;
    float topEnvelope = pow(1.0 - smoothstep(-40.0, 0.27 * h, topDistance), 1.2);
    float bottomEnvelope = pow(1.0 - smoothstep(-40.0, 0.33 * h, bottomDistance), 1.2);
    float topWave = 0.5 + 0.5 * cos(tau * (topDistance / 68.0 - phase));
    float bottomWave = 0.5 + 0.5 * cos(tau * (bottomDistance / 68.0 - phase));
    return max(topEnvelope * (0.4 + 0.6 * topWave), bottomEnvelope * (0.4 + 0.6 * bottomWave));
}

float hash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Luminance grain re-rolled 12 times a second: sd 1/255 on bare ground, 2.5/255 on dark art, up to 5.5/255 on colour.
float grain(float2 p, float time, float art) {
    float seed = fmod(floor(time * 12.0), 97.0);
    float noise = hash(floor(p / 0.7) + seed * float2(17.0, 59.0)) - 0.5;
    float deviation = mix(1.0, 2.5, smoothstep(0.0, 0.1, art)) + 3.0 * smoothstep(0.1, 1.0, art);
    return noise * (deviation / 255.0) / 0.2887;
}

} // namespace regent

// kind 0: corner glows breathing on a 3.8 s cycle. kind 1: rings field. kind 2: arcs field.
[[ stitchable ]] half4 regentBackdrop(float2 position, float2 size, float time, float kind, half4 ground,
                                      device const half4 *ramp, int rampCount, half4 glow, half4 glowRest) {
    half3 color;
    float art;
    if (kind < 0.5) {
        float breath = 0.5 - 0.5 * cos(regent::tau * time / 3.8);
        float topLeft = 1.0 - smoothstep(20.0, 170.0, length(position));
        float bottomRight = 1.0 - smoothstep(30.0, 190.0, length(position - size));
        half3 bright = mix(glowRest.rgb, glow.rgb, half(0.35 + 0.65 * breath));
        color = mix(ground.rgb, glowRest.rgb, half(topLeft * mix(0.75, 1.0, breath)));
        color = mix(color, bright, half(bottomRight));
        art = 0.1 * max(topLeft, bottomRight);
    } else {
        float field = kind < 1.5 ? regent::ringsField(position, size, time) : regent::arcsField(position, size, time);
        art = field * regent::edgeMask(position.y, size.y);
        color = regent::rampColor(art, ground.rgb, ramp, rampCount);
    }
    color += half(regent::grain(position, time, art));
    return half4(color, 1.0);
}

// An inner glow hugging a rounded screen edge: 16 pt deep at the top and sides, 35 pt at the bottom.
[[ stitchable ]] half4 regentEdgeGlow(float2 position, float2 size, half4 glow, float radius) {
    float2 halfSize = size * 0.5;
    float2 q = abs(position - halfSize) - (halfSize - radius);
    float outside = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float inset = max(-outside, 0.0);
    float falloff = mix(16.0, 35.0, smoothstep(size.y - 160.0, size.y - 40.0, position.y));
    float alpha = 1.0 - smoothstep(0.0, falloff, inset);
    return glow * half(alpha * alpha);
}
