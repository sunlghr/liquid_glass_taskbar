#version 460 core
precision highp float;

#include <flutter/runtime_effect.glsl>

// Logical-coordinate silhouette mask for the taskbar bottom morph zone, used
// with ShaderMask(blendMode: BlendMode.dstIn).
//
// Inside the ShaderMask SaveLayer, LiquidBackdropLayer paints unclipped live
// desktop pixels across the full morph zone so AdaptiveLiquidGlassLayer's
// refraction and frost blur never pull transparent black halos at the glass
// borders. This mask then zeroes alpha strictly outside the morphing glass
// silhouette so DWM composites the real desktop and window animations cleanly
// with zero opaque backdrop ghost strips.
//
// Uniforms (all in ShaderMask-local logical pixels):
//   uBarRect: (centerX, centerY, halfWidth, halfHeight)
//   uRadii:   (topRadius, bottomRadius, dpr, edgePadLogical)
uniform vec4 uBarRect;
uniform vec4 uRadii;

layout(location = 0) out vec4 fragColor;

float fastPow(float x, float n) {
  return exp2(n * log2(max(x, 1e-4)));
}

float sdfRect(vec2 p, vec2 b) {
  vec2 d = abs(p) - b;
  return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float sdfSquircle(vec2 p, vec2 b, float r) {
  if (r <= 0.05) {
    return sdfRect(p, b);
  }
  float boxShort = min(b.x, b.y);
  r = min(r, boxShort);
  float zone = min(r * 1.528, boxShort);
  float base = 1.0 - 0.29289322 * (r / max(zone, 1e-4));
  float n = -1.0 / log2(clamp(base, 0.5, 0.9999));

  vec2 q = abs(p) - b + vec2(zone);
  vec2 m = max(q, 0.0);
  float M = max(m.x, m.y);
  float corner = 0.0;
  if (M > 1e-4) {
    vec2 mNorm = m / M;
    corner = M * fastPow(fastPow(mNorm.x, n) + fastPow(mNorm.y, n), 1.0 / n);
  }
  return min(max(q.x, q.y), 0.0) + corner - zone;
}

float sdfSquircleAsym(vec2 p, vec2 b, float rTop, float rBottom) {
  if (abs(rTop - rBottom) < 0.05) {
    return sdfSquircle(p, b, rTop);
  }
  float dT = sdfSquircle(p, b, rTop);
  float dB = sdfSquircle(p, b, rBottom);
  float t = smoothstep(-2.0, 2.0, p.y);
  return mix(dT, dB, t);
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 center = uBarRect.xy;
  vec2 halfSize = max(uBarRect.zw, vec2(1.0));
  float rTop = max(uRadii.x, 0.0);
  float rBottom = max(uRadii.y, 0.0);
  float dpr = max(uRadii.z, 1.0);
  float edgePad = max(uRadii.w, 0.0);

  vec2 p = fragCoord - center;
  float sd = sdfSquircleAsym(p, halfSize, rTop, rBottom) - edgePad;

  // Keep alpha == 1.0 across the glass body & hairline AA fringe, then roll
  // smoothly to 0.0 over 1 physical pixel outside the rim.
  float aa = max(0.75 / dpr, 0.25);
  float alpha = 1.0 - smoothstep(0.0, aa, sd);
  fragColor = vec4(alpha);
}
