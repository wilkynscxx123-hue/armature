#include <metal_stdlib>
using namespace metal;

struct MeshVertex { float2 position; float2 uv; };
struct MeshOut { float4 position [[position]]; float2 uv; };

vertex MeshOut meshVertex(const device MeshVertex *v [[buffer(0)]], uint id [[vertex_id]]) {
    return { float4(v[id].position, 0, 1), v[id].uv };
}
fragment float4 meshFragment(MeshOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    return tex.sample(s, in.uv);
}
