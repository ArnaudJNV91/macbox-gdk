// Test programs for render-pass synchronisation (src/metal/inpass_tests.rs).
// ps_write stores a value for this frame into a UAV texture at its own pixel.
// ps_read and ps_read_srv read the value that another pixel's ps_write stored
// (the mirrored pixel), through the UAV or through a shader-resource view, and
// colour their pixel green if it is this frame's value, red if not. The
// texture is reached through the directly indexed view heap, as MacBox's
// binding contract does. Built with no root signature: the tests give each
// stage its own, as the backend does.
cbuffer UserData : register(b0, space0) { uint4 ud; }; // heap index, frame, width, height

struct V { float4 position : SV_Position; };

// The corner of a triangle that covers clip space: (-1, 1), (3, 1), (-1, -3).
float4 corner(uint id)
{
    float2 uv = float2((id << 1) & 2, id & 2);
    return float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);
}

V vs_main(uint id : SV_VertexID)
{
    V v;
    v.position = corner(id);
    return v;
}

uint expected(uint2 q, uint frame)
{
    return (frame * 0x9E3779B1u) ^ (q.y << 16) ^ q.x;
}

float4 ps_write(V v) : SV_Target0
{
    RWTexture2D<uint> scratch = ResourceDescriptorHeap[ud.x];
    uint2 p = uint2(v.position.xy);
    // Some arithmetic before the store, so the store lands late. The width
    // is never 0, so the value stored is always expected(p, frame).
    uint acc = p.x * 7u + p.y;
    [loop] for (uint i = 0; i < 256u; i++)
        acc = acc * 1664525u + 1013904223u;
    scratch[p] = expected(p, ud.y) + ((ud.z == 0u && acc == 0u) ? 1u : 0u);
    return float4(0, 0, 0, 1);
}

uint2 mirrored(uint2 p)
{
    return uint2(ud.z - 1u - p.x, ud.w - 1u - p.y);
}

float4 ps_read(V v) : SV_Target0
{
    RWTexture2D<uint> scratch = ResourceDescriptorHeap[ud.x];
    uint2 q = mirrored(uint2(v.position.xy));
    return scratch[q] == expected(q, ud.y) ? float4(0, 1, 0, 1) : float4(1, 0, 0, 1);
}

float4 ps_read_srv(V v) : SV_Target0
{
    Texture2D<uint> scratch = ResourceDescriptorHeap[ud.x + 1u];
    uint2 q = mirrored(uint2(v.position.xy));
    return scratch.Load(int3(q, 0)) == expected(q, ud.y) ? float4(0, 1, 0, 1) : float4(1, 0, 0, 1);
}
