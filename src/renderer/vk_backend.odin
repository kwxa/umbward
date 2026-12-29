#+private package
package renderer

import "core:mem"
import "umbward:resources"

// TODO: this file no longer depends on "vendor:vulkan". Maybe we should not make it a vk_* file?

Vk_Backend_Capabilities :: struct {
    ray_query:             bool,
    mesh_shaders:          bool,
    buffer_device_address: bool,
    local_read:            bool,
    async_compute:         bool,
    async_transfer:        bool,
}

Vk_Backend :: struct {
    allocator:  mem.Allocator,
    device:     Vk_Device,
    gpu_alloc:  Vk_Gpu_Allocator,
    bindless:   Vk_Bindless_Heap, // Global descriptor set/layout + free-list
    frame_ring: Vk_Frame_Ring,

    // Resource pools (maps handles -> internal Vulkan structs)
    displays:   resources.Slot_Map(Display, Vk_Display),
    textures:   resources.Slot_Map(resources.Texture, Vk_Texture),
    buffers:    resources.Slot_Map(resources.Buffer, Vk_Buffer),
    pipelines:  resources.Slot_Map(Pipeline, Vk_Pipeline),
}

// =============================================================================
// Lifecycle
// =============================================================================

vk_backend_init :: proc(
    b: ^Vk_Backend,
    desc: Renderer_Desc,
    allocator: mem.Allocator,
) -> (
    err: Error,
) {
    assert(b != nil)
    b.allocator = allocator

    defer if err != .None {
        vk_backend_destroy(b)
    }

    vk_device_init(
        &b.device,
        {
            app_name = desc.app_name,
            validation_layers = desc.validation_layers,
            preferred_surface = desc.preferred_surface,
        },
    ) or_return
    vk_gpu_allocator_init(&b.gpu_alloc, b.device, allocator) or_return
    vk_bindless_heap_init(&b.bindless, b.device, allocator) or_return
    vk_frame_ring_init(&b.frame_ring, b.device, allocator) or_return

    // Resource pools (CPU-side slot maps)
    b.displays = vk_resource_pool_create(Display, Vk_Display, allocator)
    b.textures = vk_resource_pool_create(resources.Texture, Vk_Texture, allocator)
    b.buffers = vk_resource_pool_create(resources.Buffer, Vk_Buffer, allocator)
    b.pipelines = vk_resource_pool_create(Pipeline, Vk_Pipeline, allocator)

    return .None
}

vk_backend_destroy :: proc(b: ^Vk_Backend) {
    if b == nil {
        return
    }

    // Wait for all GPU work to finish before destroying any Vulkan resources
    vk_device_wait_idle(b.device)

    // Destroy any remaining GPU resources still alive in pools, then free pools
    for &pip in resources.slot_map_values(&b.pipelines) {
        vk_pipeline_destroy(&pip, b.device)
    }
    resources.slot_map_destroy(&b.pipelines)
    for &buf in resources.slot_map_values(&b.buffers) {
        vk_buffer_destroy(&buf, b.device, &b.gpu_alloc)
    }
    resources.slot_map_destroy(&b.buffers)
    for &tex in resources.slot_map_values(&b.textures) {
        vk_texture_destroy(&tex, b.device, &b.gpu_alloc)
    }
    resources.slot_map_destroy(&b.textures)
    for &dis in resources.slot_map_values(&b.displays) {
        vk_display_destroy(&dis, b.device)
    }
    resources.slot_map_destroy(&b.displays)

    vk_frame_ring_destroy(&b.frame_ring, b.device)

    // Destroy global bindless descriptor pool/layout and GPU memory blocks
    vk_bindless_heap_destroy(&b.bindless, b.device)
    vk_gpu_allocator_destroy(&b.gpu_alloc, b.device)

    // Destroy Vulkan devices and instances and unload Vulkan library
    vk_device_destroy(&b.device)

    b^ = {}
}

// =============================================================================
// Helpers
// =============================================================================

// Retrieve the internal `Vk_Display` associated with the `Display` handle
vk_backend_get_display :: proc(b: ^Vk_Backend, disp: Display) -> (vk_disp: ^Vk_Display, ok: bool) {
    assert(b != nil)
    return resources.slot_map_get(&b.displays, disp)
}

vk_backend_get_capabilities :: proc(b: Vk_Backend) -> Vk_Backend_Capabilities {
    dev := b.device
    g, has_g := dev.queues[.Graphics].?
    c, has_c := dev.queues[.Compute].?
    t, has_t := dev.queues[.Transfer].?

    // Async compute is supported if the compute queue is not the same queue family as the graphics queue
    async_compute := has_g && has_c && c.family != g.family
    // Async transfer is supported if the transfer queue is not the same queue family as the graphics or compute queues
    async_transfer := has_g && has_t && t.family != g.family && (!has_c || t.family != c.family)

    return {
        ray_query             = dev.physical_caps.ray_query,
        mesh_shaders          = false, // Probed when mesh shader support is wired up
        buffer_device_address = true, // Mandatory Vulkan 1.2 feature
        local_read            = false, // Probed when Vulkan 1.4 local read is wired up
        async_compute         = async_compute,
        async_transfer        = async_transfer,
    }
}
