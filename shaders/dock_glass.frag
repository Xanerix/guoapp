#include <flutter/runtime_effect.glsl>

uniform vec2 uTextureSize;
uniform vec2 uSize;
uniform vec4 uLens;
uniform vec2 uViewport;
uniform vec2 uOrigin;
uniform vec2 uTilt;
uniform float uLift;
uniform float uDark;
uniform vec4 uTint;
uniform sampler2D uScene;
out vec4 fragColor;

vec3 sampleScene(vec2 uv) {
  return texture(uScene, clamp(uv, vec2(0.0), vec2(1.0))).rgb;
}

vec3 frost(vec2 uv) {
  vec2 a = vec2(1.8, 1.8) / uViewport;
  vec2 b = vec2(4.2, 0.0) / uViewport;
  vec2 c = vec2(0.0, 4.2) / uViewport;
  vec3 color = 2.0 * sampleScene(uv);
  color += sampleScene(uv + a) + sampleScene(uv - a);
  color += sampleScene(uv + vec2(a.x, -a.y)) + sampleScene(uv - vec2(a.x, -a.y));
  color += sampleScene(uv + b) + sampleScene(uv - b);
  color += sampleScene(uv + c) + sampleScene(uv - c);
  return mix(color * 0.1, uTint.rgb, uTint.a);
}

vec3 capsule(vec2 p, vec2 halfSize) {
  float r = min(halfSize.x, halfSize.y);
  vec2 axis = halfSize - r;
  vec2 delta = p - clamp(p, -axis, axis);
  float dist = length(delta);
  return vec3(delta / max(dist, 0.001), r - dist);
}

void main() {
  vec2 uv = FlutterFragCoord().xy / uTextureSize;
  vec2 p = uv * uViewport - uOrigin;
  vec2 halfSize = uSize * 0.5;
  vec2 local = p - halfSize;
  vec3 bar = capsule(local, halfSize);
  vec3 lens = capsule(p - uLens.xy, uLens.zw);
  float inside = smoothstep(-0.6, 0.6, lens.z);
  float bevel = 1.0 - smoothstep(0.0, 5.0, bar.z);
  float edge = inside * (1.0 - smoothstep(0.0, 6.5, lens.z));
  float highlight = inside * (0.12 + 0.035 * uLift);
  if (bar.z >= 5.0 && abs(lens.z - 1.0) >= 8.0) {
    fragColor = vec4(mix(frost(uv), vec3(1.0), highlight), 1.0);
    return;
  }
  float contact = 1.0 - smoothstep(0.0, 4.5, abs(lens.z + 0.5));
  float inset = 1.0 - smoothstep(0.0, 8.0, abs(lens.z - 1.0));

  vec2 slope = bar.xy * (1.35 * bevel) + local / halfSize * vec2(0.055, 0.075);
  slope += lens.xy * edge * (0.82 + 0.46 * uLift);
  vec3 normal = normalize(vec3(slope, 1.0));
  vec3 view = normalize(vec3(-local / halfSize * vec2(0.26, 0.08), 1.0));
  vec3 ray = refract(vec3(0.0, 0.0, -1.0), normal, 1.0 / 1.48);
  vec2 shift = ray.xy / max(0.4, -ray.z) * (5.0 * bevel + (8.0 + 3.0 * uLift) * edge);
  vec3 scene = frost(uv + shift / uViewport);

  vec3 reflected = reflect(-view, normal);
  float center = uLens.x / uSize.x - 0.5;
  vec3 light = normalize(vec3(-0.38 + center * 0.76 + uTilt.x * 1.35,
                              -0.78 + uTilt.y * 0.68, 0.82));
  float spec = pow(max(dot(reflected, light), 0.0), 32.0);
  float fresnel = 0.038 + 0.962 * pow(1.0 - clamp(dot(normal, view), 0.0, 1.0), 5.0);
  vec2 skyUV = uv + reflected.xy * vec2(36.0, 48.0) / uViewport;
  vec3 sky = mix(sampleScene(skyUV), uTint.rgb, uTint.a);
  float energy = dot(sky, vec3(0.2126, 0.7152, 0.0722));

  float lower = smoothstep(-0.45, 0.85, lens.y);
  float shade = lower * (contact * 0.09 + inset * 0.08) + 0.12 * max(bar.y, 0.0) * bevel;
  float facing = max(dot(lens.xy, normalize(light.xy)), 0.0);
  float glint = pow(facing, 3.0) * edge + 0.12 * inset;
  vec3 color = mix(scene, sky, fresnel * max(bevel, edge));
  color *= 1.0 - shade;
  color = mix(color, vec3(1.0), highlight);
  color += spec * (bevel + edge) * (0.28 + 0.34 * energy);
  color += (0.12 + 0.14 * uLift) * glint + (0.065 + 0.2 * fresnel) * bevel;
  color += uDark * (0.035 * inset + 0.04 * contact);
  fragColor = vec4(clamp(color, vec3(0.0), vec3(1.0)), 1.0);
}
