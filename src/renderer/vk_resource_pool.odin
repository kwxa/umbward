#+private package
package renderer

import "base:intrinsics"
import "umbward:resources"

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
    assert(pool != nil)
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

// Return the appropriate tag as a u8 for the given handle
@(private = "file")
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
