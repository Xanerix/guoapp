#include <flutter/runtime_effect.glsl>

uniform vec2 uTextureSize;
uniform vec2 uSize;
uniform vec2 uOrigin;
uniform vec2 uTilt;
uniform vec2 uTouch;
uniform float uRatio;
uniform float uLift;
uniform float uDark;
uniform float uLens;
uniform vec2 uLensCenter;
uniform vec2 uLensHalf;
uniform vec2 uFocusOffset;
uniform float uPitch;
uniform float uOpacity;
uniform float uClassic;
uniform float uLeftEdge;
uniform sampler2D uScene;
out vec4 fragColor;

const vec3 luma = vec3(0.2126, 0.7152, 0.0722);
const float dockBand = 12.0;

vec3 sampleScene(vec2 point) {
  vec2 uv = (point + uOrigin) * uRatio / uTextureSize;
  return texture(uScene, clamp(uv, vec2(0.0), vec2(1.0))).rgb;
}

vec3 substrate(vec2 p, vec2 bend, float depth, float glow) {
  vec2 local = p - 0.5 * uSize;
  float tab = abs(mod(p.x - uLeftEdge, uPitch) - 0.5 * uPitch);
  float interior = smoothstep(1.0, 10.0, depth);
  float nearTab = 1.0 - smoothstep(min(14.0, 0.24 * uPitch), 0.5 * uPitch, tab);
  float legibility = interior * (0.34 + 0.66 * nearTab);
  float curve = 1.0 - min(1.0, depth / dockBand);
  vec2 q = p - local * vec2(0.028 + 0.068 * curve * curve, 0.075) + bend * 9.5;
  vec3 scene = sampleScene(q);
  if (legibility > 0.0) {
    vec2 a = vec2(1.6, 1.6);
    vec2 b = vec2(-1.6, 1.6);
    vec3 soft = sampleScene(q - a) + sampleScene(q + a)
              + sampleScene(q - b) + sampleScene(q + b);
    scene = mix(scene, soft * 0.25, mix(0.30, 0.72, clamp((uOpacity - 0.20) / 0.50, 0.0, 1.0)) * legibility);
  }
  float low = clamp((uOpacity - 0.20) / 0.50, 0.0, 1.0);
  float high = clamp((uOpacity - 0.70) / 0.30, 0.0, 1.0);
  float brightness = dot(scene, luma);
  vec3 color = mix(vec3(brightness), scene, 1.12);
  if (uDark > 0.5) {
    float density = mix(0.06, 0.30 + 0.48 * brightness, legibility) * mix(0.25, 1.0, low);
    color = mix(color, vec3(0.105, 0.115, 0.135), density);
  }
  if (high > 0.0) {
    vec3 solidTint = mix(vec3(0.97, 0.98, 0.99), vec3(0.105, 0.115, 0.135), uDark);
    color = mix(color, solidTint, high * 0.92);
  }
  return mix(color, vec3(1.0), glow * 0.09);
}

void main() {
  vec2 point = FlutterFragCoord().xy / uRatio - uOrigin;
  vec2 halfSize = uSize * 0.5;
  vec2 local = point - halfSize;
  float radius = min(halfSize.x, halfSize.y);
  bool classicBase = uClassic > 0.5 && uLens < 0.5;
  float depth;
  vec2 outward;
  float band;
  if (classicBase) {
    depth = max(point.y, 0.0);
    outward = vec2(0.0, -1.0);
    band = min(halfSize.y, dockBand);
  } else {
    vec2 axis = halfSize - radius;
    vec2 delta = local - clamp(local, -axis, axis);
    float dist = length(delta);
    if (dist > radius + 1.0) {
      fragColor = vec4(0.0);
      return;
    }
    depth = max(radius - dist, 0.0);
    outward = delta / max(0.001, dist);
    band = min(radius, mix(dockBand, 9.0, uLens));
  }
  vec2 contact = (point - uTouch) / vec2(58.0, 46.0);
  float glow = uLift * exp(-dot(contact, contact));
  if (uLens < 0.5 && depth >= dockBand) {
    vec3 center = substrate(point, vec2(0.0), depth, glow);
    fragColor = vec4(clamp(center, vec3(0.0), vec3(1.0)), 1.0);
    return;
  }
  float x = 1.0 - min(1.0, depth / band);
  float x3 = x * x * x;
  float slope = x3 / pow(max(0.001, 1.0 - x3 * x), 0.75);
  vec3 normal = normalize(vec3(outward * slope, 1.0));
  vec3 ray = refract(vec3(0.0, 0.0, -1.0), normal, 1.0 / 1.48);
  vec2 bend = ray.xy / max(0.4, -ray.z);
  vec3 color;
  float surface = 1.0;
  if (uLens > 0.5) {
    float focus = 1.0 - smoothstep(0.06, 0.33, abs(uFocusOffset.x) / uPitch);
    float zoom = 0.105 * focus * uLift * smoothstep(0.0, 8.0, depth);
    float arc = 4.0 * x * (1.0 - x);
    float edgeShift = min(1.9, band * 0.21) * arc * arc * uLift;
    vec2 q = point - (local + uFocusOffset) * zoom - outward * edgeShift;
    color = sampleScene(q);
    float brightness = dot(color, luma);
    surface = smoothstep(0.24, 0.72, mix(brightness, 1.0 - brightness, uDark));
    vec3 tint = mix(vec3(0.39, 0.47, 0.61), vec3(0.66, 0.75, 0.90), uDark);
    color = mix(color, tint, (0.055 + 0.05 * x) * uLift * surface);
    color = mix(color, vec3(1.0), 0.06 * glow * surface);
  } else {
    color = substrate(point, bend, depth, glow);
  }

  vec2 light = normalize(vec2(-0.52, -0.86) + uTilt * vec2(0.93, 0.52));
  vec2 reflection = outward;
  if (uLens < 0.5) {
    reflection = normalize(outward + vec2(0.38 * local.x / halfSize.x, 0.0));
  }
  float facing = dot(reflection, light);
  float shine = pow(max(0.0, facing), 4.0) + 0.72 * pow(max(0.0, -facing), 6.0);
  float rim = 1.0 - smoothstep(0.25, 1.45, depth);
  float bevel = 1.0 - smoothstep(0.0, 4.8, depth);
  float fresnel = pow(1.0 - normal.z, 3.0);
  float strength = mix(1.0, uLift * surface, uLens);
  if (uLens < 0.5 && uLift > 0.0) {
    float lensRadius = min(uLensHalf.x, uLensHalf.y);
    vec2 lensDelta = max(abs(point - uLensCenter) - (uLensHalf - lensRadius), vec2(0.0));
    float covered = smoothstep(-2.0, 3.0, lensRadius - length(lensDelta));
    strength *= 1.0 - covered * uLift;
  }
  float shade = mix(0.035, 0.10, uLens) * (1.0 - shine) * bevel;
  shade += mix(0.018, 0.065, uLens) * max(0.0, outward.y) * (bevel - rim);
  color *= 1.0 - shade * strength;
  float glint = (0.15 + 0.67 * shine + 0.16 * glow) * rim + 0.18 * fresnel;
  glint += (0.08 + 0.24 * shine) * x3;
  color = mix(color, vec3(1.0), min(0.94, glint * strength));
  fragColor = vec4(clamp(color, vec3(0.0), vec3(1.0)), 1.0);
}
