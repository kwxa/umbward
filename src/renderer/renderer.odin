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

Renderer_Desc :: struct {
    app_name:          string,
    validation_layers: bool, // Enable Vulkan validation layers
    preferred_surface: surface.Handle, // Optional: hint for picking a GPU that can present; nil for headless
    allocator:         mem.Allocator, // Defaults to context.allocator if nil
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

create :: proc(desc: Renderer_Desc) -> (r: Renderer, err: Error) {
    allocator := desc.allocator.procedure != nil ? desc.allocator : context.allocator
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

wait_idle :: proc(rend: ^Renderer) {
    ensure(rend != nil && rend.backend != nil, "Renderer must be non-nil and initialized")
    vk_device_wait_idle(rend.backend.device)
}
