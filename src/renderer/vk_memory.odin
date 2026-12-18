#+private package
package renderer

Vk_Gpu_Allocator :: struct {}

Vk_Allocation :: struct {}

Vk_Staging_Ring :: struct {}

// TODO: implement GPU memory allocator
vk_gpu_allocator_init :: proc(
    dev: Vk_Device,
    gpu_alloc: ^Vk_Gpu_Allocator,
    allocator := context.allocator,
) -> Error {
    _ = dev
    _ = gpu_alloc
    _ = allocator
    return .None
}

// TODO: implement GPU memory allocator teardown
vk_gpu_allocator_destroy :: proc(dev: Vk_Device, gpu_alloc: ^Vk_Gpu_Allocator) {
    _ = dev
    if gpu_alloc == nil {
        return
    }
    gpu_alloc^ = {}
}
