#+private package
package renderer

import vk "vendor:vulkan"

Vk_Barrier_Batch :: struct {
    image_barriers:  [dynamic]vk.ImageMemoryBarrier2,
    buffer_barriers: [dynamic]vk.BufferMemoryBarrier2,
}

Vk_Compiled_Pass :: struct {
    pass_index:    u32, // Index into the frontend Render_Graph passes
    queue_kind:    Vk_Queue_Kind,
    pre_barriers:  Vk_Barrier_Batch, // Emitted right before this pass runs
    color_targets: Maybe([dynamic]vk.RenderingAttachmentInfo),
    depth_target:  Maybe(vk.RenderingAttachmentInfo),
}

Vk_Submit_Batch :: struct {
    queue_kind:  Vk_Queue_Kind,
    pass_range:  [2]u32, // Contiguous slice of compiled passes
    wait_sems:   [dynamic]vk.SemaphoreSubmitInfo,
    signal_sems: [dynamic]vk.SemaphoreSubmitInfo,
}
