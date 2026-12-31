#version 460 core
precision highp float;

#include <flutter/runtime_effect.glsl>

// Flutter 3.46+ unified render-to-texture Y convention (top-down on all
// backends); only flip on pre-3.46 OpenGL ES stages.
#if defined(IMPELLER_TARGET_OPENGLES) && \
    !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
#define POPUP_GLASS_FLIP_Y 1
#endif

// Slot 0-1: Automatically populated by Impeller ImageFilter.shader to the
// physical pixel dimensions of uInput.
uniform vec2 uSize;
// Slot 2-5: (logicalWidth, logicalHeight, cornerRadius, thickness)
uniform vec4 uGeom;
// Slot 6-9: (refractiveIndex, chromaticAberration, saturation, lightIntensity)
uniform vec4 uOptics;
// Slot 10-13: straight RGBA glass tint color
uniform vec4 uGlassColor;
// Slot 14-17: (rimLight, rimShade, fresnelStrength, isDark)
uniform vec4 uRim;
// Slot 18-21: straight RGBA optional readability tint overlay
uniform vec4 uSurfaceTint;

// Sampler 0: Automatically bound by Impeller ImageFilter.shader to the
// pre-blurred popup-local cropped desktop texture.
uniform sampler2D uInput;

layout(location = 0) out vec4 fragColor;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);

vec3 applyGlassTint(vec3 baseRgb, vec4 tint) {
  if (tint.a <= 0.001) {
    return baseRgb;
  }
  float baseLuma = dot(baseRgb, kLuma);
  float tintLuma = dot(tint.rgb, kLuma);
  vec3 lumaMatched = clamp(tint.rgb + vec3(baseLuma - tintLuma), 0.0, 1.0);
  float chroma = max(max(tint.r, tint.g), tint.b) -
                 min(min(tint.r, tint.g), tint.b);
  float chromaWeight = clamp(chroma * 8.0, 0.0, 1.0);
  vec3 directMix = mix(baseRgb, tint.rgb, tint.a);
  vec3 chromaMix = mix(baseRgb, lumaMatched, tint.a);
  return mix(directMix, chromaMix, chromaWeight);
}

void main() {
  vec2 safeSize = max(uSize, vec2(1.0));
  vec2 safeLogical = max(uGeom.xy, vec2(1.0));
  vec2 uv = FlutterFragCoord().xy / safeSize;
  vec2 local = uv * safeLogical;

  vec2 halfSize = safeLogical * 0.5;
  vec2 p = local - halfSize;
  float r = min(uGeom.z, min(halfSize.x, halfSize.y));

  // Analytical rounded-rectangle SDF (<= 0 inside, > 0 outside). Flutter's
  // RSuperellipse used by the content clip is within ~0.5 px of this circle
  // at card radii (FlClash / prism_ui card radius 24), so the glass bevel and
  // refraction stay aligned with the continuous superellipse outline.
  vec2 q = abs(p) - (halfSize - vec2(r));
  vec2 maxQ = max(q, vec2(0.0));
  float maxQLen = length(maxQ);
  float dist = maxQLen + min(max(q.x, q.y), 0.0) - r;

  // Resolution-aware smooth anti-aliasing edge
  float pxLogical = max(safeLogical.x / safeSize.x, safeLogical.y / safeSize.y);
  float aa = max(pxLogical * 0.75, 0.35);
  float mask = 1.0 - smoothstep(-aa, aa, dist);

  // Single if/else in main() with no early returns (HLSL/FXC compatibility)
  if (mask <= 0.001) {
    fragColor = vec4(0.0);
  } else {
    float dEdge = max(-dist, 0.0);
    float bevel = clamp(uGeom.w * 0.55, 6.0, min(halfSize.x, halfSize.y) * 0.42);
    float tBevel = clamp(1.0 - dEdge / bevel, 0.0, 1.0);
    float slope = tBevel * tBevel * (3.0 - 2.0 * tBevel);

    // Smooth C1 outward normal across both rounded corners and straight edges.
    // Strictly keep edge0 < edge1 in smoothstep() for GLSL/SPIR-V/HLSL safety.
    vec2 outwardN;
    if (maxQLen > 0.001) {
      outwardN = sign(p) * (maxQ / maxQLen);
    } else {
      float dx = halfSize.x - abs(p.x);
      float dy = halfSize.y - abs(p.y);
      float wx = 1.0 - smoothstep(dy - 4.0, dy + 4.0, dx);
      float wy = 1.0 - smoothstep(dx - 4.0, dx + 4.0, dy);
      vec2 edgeGrad = vec2(
        (p.x < 0.0 ? -1.0 : 1.0) * wx,
        (p.y < 0.0 ? -1.0 : 1.0) * wy
      );
      float gLen = length(edgeGrad);
      outwardN = gLen > 0.001 ? (edgeGrad / gLen) : vec2(0.0, -1.0);
    }

    // Paraxial convex bezel refraction (zero displacement in flat interior)
    float iorDelta = max(uOptics.x - 1.0, 0.0);
    vec2 refractLogical = -outwardN * slope * iorDelta * uGeom.w * 0.40;
    vec2 refractUV = refractLogical / safeLogical;

    vec2 baseUV = uv;
#ifdef POPUP_GLASS_FLIP_Y
    baseUV.y = 1.0 - baseUV.y;
    refractUV.y = -refractUV.y;
#endif
    vec2 sampleUV = clamp(baseUV + refractUV, vec2(0.002), vec2(0.998));

    // Flat interior (>85% of pixels): 1 hardware-bilinear tap.
    // Curved bevel rim: 3-tap RGB prismatic dispersion along outward normal.
    vec3 bgRgb;
    float ca = uOptics.y * slope;
    if (ca > 0.003) {
      vec2 caShift = (outwardN * ca * 2.8) / safeLogical;
#ifdef POPUP_GLASS_FLIP_Y
      caShift.y = -caShift.y;
#endif
      float rCh = texture(uInput, clamp(sampleUV + caShift, vec2(0.002), vec2(0.998))).r;
      float gCh = texture(uInput, sampleUV).g;
      float bCh = texture(uInput, clamp(sampleUV - caShift, vec2(0.002), vec2(0.998))).b;
      bgRgb = vec3(rCh, gCh, bCh);
    } else {
      bgRgb = texture(uInput, sampleUV).rgb;
    }

    // Rec. 709 saturation boost matching Premium glass depth
    float bgLuma = dot(bgRgb, kLuma);
    vec3 col = clamp(mix(vec3(bgLuma), bgRgb, uOptics.z), 0.0, 1.0);

    // Subtle dark-glass body shade + glass color tint + readability veil
    float isDark = uRim.w;
    col *= (1.0 - isDark * 0.14);
    col = applyGlassTint(col, uGlassColor);
    if (uSurfaceTint.a > 0.001) {
      col = mix(col, uSurfaceTint.rgb, uSurfaceTint.a);
    }

    // iOS 27 edge lighting calibrated to liquid_glass_render.frag:
    // - Outer 1px hairline stays subtly shaded (never painted harsh opaque white).
    // - Soft directional rim highlight sits inset just inside the hairline along
    //   the top/bottom light axis, eased down on already-bright backdrops.
    // - Tight grazing Fresnel glint confined to the outer curved bevel.
    vec2 lightDir = vec2(0.0, -1.0);
    float along = dot(outwardN, lightDir);
    float lit = max(along, 0.0);
    float opp = max(-along, 0.0);
    float lobe = lit * lit * lit + 0.80 * opp * opp * opp;

    float hairline = 1.0 - smoothstep(0.35, 1.10, dEdge);
    float innerMask = 1.0 - hairline;

    float bodyLuma = clamp(dot(col, kLuma), 0.0, 1.0);
    float lumaEase = sqrt(max(1.0 - bodyLuma, 0.0));

    float t2 = tBevel * tBevel;
    float fresnel = (t2 * t2) * uRim.z * (isDark > 0.5 ? 0.08 : 0.045) *
                    lumaEase * innerMask;

    float inset = max(dEdge - 0.85, 0.0);
    float rimGlow = uRim.x * lobe * lumaEase *
                    (0.135 * exp(-inset / 1.45) + 0.028 * exp(-inset / 5.5)) *
                    (0.65 + 0.65 * uOptics.w) *
                    innerMask;

    float acrossRaw = max(1.0 - along * along, 0.0);
    float acrossSqrt = sqrt(acrossRaw);
    float across = acrossRaw * acrossSqrt * sqrt(acrossSqrt);
    float shadeEnds = isDark > 0.5 ? 0.0 : 0.22;
    float rimDarken = hairline * uRim.y * (isDark > 0.5 ? 0.14 : 0.22) *
                      mix(shadeEnds, 1.0, across);

    col = clamp(col + vec3(fresnel + rimGlow), 0.0, 1.0);
    if (isDark > 0.5) {
      col = mix(col, vec3(1.0), hairline * (0.09 + 0.09 * lobe));
    }
    col = max(col - vec3(rimDarken), vec3(0.0));

    // Premultiplied RGBA output
    fragColor = vec4(col * mask, mask);
  }
}
