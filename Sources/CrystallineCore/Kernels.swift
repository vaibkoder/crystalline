/// Metal source, compiled when the engine starts so the package builds with plain `swift build`.
let kernelSource = #"""
#include <metal_stdlib>
using namespace metal;

constant int TILE = 32;              // cells per threadgroup side
constant float DENSITY_UNIT = 1024;  // fixed-point density

// ---------------------------------------------------------------- exposure

struct ExposeP {
    float4 row0, row1, row2;         // spectral sensitivity
    float4 filter;                   // per-layer gain, w = overall gain
    float4 misc;                     // x = light-source boost, y = leak strength, z = leak seed
};

static inline float hash1(uint n) { n = (n ^ 61u) ^ (n >> 16); n *= 9u; n ^= n >> 4; n *= 0x27d4eb2du; n ^= n >> 15; return float(n >> 8) / 16777216.0f; }
static inline float noise1(float x, uint seed) {
    float i = floor(x), f = x - i; f = f * f * (3 - 2 * f);
    return mix(hash1(uint(int(i) + 4096) * 31u + seed), hash1(uint(int(i) + 4097) * 31u + seed), f);
}
// Stray light through a camera's back: it creeps in from the edges, fades with depth, and
// mostly reaches the red-sensitive layer because it arrives through the film base.
static float3 lightLeak(float2 uv, float aspect, uint seed) {
    float3 sum = 0;
    for (uint i = 0; i < 3; i++) {
        uint s = seed * 977u + i * 131u;
        float side = hash1(s), at = hash1(s + 1), width = mix(0.08f, 0.45f, hash1(s + 2)), depth = mix(0.05f, 0.22f, hash1(s + 3));
        bool across = side < 0.7f;                          // usually along the short edges
        float d = across ? uv.x * aspect : uv.y, t = across ? uv.y : uv.x;
        if (fract(side * 7.0f) > 0.5f) d = (across ? aspect : 1.0f) - d;
        d += 0.05f * (noise1(t * 5.0f, s + 9) - 0.5f) + 0.12f * (t - at) * (hash1(s + 4) - 0.5f);
        float body = exp(-max(d, 0.0f) / depth) * exp(-pow((t - at) / width, 2.0f));
        body *= 0.65f + 0.35f * noise1(t * 14.0f, s + 5);
        sum += body * mix(0.35f, 1.0f, hash1(s + 6)) * mix(float3(1, 0.22f, 0.02f), float3(1, 0.5f, 0.14f), hash1(s + 7));
    }
    return sum;
}

kernel void expose(texture2d<float, access::read> scene [[texture(0)]],
                   texture2d<float, access::write> latent [[texture(1)]],
                   constant ExposeP& p [[buffer(0)]],
                   uint2 g [[thread_position_in_grid]]) {
    float3 c = max(scene.read(g).rgb, 0.0f);
    // A sensor clips light sources; film would have seen how bright they really were.
    float peak = max(c.r, max(c.g, c.b));
    // Only where every channel is near clipping: a golden sky keeps its colour.
    float low = min(c.r, min(c.g, c.b));
    float t = smoothstep(0.75f, 1.0f, 0.4f * peak + 0.6f * low);
    c *= (1.0f + p.misc.x * t * t) * p.filter.w;
    float3 e = float3(dot(p.row0.rgb, c), dot(p.row1.rgb, c), dot(p.row2.rgb, c)) * p.filter.rgb;
    if (p.misc.y > 0) {
        float2 size = float2(scene.get_width(), scene.get_height());
        float3 l = lightLeak((float2(g) + 0.5f) / size, size.x / size.y, uint(p.misc.z));
        e += 24.0f * p.misc.y * p.misc.y * l * l;           // additive light, before halation and development
    }
    latent.write(float4(clamp(e, 1e-5f, 6e4f), 1), g);
}

struct BlurP { float sigma; int radius; int2 dir; };

kernel void blur(texture2d<float, access::read> src [[texture(0)]],
                 texture2d<float, access::write> dst [[texture(1)]],
                 constant BlurP& p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    int2 hi = int2(src.get_width(), src.get_height()) - 1;
    float3 a = 0; float w = 0;
    for (int i = -p.radius; i <= p.radius; i++) {
        float k = exp(-0.5f * float(i * i) / (p.sigma * p.sigma));
        a += k * src.read(uint2(clamp(int2(g) + p.dir * i, int2(0), hi))).rgb; w += k;
    }
    dst.write(float4(a / w, 1), g);
}

kernel void shrink(texture2d<float, access::sample> src [[texture(0)]],
                   texture2d<float, access::write> dst [[texture(1)]], uint2 g [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 size = float2(dst.get_width(), dst.get_height());
    float3 a = 0;
    for (int y = 0; y < 6; y++) for (int x = 0; x < 6; x++)
        a += src.sample(s, (float2(g) + (float2(x, y) + 0.5f) / 6.0f) / size).rgb;
    dst.write(float4(a / 36.0f, 1), g);
}

kernel void bounce(texture2d<float, access::read> src [[texture(0)]],
                   texture2d<float, access::write> dst [[texture(1)]],
                   constant int& radius [[buffer(0)]], constant float* k [[buffer(1)]],
                   uint2 g [[thread_position_in_grid]]) {
    int2 hi = int2(src.get_width(), src.get_height()) - 1;
    float3 a = 0; int n = 0;
    for (int y = -radius; y <= radius; y++) for (int x = -radius; x <= radius; x++, n++)
        a += k[n] * src.read(uint2(clamp(int2(g) + int2(x, y), int2(0), hi))).rgb;
    dst.write(float4(a, 1), g);
}

kernel void addBounce(texture2d<float, access::read> direct [[texture(0)]],
                      texture2d<float, access::sample> halo [[texture(1)]],
                      texture2d<float, access::write> dst [[texture(2)]],
                      constant float4& amount [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::normalized);
    float2 uv = (float2(g) + 0.5f) / float2(dst.get_width(), dst.get_height());
    float3 h = halo.sample(s, uv).rgb;
    dst.write(float4((direct.read(g).rgb + amount.rgb * h) / (1.0f + amount.rgb), 1), g);
}

// --------------------------------------------------------------- chemistry

struct ChemP {
    float4 couple0, couple1, couple2; // stops held back per unit density
    float4 range;                     // xMin, xMax, midStops, lut size
    float4 dmax;                      // w = 1 for slide film
    float4 dye0, dye1, dye2;          // layer dyes -> scanner densities
};

static inline float3 developed(float3 stops, constant ChemP& p, constant float4* lut) {
    float3 t = clamp((stops + p.range.z - p.range.x) / (p.range.y - p.range.x), 0.0f, 0.9999f) * (p.range.w - 1.0f);
    uint3 i = uint3(t); float3 f = t - float3(i);
    return float3(mix(lut[i.x].x, lut[i.x + 1].x, f.x), mix(lut[i.y].y, lut[i.y + 1].y, f.y), mix(lut[i.z].z, lut[i.z + 1].z, f.z));
}
static inline float3 scanned(float3 d, constant ChemP& p) {
    if (p.dmax.w > 0.5f) d = p.dmax.rgb - d;
    return float3(dot(p.dye0.rgb, d), dot(p.dye1.rgb, d), dot(p.dye2.rgb, d));
}

kernel void silverMap(texture2d<float, access::read> latent [[texture(0)]],
                      texture2d<float, access::write> dst [[texture(1)]],
                      constant ChemP& p [[buffer(0)]], constant float4* lut [[buffer(1)]],
                      uint2 g [[thread_position_in_grid]]) {
    dst.write(float4(developed(log2(latent.read(g).rgb), p, lut), 1), g);
}

// Development by-products diffuse sideways and hold back their neighbours.
kernel void inhibit(texture2d<float, access::read> latent [[texture(0)]],
                    texture2d<float, access::read> silver [[texture(1)]],
                    texture2d<float, access::write> dst [[texture(2)]],
                    texture2d<float, access::write> negative [[texture(3)]],
                    constant ChemP& p [[buffer(0)]], constant float4* lut [[buffer(1)]],
                    uint2 g [[thread_position_in_grid]]) {
    float3 s = silver.read(g).rgb;
    float3 x = log2(latent.read(g).rgb) - float3(dot(p.couple0.rgb, s), dot(p.couple1.rgb, s), dot(p.couple2.rgb, s));
    dst.write(float4(exp2(x), 1), g);
    negative.write(float4(scanned(developed(x, p, lut), p), 1), g);  // grain-free proof until crystals arrive
}

// ---------------------------------------------------------------- crystals

struct CrystalP {
    float4 lambda;       // mean crystals per cell, per layer
    float4 latitude;     // speed range in stops
    float4 dye;          // density per unit crystal
    float4 dye0, dye1, dye2;
    float4 geom;         // cell um, pixel um, half scanner aperture um, cloud radius in cells
    float4 size;         // log-area sigma, size/speed link, photons at mid grey, slide flag
    int4 block;          // pixel x, y, w, h
    int4 tile;           // first tile x, y, layer count, border cells
    uint4 seed;          // pattern, fixed-point light scale
};

static inline uint pcg(thread uint& s) {
    s = s * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
static inline float unit(uint v) { return (float(v >> 8) + 0.5f) * (1.0f / 16777216.0f); }
static inline float2 unit2(uint v) { return (float2(v & 0xffffu, v >> 16) + 0.5f) * (1.0f / 65536.0f); }
static inline uint cellSeed(int2 c, uint layer, uint seed) {
    uint h = uint(c.x + 65536) * 0x9E3779B1u ^ (uint(c.y + 65536) * 0x85EBCA77u + 0x27D4EB2Fu) ^ ((layer + 1u + seed * 7u) * 0xC2B2AE3Du);
    h ^= h >> 15; h *= 0x2C1B3C6Du; h ^= h >> 12; h *= 0x297A2D39u; h ^= h >> 15;
    return h;
}

// Every crystal in this patch of film gets a place, a size and a speed, counts its
// photons, and if it caught four or more it develops into a dye cloud. The patch is
// then scanned by averaging the light it lets through. Crystals are derived from
// their position, so patches agree at their borders and nothing has to be stored.
kernel void crystals(texture2d<float, access::sample> latent [[texture(0)]],
                     device atomic_uint* light [[buffer(0)]],
                     constant CrystalP& p [[buffer(1)]],
                     threadgroup atomic_uint* density [[threadgroup(0)]],
                     uint2 tg [[threadgroup_position_in_grid]],
                     uint2 lt [[thread_position_in_threadgroup]],
                     uint li [[thread_index_in_threadgroup]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge, coord::pixel);
    const int border = p.tile.w, inner = TILE - 2 * border, layers = p.tile.z;
    const float cell = p.geom.x, pixel = p.geom.y, half_ = p.geom.z, cloud = p.geom.w;
    for (int l = 0; l < 3; l++) atomic_store_explicit(&density[li * 3 + l], 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    int2 first = (int2(tg) + p.tile.xy) * inner;
    int2 c = first + int2(lt) - border;
    float3 light0 = latent.sample(s, (float2(c) + 0.5f) * cell / pixel, level(0)).rgb;

    for (int l = 0; l < layers; l++) {
        uint rng = cellSeed(c, uint(l), p.seed.x);
        float lam = p.lambda[l], prob = exp(-lam), cum = prob, k = unit(pcg(rng));
        int n = 0;
        while (k > cum && n < 48) { n++; prob *= lam / float(n); cum += prob; }

        float photons = light0[l] * p.size.z;
        for (int j = 0; j < n; j++) {
            uint a = pcg(rng), b = pcg(rng), d = pcg(rng), e = pcg(rng);
            float2 off = unit2(a), gs = unit2(b), vd = unit2(d);
            float area = exp(p.size.x * sqrt(-2.0f * log(gs.x)) * cos(6.2831853f * gs.y) - 0.5f * p.size.x * p.size.x);
            float q = photons * area * exp2(-p.latitude[l] * vd.x);
            float hit = q > 40.0f ? 1.0f : 1.0f - exp(-q) * (1.0f + q * (1.0f + q * (0.5f + q / 6.0f)));
            bool develops = unit(e) < hit;
            if (develops == (p.size.w > 0.5f)) continue;   // slide film keeps the crystals light missed

            float amount = p.dye[l] * area * exp2(-p.size.y * vd.x) * DENSITY_UNIT;
            float wx[5], wy[5], sx = 0, sy = 0;
            for (int i = 0; i < 5; i++) {
                float2 r = max(cloud - abs(float(i - 2) + 0.5f - off), 0.0f);
                wx[i] = r.x; wy[i] = r.y; sx += r.x; sy += r.y;
            }
            amount /= sx * sy;
            for (int y = 0; y < 5; y++) { if (wy[y] <= 0) continue;
                for (int x = 0; x < 5; x++) { if (wx[x] <= 0) continue;
                    int2 t = int2(lt) + int2(x, y) - 2;
                    if (any(t < 0) || any(t >= TILE)) continue;
                    uint u = uint(amount * wx[x] * wy[y] + vd.y);
                    if (u) atomic_fetch_add_explicit(&density[(t.y * TILE + t.x) * 3 + l], u, memory_order_relaxed);
                } }
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Scan. Each thread takes some of the pixels whose aperture touches this patch.
    float reach = half_ + 0.5f * cell;
    float2 lo = (float2(first) + 0.5f) * cell - reach, hi = (float2(first + inner) - 0.5f) * cell + reach;
    int2 p0 = max(int2(floor(lo / pixel - 0.5f)), p.block.xy);
    int2 p1 = min(int2(ceil(hi / pixel - 0.5f)), p.block.xy + p.block.zw - 1);
    int2 count = p1 - p0 + 1;
    if (any(count <= 0)) return;
    for (int i = int(li); i < count.x * count.y; i += TILE * TILE) {
        int2 px = p0 + int2(i % count.x, i / count.x);
        float2 centre = (float2(px) + 0.5f) * pixel;
        int2 c0 = max(int2(floor((centre - reach) / cell - 0.5f)), first);
        int2 c1 = min(int2(ceil((centre + reach) / cell - 0.5f)), first + inner - 1);
        float3 sum = 0; float weight = 0;
        for (int y = c0.y; y <= c1.y; y++) {
            float wy = saturate((reach - abs((float(y) + 0.5f) * cell - centre.y)) / cell);
            if (wy <= 0) continue;
            for (int x = c0.x; x <= c1.x; x++) {
                float w = wy * saturate((reach - abs((float(x) + 0.5f) * cell - centre.x)) / cell);
                if (w <= 0) continue;
                int2 t = int2(x, y) - first + border; int o = (t.y * TILE + t.x) * 3;
                float3 d = float3(atomic_load_explicit(&density[o], memory_order_relaxed),
                                  atomic_load_explicit(&density[o + 1], memory_order_relaxed),
                                  atomic_load_explicit(&density[o + 2], memory_order_relaxed)) / DENSITY_UNIT;
                sum += w * exp10(-float3(dot(p.dye0.rgb, d), dot(p.dye1.rgb, d), dot(p.dye2.rgb, d)));
                weight += w;
            }
        }
        if (weight <= 0) continue;
        int2 q = px - p.block.xy; int o = (q.y * p.block.z + q.x) * 4;
        uint4 v = uint4(float4(sum, weight) * float(p.seed.y) + 0.5f);
        for (int k = 0; k < 4; k++) atomic_fetch_add_explicit(&light[o + k], v[k], memory_order_relaxed);
    }
}

kernel void readScanner(device uint* light [[buffer(0)]], constant int4& block [[buffer(1)]],
                        texture2d<float, access::write> negative [[texture(0)]],
                        uint2 g [[thread_position_in_grid]]) {
    uint o = (g.y * uint(block.z) + g.x) * 4;
    float4 v = float4(light[o], light[o + 1], light[o + 2], light[o + 3]);
    for (int k = 0; k < 4; k++) light[o + k] = 0;
    if (v.w > 0) negative.write(float4(-log10(max(v.rgb / v.w, 1e-5f)), 1), uint2(block.xy) + g);
}

// ------------------------------------------------------------------- print

struct PrintP {
    float4 ref;        // scanner density of mid grey
    float4 gain;       // density -> scene stops, w = +1 negative / -1 slide
    float4 offset;     // printer lights in stops
    float4 gamma;      // per-channel contrast, w = overall contrast
    float4 paper;      // white density, black density, saturation, sharpen
    float4 grain;      // amount, colour grain, highlights, shadows
    float4 flags;      // y = slide, z = film has holes or cut edges
};

// Where there is no film the light table or bare paper shows.
static inline float3 onPaper(float3 c, texture2d<float, access::read> scene, uint2 g, constant PrintP& p) {
    if (p.flags.z < 0.5f) return c;
    return mix(float3(0.90f, 0.885f, 0.85f), c, saturate(scene.read(g).a));
}

kernel void makePrint(texture2d<float, access::read> negative [[texture(0)]],
                      texture2d<float, access::read> latent [[texture(1)]],
                      texture2d<float, access::write> dst [[texture(2)]],
                      texture2d<float, access::read> scene [[texture(3)]],
                      constant PrintP& p [[buffer(0)]], constant ChemP& chem [[buffer(1)]],
                      constant float4* lut [[buffer(2)]], constant int4& block [[buffer(3)]],
                      uint2 at [[thread_position_in_grid]]) {
    uint2 g = at + uint2(block.xy);
    int2 hi = int2(negative.get_width(), negative.get_height()) - 1;
    float3 d = negative.read(g).rgb;
    if (p.paper.w > 0) {
        float3 n = 0;
        n += negative.read(uint2(clamp(int2(g) + int2(1, 0), int2(0), hi))).rgb;
        n += negative.read(uint2(clamp(int2(g) - int2(1, 0), int2(0), hi))).rgb;
        n += negative.read(uint2(clamp(int2(g) + int2(0, 1), int2(0), hi))).rgb;
        n += negative.read(uint2(clamp(int2(g) - int2(0, 1), int2(0), hi))).rgb;
        d += p.paper.w * (d - 0.25f * n);
    }
    // Split the scan into picture and grain so grain can be turned up, down or grey.
    float3 clean = scanned(developed(log2(latent.read(g).rgb), chem, lut), chem);
    float3 r = d - clean;
    r = mix(float3(dot(r, float3(0.3f, 0.45f, 0.25f))), r, p.grain.y) * p.grain.x;
    d = clean + r;

    float3 y = (d - p.ref.rgb) * p.gain.rgb * p.gain.w;     // stops from mid grey
    y = y * p.gamma.rgb + p.offset.rgb;
    float m = dot(y, float3(0.25f, 0.6f, 0.15f));
    y = m + (y - m) * p.paper.z;
    // All three layers move together, so pulling a sky down or lifting a shadow keeps its colour.
    y += p.grain.z * smoothstep(0.0f, 3.2f, m) + p.grain.w * (1.0f - smoothstep(-3.2f, 0.0f, m));

    const float mid = 0.7447f;                              // density of 18% grey
    float white = p.paper.x, black = p.paper.y, A = black - white;
    if (p.flags.y > 0.5f) {                                 // slides are viewed directly
        float3 v = mid - y * 0.30103f * p.gamma.w;
        float3 deep = 1.0f + (black - 1.0f) * (1.0f - exp(-max(v - 1.0f, 0.0f) / (black - 1.0f)));
        dst.write(float4(onPaper(min(exp10(-(white + select(v, deep, v > 1.0f))), 1.0f), scene, g, p), 1), g);
        return;
    }
    float t = (mid - white) / A;
    float k = p.gamma.w * 0.30103f / (A * t * (1.0f - t));
    float3 out = exp10(-(white + A / (1.0f + (1.0f / t - 1.0f) * exp(k * y))));
    dst.write(float4(onPaper(out, scene, g, p), 1), g);
}

// ----------------------------------------------------------------- display

struct ViewP { float4 rect; float4 opts; float4 before; };
struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut viewVertex(uint id [[vertex_id]], constant ViewP& p [[buffer(0)]]) {
    float2 c = float2(id & 1, id >> 1);
    VOut o; o.uv = c;
    o.pos = float4(mix(p.rect.x, p.rect.z, c.x), mix(p.rect.y, p.rect.w, c.y), 0, 1);
    return o;
}
fragment float4 viewFragment(VOut in [[stage_in]], texture2d<float> image [[texture(0)]],
                             texture2d<float> scene [[texture(1)]], constant ViewP& p [[buffer(0)]]) {
    constexpr sampler soft(filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler hard(filter::nearest, address::clamp_to_edge);
    // `opts.z` is how much of the photo, from the left, shows the original.
    if (p.opts.y > 0.5f || in.uv.x < p.opts.z) {
        if (p.opts.w > 0.5f) return float4(p.opts.x > 2.0f ? scene.sample(hard, in.uv).rgb : scene.sample(soft, in.uv).rgb, 1);
        float3 c = max(scene.sample(soft, in.uv).rgb * p.before.x, 0.0f);
        return float4(1.0f - exp(-c * 1.1f), 1);             // plain rendering of the RAW
    }
    return float4(p.opts.x > 2.0f ? image.sample(hard, in.uv).rgb : image.sample(soft, in.uv).rgb, 1);
}
"""#
