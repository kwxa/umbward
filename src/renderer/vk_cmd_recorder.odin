#+private package
package renderer

import "core:log"
import "core:strings"
import vk "vendor:vulkan"

Vk_Cmd_Scope :: enum u8 {
    None,
    Render,
    Compute,
    Transfer,
}

// Per-command-buffer recording session shared by the render graph and scoped pass encoders.
// This struct is ephemeral. It lives only for the duration of one `vk_cmd_rec_begin` .. `vk_cmd_rec_end` pair.
// This struct stays strictly focused on Vulkan command emission.
Vk_Cmd_Recorder :: struct {
    buf:          vk.CommandBuffer,
    queue_family: Vk_Queue_Family,
    queue_flags:  vk.QueueFlags, // Hardware capabilities of the target queue family
    scope:        Vk_Cmd_Scope,
    render_area:  vk.Rect2D, // Valid only while scope == .Render
}

// Submit-ready token produced by `vk_cmd_rec_end`
Vk_Recorded_Cmd :: struct {
    buf:          vk.CommandBuffer,
    queue_family: Vk_Queue_Family,
}

// Non-owning barrier view passed by value to `vk_cmd_rec_barrier`.
// Buffers use `.CONCURRENT` across active work queue families and sync via `memory_barriers`.
Vk_Barrier_Batch :: struct {
    memory_barriers: []vk.MemoryBarrier2,
    image_barriers:  []vk.ImageMemoryBarrier2,
}

Vk_Render_Begin_Info :: struct {
    area:               vk.Rect2D,
    layer_count:        u32, // 0 means 1 layer
    flags:              vk.RenderingFlags,
    color_attachments:  []vk.RenderingAttachmentInfo,
    depth_attachment:   Maybe(^vk.RenderingAttachmentInfo),
    stencil_attachment: Maybe(^vk.RenderingAttachmentInfo),
}

// =============================================================================
// Command Buffer Lifecycle
// =============================================================================

vk_cmd_rec_begin :: proc(
    buf: vk.CommandBuffer,
    queue_family: Vk_Queue_Family,
    queue_flags: vk.QueueFlags,
) -> (
    rec: Vk_Cmd_Recorder,
    err: Error,
) {
    assert(buf != nil)

    begin_info := vk.CommandBufferBeginInfo {
        sType = .COMMAND_BUFFER_BEGIN_INFO,
        flags = {.ONE_TIME_SUBMIT},
    }
    if res := vk.BeginCommandBuffer(buf, &begin_info); res != .SUCCESS {
        log.errorf("vk.BeginCommandBuffer failed: %v", res)
        return {}, .Command_Failed
    }

    return {buf = buf, queue_family = queue_family, queue_flags = queue_flags, scope = .None},
        .None
}

// Closes recording and zeros-out `rec` even on failure.
// Returns a submit-ready token (`Vk_Recorded_Cmd`)
vk_cmd_rec_end :: proc(rec: ^Vk_Cmd_Recorder) -> (cmd: Vk_Recorded_Cmd, err: Error) {
    assert(rec != nil)
    assert(rec.buf != nil)
    assert(rec.scope == .None, "Active pass scope must be closed before ending command buffer")

    cmd = {
        buf          = rec.buf,
        queue_family = rec.queue_family,
    }

    rec^ = {}
    if res := vk.EndCommandBuffer(cmd.buf); res != .SUCCESS {
        log.errorf("vk.EndCommandBuffer failed: %v", res)
        return {}, .Command_Failed
    }

    return cmd, .None
}

// =============================================================================
// Synchronization and Debug Markers
// =============================================================================

vk_cmd_rec_barrier :: proc(rec: ^Vk_Cmd_Recorder, batch: Vk_Barrier_Batch) {
    assert(rec != nil)
    assert(rec.buf != nil)
    assert(rec.scope == .None, "Barriers must be emitted outside an active pass scope")

    // Early return when the barrier batch is completely empty
    if len(batch.memory_barriers) == 0 && len(batch.image_barriers) == 0 {
        return
    }

    dep_info := vk.DependencyInfo {
        sType                   = .DEPENDENCY_INFO,
        memoryBarrierCount      = u32(len(batch.memory_barriers)),
        pMemoryBarriers         = raw_data(batch.memory_barriers),
        imageMemoryBarrierCount = u32(len(batch.image_barriers)),
        pImageMemoryBarriers    = raw_data(batch.image_barriers),
    }
    vk.CmdPipelineBarrier2(rec.buf, &dep_info)
}

vk_cmd_rec_begin_debug_label :: proc(
    rec: ^Vk_Cmd_Recorder,
    name: string,
    color: [4]f32 = {0.25, 0.55, 0.85, 1.0},
) -> bool {
    assert(rec != nil)
    assert(rec.buf != nil)
    // Per Vulkan spec, vk.CmdBeginDebugUtilsLabelEXT only supports queues with GRAPHICS or COMPUTE
    assert(
        .GRAPHICS in rec.queue_flags || .COMPUTE in rec.queue_flags,
        "vk_cmd_rec_begin_debug_label requires a queue family supporting GRAPHICS or COMPUTE",
    )

    if vk.CmdBeginDebugUtilsLabelEXT == nil ||
       vk.CmdEndDebugUtilsLabelEXT == nil ||
       len(name) == 0 {
        return false
    }

    c_name := strings.clone_to_cstring(name, context.temp_allocator)
    label := vk.DebugUtilsLabelEXT {
        sType      = .DEBUG_UTILS_LABEL_EXT,
        pLabelName = c_name,
        color      = color,
    }
    vk.CmdBeginDebugUtilsLabelEXT(rec.buf, &label)
    return true
}

vk_cmd_rec_end_debug_label :: proc(rec: ^Vk_Cmd_Recorder, active: bool) {
    assert(rec != nil)
    assert(rec.buf != nil)

    if !active || vk.CmdEndDebugUtilsLabelEXT == nil {
        return
    }
    vk.CmdEndDebugUtilsLabelEXT(rec.buf)
}

// =============================================================================
// Pass Scopes
// =============================================================================

vk_cmd_rec_begin_render :: proc(
    rec: ^Vk_Cmd_Recorder,
    inf: Vk_Render_Begin_Info,
) -> Vk_Render_Encoder {
    assert(rec != nil)
    assert(rec.buf != nil)
    assert(rec.scope == .None, "Cannot nest pass scopes")
    assert(
        .GRAPHICS in rec.queue_flags,
        "Render scope requires a queue family supporting GRAPHICS",
    )
    assert(inf.area.extent.width > 0 && inf.area.extent.height > 0)
    assert(inf.area.offset.x >= 0 && inf.area.offset.y >= 0)

    // Begin rendering
    depth_inf := inf.depth_attachment.? or_else nil
    stenc_inf := inf.stencil_attachment.? or_else nil
    layer_ct := inf.layer_count > 0 ? inf.layer_count : 1
    rend_inf := vk.RenderingInfo {
        sType                = .RENDERING_INFO,
        flags                = inf.flags,
        renderArea           = inf.area,
        layerCount           = layer_ct,
        colorAttachmentCount = u32(len(inf.color_attachments)),
        pColorAttachments    = raw_data(inf.color_attachments),
        pDepthAttachment     = depth_inf,
        pStencilAttachment   = stenc_inf,
    }
    vk.CmdBeginRendering(rec.buf, &rend_inf)

    // Start scope
    rec.scope = .Render
    rec.render_area = inf.area

    enc := Vk_Render_Encoder {
        rec = rec,
    }

    // Default full-target dynamic viewport and scissor for inline recording
    if .CONTENTS_SECONDARY_COMMAND_BUFFERS not_in inf.flags {
        vk_render_enc_set_viewport(
            &enc,
            f32(inf.area.offset.x),
            f32(inf.area.offset.y),
            f32(inf.area.extent.width),
            f32(inf.area.extent.height),
        )
        vk_render_enc_set_scissor(
            &enc,
            inf.area.offset.x,
            inf.area.offset.y,
            inf.area.extent.width,
            inf.area.extent.height,
        )
    }

    return enc
}

// Consumes `enc`
vk_cmd_rec_end_render :: proc(enc: ^Vk_Render_Encoder) {
    assert(enc != nil)
    assert(enc.rec != nil)
    assert(enc.rec.buf != nil)
    assert(
        enc.rec.scope == .Render,
        "vk_cmd_rec_end_render cannot be called outside a Render scope",
    )

    vk.CmdEndRendering(enc.rec.buf)
    enc.rec.scope = .None
    enc.rec.render_area = {}
    enc^ = {}
}

vk_cmd_rec_begin_compute :: proc(rec: ^Vk_Cmd_Recorder) -> Vk_Compute_Encoder {
    assert(rec != nil)
    assert(rec.buf != nil)
    assert(rec.scope == .None, "Cannot nest pass scopes")
    assert(.COMPUTE in rec.queue_flags, "Compute scope requires a queue family supporting COMPUTE")

    rec.scope = .Compute
    return Vk_Compute_Encoder{rec = rec}
}

// Consumes `enc`
vk_cmd_rec_end_compute :: proc(enc: ^Vk_Compute_Encoder) {
    assert(enc != nil)
    assert(enc.rec != nil)
    assert(
        enc.rec.scope == .Compute,
        "vk_cmd_rec_end_compute cannot be called outside a Compute scope",
    )

    enc.rec.scope = .None
    enc^ = {}
}

vk_cmd_rec_begin_transfer :: proc(rec: ^Vk_Cmd_Recorder) -> Vk_Transfer_Encoder {
    assert(rec != nil)
    assert(rec.buf != nil)
    assert(rec.scope == .None, "Cannot nest pass scopes")
    // Per Vulkan spec, GRAPHICS and COMPUTE families implicitly support transfer operations
    assert(
        .TRANSFER in rec.queue_flags ||
        .GRAPHICS in rec.queue_flags ||
        .COMPUTE in rec.queue_flags,
        "Transfer scope requires a queue family supporting TRANSFER, GRAPHICS, or COMPUTE",
    )

    rec.scope = .Transfer
    return Vk_Transfer_Encoder{rec = rec}
}

// Consumes `enc`
vk_cmd_rec_end_transfer :: proc(enc: ^Vk_Transfer_Encoder) {
    assert(enc != nil)
    assert(enc.rec != nil)
    assert(
        enc.rec.scope == .Transfer,
        "vk_cmd_rec_end_transfer cannot be called outside a Transfer scope",
    )

    enc.rec.scope = .None
    enc^ = {}
}
