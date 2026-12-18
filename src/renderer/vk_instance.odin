#+private package
package renderer

import "core:log"
import "core:strings"
import "umbward:surface"
import vk "vendor:vulkan"

vk_device_instance_init :: proc(
    dev: ^Vk_Device,
    desc: Vk_Device_Desc,
) -> (
    validation_enabled: bool,
    err: Error,
) {
    // Only support Vulkan 1.3 or higher
    loader_version: u32 = vk.API_VERSION_1_0
    if vk.EnumerateInstanceVersion != nil {
        if vk.EnumerateInstanceVersion(&loader_version) != .SUCCESS {
            return false, .Backend_Init_Failed
        }
    }
    if loader_version < vk.API_VERSION_1_3 {
        log.error("Vulkan 1.3 or higher is required")
        return false, .Backend_Init_Failed
    }

    // Enumerate available instance extensions
    available_exts, ext_ok := vk_instance_available_extensions(context.temp_allocator)
    if !ext_ok {
        return false, .Backend_Init_Failed
    }
    extensions := make([dynamic]cstring, 0, 8, context.temp_allocator)
    layers := make([dynamic]cstring, 0, 2, context.temp_allocator)
    flags: vk.InstanceCreateFlags

    // Get surface extensions (skipped for headless)
    if surface.handle_is_valid(desc.preferred_surface) {
        platform_ext := vk_instance_surface_extension_name(desc.preferred_surface)
        if !vk_instance_has_extension(available_exts, vk.KHR_SURFACE_EXTENSION_NAME) ||
           !vk_instance_has_extension(available_exts, platform_ext) {
            log.errorf("Missing required Vulkan surface extension: %s", platform_ext)
            return false, .Surface_Create_Failed
        }
        append(&extensions, vk.KHR_SURFACE_EXTENSION_NAME)
        append(&extensions, platform_ext)
    }

    // Required for macOS (MoltenVK)
    when ODIN_OS == .Darwin {
        if vk_instance_has_extension(
            available_exts,
            vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME,
        ) {
            append(&extensions, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)
            flags += {.ENUMERATE_PORTABILITY_KHR}
        }
    }

    // Get validation layers
    if desc.validation_layers {
        available_layers, layer_ok := vk_instance_available_layers(context.temp_allocator)
        has_layer := layer_ok && vk_instance_has_layer(available_layers, VALIDATION_LAYER_NAME)
        has_debug := vk_instance_has_extension(available_exts, vk.EXT_DEBUG_UTILS_EXTENSION_NAME)

        if has_layer && has_debug {
            append(&layers, VALIDATION_LAYER_NAME)
            append(&extensions, vk.EXT_DEBUG_UTILS_EXTENSION_NAME)
            validation_enabled = true
        } else {
            log.warnf(
                "Vulkan validation requested, but layer or %s is unavailable",
                vk.EXT_DEBUG_UTILS_EXTENSION_NAME,
            )
        }
    }

    // Create vk.ApplicationInfo and vk.InstanceCreateInfo
    app_name := len(desc.app_name) > 0 ? desc.app_name : "Umbward"
    c_app_name := strings.clone_to_cstring(app_name, context.temp_allocator)
    app_info := vk.ApplicationInfo {
        sType              = .APPLICATION_INFO,
        pApplicationName   = c_app_name,
        applicationVersion = vk.MAKE_VERSION(0, 1, 0),
        pEngineName        = "Umbward",
        engineVersion      = vk.MAKE_VERSION(0, 1, 0),
        apiVersion         = vk.API_VERSION_1_3,
    }
    instance_info := vk.InstanceCreateInfo {
        sType                   = .INSTANCE_CREATE_INFO,
        flags                   = flags,
        pApplicationInfo        = &app_info,
        enabledLayerCount       = u32(len(layers)),
        ppEnabledLayerNames     = raw_data(layers),
        enabledExtensionCount   = u32(len(extensions)),
        ppEnabledExtensionNames = raw_data(extensions),
    }

    // Chain debug messenger create info to capture messages
    debug_ci: vk.DebugUtilsMessengerCreateInfoEXT
    if validation_enabled {
        debug_ci = vk_debug_messenger_create_info(&dev.debug_logger)
        instance_info.pNext = &debug_ci
    }

    // Create instance
    if res := vk.CreateInstance(&instance_info, nil, &dev.instance); res != .SUCCESS {
        log.errorf("vk.CreateInstance failed: %v", res)
        return false, .Backend_Init_Failed
    }

    vk.load_proc_addresses_instance(dev.instance)

    return validation_enabled, .None
}

@(private = "file")
vk_instance_surface_extension_name :: proc(h: surface.Handle) -> cstring {
    switch _ in h {
    case surface.Win32_Handle:
        return vk.KHR_WIN32_SURFACE_EXTENSION_NAME
    case surface.X11_Handle:
        return vk.KHR_XLIB_SURFACE_EXTENSION_NAME
    case surface.Wayland_Handle:
        return vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME
    case surface.Cocoa_Handle:
        return vk.EXT_METAL_SURFACE_EXTENSION_NAME
    }
    return nil
}

@(private = "file")
vk_instance_available_extensions :: proc(
    allocator := context.temp_allocator,
) -> (
    exts: []vk.ExtensionProperties,
    ok: bool,
) {
    count: u32
    if vk.EnumerateInstanceExtensionProperties(nil, &count, nil) != .SUCCESS {
        return nil, false
    }
    if count == 0 {
        return nil, true
    }
    exts = make([]vk.ExtensionProperties, count, allocator)
    if vk.EnumerateInstanceExtensionProperties(nil, &count, raw_data(exts)) != .SUCCESS {
        return nil, false
    }
    return exts, true
}

@(private = "file")
vk_instance_available_layers :: proc(
    allocator := context.temp_allocator,
) -> (
    layers: []vk.LayerProperties,
    ok: bool,
) {
    count: u32
    if vk.EnumerateInstanceLayerProperties(&count, nil) != .SUCCESS {
        return nil, false
    }
    if count == 0 {
        return nil, true
    }
    layers = make([]vk.LayerProperties, count, allocator)
    if vk.EnumerateInstanceLayerProperties(&count, raw_data(layers)) != .SUCCESS {
        return nil, false
    }
    return layers, true
}

@(private = "file")
vk_instance_has_extension :: proc(available: []vk.ExtensionProperties, name: cstring) -> bool {
    for &ext in available {
        if cstring(&ext.extensionName[0]) == name {
            return true
        }
    }
    return false
}

@(private = "file")
vk_instance_has_layer :: proc(available: []vk.LayerProperties, name: cstring) -> bool {
    for &layer in available {
        if cstring(&layer.layerName[0]) == name {
            return true
        }
    }
    return false
}
