#+private package
package renderer

import "base:intrinsics"
import "core:dynlib"
import "core:log"
import "core:os"
import "umbward:surface"
import vk "vendor:vulkan"

VALIDATION_LAYER_NAME :: "VK_LAYER_KHRONOS_validation"

Vk_Device :: struct {
    lib:             dynlib.Library,
    instance:        vk.Instance,
    debug_logger:    log.Logger,
    debug_messenger: vk.DebugUtilsMessengerEXT,
    physical:        vk.PhysicalDevice,
    physical_props:  vk.PhysicalDeviceProperties,
    physical_caps:   Vk_Physical_Capabilities,
    logical:         vk.Device,
    queues:          [Vk_Queue_Kind]Maybe(Vk_Queue),
}

Vk_Device_Desc :: struct {
    app_name:          string,
    validation_layers: bool,
    preferred_surface: Maybe(surface.Handle), // nil for headless
}

vk_device_init :: proc(dev: ^Vk_Device, desc: Vk_Device_Desc) -> (err: Error) {
    assert(dev != nil, "dev must be non-nil")

    defer if err != .None {
        vk_device_destroy(dev)
    }

    dev.debug_logger = context.logger

    // Dynamically load Vulkan library and global procs
    vk_device_library_load(dev) or_return

    // Create instance
    validation_enabled := vk_device_instance_init(dev, desc) or_return
    if validation_enabled {
        vk_device_debug_messenger_init(dev) or_return
    }

    // Temporary probe surface for presentation-aware GPU/queue selection
    probe_surface: vk.SurfaceKHR
    if preferred_surface, has_surface := desc.preferred_surface.?; has_surface {
        probe_surface = vk_surface_create(dev.instance, preferred_surface) or_return
    }
    defer vk_surface_destroy(&probe_surface, dev.instance)

    // Score/select physical device
    vk_device_physical_init(dev, probe_surface) or_return

    // Create logical device
    vk_device_logical_init(dev) or_return

    // Check that everything was initialized properly
    vk_device_assert_fully_initialized(dev^, validation_enabled, probe_surface != 0)

    return .None
}

vk_device_destroy :: proc(dev: ^Vk_Device) {
    if dev == nil {
        return
    }

    vk_device_wait_idle(dev^)

    if dev.logical != nil && vk.DestroyDevice != nil {
        vk.DestroyDevice(dev.logical, nil)
    }

    if dev.instance != nil {
        if dev.debug_messenger != 0 && vk.DestroyDebugUtilsMessengerEXT != nil {
            vk.DestroyDebugUtilsMessengerEXT(dev.instance, dev.debug_messenger, nil)
        }
        if vk.DestroyInstance != nil {
            vk.DestroyInstance(dev.instance, nil)
        }
    }

    if dev.lib != nil {
        dynlib.unload_library(dev.lib)
    }

    dev^ = {}
}

// Safe to call during partial-init teardown when `dev.logical` or `vk.DeviceWaitIdle` is nil
vk_device_wait_idle :: proc(dev: Vk_Device) {
    if dev.logical != nil && vk.DeviceWaitIdle != nil {
        vk.DeviceWaitIdle(dev.logical)
    }
}

vk_has_extension :: proc(available: []vk.ExtensionProperties, name: cstring) -> bool {
    for &ext in available {
        if cstring(&ext.extensionName[0]) == name {
            return true
        }
    }
    return false
}

@(private = "file")
vk_device_library_load :: proc(dev: ^Vk_Device) -> Error {
    assert(dev != nil, "dev must be non-nil")

    when ODIN_OS == .Windows {
        LIB_NAMES :: [?]string{"vulkan-1.dll"}
        SDK_LIB_SUBDIR :: "Bin"
    } else when ODIN_OS == .Linux {
        LIB_NAMES :: [?]string{"libvulkan.so.1", "libvulkan.so"}
        SDK_LIB_SUBDIR :: "lib"
    } else when ODIN_OS == .Darwin {
        LIB_NAMES :: [?]string{"libvulkan.1.dylib", "libvulkan.dylib", "libMoltenVK.dylib"}
        SDK_LIB_SUBDIR :: "lib"
    } else {
        #panic("Unsupported OS for Vulkan")
    }

    // Look for bare library names
    lib: dynlib.Library
    loaded := false
    for name in LIB_NAMES {
        if candidate, ok := dynlib.load_library(name); ok {
            lib = candidate
            loaded = true
            break
        }
    }

    // If failed, look for explicit VULKAN_SDK installation
    if !loaded {
        if sdk_dir, found := os.lookup_env("VULKAN_SDK", context.temp_allocator);
           found && len(sdk_dir) > 0 {
            for name in LIB_NAMES {
                if path, err := os.join_path(
                    {sdk_dir, SDK_LIB_SUBDIR, name},
                    context.temp_allocator,
                ); err == .None {
                    if candidate, ok := dynlib.load_library(path); ok {
                        lib = candidate
                        loaded = true
                        break
                    }
                }
            }
        }
    }

    // If failed again, search fallback directories
    // macOS does not search /usr/local/lib or /opt/homebrew/lib by default at runtime, so search manually
    when ODIN_OS == .Darwin {
        FALLBACK_PATHS :: [?]string {
            "/usr/local/lib/libvulkan.1.dylib",
            "/usr/local/lib/libvulkan.dylib",
            "/opt/homebrew/lib/libvulkan.1.dylib",
            "/opt/homebrew/lib/libvulkan.dylib",
            "/usr/local/lib/libMoltenVK.dylib",
            "/opt/homebrew/lib/libMoltenVK.dylib",
        }
        if !loaded {
            for path in FALLBACK_PATHS {
                if candidate, ok := dynlib.load_library(path); ok {
                    lib = candidate
                    loaded = true
                    break
                }
            }
        }
    }


    // If failed again, there is no hope
    if !loaded {
        log.errorf("Failed to load Vulkan library (tried %v): %s", LIB_NAMES, dynlib.last_error())
        return .Backend_Init_Failed
    }

    get_instance_proc_addr, found := dynlib.symbol_address(lib, "vkGetInstanceProcAddr")
    if !found || get_instance_proc_addr == nil {
        log.errorf("Failed to find vkGetInstanceProcAddr: %s", dynlib.last_error())
        dynlib.unload_library(lib)
        return .Backend_Init_Failed
    }

    vk.load_proc_addresses_global(get_instance_proc_addr)
    if vk.CreateInstance == nil {
        log.error("Failed to load global Vulkan procedures")
        dynlib.unload_library(lib)
        return .Backend_Init_Failed
    }

    dev.lib = lib
    return .None
}

@(private = "file")
vk_device_logical_init :: proc(dev: ^Vk_Device) -> Error {
    assert(dev != nil, "dev must be non-nil")
    assert(dev.physical != nil, "dev.physical must be non-nil")

    // Deduplicate queue families so we have 1 queue per unique family
    queue_priority: f32 = 1.0
    queue_infos: [len(Vk_Queue_Kind)]vk.DeviceQueueCreateInfo
    queue_info_count := 0
    for q_opt in dev.queues {
        q, ok := q_opt.?
        if !ok {
            continue
        }
        already_added := false
        for i in 0 ..< queue_info_count {
            if queue_infos[i].queueFamilyIndex == u32(q.family) {
                already_added = true
                break
            }
        }
        if already_added {
            continue
        }
        queue_infos[queue_info_count] = vk.DeviceQueueCreateInfo {
            sType            = .DEVICE_QUEUE_CREATE_INFO,
            queueFamilyIndex = u32(q.family),
            queueCount       = 1,
            pQueuePriorities = &queue_priority,
        }
        queue_info_count += 1
    }

    // Collect required and optional device extensions
    caps := dev.physical_caps
    has_rt := caps.ray_query || caps.ray_tracing_pipeline
    extensions := make([dynamic]cstring, 0, 10, context.temp_allocator)
    if dev.queues[.Present] != nil {
        append(&extensions, vk.KHR_SWAPCHAIN_EXTENSION_NAME)
    }
    if caps.portability_subset {
        append(&extensions, "VK_KHR_portability_subset")
    }
    if has_rt {
        append(&extensions, vk.KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME)
        append(&extensions, vk.KHR_DEFERRED_HOST_OPERATIONS_EXTENSION_NAME)
    }
    if caps.ray_query {
        append(&extensions, vk.KHR_RAY_QUERY_EXTENSION_NAME)
    }
    if caps.ray_tracing_pipeline {
        append(&extensions, vk.KHR_RAY_TRACING_PIPELINE_EXTENSION_NAME)
        append(&extensions, vk.KHR_PIPELINE_LIBRARY_EXTENSION_NAME)
    }
    if caps.rt_position_fetch {
        append(&extensions, vk.KHR_RAY_TRACING_POSITION_FETCH_EXTENSION_NAME)
    }
    if caps.rt_maintenance1 {
        append(&extensions, vk.KHR_RAY_TRACING_MAINTENANCE_1_EXTENSION_NAME)
    }

    // Build feature pNext chain
    features_13 := vk.PhysicalDeviceVulkan13Features {
        sType            = .PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
        dynamicRendering = true,
        synchronization2 = true,
    }
    features_12 := vk.PhysicalDeviceVulkan12Features {
        sType                                         = .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
        pNext                                         = &features_13,
        timelineSemaphore                             = true,
        bufferDeviceAddress                           = true,
        descriptorIndexing                            = true,
        runtimeDescriptorArray                        = true,
        descriptorBindingPartiallyBound               = true,
        descriptorBindingVariableDescriptorCount      = true,
        descriptorBindingSampledImageUpdateAfterBind  = true,
        descriptorBindingStorageImageUpdateAfterBind  = true,
        descriptorBindingStorageBufferUpdateAfterBind = true,
        shaderSampledImageArrayNonUniformIndexing     = true,
        shaderStorageImageArrayNonUniformIndexing     = true,
        shaderStorageBufferArrayNonUniformIndexing    = true,
    }
    features_2 := vk.PhysicalDeviceFeatures2 {
        sType = .PHYSICAL_DEVICE_FEATURES_2,
        pNext = &features_12,
    }
    as_features := vk.PhysicalDeviceAccelerationStructureFeaturesKHR {
        sType                                                 = .PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR,
        accelerationStructure                                 = true,
        descriptorBindingAccelerationStructureUpdateAfterBind = b32(caps.rt_bindless_as),
    }
    if has_rt {
        as_features.pNext = features_2.pNext
        features_2.pNext = &as_features
    }
    rq_features := vk.PhysicalDeviceRayQueryFeaturesKHR {
        sType    = .PHYSICAL_DEVICE_RAY_QUERY_FEATURES_KHR,
        rayQuery = true,
    }
    if caps.ray_query {
        rq_features.pNext = features_2.pNext
        features_2.pNext = &rq_features
    }
    rtp_features := vk.PhysicalDeviceRayTracingPipelineFeaturesKHR {
        sType              = .PHYSICAL_DEVICE_RAY_TRACING_PIPELINE_FEATURES_KHR,
        rayTracingPipeline = true,
    }
    if caps.ray_tracing_pipeline {
        rtp_features.pNext = features_2.pNext
        features_2.pNext = &rtp_features
    }
    pos_fetch_features := vk.PhysicalDeviceRayTracingPositionFetchFeaturesKHR {
        sType                   = .PHYSICAL_DEVICE_RAY_TRACING_POSITION_FETCH_FEATURES_KHR,
        rayTracingPositionFetch = true,
    }
    if caps.rt_position_fetch {
        pos_fetch_features.pNext = features_2.pNext
        features_2.pNext = &pos_fetch_features
    }
    maint1_features := vk.PhysicalDeviceRayTracingMaintenance1FeaturesKHR {
        sType                  = .PHYSICAL_DEVICE_RAY_TRACING_MAINTENANCE_1_FEATURES_KHR,
        rayTracingMaintenance1 = true,
    }
    if caps.rt_maintenance1 {
        maint1_features.pNext = features_2.pNext
        features_2.pNext = &maint1_features
    }

    // Create logical device
    device_info := vk.DeviceCreateInfo {
        sType                   = .DEVICE_CREATE_INFO,
        pNext                   = &features_2,
        queueCreateInfoCount    = u32(queue_info_count),
        pQueueCreateInfos       = &queue_infos[0],
        enabledExtensionCount   = u32(len(extensions)),
        ppEnabledExtensionNames = raw_data(extensions),
        // pEnabledFeatures must be nil when PhysicalDeviceFeatures2 is in pNext
    }

    if res := vk.CreateDevice(dev.physical, &device_info, nil, &dev.logical); res != .SUCCESS {
        log.errorf("vk.CreateDevice failed: %v", res)
        return .Backend_Init_Failed
    }

    vk.load_proc_addresses_device(dev.logical)

    // Retrieve queue handles
    for &q_opt in dev.queues {
        if q, ok := q_opt.?; ok {
            vk.GetDeviceQueue(dev.logical, u32(q.family), 0, &q.handle)
            q_opt = q
        }
    }

    return .None
}

@(private = "file")
vk_device_assert_fully_initialized :: proc(
    dev: Vk_Device,
    validation_enabled: bool,
    expect_present: bool,
) {
    // Fails to compile if a new field is added to Vk_Device without updating the checks below
    #assert(intrinsics.type_struct_field_count(Vk_Device) == 9)

    assert(dev.lib != nil, "Vulkan library not loaded")
    assert(dev.instance != nil, "vk.Instance not initialized")
    assert(
        !validation_enabled || dev.debug_messenger != 0,
        "vk.DebugUtilsMessengerEXT not initialized",
    )
    assert(dev.physical != nil, "vk.PhysicalDevice not selected")
    assert(dev.physical_props.apiVersion != 0, "vk.PhysicalDeviceProperties not populated")
    assert(dev.logical != nil, "vk.Device not initialized")

    graphics, has_graphics := dev.queues[.Graphics].?
    assert(has_graphics && graphics.handle != nil, "Graphics queue not initialized")

    if expect_present {
        present, has_present := dev.queues[.Present].?
        assert(has_present && present.handle != nil, "Present queue not initialized")
    }

    for q_opt in dev.queues {
        if q, ok := q_opt.?; ok {
            assert(q.handle != nil, "Queue entry has nil vk.Queue handle")
        }
    }
}
