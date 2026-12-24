#+private package
package renderer

import "base:intrinsics"
import "core:mem"
import "umbward:resources"
import vk "vendor:vulkan"

MAX_FRAMES_IN_FLIGHT :: 2

Vk_Frame :: struct {
    in_flight_fence: vk.Fence, // TODO: Replace with timeline semaphore
    pools:           [Vk_Queue_Kind]Maybe(Vk_Cmd_Pool),
    // staging_ring: ...
    // deferred_deletions: ...
}

Vk_Backend :: struct {
    allocator:   mem.Allocator,
    device:      Vk_Device,
    gpu_alloc:   Vk_Gpu_Allocator,
    bindless:    Vk_Bindless_Heap, // Global descriptor set/layout + free-list
    frames:      [MAX_FRAMES_IN_FLIGHT]Vk_Frame,
    frame_count: u64, // Monotonic; current index = frame_count % MAX_FRAMES_IN_FLIGHT

    // Resource pools (maps handles -> internal Vulkan structs)
    displays:    resources.Slot_Map(Display, Vk_Display),
    textures:    resources.Slot_Map(resources.Texture, Vk_Texture),
    buffers:     resources.Slot_Map(resources.Buffer, Vk_Buffer),
    pipelines:   resources.Slot_Map(Pipeline, Vk_Pipeline),
}

vk_backend_init :: proc(
    b: ^Vk_Backend,
    desc: Renderer_Desc,
    allocator: mem.Allocator,
) -> (
    err: Error,
) {
    assert(b != nil, "b must be non-nil")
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
    vk_frames_init(&b.frames, b.device, allocator) or_return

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

    // Destroy per-frame resources
    vk_frames_destroy(&b.frames, b.device)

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

// Return the appropriate tag as a u8 for the given handle
vk_handle_tag :: proc(
    $H: typeid,
) -> u8 where intrinsics.type_base_type(H) == intrinsics.type_base_type(resources.Handle) &&
    H != resources.Handle {
    when H == Display {
        return u8(Handle_Tag.Display)
    } else when H == resources.Texture {
        return u8(Handle_Tag.Texture)
    } else when H == resources.Buffer {
        return u8(Handle_Tag.Buffer)
    } else when H == Pipeline {
        return u8(Handle_Tag.Pipeline)
    } else {
        #panic("Unknown renderer handle type")
    }
}

// TODO: create proper Vk_Resource_Pool type
vk_resource_pool_create :: proc(
    $H, $T: typeid,
    allocator := context.allocator,
) -> resources.Slot_Map(H, T) {
    return resources.slot_map_create(H, T, vk_handle_tag(H), allocator)
}

// TODO: create proper Vk_Resource_Pool type
vk_resource_pool_emplace :: proc(
    pool: ^resources.Slot_Map($H, $T),
) -> (
    handle: H,
    value: ^T,
    err: Error,
) {
    expected_tag := vk_handle_tag(H)
    assert(pool != nil, "pool must be non-nil")
    assert(pool.tag == expected_tag, "Resource pool tag mismatch (uninitialized or wrong tag)")

    slot_err: resources.Error
    handle, value, slot_err = resources.slot_map_emplace(pool)
    if slot_err != .None {
        return {}, nil, .Out_Of_Memory
    }

    assert(resources.Handle(handle).tag == expected_tag, "Minted handle has wrong tag")
    assert(resources.Handle(handle).gen != 0, "Minted handle has invalid generation 0")
    return handle, value, .None
}

vk_backend_get_display :: proc(b: ^Vk_Backend, disp: Display) -> (vk_disp: ^Vk_Display, ok: bool) {
    assert(b != nil, "b must be non-nil")
    return resources.slot_map_get(&b.displays, disp)
}

// TODO: initialize each frame
vk_frames_init :: proc(
    frames: ^[MAX_FRAMES_IN_FLIGHT]Vk_Frame,
    dev: Vk_Device,
    allocator := context.allocator,
) -> Error {
    assert(frames != nil, "frames must be non-nil")
    assert(dev.logical != nil, "dev.logical must be non-nil")
    _ = allocator
    return .None
}

// TODO: destroy all frames
vk_frames_destroy :: proc(frames: ^[MAX_FRAMES_IN_FLIGHT]Vk_Frame, dev: Vk_Device) {
    _ = dev
    if frames == nil {
        return
    }
    frames^ = {}
}
