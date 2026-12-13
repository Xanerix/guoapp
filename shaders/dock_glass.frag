#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uInset;
uniform vec4 uLens;
uniform float uLift;
uniform vec3 uBar;
uniform vec3 uThumb;
uniform sampler2D uPage;
out vec4 fragColor;

vec3 capsule(vec2 p, vec2 halfSize) {
  float r = min(halfSize.x, halfSize.y);
  vec2 axis = max(halfSize - r, vec2(0.0));
  vec2 delta = p - clamp(p, -axis, axis);
  float len = length(delta);
  return vec3(delta / max(len, 0.001), len - r);
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec3 bar = capsule(p - uSize * 0.5, uSize * 0.5 - uInset);
  vec3 lens = capsule(p - uLens.xy, uLens.zw);
  float selected = 1.0 - smoothstep(-0.55, 0.55, lens.z);
  float raised = selected * uLift;
  float depth = max(-lens.z, 0.0);
  float edge = max(-bar.z, 0.0);

  float opacity = 1.0 - 0.24 * uLift;
  vec3 color = mix(uBar, uThumb, selected) * opacity;
  float lip = 1.0 - smoothstep(0.0, 1.15, edge);
  float barLight = dot(bar.xy, vec2(-0.35, -0.937));
  color += vec3(uLift * lip * (0.035 + 0.095 * barLight * barLight));
  float vertical = (p.y - uLens.y) / uLens.w;
  color += vec3(raised * (0.033 - 0.018 * vertical));
  if (raised > 0.0) {
    float bend = smoothstep(0.0, 4.5, depth) * (1.0 - smoothstep(5.0, 13.0, depth));
    vec2 uv = p / uSize;
    vec2 offset = lens.xy * (4.0 * bend * uLift) / uSize;
    vec3 refraction = texture(uPage, uv + offset).rgb - texture(uPage, uv).rgb;
    color += clamp(refraction * 0.23, vec3(-0.03), vec3(0.03)) * raised;

    float tilt = (uLens.x / uSize.x - 0.5) * 0.65;
    vec2 light = normalize(vec2(-0.8 + tilt, -1.0));
    float shine = pow(abs(dot(lens.xy, light)), 6.0);
    float rim = 1.0 - smoothstep(0.05, 1.25, depth);
    float glint = rim * (0.035 + 0.32 * shine) + exp(-depth * 0.42) * 0.065 * shine;
    color += raised * vec3(0.94, 0.98, 1.0) * glint;
  }
  fragColor = vec4(clamp(color, vec3(0.0), vec3(opacity)), opacity);
}
