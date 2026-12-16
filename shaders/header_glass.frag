#include <flutter/runtime_effect.glsl>

uniform vec2 uTextureSize;
uniform vec2 uSize;
uniform vec2 uOrigin;
uniform float uRatio;
uniform float uTopInset;
uniform float uFeather;
uniform float uOpacity;
uniform vec3 uTint;
uniform float uDark;
uniform sampler2D uScene;
out vec4 fragColor;

const vec3 luma = vec3(0.2126, 0.7152, 0.0722);
const float twoPi = 6.2831853;

vec3 sampleScene(vec2 point) {
  vec2 uv = (point + uOrigin) * uRatio / uTextureSize;
#ifdef IMPELLER_TARGET_OPENGLES
  uv.y = 1.0 - uv.y;
#endif
  return texture(uScene, clamp(uv, vec2(0.0), vec2(1.0))).rgb;
}

void main() {
  vec2 point = FlutterFragCoord().xy / uRatio - uOrigin;
  float startY = uTopInset * 0.35;
  float span = max(uSize.y - startY, 1.0);
  float p = clamp((point.y - startY) / span, 0.0, 1.0);
  float s = 1.0 - smoothstep(0.0, 1.0, p);
  float tail = 1.0 - smoothstep(max(uSize.y - max(uFeather, 1.0), startY), uSize.y, point.y);
  float blurWeight = pow(s, 1.15) * (0.35 + 0.65 * tail);
  float tintWeight = pow(s, 1.35) * (0.35 + 0.65 * tail);

  float maxBlur = 13.5;
  float radius = maxBlur * blurWeight;
  vec3 blurred;
  if (radius < 0.15) {
    blurred = sampleScene(point);
  } else {
    float angle = fract(52.9829189 * fract(dot(FlutterFragCoord().xy, vec2(0.06711056, 0.00583715)))) * twoPi;
    vec3 acc = sampleScene(point) * 0.18;
    float innerRadius = radius * 0.45;
    for (int i = 0; i < 6; i++) {
      float theta = angle + float(i) * (twoPi / 6.0);
      acc += sampleScene(point + vec2(cos(theta), sin(theta)) * innerRadius) * 0.07;
    }
    for (int i = 0; i < 10; i++) {
      float theta = angle + (float(i) + 0.5) * (twoPi / 10.0);
      acc += sampleScene(point + vec2(cos(theta), sin(theta)) * radius) * 0.04;
    }
    blurred = acc;
  }

  float brightness = dot(blurred, luma);
  float saturation = mix(1.0, uDark > 0.5 ? 1.12 : 1.08, tail);
  vec3 color = mix(vec3(brightness), blurred, saturation);
  float alpha = clamp(uOpacity, 0.0, 1.0) * tintWeight;
  color = mix(color, uTint, alpha);
  fragColor = vec4(clamp(color, vec3(0.0), vec3(1.0)), 1.0);
}
