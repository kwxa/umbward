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
vk_buffer_destroy :: proc(buf: ^Vk_Buffer, dev: Vk_Device, gpu_alloc: ^Vk_Gpu_Allocator) {
    _ = dev
    _ = gpu_alloc
    if buf == nil {
        return
    }
    buf^ = {}
}

// TODO: implement global bindless descriptor heap
vk_bindless_heap_init :: proc(
    heap: ^Vk_Bindless_Heap,
    dev: Vk_Device,
    allocator := context.allocator,
) -> Error {
    assert(heap != nil, "heap must be non-nil")
    assert(dev.logical != nil, "dev.logical must be non-nil")
    _ = allocator
    return .None
}

// TODO: implement global bindless descriptor heap teardown
vk_bindless_heap_destroy :: proc(heap: ^Vk_Bindless_Heap, dev: Vk_Device) {
    _ = dev
    if heap == nil {
        return
    }
    heap^ = {}
}
