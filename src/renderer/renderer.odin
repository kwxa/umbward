package renderer

import "core:mem"
import "umbward:surface"

Error :: enum u8 {
    None,
    Backend_Init_Failed,
    Device_Not_Found,
    Surface_Create_Failed,
    Swapchain_Failed,
    Display_Not_Found,
    Out_Of_Memory,
    Invalid_Resource,
    Shader_Create_Failed,
    Pipeline_Create_Failed,
    Command_Failed,
    Submit_Failed,
    Sync_Failed,
}

Renderer_Capabilities :: distinct Vk_Backend_Capabilities

Renderer_Desc :: struct {
    app_name:          string,
    validation_layers: bool, // Enable Vulkan validation layers
    preferred_surface: Maybe(surface.Handle), // Hint for picking a GPU that can present; nil for headless
}

Renderer :: struct {
    backend:   ^Vk_Backend,
    allocator: mem.Allocator,
}

Buffer_Address :: distinct u64
Bindless_Index :: distinct u32

// This can be thought of as a pool discriminator.
// It tells you which backing pool the `Handle` belongs to so that a `Handle` cannot
// belong to multiple pools at once.
@(private = "package")
Handle_Tag :: enum u8 {
    None     = 0, // Matches resources.INVALID_HANDLE
    Display  = 1,
    Texture  = 2,
    Buffer   = 3,
    Pipeline = 4,
}

// =============================================================================
// Lifecycle
// =============================================================================

create :: proc(desc: Renderer_Desc, allocator := context.allocator) -> (r: Renderer, err: Error) {
    backend, alloc_err := new(Vk_Backend, allocator)
    if alloc_err != .None {
        return {}, .Out_Of_Memory
    }

    if init_err := vk_backend_init(backend, desc, allocator); init_err != .None {
        free(backend, allocator)
        return {}, init_err
    }

    return Renderer{backend = backend, allocator = allocator}, .None
}

destroy :: proc(rend: ^Renderer) {
    if rend == nil || rend.backend == nil {
        return
    }

    vk_backend_destroy(rend.backend)
    free(rend.backend, rend.allocator)

    rend^ = {}
}


// =============================================================================
// Other
// =============================================================================

capabilities :: proc(r: Renderer) -> Renderer_Capabilities {
    ensure(r.backend != nil, "Renderer must be initialized")
    return Renderer_Capabilities(vk_backend_get_capabilities(r.backend^))
}

// Headless-safe
frame_begin :: proc(r: ^Renderer) -> Error {
    ensure(r != nil && r.backend != nil, "Renderer must be non-nil and initialized")
    return vk_frame_ring_begin_frame(&r.backend.frame_ring, r.backend.device)
}

// Finalize and present all displays acquired this frame.
// All acquired but untouched displays get cleared to black.
// The frame counter gets incremented by 1.
frame_end :: proc(r: ^Renderer) -> Error {
    ensure(r != nil && r.backend != nil, "Renderer must be non-nil and initialized")
    return vk_frame_ring_end_frame(&r.backend.frame_ring, r.backend.device, &r.backend.displays)
}

rgraph_is_complete :: proc(r: Renderer, token: RGraph_Sync_Token) -> bool {
    assert(r.backend != nil, "Renderer must be initialized")
    return vk_frame_ring_sync_is_complete(r.backend.frame_ring, r.backend.device, token)
}

rgraph_wait :: proc(r: Renderer, token: RGraph_Sync_Token) -> Error {
    ensure(r.backend != nil, "Renderer must be initialized")
    return vk_frame_ring_sync_wait(r.backend.frame_ring, r.backend.device, token)
}

wait_idle :: proc(r: ^Renderer) {
    ensure(r != nil && r.backend != nil, "Renderer must be non-nil and initialized")
    vk_device_wait_idle(r.backend.device)
}
