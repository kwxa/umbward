package renderer

import "umbward:resources"
import "umbward:surface"

Display :: distinct resources.Handle

Present_Mode :: enum u8 {
    Fifo, // VSync (always supported)
    Mailbox, // Low-latency triple-buffered (falls back to Fifo)
    Immediate, // Uncapped (may cause tearing)
}

Display_Desc :: struct {
    surface:      surface.Handle,
    width:        u32,
    height:       u32,
    present_mode: Present_Mode,
}

display_create :: proc(r: ^Renderer, desc: Display_Desc) -> (disp: Display, err: Error) {
    ensure(r != nil && r.backend != nil, "Renderer must be non-nil and initialized")

    disp_handle, vk_disp := vk_resource_pool_emplace(&r.backend.displays) or_return

    if init_err := vk_display_init(vk_disp, r.backend.device, desc, r.backend.allocator);
       init_err != .None {
        _, remove_ok := resources.slot_map_remove(&r.backend.displays, disp_handle)
        // Removal should always succeed since we emplaced the display into the slot map
        assert(remove_ok, "Failed to remove possibly corrupt display")
        return {}, init_err
    }

    return disp_handle, .None
}

display_destroy :: proc(r: ^Renderer, disp: Display) {
    if r == nil || r.backend == nil {
        return
    }

    if vk_disp, ok := resources.slot_map_remove(&r.backend.displays, disp); ok {
        vk_display_destroy(&vk_disp, r.backend.device)
    }
}

display_resize :: proc(r: ^Renderer, disp: Display, width, height: u32) {
    ensure(r != nil && r.backend != nil, "Renderer must be non-nil and initialized")

    if vk_disp, ok := vk_backend_get_display(r.backend, disp); ok {
        vk_display_resize(vk_disp, width, height)
    }
}

/*
Return a stable `resources.Texture` proxy handle representing `disp`'s swapchain
backbuffer so the display can be passed into rendergraph passes and other
texture-accepting APIs uniformly alongside regular GPU textures.

The returned handle remains valid across frames and swapchain resizes,
resolving internally into whichever swapchain image is acquired for the current frame.

Inputs:
- disp (`Display`): Display handle to expose as a texture

Returns:
- tex (`Texture`): Display-backed texture proxy handle, or `{}` if `disp` is invalid or not Display-tagged
- ok (`bool`): `true` if `disp` has a non-zero generation and carries `Handle_Tag.Display`; `false` otherwise
*/
display_get_texture :: proc(disp: Display) -> (tex: resources.Texture, ok: bool) {
    h := resources.Handle(disp)
    if h.gen == 0 || h.tag != u8(Handle_Tag.Display) {
        return {}, false
    }

    return resources.Texture(disp), true
}

display_get_format :: proc(
    r: Renderer,
    disp: Display,
) -> (
    fmt: resources.Texture_Format,
    ok: bool,
) {
    assert(r.backend != nil, "Renderer must be initialized")

    if vk_disp, get_ok := vk_backend_get_display(r.backend, disp); get_ok {
        return vk_disp.format, true
    }

    return .Undefined, false
}

display_get_extent :: proc(r: Renderer, disp: Display) -> (width, height: u32, ok: bool) {
    assert(r.backend != nil, "Renderer must be initialized")

    if vk_disp, get_ok := vk_backend_get_display(r.backend, disp); get_ok {
        return vk_disp.swapchain.extent.width, vk_disp.swapchain.extent.height, true
    }

    return 0, 0, false
}

/*
Report whether `handle` is a Display-backed swapchain proxy returned by `display_get_texture`
rather than a regular texture from the texture pool.

Checks only the `handle`'s `Handle_Tag` bits and does NOT validate pool liveness.

Inputs:
- handle (`Texture`): Texture handle to inspect

Returns:
- (`bool`): `true` if `handle` carries `Handle_Tag.Display`; `false` otherwise
*/
@(private = "package")
texture_is_display_backed :: proc(handle: resources.Texture) -> bool {
    return resources.Handle(handle).tag == u8(Handle_Tag.Display)
}
