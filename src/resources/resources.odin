package resources

import "base:intrinsics"

Error :: enum u8 {
    None,
    Out_Of_Memory,
    Pool_Full,
}

// Opaque generational handle:
// bits  0..31: slot index (u32)
// bits 32..55: generation (24-bit, never 0 for live handles)
// bits 56..63: pool tag   (u8, distinguishes Display handles from Textures, for example)
Handle :: bit_field u64 {
    idx: u32 | 32,
    gen: u32 | 24, // 0 = invalid; live handles use 1..=HANDLE_GEN_MAX
    tag: u8  | 8,
}

INVALID_HANDLE :: Handle{}

@(private)
HANDLE_GEN_BITS :: 24
@(private)
HANDLE_GEN_MAX :: u32(1 << HANDLE_GEN_BITS) - 1 // 24 ones (0x0000_0000_00FF_FFFF)

handle_is_valid :: proc(
    h: $H,
) -> bool where intrinsics.type_base_type(H) ==
    intrinsics.type_base_type(Handle) {
    return Handle(h) != INVALID_HANDLE
}
