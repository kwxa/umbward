package resources

// Default subresource is the whole texture
FULL_TEXTURE_SUBRESOURCE :: Texture_Subresource{}

Texture :: distinct Handle

Texture_Format :: enum u8 {
    Undefined,
    R8_UNorm,
    RG8_UNorm,
    RGBA8_UNorm,
    RGBA8_SRGB,
    BGRA8_UNorm,
    BGRA8_SRGB,
    R16_Float,
    RG16_Float,
    RGBA16_Float,
    R32_Float,
    RG32_Float,
    RGBA32_Float,
    R32_UInt,
    D32_Float,
    D24_UNorm_S8_UInt,
}

Texture_Dimension :: enum u8 {
    D2,
    D3,
    Cube,
}

Texture_Usage :: enum u8 {
    Sampled,
    Storage,
    Color_Target,
    Depth_Target,
    Transfer_Src,
    Transfer_Dst,
}

Texture_Usage_Flags :: bit_set[Texture_Usage;u16]

Texture_Desc :: struct {
    width:      u32,
    height:     u32,
    depth:      u32,
    mip_levels: u32,
    format:     Texture_Format,
    dimension:  Texture_Dimension,
    usage:      Texture_Usage_Flags,
    name:       string,
}

Texture_Subresource :: struct {
    base_mip:    u32,
    mip_count:   u32, // 0 => all remaining mips
    base_layer:  u32,
    layer_count: u32, // 0 => all remaining layers
    format:      Texture_Format, // .Undefined => inherit texture's format
}
