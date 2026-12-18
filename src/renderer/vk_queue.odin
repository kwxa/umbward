#+private package
package renderer

import vk "vendor:vulkan"

Vk_Queue_Kind :: enum {
    Graphics,
    Compute,
    Transfer,
    Present,
}

Vk_Queue_Family :: distinct u32

Vk_Queue :: struct {
    handle:       vk.Queue,
    family:       Vk_Queue_Family,
    family_props: vk.QueueFamilyProperties,
}
