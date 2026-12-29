package renderer

Render_Encoder :: struct {
    impl: Vk_Render_Encoder,
}

Compute_Encoder :: struct {
    impl: Vk_Compute_Encoder,
}

Transfer_Encoder :: struct {
    impl: Vk_Transfer_Encoder,
}

render_enc_set_viewport :: proc(
    enc: ^Render_Encoder,
    x, y, width, height: f32,
    min_depth: f32 = 0.0,
    max_depth: f32 = 1.0,
) {
    assert(enc != nil)
    vk_render_enc_set_viewport(&enc.impl, x, y, width, height, min_depth, max_depth)
}

render_enc_set_scissor :: proc(enc: ^Render_Encoder, x, y: i32, width, height: u32) {
    assert(enc != nil)
    vk_render_enc_set_scissor(&enc.impl, x, y, width, height)
}

render_enc_get_extent :: proc(enc: Render_Encoder) -> (width, height: u32) {
    ext := vk_render_enc_get_extent(enc.impl)
    return ext.width, ext.height
}
