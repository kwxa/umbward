#+private package
package renderer

import vk "vendor:vulkan"

Vk_Buffer_State :: struct {
    stage:        vk.PipelineStageFlags2,
    access:       vk.AccessFlags2,
    queue_family: Vk_Queue_Family,
}

Vk_Buffer :: struct {}

Vk_Sampler :: struct {}

Vk_Bindless_Heap :: struct {}

Vk_Deletion_Queue :: struct {}

// TODO: implement buffer teardown
vk_buffer_destroy :: proc(dev: Vk_Device, gpu_alloc: ^Vk_Gpu_Allocator, buf: ^Vk_Buffer) {
    _ = dev
    _ = gpu_alloc
    if buf == nil {
        return
    }
    buf^ = {}
}

// TODO: implement global bindless descriptor heap
vk_bindless_heap_init :: proc(
    dev: Vk_Device,
    heap: ^Vk_Bindless_Heap,
    allocator := context.allocator,
) -> Error {
    _ = dev
    _ = heap
    _ = allocator
    return .None
}

// TODO: implement global bindless descriptor heap teardown
vk_bindless_heap_destroy :: proc(dev: Vk_Device, heap: ^Vk_Bindless_Heap) {
    _ = dev
    if heap == nil {
        return
    }
    heap^ = {}
}
