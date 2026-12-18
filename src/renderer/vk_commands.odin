#+private package
package renderer

import vk "vendor:vulkan"

Vk_Cmd_Recorder :: struct {
    buf: vk.CommandBuffer,
}

Vk_Cmd_Pool :: struct {
    pool:         vk.CommandPool,
    queue_family: Vk_Queue_Family,
    bufs:         [dynamic]vk.CommandBuffer, // Allocated on demand and reused across frames
    next_buf_idx: u32, // Bump-allocator index into `bufs` for next buffer to hand out
}
