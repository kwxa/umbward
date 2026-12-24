#+private package
package renderer

import "core:log"
import "core:mem"
import "umbward:resources"
import vk "vendor:vulkan"

Vk_Swapchain_Desc :: struct {
    surface:          vk.SurfaceKHR,
    requested_extent: vk.Extent2D,
    present_mode:     Present_Mode,
}

Vk_Swapchain_Texture :: struct {
    texture:         Vk_Texture,
    render_finished: vk.Semaphore,
}

Vk_Swapchain :: struct {
    handle:       vk.SwapchainKHR,
    extent:       vk.Extent2D,
    textures:     []Vk_Swapchain_Texture,
    acquired_idx: Maybe(u32),
}

// Create or recreate a swapchain in place.
// This function is safe to call on both a zero-initialized and live `Vk_Swapchain`.
// Always returns the selected `format` on success, even when the surface is minimized,
// in which case `sc` is cleanly zeroed-out to `{}` with `err == .None`.
vk_swapchain_recreate :: proc(
    sc: ^Vk_Swapchain,
    dev: Vk_Device,
    desc: Vk_Swapchain_Desc,
    allocator := context.allocator,
) -> (
    format: resources.Texture_Format,
    err: Error,
) {
    assert(sc != nil, "sc must be non-nil")
    assert(
        dev.physical != nil && dev.logical != nil,
        "Vk_Device must be initialized before creating a swapchain",
    )
    if desc.surface == 0 {
        return .Undefined, .Invalid_Resource
    }

    _, has_graphics := dev.queues[.Graphics].?
    _, has_present := dev.queues[.Present].?
    if !has_graphics || !has_present {
        log.error("Cannot create swapchain: device lacks graphics or present queue")
        return .Undefined, .Swapchain_Failed
    }

    // Query surface capabilities
    caps: vk.SurfaceCapabilitiesKHR
    if res := vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(dev.physical, desc.surface, &caps);
       res != .SUCCESS {
        log.errorf("vk.GetPhysicalDeviceSurfaceCapabilitiesKHR failed: %v", res)
        return .Undefined, .Swapchain_Failed
    }

    // Choose surface format
    formats, format_ok := vk_swapchain_surface_formats(
        dev.physical,
        desc.surface,
        context.temp_allocator,
    )
    if !format_ok {
        log.error("vk_swapchain_surface_formats failed")
        return .Undefined, .Swapchain_Failed
    }
    surf_format, tex_format, chosen_ok := vk_swapchain_choose_surface_format(formats)
    if !chosen_ok {
        log.error("No supported Vulkan surface format maps to resources.Texture_Format")
        return .Undefined, .Swapchain_Failed
    }

    // Choose present mode
    modes, mode_ok := vk_swapchain_present_modes(
        dev.physical,
        desc.surface,
        context.temp_allocator,
    )
    if !mode_ok {
        log.error("vk_swapchain_present_modes failed")
        return .Undefined, .Swapchain_Failed
    }
    mode := vk_swapchain_choose_present_mode(modes, desc.present_mode)
    extent := vk_swapchain_choose_extent(caps, desc.requested_extent)

    // Choose swapchain texture usage
    img_usage, tex_usage, usage_ok := vk_swapchain_choose_usage(caps.supportedUsageFlags)
    if !usage_ok {
        log.error("Surface does not support COLOR_ATTACHMENT usage")
        return .Undefined, .Swapchain_Failed
    }

    // Choose composite alpha mode
    composite_alpha, alpha_ok := vk_swapchain_choose_composite_alpha(caps.supportedCompositeAlpha)
    if !alpha_ok {
        log.error("Surface has no supported composite alpha mode")
        return .Undefined, .Swapchain_Failed
    }

    // Ensure the GPU is finished with the old swapchain before tearing down
    // views and semaphores.
    // TODO: Retire old swapchain via `Vk_Deletion_Queue`
    if sc.handle != 0 {
        vk_device_wait_idle(dev)
    }

    // Tear down old texture views and render_finished semaphores,
    // keeping `old_handle` alive until the end of this scope to pass into `vk.CreateSwapchainKHR`.
    old_handle := sc.handle
    sc.handle = 0
    vk_swapchain_destroy_textures(sc, dev, allocator)
    defer if old_handle != 0 && vk.DestroySwapchainKHR != nil {
        vk.DestroySwapchainKHR(dev.logical, old_handle, nil)
    }

    // Handle minimized window by zeroing out `sc`.
    if extent.width == 0 || extent.height == 0 {
        sc^ = {}
        return tex_format, .None
    }

    defer if err != .None {
        vk_swapchain_destroy(sc, dev, allocator)
    }

    // Initialize swapchain create info
    min_image_count := max(caps.minImageCount + 1, u32(MAX_FRAMES_IN_FLIGHT))
    if caps.maxImageCount > 0 && min_image_count > caps.maxImageCount {
        min_image_count = caps.maxImageCount
    }
    swapchain_ci := vk.SwapchainCreateInfoKHR {
        sType            = .SWAPCHAIN_CREATE_INFO_KHR,
        surface          = desc.surface,
        minImageCount    = min_image_count,
        imageFormat      = surf_format.format,
        imageColorSpace  = surf_format.colorSpace,
        imageExtent      = extent,
        imageArrayLayers = 1,
        imageUsage       = img_usage,
        imageSharingMode = .EXCLUSIVE,
        preTransform     = caps.currentTransform,
        compositeAlpha   = composite_alpha,
        presentMode      = mode,
        clipped          = true,
        oldSwapchain     = old_handle,
    }

    // Create swapchain
    if res := vk.CreateSwapchainKHR(dev.logical, &swapchain_ci, nil, &sc.handle); res != .SUCCESS {
        log.errorf("vk.CreateSwapchainKHR failed: %v", res)
        return .Undefined, .Swapchain_Failed
    }
    sc.extent = extent
    sc.acquired_idx = nil

    // Retrieve raw Vulkan swapchain images
    img_count: u32
    if res := vk.GetSwapchainImagesKHR(dev.logical, sc.handle, &img_count, nil);
       res != .SUCCESS || img_count == 0 {
        log.errorf("vk.GetSwapchainImagesKHR failed to retrieve image count: %v", res)
        return .Undefined, .Swapchain_Failed
    }
    imgs := make([]vk.Image, img_count, context.temp_allocator)
    if res := vk.GetSwapchainImagesKHR(dev.logical, sc.handle, &img_count, raw_data(imgs));
       res != .SUCCESS {
        log.errorf("vk.GetSwapchainImagesKHR failed to retrieve images: %v", res)
        return .Undefined, .Swapchain_Failed
    }

    // Wrap each Vulkan swapchain image in a `Vk_Texture` paired with a present semaphore
    textures, alloc_err := make([]Vk_Swapchain_Texture, img_count, allocator)
    if alloc_err != .None {
        return .Undefined, .Out_Of_Memory
    }
    sc.textures = textures
    sem_ci := vk.SemaphoreCreateInfo {
        sType = .SEMAPHORE_CREATE_INFO,
    }
    for img, i in imgs {
        slot := &sc.textures[i]
        vk_texture_init_external(
            &slot.texture,
            dev,
            img,
            surf_format.format,
            extent.width,
            extent.height,
            tex_usage,
            allocator,
        ) or_return

        if res := vk.CreateSemaphore(dev.logical, &sem_ci, nil, &slot.render_finished);
           res != .SUCCESS {
            log.errorf("vk.CreateSemaphore (render_finished) failed: %v", res)
            return .Undefined, .Out_Of_Memory
        }
    }

    return tex_format, .None
}

// Caller must ensure the GPU is no longer using this swapchain.
// This function is safe to call on a nil/partial/zero state swapchain.
vk_swapchain_destroy :: proc(sc: ^Vk_Swapchain, dev: Vk_Device, allocator := context.allocator) {
    if sc == nil {
        return
    }

    vk_swapchain_destroy_textures(sc, dev, allocator)

    if dev.logical != nil && sc.handle != 0 && vk.DestroySwapchainKHR != nil {
        vk.DestroySwapchainKHR(dev.logical, sc.handle, nil)
    }

    sc^ = {}
}

// =============================================================================
// Helpers
// =============================================================================

@(private = "file")
vk_swapchain_destroy_textures :: proc(
    sc: ^Vk_Swapchain,
    dev: Vk_Device,
    allocator: mem.Allocator,
) {
    assert(sc != nil, "sc must be non-nil")
    if sc.textures != nil {
        for &tex in sc.textures {
            // Destroy texture
            vk_texture_destroy(&tex.texture, dev, nil)
            // Destroy semaphore
            if dev.logical != nil && tex.render_finished != 0 && vk.DestroySemaphore != nil {
                vk.DestroySemaphore(dev.logical, tex.render_finished, nil)
                tex.render_finished = 0
            }
        }
        delete(sc.textures, allocator)
        sc.textures = nil
    }
    sc.acquired_idx = nil
}

@(private = "file")
vk_swapchain_surface_formats :: proc(
    physical: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    allocator := context.temp_allocator,
) -> (
    formats: []vk.SurfaceFormatKHR,
    ok: bool,
) {
    assert(physical != nil, "physical must be non-nil")
    count: u32
    if vk.GetPhysicalDeviceSurfaceFormatsKHR(physical, surface, &count, nil) != .SUCCESS ||
       count == 0 {
        return nil, false
    }
    formats = make([]vk.SurfaceFormatKHR, count, allocator)
    if vk.GetPhysicalDeviceSurfaceFormatsKHR(physical, surface, &count, raw_data(formats)) !=
       .SUCCESS {
        return nil, false
    }
    return formats, true
}

@(private = "file")
vk_swapchain_present_modes :: proc(
    physical: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    allocator := context.temp_allocator,
) -> (
    modes: []vk.PresentModeKHR,
    ok: bool,
) {
    assert(physical != nil, "physical must be non-nil")
    count: u32
    if vk.GetPhysicalDeviceSurfacePresentModesKHR(physical, surface, &count, nil) != .SUCCESS ||
       count == 0 {
        return nil, false
    }
    modes = make([]vk.PresentModeKHR, count, allocator)
    if vk.GetPhysicalDeviceSurfacePresentModesKHR(physical, surface, &count, raw_data(modes)) !=
       .SUCCESS {
        return nil, false
    }
    return modes, true
}

@(private = "file")
vk_swapchain_choose_surface_format :: proc(
    formats: []vk.SurfaceFormatKHR,
) -> (
    surf_format: vk.SurfaceFormatKHR,
    tex_format: resources.Texture_Format,
    ok: bool,
) {
    PREFERRED :: [?]vk.Format{.B8G8R8A8_SRGB, .R8G8B8A8_SRGB, .B8G8R8A8_UNORM, .R8G8B8A8_UNORM}
    for preferred in PREFERRED {
        for fmt in formats {
            if fmt.format == preferred && fmt.colorSpace == .SRGB_NONLINEAR {
                return fmt, vk_texture_format_from_vk(fmt.format), true
            }
        }
    }

    // Choose the first format representable by `resources.Texture_Format` as fallback (prefer sRGB color space)
    fallback_surf: vk.SurfaceFormatKHR
    fallback_tex := resources.Texture_Format.Undefined
    for candidate_surf in formats {
        candidate_tex := vk_texture_format_from_vk(candidate_surf.format)
        if candidate_tex == .Undefined {
            continue
        }
        // Prefer sRGB color space
        if candidate_surf.colorSpace == .SRGB_NONLINEAR {
            return candidate_surf, candidate_tex, true
        }
        // Assign fallback anyways
        if fallback_tex == .Undefined {
            fallback_surf = candidate_surf
            fallback_tex = candidate_tex
        }
    }

    if fallback_tex != .Undefined {
        return fallback_surf, fallback_tex, true
    }
    return {}, .Undefined, false
}

@(private = "file")
vk_swapchain_choose_present_mode :: proc(
    available: []vk.PresentModeKHR,
    requested: Present_Mode,
) -> vk.PresentModeKHR {
    desired: vk.PresentModeKHR
    switch requested {
    case .Fifo:
        // FIFO is guaranteed, so early return
        return .FIFO
    case .Mailbox:
        desired = .MAILBOX
    case .Immediate:
        desired = .IMMEDIATE
    }

    for mode in available {
        if mode == desired {
            return mode
        }
    }

    // FIFO is guaranteed
    return .FIFO
}

// Choose a swapchain image extent from surface capabilities and requested window size.
// Uses the surface's fixed `currentExtent` when defined.
// Clamps `requested` to the surface's supported bounds if `currentExtent` is undefined.
// Returns `{0, 0}` when the surface or requested size is minimized.
@(private = "file")
vk_swapchain_choose_extent :: proc(
    caps: vk.SurfaceCapabilitiesKHR,
    requested: vk.Extent2D,
) -> vk.Extent2D {
    if caps.currentExtent.width != max(u32) && caps.currentExtent.height != max(u32) {
        return caps.currentExtent
    }
    // Minimized case
    if requested.width == 0 || requested.height == 0 {
        return {}
    }
    return {
        width = clamp(requested.width, caps.minImageExtent.width, caps.maxImageExtent.width),
        height = clamp(requested.height, caps.minImageExtent.height, caps.maxImageExtent.height),
    }
}

// Get the appropriate usage flags for the to-be-created swapchain images
@(private = "file")
vk_swapchain_choose_usage :: proc(
    supported: vk.ImageUsageFlags,
) -> (
    img_usage: vk.ImageUsageFlags,
    tex_usage: resources.Texture_Usage_Flags,
    ok: bool,
) {
    // If swapchain image does not support being a color attachment, just give up
    if .COLOR_ATTACHMENT not_in supported {
        return {}, {}, false
    }
    img_usage += {.COLOR_ATTACHMENT}
    tex_usage += {.Color_Target}

    if .TRANSFER_DST in supported {
        img_usage += {.TRANSFER_DST}
        tex_usage += {.Transfer_Dst}
    }
    if .TRANSFER_SRC in supported {
        img_usage += {.TRANSFER_SRC}
        tex_usage += {.Transfer_Src}
    }
    return img_usage, tex_usage, true
}

// Select the first supported composite alpha mode from a candidate list.
// For a swapchain, .OPAQUE is highest priority.
@(private = "file")
vk_swapchain_choose_composite_alpha :: proc(
    supported: vk.CompositeAlphaFlagsKHR,
) -> (
    flags: vk.CompositeAlphaFlagsKHR,
    ok: bool,
) {
    // Ordered (`.OPAQUE` .. `.INHERIT`)
    CANDIDATES :: [?]vk.CompositeAlphaFlagKHR{.OPAQUE, .PRE_MULTIPLIED, .POST_MULTIPLIED, .INHERIT}
    for flag in CANDIDATES {
        if flag in supported {
            return {flag}, true
        }
    }
    return {}, false
}
