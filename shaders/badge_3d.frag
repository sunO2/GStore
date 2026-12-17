// 3D 徽章：圆角厚片，正面外凸、背面整面内凹，绕 Y 轴旋转。
// 使用 SDF 射线步进求交，头部法线 + Blinn-Phong 光照，正面采样图标纹理。

#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uAngle;
uniform vec3 uBaseColor;
uniform vec3 uDarkColor;
uniform vec3 uLightColor;
uniform sampler2D uIcon;

out vec4 fragColor;

const float HALF_SIZE = 20.5;
const float CORNER_RADIUS = 10.5;
const float HALF_THICK = 2.8;
const float FRONT_BULGE = 3.2;
const float BACK_BOWL = 2.6;
const float CAMERA_DIST = 150.0;
const float BOUND_RADIUS = 33.0;

float sdRoundedBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

vec3 rotateY(vec3 p, float angle) {
  float c = cos(angle);
  float s = sin(angle);
  return vec3(c * p.x + s * p.z, p.y, -s * p.x + c * p.z);
}

float map(vec3 p) {
  float d = sdRoundedBox(p.xy, vec2(HALF_SIZE), CORNER_RADIUS);
  float inner = clamp(-d / 20.0, 0.0, 1.0);
  float profile = 1.0 - (1.0 - inner) * (1.0 - inner);
  float zFront = HALF_THICK + FRONT_BULGE * profile;
  float zBack = -HALF_THICK + BACK_BOWL * profile;
  return max(d, max(p.z - zFront, zBack - p.z));
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  float unit = max(min(uSize.x, uSize.y) / 44.0, 0.001);
  vec2 centered = (frag - uSize * 0.5) / unit;

  vec4 result = vec4(0.0);

  vec3 roWorld = vec3(0.0, 0.0, CAMERA_DIST);
  vec3 rdWorld = normalize(vec3(centered.x, centered.y, -CAMERA_DIST));
  vec3 ro = rotateY(roWorld, -uAngle);
  vec3 rd = rotateY(rdWorld, -uAngle);

  float b = dot(ro, rd);
  float c = dot(ro, ro) - BOUND_RADIUS * BOUND_RADIUS;
  float disc = b * b - c;

  if (disc > 0.0) {
    float sq = sqrt(disc);
    float t = max(-b - sq, 0.0);
    float tEnd = -b + sq;
    bool hit = false;
    vec3 p = ro;

    for (int i = 0; i < 64; i++) {
      p = ro + rd * t;
      float d = map(p);
      if (d < 0.06) {
        hit = true;
        break;
      }
      t += max(d * 0.65, 0.12);
      if (t > tEnd) {
        break;
      }
    }

    if (hit) {
      float e = 0.28;
      vec3 n = normalize(vec3(
        map(p + vec3(e, 0.0, 0.0)) - map(p - vec3(e, 0.0, 0.0)),
        map(p + vec3(0.0, e, 0.0)) - map(p - vec3(0.0, e, 0.0)),
        map(p + vec3(0.0, 0.0, e)) - map(p - vec3(0.0, 0.0, e))
      ));
      vec3 nWorld = rotateY(n, uAngle);
      vec3 hitWorld = rotateY(p, uAngle);
      vec3 viewDir = normalize(roWorld - hitWorld);

      vec3 lightDir = normalize(vec3(-0.45, -0.65, 0.80));
      vec3 fillDir = normalize(vec3(0.55, 0.45, 0.55));
      float diff = max(dot(nWorld, lightDir), 0.0);
      float fill = max(dot(nWorld, fillDir), 0.0);
      vec3 halfDir = normalize(lightDir + viewDir);
      float spec = pow(max(dot(nWorld, halfDir), 0.0), 36.0);
      float rim = pow(1.0 - max(dot(nWorld, viewDir), 0.0), 3.0);

      vec3 albedo = mix(uDarkColor, uBaseColor, 0.65 + 0.35 * nWorld.z);
      vec3 color = albedo * (0.38 + 0.78 * diff + 0.16 * fill);

      vec2 uv = clamp(p.xy / (2.0 * HALF_SIZE) + 0.5, 0.0, 1.0);
      vec4 icon = texture(uIcon, uv);
      float frontFace = smoothstep(0.05, 0.25, n.z);
      float iconAlpha = icon.a * frontFace;
      vec3 iconShade = icon.rgb * (0.58 + 0.58 * diff + 0.12 * fill);
      color = color * (1.0 - iconAlpha) + iconShade * frontFace;

      color += uLightColor * spec * mix(0.80, 0.55, iconAlpha);
      color += uLightColor * rim * 0.14 * (1.0 - 0.55 * iconAlpha);

      result = vec4(clamp(color, 0.0, 1.0), 1.0);
    }
  }

  fragColor = result;
}
