#+private package
package renderer

Vk_Gpu_Allocator :: struct {}

Vk_Allocation :: struct {}

Vk_Staging_Ring :: struct {}

// TODO: implement GPU memory allocator
vk_gpu_allocator_init :: proc(
    gpu_alloc: ^Vk_Gpu_Allocator,
    dev: Vk_Device,
    allocator := context.allocator,
) -> Error {
    assert(gpu_alloc != nil, "gpu_alloc must be non-nil")
    assert(dev.physical != nil && dev.logical != nil, "Vk_Device must be initialized")
    _ = allocator
    return .None
}

// TODO: implement GPU memory allocator teardown
vk_gpu_allocator_destroy :: proc(gpu_alloc: ^Vk_Gpu_Allocator, dev: Vk_Device) {
    _ = dev
    if gpu_alloc == nil {
        return
    }
    gpu_alloc^ = {}
}
