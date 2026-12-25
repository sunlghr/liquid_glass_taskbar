#version 460 core
precision highp float;

#include <flutter/runtime_effect.glsl>

// Flutter 3.46+ unified render-to-texture Y convention (top-down on all
// backends); only flip on pre-3.46 OpenGL ES stages.
#if defined(IMPELLER_TARGET_OPENGLES) && \
    !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
#define LENS_FLIP_SAMPLE_Y 1
#endif

// Slot 0-1: Automatically populated by Impeller ImageFilter.shader to the
// physical pixel dimensions of uInput (the backdrop pass texture).
uniform vec2 uSize;
// Slot 2-5: Unsnapped pill geometry in pass-relative physical pixels:
//   (centerX, centerY, halfWidth, halfHeight)
uniform vec4 uPillRect;
// Slot 6-9: (cornerRadiusPx, dpr, thicknessLogical, visibility)
uniform vec4 uShapeParams;
// Slot 10-13: (refractiveIndex, chromaticAberration, pinchStrength, lightIntensity)
uniform vec4 uOptics;
// Slot 14-17: (isDarkGlass, saturation, rimLight, rimShade)
uniform vec4 uStyle;

// Sampler 0: Automatically bound by Impeller BackdropFilter to the live
// composited taskbar capsule + icons beneath this lens.
uniform sampler2D uInput;

layout(location = 0) out vec4 fragColor;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);

float fastPow(float x, float n) {
  return exp2(n * log2(max(x, 1e-4)));
}

// Evaluates the exact Euclidean-normalized continuous-curvature squircle SDF
// (matching Apple iOS 27 RoundedSuperellipse) in physical pixels, returning:
//   x: true Euclidean signed distance (<= 0 inside, > 0 outside)
//   y: outward unit normal X
//   z: outward unit normal Y
vec3 evalSquircle(vec2 p, vec2 halfSize, float radius) {
  float boxShort = min(halfSize.x, halfSize.y);
  float r = min(radius, boxShort);
  float zone = min(r * 1.528, boxShort);
  float base = 1.0 - 0.29289322 * (r / max(zone, 1e-4));
  float n = -1.0 / log2(clamp(base, 0.5, 0.9999));

  vec2 absP = abs(p);
  vec2 sgn = vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
  vec2 q = absP - halfSize + vec2(zone);

  float sd;
  float gradMag = 1.0;
  vec2 outwardN;

  if (q.x > 0.0 && q.y > 0.0) {
    float M = max(q.x, q.y);
    vec2 u = q / max(M, 1e-4);
    float uxn = fastPow(u.x, n);
    float uyn = fastPow(u.y, n);
    float S = uxn + uyn;
    float sInvN = fastPow(S, 1.0 / n);
    float corner = M * sInvN;
    sd = corner - zone;

    // Exact analytical gradient of (q.x^n + q.y^n)^(1/n):
    //   ∂f/∂q_i = u_i^(n-1) * S^(1/n - 1)
    float gx = u.x > 1e-4 ? (uxn / u.x) : 0.0;
    float gy = u.y > 1e-4 ? (uyn / u.y) : 0.0;
    vec2 gVec = vec2(gx, gy);
    float gLen = length(gVec);
    gradMag = max(gLen * (sInvN / max(S, 1e-4)), 0.5);
    outwardN = gLen > 1e-4 ? (sgn * (gVec / gLen)) : sgn * vec2(0.70710678);
  } else {
    sd = max(q.x, q.y) - zone;
    // C1-smooth interior normal blend across straight edges so bevel lighting
    // and refraction never exhibit a hard 45-degree crease.
    float dx = halfSize.x - absP.x;
    float dy = halfSize.y - absP.y;
    float blendW = max(3.5, min(halfSize.x, halfSize.y) * 0.18);
    float wx = 1.0 - smoothstep(dy - blendW, dy + blendW, dx);
    float wy = 1.0 - smoothstep(dx - blendW, dx + blendW, dy);
    vec2 edgeGrad = vec2(sgn.x * wx, sgn.y * wy);
    float gLen = length(edgeGrad);
    outwardN = gLen > 1e-4 ? (edgeGrad / gLen) : vec2(0.0, -1.0);
  }

  return vec3(sd / gradMag, outwardN.x, outwardN.y);
}

// Fast scalar-only squircle SDF for soft shadow evaluation.
float evalSquircleDist(vec2 p, vec2 halfSize, float radius) {
  return evalSquircle(p, halfSize, radius).x;
}

vec4 sampleBackdrop(vec2 uv, vec2 invSize) {
  vec2 halfTexel = 0.5 * invSize;
  vec2 safeUV = clamp(uv, halfTexel, max(halfTexel, vec2(1.0) - halfTexel));
#ifdef LENS_FLIP_SAMPLE_Y
  safeUV.y = 1.0 - safeUV.y;
#endif
  return texture(uInput, safeUV);
}

vec3 unpremultiply(vec4 c) {
  return c.a > 0.001 ? clamp(c.rgb / c.a, 0.0, 1.0) : c.rgb;
}

void main() {
  vec2 safeSize = max(uSize, vec2(1.0));
  vec2 invSize = 1.0 / safeSize;

  vec2 center = uPillRect.xy;
  vec2 halfSize = max(uPillRect.zw, vec2(2.0));
  float cornerRadius = max(uShapeParams.x, 1.0);
  float dpr = max(uShapeParams.y, 1.0);
  float thicknessLogical = max(uShapeParams.z, 6.0);
  float vis = clamp(uShapeParams.w, 0.0, 1.0);

  float refractiveIndex = uOptics.x;
  float chromaticAberration = uOptics.y;
  float pinchStrength = clamp(uOptics.z, 0.0, 1.0);
  float lightIntensity = max(uOptics.w, 0.0);

  float isDark = step(0.5, uStyle.x);
  float saturation = uStyle.y;
  float rimLightStrength = uStyle.z;
  float rimShadeStrength = uStyle.w;

  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 p = fragCoord - center;

  vec3 sdf = evalSquircle(p, halfSize, cornerRadius);
  float sdN = sdf.x;
  vec2 outwardN = sdf.yz;

  // Resolution-aware outer anti-aliasing band in physical pixels.
  // 1.56 physical px smoothstep (0.78 half-width) satisfies Nyquist cleanly at
  // 1.0x (96 DPI) while keeping the silhouette crisp on HiDPI monitors.
  float aaHalf = 0.78;
  float shapeMask = 1.0 - smoothstep(-aaHalf, aaHalf, sdN);

  // Analytic soft outer lift shadow (matches LensInnerShadowPainter elevation
  // without stencil clipping or MaskFilter.blur saveLayers).
  float shadowOffsetY = 4.2 * dpr;
  float shadowSigma = max(3.6, 3.2 * dpr);
  float sdShadow = evalSquircleDist(
      p - vec2(0.0, shadowOffsetY),
      max(halfSize - vec2(0.5 * dpr), vec2(1.0)),
      cornerRadius);
  float shadowDist = max(sdShadow, 0.0);
  float shadowAlpha = 0.0;
  if (shadowDist < shadowSigma * 3.0 && vis > 0.005) {
    float g = shadowDist / shadowSigma;
    float baseShadowOp = mix(0.115, 0.18, isDark);
    shadowAlpha = exp(-0.5 * g * g) * baseShadowOp * vis;
  }

  // Single if/else in main() with no early returns (HLSL/FXC compatibility).
  if (vis <= 0.005 || (shapeMask <= 0.001 && shadowAlpha <= 0.001)) {
    fragColor = vec4(0.0);
  } else if (shapeMask <= 0.001) {
    // Pure outer shadow halo outside the pill silhouette.
    fragColor = vec4(0.0, 0.0, 0.0, shadowAlpha);
  } else {
    float dEdge = max(-sdN, 0.0);
    float shortHalf = min(halfSize.x, halfSize.y);
    float bevelPx = clamp(thicknessLogical * dpr * 0.48, 7.0 * dpr, shortHalf * 0.66);
    float rimProgress = clamp(dEdge / max(bevelPx, 1.0), 0.0, 1.0);
    float bevelSlope = 1.0 - rimProgress;
    float bevelCurve = bevelSlope * bevelSlope;

    // ── Non-canceling two-zone iOS 27 _UILiquidLensView refraction ───────────
    // Zone 1 (outer meniscus lip, dEdge 0..4 px): pulls strongly inward along
    //   -outwardN.x on the left/right rounded end caps so passing icons wrap
    //   and bend richly around the leading/trailing liquid noses, while keeping
    //   vertical inward pull near zero along the flat top/bottom edges and
    //   upper shoulders (matching Apple _UILiquidLensView) so the bubble's top
    //   lip never reaches down into tall/dark app icons during jelly squash
    //   and never double-crosses vertDispPx.
    // Zone 2 (mid-bevel concave moat): pushes left/right end caps (capDispPx)
    //   and top/bottom rims (vertDispPx) outward to form the signature concave
    //   liquid-lens bevel while leaving the center flat and razor-sharp.
    vec2 normP = p / halfSize;
    vec2 absNorm = abs(normP);
    float tipDistPx = max(halfSize.x - abs(p.x), 0.0);
    float capAbsX = clamp(1.0 - tipDistPx / max(halfSize.y * 1.30, 1.0), 0.0, 1.0);
    float capFactor = smoothstep(0.28, 0.78, capAbsX);
    float vertHorizMask = 1.0 - smoothstep(0.45, 0.88, capAbsX);
    float vertZone = smoothstep(0.38, 0.78, absNorm.y) * vertHorizMask;
    float sideDominance = outwardN.x * outwardN.x;

    float iorDelta = max(refractiveIndex - 1.0, 0.0);
    float meniscusWave = 1.0 - smoothstep(1.35 * dpr, 4.05 * dpr, dEdge);
    float meniscusReachPx = iorDelta * bevelPx * 1.68
                          + 2.4 * dpr * smoothstep(0.02, 0.16, iorDelta);
    vec2 meniscusDir = vec2(
        -outwardN.x,
        -outwardN.y * (0.18 * sideDominance * capFactor));
    vec2 meniscusDispPx = meniscusDir * meniscusWave * meniscusReachPx * vis;

    float pinchLift = clamp(pinchStrength / 0.40, 0.0, 1.40);
    float capPinchBand = smoothstep(2.0 * dpr, 4.8 * dpr, dEdge)
                       * (1.0 - smoothstep(7.2 * dpr, 13.8 * dpr, dEdge));
    float vertPinchBand = smoothstep(0.9 * dpr, 3.8 * dpr, dEdge)
                        * (1.0 - smoothstep(7.2 * dpr, 13.8 * dpr, dEdge));

    vec2 capDispPx = vec2(outwardN.x, outwardN.y * 0.45)
                   * (3.6 * dpr) * capFactor * capPinchBand * pinchLift * vis;
    vec2 vertDispPx = vec2(0.0, normP.y)
                    * min(shortHalf * 0.20, 6.2 * dpr)
                    * vertZone * vertPinchBand * pinchLift * vis;

    // Preserve convex bevel refraction across the mid-rim when pinch is low/off,
    // without pulling tall dark icons up into the top horizontal rim.
    float gentleBevel = smoothstep(1.8 * dpr, 4.2 * dpr, dEdge)
                      * bevelCurve * (1.0 - 0.90 * clamp(pinchLift, 0.0, 1.0));
    vec2 fallbackDir = vec2(
        -outwardN.x,
        -outwardN.y * (0.25 + 0.75 * sideDominance));
    vec2 fallbackBevelDispPx = fallbackDir * gentleBevel * iorDelta * bevelPx * 1.45 * vis;

    vec2 totalDispPx = meniscusDispPx + capDispPx + vertDispPx + fallbackBevelDispPx;
    float maxReach = shortHalf * 0.50;
    float reachSq = dot(totalDispPx, totalDispPx);
    if (reachSq > maxReach * maxReach) {
      totalDispPx *= maxReach / sqrt(reachSq);
    }

    vec2 baseUV = fragCoord * invSize;
    vec2 refractedUV = (fragCoord + totalDispPx) * invSize;

    // ── Visible prismatic chromatic dispersion across the curved bevel ───────
    vec4 centerSample = sampleBackdrop(refractedUV, invSize);
    vec3 refractedRgb = unpremultiply(centerSample);
    if (centerSample.a < 0.99) {
      vec4 baseSample = sampleBackdrop(baseUV, invSize);
      refractedRgb = mix(unpremultiply(baseSample), refractedRgb, centerSample.a);
    }

    float caEdgeIn = smoothstep(max(0.65, 0.55 * dpr), max(2.15, 1.85 * dpr), dEdge);
    float caStrength = chromaticAberration > 0.004
        ? max(chromaticAberration * 11.5, pinchStrength * 3.5)
        : 0.0;
    float caReachPx = clamp(caStrength * bevelCurve * caEdgeIn * dpr * vis, 0.0, 3.2 * dpr);
    if (caReachPx > 0.08) {
      vec2 caShiftPx = vec2(
          outwardN.x,
          outwardN.y * (0.65 + 0.35 * sideDominance)) * caReachPx;
      vec4 rSample = sampleBackdrop((fragCoord + totalDispPx + caShiftPx) * invSize, invSize);
      vec4 bSample = sampleBackdrop((fragCoord + totalDispPx - caShiftPx) * invSize, invSize);
      vec3 rRgb = unpremultiply(rSample);
      vec3 bRgb = unpremultiply(bSample);
      // Gate R/B separation where samples are opaque to avoid edge fringes.
      float validRB = min(rSample.a, bSample.a);
      refractedRgb.r = mix(refractedRgb.r, rRgb.r, validRB);
      refractedRgb.b = mix(refractedRgb.b, bRgb.b, validRB);
    }

    // Rec. 709 saturation lift on the curved bevel (pure clarity in center).
    float bgLuma = dot(refractedRgb, kLuma);
    float effectiveSat = mix(1.0, saturation, 0.45 + 0.55 * bevelSlope);
    vec3 col = clamp(mix(vec3(bgLuma), refractedRgb, mix(1.0, effectiveSat, vis)), 0.0, 1.0);

    // Subtle glass lift so the droplet reads as elevated crystal over dark or
    // uniform backdrops without clouding the center icon.
    float centerLift = mix(0.032, 0.088, isDark) * (1.0 - clamp(bgLuma, 0.0, 1.0)) * vis;
    col = clamp(col + vec3(centerLift), 0.0, 1.0);

    // ── Built-in soft top inner dome shadow (analytic, zero stencil clip) ────
    float innerShadowOffset = 6.5 * dpr;
    float sdInner = evalSquircleDist(
        p - vec2(0.0, innerShadowOffset),
        halfSize,
        cornerRadius);
    float topInnerMask = smoothstep(-1.5 * dpr, 4.5 * dpr, sdInner)
                       * smoothstep(max(1.6, 1.4 * dpr), max(3.4, 2.9 * dpr), dEdge)
                       * (1.0 - smoothstep(-0.35, 0.25, normP.y));
    float innerShadowStrength = mix(0.085, 0.115, isDark) * vis;
    col *= (1.0 - topInnerMask * innerShadowStrength);

    // ── Separated double-ring iOS 27 glass rim (zero cancellation, silky AA) ─
    // 1. Outer glass contour (dEdge 0.0..2.35 px, strictly 0 on sdN >= 0 outer
    //    AA fringe so curved corners never show a jagged dark crust).
    // 2. Inset specular rim highlight & Fresnel sheen (dEdge >= 1.05 px) sit
    //    cleanly INSIDE the dark contour for crisp dark-over-bright contrast.
    vec2 lightDir = normalize(vec2(-0.18, -0.98));
    float along = dot(outwardN, lightDir);
    float lit = max(along, 0.0);
    float opp = max(-along, 0.0);
    float lobe = 0.96 * lit * lit * lit + 0.84 * opp * opp * opp;
    float vertArch = outwardN.y * outwardN.y;
    float specLobe = max(max(lobe, vertArch * mix(0.70, 0.58, isDark)), 0.22);

    float contourIn = smoothstep(0.0, max(0.95, 0.85 * dpr), dEdge);
    float contourOut = 1.0 - smoothstep(max(1.10, 0.95 * dpr), max(2.35, 2.05 * dpr), dEdge);
    float contourBand = contourIn * contourOut;

    float bodyLuma = clamp(dot(col, kLuma), 0.0, 1.0);
    float lumaEase = pow(max(1.0 - bodyLuma, 0.02), 0.30);

    float rimRise = smoothstep(max(1.05, 0.95 * dpr), max(2.35, 2.05 * dpr), dEdge);
    float inset = max(dEdge - max(1.75, 1.55 * dpr), 0.0);
    float coreDecay = max(1.85, 1.55 * dpr);
    float tailDecay = max(6.2, 5.2 * dpr);
    float rimCore = exp(-inset / coreDecay);
    float rimTail = exp(-inset / tailDecay);
    float lightBoost = 0.95 + 1.05 * lightIntensity;
    float specRim = rimLightStrength * specLobe * lumaEase * lightBoost
                  * (0.29 * rimCore + 0.075 * rimTail)
                  * rimRise * (1.0 - contourBand * 0.82) * vis;

    // Grazing Fresnel sheen around the curved meniscus, inset inside contour.
    float fresnel = (bevelCurve * bevelSlope) * mix(0.135, 0.21, isDark)
                  * (0.50 + 0.50 * lumaEase) * rimRise
                  * (1.0 - contourBand * 0.70) * vis;

    // Brightness-adaptive contour darkening (matches iOS 27 bright-backdrop
    // rim boost while keeping transitions >= 1.0 px wide for silky 1.0x AA).
    float acrossRaw = max(1.0 - along * along, 0.0);
    float across = acrossRaw * sqrt(acrossRaw);
    float brightBg = smoothstep(0.32, 0.72, bgLuma);
    float shadeEnds = mix(mix(0.36, 0.60, brightBg), 0.05, isDark);
    float maxShade = mix(mix(0.20, 0.30, brightBg), 0.13, isDark);
    float rimDarken = rimShadeStrength * maxShade
                    * mix(shadeEnds, 1.0, across)
                    * contourBand * vis;

    col = clamp(col + vec3(specRim + fresnel), 0.0, 1.0);
    if (isDark > 0.5) {
      float darkCrisp = contourBand * (0.16 + 0.18 * specLobe) * vis;
      col = mix(col, vec3(1.0), darkCrisp);
    }
    col = max(col - vec3(rimDarken), vec3(0.0));

    // Fade optical transition smoothly when visibility < 1.0 (enter/leave).
    float glassAlpha = shapeMask * smoothstep(0.0, 0.18, vis);

    // Exact premultiplied SrcOver compositing of glass OVER outer lift shadow:
    //   rgb = glassRgb * glassAlpha
    //   a   = glassAlpha + shadowAlpha * (1 - glassAlpha)
    float outAlpha = glassAlpha + shadowAlpha * (1.0 - glassAlpha);
    fragColor = vec4(col * glassAlpha, outAlpha);
  }
}
