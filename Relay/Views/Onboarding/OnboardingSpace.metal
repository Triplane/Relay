// The onboarding welcome step's background: a starfield and a slowly rotating Earth whose lower cap
// hangs from the top of the sheet. Ported from the website's WebGL globe shader, where the cap rises
// from the bottom of the viewport; keep the two looking alike.
//
// The planet is moved, not the picture flipped, so north stays up and the continents read correctly.
// That changes three things in this shader from the website's: the lens puts the disc above the frame
// (`centerY`), the shadow deepens upward, and the aurora's angle starts at the bottom of the rim so its
// seam stays out of sight. The renderer sets the rest, including the sun, now below the planet, and a
// greater tilt, which brings the city lights into the part of the disc on show.
//
// Every pixel casts a ray at a unit sphere: hits are shaded from the two textures, misses get the
// atmosphere (from the ray's closest approach to the sphere).
//
// There are two layers, so the planet can slide off while the stars stay put: `spaceStarsFragment` is
// the opaque sky and stars, and `spacePlanetFragment` is the planet and its atmosphere in premultiplied
// alpha over them. The atmosphere adds light and only partly hides the stars, so its color is more than
// its alpha can account for, which blends as additive light.

#include <metal_stdlib>
using namespace metal;

/// Matches `OnboardingSpaceRenderer.Uniforms`.
struct SpaceUniforms {
    float2 resolution; // device pixels
    float pixelRatio; // device pixels per point
    float time; // seconds, frozen at 0 with reduced motion
    float focal;
    float centerY;
    float horizon; // the limb's lowest point, in the same units as uv.y
    float distance;
    float3x3 planet; // world → planet (y north, +z at longitude 0, +x at 90° E)
    float3 sun;
    float2 edgeFade; // |uv.x| where the planet layer starts to fade and where it's gone
};

constant float PI = 3.14159265;

vertex float4 spaceVertex(uint vertexID [[vertex_id]]) {
    float2 p = float2((vertexID << 1) & 2, vertexID & 2);
    return float4(p * 2.0 - 1.0, 0.0, 1.0);
}

static float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float2 hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

static float noise(float x) {
    float i = floor(x);
    float f = fract(x);
    return mix(hash12(float2(i, 0.37)), hash12(float2(i + 1.0, 0.37)), f * f * (3.0 - 2.0 * f));
}

// One star per occupied cell, kept away from the cell's edges so no neighbours need checking.
// p and cell are in points, so stars are the same size on every display.
static float3 starLayer(float2 p, float cell, float density, float minBrightness, float maxBrightness, float radius, float time, float pixelRatio) {
    float2 id = floor(p / cell);
    float2 seed = id + cell * 17.0;
    if (hash12(seed) > density) return float3(0.0);
    float2 position = (id + 0.15 + 0.7 * hash22(seed * 1.7)) * cell;
    float d = length(p - position);
    float brightness = mix(minBrightness, maxBrightness, pow(hash12(seed * 3.1 + 7.0), 2.5));
    float twinkle = hash12(seed * 5.3 + 1.0);
    if (twinkle > 0.6) {
        brightness *= 0.6 + 0.4 * sin(time * (0.4 + twinkle * 1.6) + twinkle * 60.0);
    }
    float r = max(radius, 0.7 / pixelRatio);
    float temperature = hash12(seed * 9.7 + 3.0);
    float3 tint = mix(float3(0.72, 0.82, 1.0), float3(1.0, 0.93, 0.84), temperature);
    return tint * brightness * exp(-d * d / (r * r));
}

fragment float4 spaceStarsFragment(
    float4 position [[position]],
    constant SpaceUniforms &u [[buffer(0)]]
) {
    float2 frag = float2(position.x, u.resolution.y - position.y);
    float2 p = frag / u.pixelRatio;
    float3 color = float3(0.003, 0.005, 0.014);
    color += starLayer(p, 7.0, 0.1, 0.12, 0.4, 0.45, u.time, u.pixelRatio)
           + starLayer(p + 311.0, 23.0, 0.3, 0.3, 0.85, 0.6, u.time, u.pixelRatio)
           + starLayer(p + 977.0, 97.0, 0.35, 0.7, 1.0, 0.85, u.time, u.pixelRatio);
    color += (hash12(frag) - 0.5) / 255.0; // dither the gradients
    return float4(color, 1.0);
}

fragment float4 spacePlanetFragment(
    float4 position [[position]],
    constant SpaceUniforms &u [[buffer(0)]],
    texture2d<float> dayMap [[texture(0)]],
    texture2d<float> nightMap [[texture(1)]],
    sampler map [[sampler(0)]]
) {
    // Metal's window coordinates run downward; everything below is written with y up.
    float2 frag = float2(position.x, u.resolution.y - position.y);
    float2 uv = (frag - 0.5 * u.resolution) / u.resolution.y;

    float3 ro = float3(0.0, 0.0, u.distance);
    float3 rd = normalize(float3(uv.x, uv.y - u.centerY, -u.focal));
    float b = dot(ro, rd);
    float c = dot(ro, ro) - 1.0;
    float disc = b * b - c;
    float3 closest = ro - b * rd;
    float altitude = length(closest) - 1.0; // negative inside the disc
    float pixel = max(fwidth(altitude), 1e-5);
    float cover = 1.0 - smoothstep(-pixel, pixel, altitude);

    // Surface point: the hit, or for a miss the point under the closest approach, so the limb blends.
    float3 n = disc > 0.0 ? normalize(ro + (-b - sqrt(max(disc, 0.0))) * rd) : normalize(closest);
    float3 local = u.planet * n;
    float longitude = atan2(local.x, local.z);
    float latitude = asin(clamp(local.y, -1.0, 1.0));

    // Equirectangular lookup without a mip seam at the date line: of two u's that wrap in different
    // places, use the one whose screen derivatives don't jump here.
    float u1 = longitude / (2.0 * PI) + 0.5;
    float u2 = fract(u1 + 0.5) - 0.5;
    float v = 0.5 - latitude / PI;
    float2 dx1 = dfdx(float2(u1, v)), dy1 = dfdy(float2(u1, v));
    float2 dx2 = dfdx(float2(u2, v)), dy2 = dfdy(float2(u2, v));
    bool second = abs(dx2.x) + abs(dy2.x) < abs(dx1.x) + abs(dy1.x);
    float2 tuv = float2(second ? u2 : u1, v);
    float2 gx = second ? dx2 : dx1;
    float2 gy = second ? dy2 : dy1;
    float3 day = dayMap.sample(map, tuv, gradient2d(gx, gy)).rgb;
    float3 night = nightMap.sample(map, tuv, gradient2d(gx, gy)).rgb;
    float3 nightHalo = nightMap.sample(map, tuv, gradient2d(gx * 12.0 + float2(0.002, 0.0), gy * 12.0 + float2(0.0, 0.002))).rgb;

    // Light.
    float sunDot = dot(n, u.sun);
    float dayAmount = smoothstep(-0.08, 0.35, sunDot);
    float nightAmount = 1.0 - smoothstep(0.0, 0.3, sunDot);

    // Stylised blue surface: ocean deep navy, land lighter, both brighter by day.
    float luma = dot(day, float3(0.299, 0.587, 0.114));
    float land = smoothstep(0.01, 0.06, max(day.r, day.g) - day.b * 0.8);
    // Lakes: the map draws them like the ocean, which would paint them as black holes in the land.
    // Water whose surroundings (a mip about 1.4° per texel) are mostly land is shaded as darker land;
    // open sea and coasts, whose surroundings are at least a quarter water, stay ocean.
    float3 around = dayMap.sample(map, tuv, level(log2(float(dayMap.get_width()) / 256.0))).rgb;
    float lake = smoothstep(0.1, 0.2, max(around.r, around.g) - around.b * 0.8);
    land = max(max(land, lake), smoothstep(0.5, 0.75, luma));
    float3 nightSurface = mix(float3(0.012, 0.04, 0.13), float3(0.05, 0.11, 0.3) * (0.6 + 1.4 * luma), land);
    float3 daySurface = mix(float3(0.02, 0.09, 0.30), float3(0.28, 0.46, 0.80) * (0.55 + 0.8 * luma), land);
    float3 surface = mix(nightSurface, daySurface, dayAmount);
    float3 halfway = normalize(u.sun - rd);
    surface += float3(0.45, 0.65, 1.0) * pow(max(dot(n, halfway), 0.0), 80.0) * (1.0 - land) * dayAmount * 0.5;

    // Shadow: away from the limb, and toward the top of the sheet, the planet sinks into darkness, so
    // only the rim and the city lights carry the upper half.
    float facing = max(dot(n, -rd), 0.0);
    float depth = smoothstep(0.0, 1.0, (uv.y - u.horizon) / (0.5 - u.horizon));
    float shade = 1.0 - 0.88 * max(smoothstep(0.3, 0.95, facing) * 0.7, pow(depth, 1.4));
    surface *= shade;
    // Seen through the atmosphere the whole disc takes a blue cast, which keeps the shadow deep blue
    // rather than black.
    surface += float3(0.018, 0.055, 0.19) * mix(0.3, 1.0, shade);

    // City lights, with a soft halo from a much blurrier mip.
    float lights = smoothstep(0.16, 0.95, dot(night, float3(0.299, 0.587, 0.114)));
    float halo = smoothstep(0.04, 0.4, dot(nightHalo, float3(0.299, 0.587, 0.114)));
    surface += (float3(1.0, 0.9, 0.74) * lights + float3(0.5, 0.62, 1.0) * halo * 0.12) * nightAmount * mix(0.85, 1.0, shade);

    // Atmosphere seen against the surface: thicker toward the limb, and brighter toward the sun.
    float sunSide = dot(normalize(closest), u.sun);
    float sunBoost = 0.35 + 1.5 * smoothstep(-0.55, 0.75, sunSide);
    float3 air = mix(float3(0.08, 0.2, 0.62), float3(0.42, 0.66, 1.0), smoothstep(-0.3, 0.6, sunSide));
    surface = mix(surface, air, pow(1.0 - facing, 3.0) * 0.7);
    surface += float3(0.4, 0.62, 1.0) * exp(altitude / 0.012) * 0.7 * sunBoost;

    // Sky: navy that lightens toward the planet, a bright thin limb, a wider haze and the sunrise.
    float a = max(altitude, 0.0);
    float line = max(0.0035, pixel * 1.6);
    float3 sky = float3(0.012, 0.025, 0.075) * exp(-a / 0.5);
    float3 haze = float3(0.05, 0.12, 0.42) * exp(-a / 0.075) * sunBoost * 0.6;
    haze += float3(0.025, 0.06, 0.2) * exp(-a / 0.28) * sunBoost;
    haze += float3(0.22, 0.42, 1.0) * exp(-a / 0.02) * sunBoost * 0.55;
    haze += float3(0.5, 0.72, 1.0) * exp(-a / line) * sunBoost * 1.3;
    haze += float3(1.0, 0.93, 0.82) * exp(-a / (line * 1.5)) * pow(smoothstep(0.2, 0.95, sunSide), 2.0) * 1.4;
    sky += haze;

    // Aurora: faint curtains standing on the limb, made of rays perpendicular to it that shimmer and
    // drift slowly along the arc. They rise from just behind the horizon and fade outward.
    float2 rim = normalize(closest.xy);
    float along = atan2(rim.x, -rim.y); // 0 at the limb's lowest point, growing toward the right
    float warp = noise(along * 2.5 + u.time * 0.04) * 0.5;
    float rays = 0.55 * noise((along + warp) * 95.0 + u.time * 0.22) + 0.45 * noise((along + warp) * 33.0 - u.time * 0.1);
    float curtains = smoothstep(0.2, 0.8, noise(along * 4.5 - u.time * 0.03 + 11.0));
    float reach = 0.03 + 0.05 * noise(along * 7.0 + u.time * 0.06 + 5.0);
    float rise = smoothstep(-0.012, 0.003, altitude) * exp(-max(altitude, 0.0) / reach);
    float glowAlong = mix(0.3, 1.0, curtains) * (0.45 + 0.75 * rays * rays);
    float3 auroraColor = mix(float3(0.3, 0.88, 0.95), float3(0.32, 0.42, 1.0), smoothstep(0.0, reach * 1.5, altitude));
    float3 aurora = auroraColor * rise * glowAlong * mix(0.55, 1.0, sunBoost / 1.85) * 0.28;

    float3 color = mix(sky, surface, cover) + aurora;
    color += (hash12(frag) - 0.5) / 255.0; // dither the gradients

    // The planet hides the stars, and the bright atmosphere washes them out.
    float veil = clamp(dot(haze + aurora, float3(1.2)), 0.0, 0.9);
    float alpha = 1.0 - (1.0 - cover) * (1.0 - veil);

    // The layer overhangs the sheet, so the planet slides off whole. What's left of the faint glow by
    // the layer's edges fades out rather than ending in a line.
    float edge = 1.0 - smoothstep(u.edgeFade.x, u.edgeFade.y, abs(uv.x));
    return float4(color * edge, alpha * edge);
}
