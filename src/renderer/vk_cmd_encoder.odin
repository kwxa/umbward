#+private package
package renderer

// Scoped encoder for a render pass that binds graphics state, binds targets, and records draw calls
Vk_Render_Encoder :: struct {
    rec: ^Vk_Cmd_Recorder,
}

// Scoped encoder for compute workloads that binds compute state and records dispatch calls
Vk_Compute_Encoder :: struct {
    rec: ^Vk_Cmd_Recorder,
}

// Scoped encoder for memory operations like copying/clearing/blitting images
Vk_Transfer_Encoder :: struct {
    rec: ^Vk_Cmd_Recorder,
}

// =============================================================================
// Render Encoder Commands
// =============================================================================

vk_render_enc_set_viewport :: proc(
    enc: ^Vk_Render_Encoder,
    x, y, width, height: f32,
    min_depth: f32 = 0.0,
    max_depth: f32 = 1.0,
) {
    assert(enc != nil)
    assert(enc.rec != nil)
    assert(enc.rec.buf != nil)
    assert(enc.rec.scope == .Render, "Viewport can only be set inside a Render scope")
    // Negative height is valid for Y-flip
    assert(width > 0)
    // min_depth > max_depth is valid for reverse-Z
    assert(min_depth >= 0.0 && min_depth <= 1.0)
    assert(max_depth >= 0.0 && max_depth <= 1.0)

    vp := vk.Viewport {
        x        = x,
        y        = y,
        width    = width,
        height   = height,
        minDepth = min_depth,
        maxDepth = max_depth,
    }
    vk.CmdSetViewport(enc.rec.buf, 0, 1, &vp)
}

vk_render_enc_set_scissor :: proc(enc: ^Vk_Render_Encoder, x, y: i32, width, height: u32) {
    assert(enc != nil)
    assert(enc.rec != nil)
    assert(enc.rec.buf != nil)
    assert(enc.rec.scope == .Render, "Scissor can only be set inside a Render scope")
    assert(x >= 0 && y >= 0)

    scissor := vk.Rect2D {
        offset = {x = x, y = y},
        extent = {width = width, height = height},
    }
    vk.CmdSetScissor(enc.rec.buf, 0, 1, &scissor)
}

vk_render_enc_get_extent :: proc(enc: Vk_Render_Encoder) -> vk.Extent2D {
    assert(enc.rec != nil)
    assert(enc.rec.scope == .Render, "Extent can only be retrieved while inside a Render scope")
    return enc.rec.render_area.extent
}
