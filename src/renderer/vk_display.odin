#+private package
package renderer

import "core:log"
import "core:mem"
import "umbward:resources"
import "umbward:surface"
import vk "vendor:vulkan"

Vk_Display_Acquire_Status :: enum u8 {
    Ok,
    Suboptimal, // Acquired and valid; swapchain should be marked for recreation next frame
    Minimized, // Window extent is 0x0; skip rendering to the display for the current frame
    Out_Of_Date, // Still out of date after one recreate attempt; skip rendering the current frame
}

Vk_Display_Present_Status :: enum u8 {
    Ok,
    Needs_Recreate, // Out of date or suboptimal; swapchain should be marked for recreation next frame
}

Vk_Display :: struct {
    allocator:              mem.Allocator,
    surface:                vk.SurfaceKHR,
    swapchain:              Vk_Swapchain,
    format:                 resources.Texture_Format, // Valid even when minimized (when `swapchain.handle == 0`)
    present_mode:           Present_Mode,
    requested_extent:       vk.Extent2D,
    texture_available_sems: [MAX_FRAMES_IN_FLIGHT]vk.Semaphore,
    needs_recreate:         bool,
}

vk_display_init :: proc(
    disp: ^Vk_Display,
    dev: Vk_Device,
    desc: Display_Desc,
    allocator := context.allocator,
) -> (
    err: Error,
) {
    assert(disp != nil, "disp must be non-nil")
    assert(
        dev.instance != nil && dev.physical != nil && dev.logical != nil,
        "Vk_Device must be initialized before creating a display",
    )
    if !surface.handle_is_valid(desc.surface) {
        log.error("Cannot initialize display: invalid surface handle")
        return .Surface_Create_Failed
    }

    // Retrieve present queue
    present_queue, has_present := dev.queues[.Present].?
    if !has_present {
        log.error("Cannot initialize display: device has no present queue (headless mode)")
        return .Swapchain_Failed
    }
    assert(present_queue.handle != nil, "Present queue handle must be non-nil")

    // Create display
    defer if err != .None {
        vk_display_destroy(disp, dev)
    }
    disp^ = {
        allocator = allocator,
        surface = vk_surface_create(dev.instance, desc.surface) or_return,
        present_mode = desc.present_mode,
        requested_extent = {width = desc.width, height = desc.height},
    }

    // Validate present support on the surface
    present_supported: b32
    if vk.GetPhysicalDeviceSurfaceSupportKHR(
           dev.physical,
           u32(present_queue.family),
           disp.surface,
           &present_supported,
       ) !=
           .SUCCESS ||
       !bool(present_supported) {
        log.error("Present queue family does not support presentation on the display surface")
        return .Swapchain_Failed
    }

    // Create `texture_available_sem` for each frame
    sem_ci := vk.SemaphoreCreateInfo {
        sType = .SEMAPHORE_CREATE_INFO,
    }
    for &sem in disp.texture_available_sems {
        if res := vk.CreateSemaphore(dev.logical, &sem_ci, nil, &sem); res != .SUCCESS {
            log.errorf("vk.CreateSemaphore (texture_available) failed: %v", res)
            return .Out_Of_Memory
        }
    }

    // Initialize swapchain for display
    vk_display_recreate_swapchain(disp, dev) or_return

    return .None
}

// This function is safe to call when `Vk_Display` is nil/partial/zero state
vk_display_destroy :: proc(disp: ^Vk_Display, dev: Vk_Device) {
    if disp == nil {
        return
    }

    vk_device_wait_idle(dev)
    vk_swapchain_destroy(&disp.swapchain, dev, disp.allocator)

    if dev.logical != nil && vk.DestroySemaphore != nil {
        for &sem in disp.texture_available_sems {
            if sem != 0 {
                vk.DestroySemaphore(dev.logical, sem, nil)
                sem = 0
            }
        }
    }

    vk_surface_destroy(&disp.surface, dev.instance)

    disp^ = {}
}

// Schedule a swapchain recreation on the next acquire
vk_display_resize :: proc(disp: ^Vk_Display, width, height: u32) {
    assert(disp != nil, "disp must be non-nil")
    requested_extent := vk.Extent2D {
        width  = width,
        height = height,
    }
    if disp.requested_extent == requested_extent &&
       disp.swapchain.extent == requested_extent &&
       disp.swapchain.handle != 0 &&
       !disp.needs_recreate {
        return
    }
    disp.requested_extent = requested_extent
    disp.needs_recreate = true
}

// Acquire the next presentable texture for `frame_slot`
vk_display_acquire :: proc(
    disp: ^Vk_Display,
    dev: Vk_Device,
    frame_slot: u32,
) -> (
    status: Vk_Display_Acquire_Status,
    err: Error,
) {
    assert(disp != nil, "disp must be non-nil")
    assert(dev.physical != nil, "dev.physical must be non-nil")
    assert(dev.logical != nil, "dev.logical must be non-nil")
    assert(disp.surface != 0, "disp.surface must be valid")
    assert(frame_slot < MAX_FRAMES_IN_FLIGHT, "frame_slot out of range")
    if disp.swapchain.acquired_idx != nil {
        log.error("vk_display_acquire called while a display texture is already acquired")
        return .Out_Of_Date, .Invalid_Resource
    }

    // Recreate swapchain if necessary
    if disp.swapchain.handle == 0 || disp.needs_recreate {
        if recreate_err := vk_display_recreate_swapchain(disp, dev); recreate_err != .None {
            return .Out_Of_Date, recreate_err
        }
        if disp.swapchain.handle == 0 {
            return .Minimized, .None
        }
    }

    acquire_sem := disp.texture_available_sems[frame_slot]
    for attempt in 0 ..< 2 {
        texture_idx: u32
        res := vk.AcquireNextImageKHR(
            dev.logical,
            disp.swapchain.handle,
            max(u64),
            acquire_sem,
            0,
            &texture_idx,
        )

        #partial switch res {
        case .SUCCESS:
            disp.swapchain.acquired_idx = texture_idx
            return .Ok, .None

        case .SUBOPTIMAL_KHR:
            disp.swapchain.acquired_idx = texture_idx
            disp.needs_recreate = true
            return .Suboptimal, .None

        case .ERROR_OUT_OF_DATE_KHR:
            // Texture was not acquired, and `acquire_sem` was not signaled, so recreate and retry once
            disp.needs_recreate = true
            if attempt == 0 {
                if recreate_err := vk_display_recreate_swapchain(disp, dev);
                   recreate_err != .None {
                    return .Out_Of_Date, recreate_err
                }
                if disp.swapchain.handle == 0 {
                    return .Minimized, .None
                }
                continue
            }
            return .Out_Of_Date, .None

        case:
            log.errorf("vk.AcquireNextImageKHR failed: %v", res)
            return .Out_Of_Date, .Swapchain_Failed
        }
    }

    return .Out_Of_Date, .None
}

// Present the currently acquired display texture after its `render_finished` semaphore is signaled
vk_display_present :: proc(
    disp: ^Vk_Display,
    dev: Vk_Device,
) -> (
    status: Vk_Display_Present_Status,
    err: Error,
) {
    assert(disp != nil, "disp must be non-nil")
    assert(dev.logical != nil, "dev.logical must be non-nil")
    if disp.swapchain.handle == 0 {
        return .Needs_Recreate, .Invalid_Resource
    }

    // Check if a texture has been acquired for the display
    acquired_idx, has_acquired := disp.swapchain.acquired_idx.?
    if !has_acquired || int(acquired_idx) >= len(disp.swapchain.textures) {
        log.error("Cannot present display: no display texture acquired")
        return .Needs_Recreate, .Swapchain_Failed
    }

    // Get presentation queue
    present_queue, has_present := dev.queues[.Present].?
    if !has_present {
        return .Needs_Recreate, .Swapchain_Failed
    }
    assert(present_queue.handle != nil, "Present queue handle must be non-nil")

    // Get acquired texture
    tex := &disp.swapchain.textures[acquired_idx]

    // Make explicit copies to be passed into present info (just in case)
    wait_sem := tex.render_finished
    sc_handle := disp.swapchain.handle
    tex_idx := acquired_idx

    // Reset texture acquisition state
    disp.swapchain.acquired_idx = nil
    tex.texture.state.stage = {}
    tex.texture.state.access = {}

    // Present the texture
    present_info := vk.PresentInfoKHR {
        sType              = .PRESENT_INFO_KHR,
        waitSemaphoreCount = 1,
        pWaitSemaphores    = &wait_sem,
        swapchainCount     = 1,
        pSwapchains        = &sc_handle,
        pImageIndices      = &tex_idx,
    }
    res := vk.QueuePresentKHR(present_queue.handle, &present_info)
    #partial switch res {
    case .SUCCESS:
        if disp.needs_recreate {
            return .Needs_Recreate, .None
        }
        return .Ok, .None

    case .SUBOPTIMAL_KHR, .ERROR_OUT_OF_DATE_KHR:
        disp.needs_recreate = true
        return .Needs_Recreate, .None

    case:
        log.errorf("vk.QueuePresentKHR failed: %v", res)
        disp.needs_recreate = true
        return .Needs_Recreate, .Swapchain_Failed
    }
}

// Return the currently acquired texture or nil if the display is minimized or the texture has not been acquired
vk_display_get_current_texture :: proc(disp: ^Vk_Display) -> (tex: ^Vk_Texture, ok: bool) {
    assert(disp != nil, "disp must be non-nil")
    acquired_idx, has_acquired := disp.swapchain.acquired_idx.?
    if !has_acquired || int(acquired_idx) >= len(disp.swapchain.textures) {
        return nil, false
    }
    return &disp.swapchain.textures[acquired_idx].texture, true
}

// Return the semaphore that the submit writing to `disp` must wait on before accessing the acquired texture
vk_display_get_acquire_semaphore :: proc(
    disp: Vk_Display,
    frame_slot: u32,
) -> (
    sem: vk.Semaphore,
    ok: bool,
) {
    assert(frame_slot < MAX_FRAMES_IN_FLIGHT, "frame_slot out of range")
    if disp.swapchain.acquired_idx == nil {
        return 0, false
    }
    return disp.texture_available_sems[frame_slot], true
}

// Return the semaphore that the submit writing to `disp` must signal before the display texture can be presented
vk_display_get_present_semaphore :: proc(disp: Vk_Display) -> (sem: vk.Semaphore, ok: bool) {
    acquired_idx, has_acquired := disp.swapchain.acquired_idx.?
    if !has_acquired || int(acquired_idx) >= len(disp.swapchain.textures) {
        return 0, false
    }
    return disp.swapchain.textures[acquired_idx].render_finished, true
}

vk_surface_create :: proc(
    instance: vk.Instance,
    handle: surface.Handle,
) -> (
    vk_surface: vk.SurfaceKHR,
    err: Error,
) {
    assert(instance != nil, "vk.Instance must be non-nil")
    if !surface.handle_is_valid(handle) {
        log.error("Cannot create Vulkan surface: invalid surface handle")
        return 0, .Surface_Create_Failed
    }

    res: vk.Result
    switch h in handle {
    case surface.Win32_Handle:
        if vk.CreateWin32SurfaceKHR == nil {
            log.error("vk.CreateWin32SurfaceKHR proc not loaded")
            return 0, .Surface_Create_Failed
        }
        ci := vk.Win32SurfaceCreateInfoKHR {
            sType     = .WIN32_SURFACE_CREATE_INFO_KHR,
            hinstance = vk.HINSTANCE(h.hinstance),
            hwnd      = vk.HWND(h.hwnd),
        }
        res = vk.CreateWin32SurfaceKHR(instance, &ci, nil, &vk_surface)
    case surface.X11_Handle:
        if vk.CreateXlibSurfaceKHR == nil {
            log.error("vk.CreateXlibSurfaceKHR proc not loaded")
            return 0, .Surface_Create_Failed
        }
        ci := vk.XlibSurfaceCreateInfoKHR {
            sType  = .XLIB_SURFACE_CREATE_INFO_KHR,
            dpy    = (^vk.XlibDisplay)(h.display),
            window = vk.XlibWindow(h.window),
        }
        res = vk.CreateXlibSurfaceKHR(instance, &ci, nil, &vk_surface)
    case surface.Wayland_Handle:
        if vk.CreateWaylandSurfaceKHR == nil {
            log.error("vk.CreateWaylandSurfaceKHR proc not loaded")
            return 0, .Surface_Create_Failed
        }
        ci := vk.WaylandSurfaceCreateInfoKHR {
            sType   = .WAYLAND_SURFACE_CREATE_INFO_KHR,
            display = (^vk.wl_display)(h.display),
            surface = (^vk.wl_surface)(h.surface),
        }
        res = vk.CreateWaylandSurfaceKHR(instance, &ci, nil, &vk_surface)
    case surface.Cocoa_Handle:
        if vk.CreateMetalSurfaceEXT == nil {
            log.error("vk.CreateMetalSurfaceEXT proc not loaded")
            return 0, .Surface_Create_Failed
        }
        ci := vk.MetalSurfaceCreateInfoEXT {
            sType  = .METAL_SURFACE_CREATE_INFO_EXT,
            pLayer = (^vk.CAMetalLayer)(h.metal_layer),
        }
        res = vk.CreateMetalSurfaceEXT(instance, &ci, nil, &vk_surface)
    case:
        return 0, .Surface_Create_Failed
    }

    if res != .SUCCESS {
        log.errorf("Failed to create Vulkan surface: %v", res)
        return 0, .Surface_Create_Failed
    }

    return vk_surface, .None
}

vk_surface_destroy :: proc(vk_surface: ^vk.SurfaceKHR, instance: vk.Instance) {
    if instance == nil || vk_surface == nil || vk_surface^ == 0 {
        return
    }
    if vk.DestroySurfaceKHR != nil {
        vk.DestroySurfaceKHR(instance, vk_surface^, nil)
    }
    vk_surface^ = 0
}

@(private = "file")
vk_display_recreate_swapchain :: proc(disp: ^Vk_Display, dev: Vk_Device) -> (err: Error) {
    assert(disp != nil, "disp must be non-nil")
    disp.needs_recreate = true
    format := vk_swapchain_recreate(
        &disp.swapchain,
        dev,
        {
            surface = disp.surface,
            requested_extent = disp.requested_extent,
            present_mode = disp.present_mode,
        },
        disp.allocator,
    ) or_return

    disp.format = format
    disp.needs_recreate = disp.swapchain.handle == 0
    return .None
}
