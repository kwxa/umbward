#+private package
package renderer

import "core:log"
import vk "vendor:vulkan"

Vk_Physical_Capabilities :: struct {
    ray_query:            bool, // VK_KHR_acceleration_structure, VK_KHR_deferred_host_operations, VK_KHR_ray_query
    ray_tracing_pipeline: bool, // VK_KHR_ray_tracing_pipeline, VK_KHR_pipeline_library
    rt_bindless_as:       bool, // descriptorBindingAccelerationStructureUpdateAfterBind
    rt_position_fetch:    bool, // VK_KHR_ray_tracing_position_fetch
    rt_maintenance1:      bool, // VK_KHR_ray_tracing_maintenance1
    portability_subset:   bool, // VK_KHR_portability_subset (macOS/MoltenVK)
}

@(private = "file")
Vk_Physical_Candidate :: struct {
    physical: vk.PhysicalDevice,
    props:    vk.PhysicalDeviceProperties,
    caps:     Vk_Physical_Capabilities,
    queues:   [Vk_Queue_Kind]Maybe(Vk_Queue),
    score:    u64,
}

vk_device_physical_init :: proc(dev: ^Vk_Device, probe_surface: vk.SurfaceKHR) -> Error {
    assert(dev != nil, "dev must be non-nil")
    assert(dev.instance != nil, "dev.instance must be non-nil")

    devices, ok := vk_physical_enumerate(dev.instance, context.temp_allocator)
    if !ok {
        log.error("Failed to enumerate Vulkan physical devices")
        return .Backend_Init_Failed
    }
    if len(devices) == 0 {
        log.error("No Vulkan physical devices found")
        return .Device_Not_Found
    }

    best: Vk_Physical_Candidate
    found := false

    for physical in devices {
        candidate, eligible := vk_physical_evaluate(physical, probe_surface)
        if !eligible {
            continue
        }
        if !found || candidate.score > best.score {
            best = candidate
            found = true
        }
    }

    if !found {
        log.error("No suitable Vulkan 1.3 physical device found")
        return .Device_Not_Found
    }

    dev.physical = best.physical
    dev.physical_props = best.props
    dev.physical_caps = best.caps
    dev.queues = best.queues

    log.infof(
        "Selected Vulkan GPU: %s (type=%v, score=%d)",
        cstring(&dev.physical_props.deviceName[0]),
        dev.physical_props.deviceType,
        best.score,
    )

    return .None
}

@(private = "file")
vk_physical_enumerate :: proc(
    instance: vk.Instance,
    allocator := context.temp_allocator,
) -> (
    devices: []vk.PhysicalDevice,
    ok: bool,
) {
    assert(instance != nil, "instance must be non-nil")
    count: u32
    if vk.EnumeratePhysicalDevices(instance, &count, nil) != .SUCCESS {
        return nil, false
    }
    if count == 0 {
        return nil, true
    }
    devices = make([]vk.PhysicalDevice, count, allocator)
    if vk.EnumeratePhysicalDevices(instance, &count, raw_data(devices)) != .SUCCESS {
        return nil, false
    }
    return devices, true
}

@(private = "file")
vk_physical_evaluate :: proc(
    physical: vk.PhysicalDevice,
    probe_surface: vk.SurfaceKHR,
) -> (
    candidate: Vk_Physical_Candidate,
    eligible: bool,
) {
    assert(physical != nil, "physical must be non-nil")
    props: vk.PhysicalDeviceProperties
    vk.GetPhysicalDeviceProperties(physical, &props)

    // Require Vulkan 1.3+
    if props.apiVersion < vk.API_VERSION_1_3 {
        return {}, false
    }

    // Get available extensions
    exts, ext_ok := vk_physical_available_extensions(physical, context.temp_allocator)
    if !ext_ok {
        return {}, false
    }

    // Check required extensions and query optional capabilities
    if probe_surface != 0 {
        if !vk_has_extension(exts, vk.KHR_SWAPCHAIN_EXTENSION_NAME) {
            return {}, false
        }
        if !vk_physical_surface_adequate(physical, probe_surface) {
            return {}, false
        }
    }
    caps, features_ok := vk_physical_query_features(physical, exts)
    if !features_ok {
        return {}, false
    }

    // Select required and optional queues
    queues, queues_ok := vk_physical_select_queues(physical, probe_surface)
    if !queues_ok {
        return {}, false
    }

    return Vk_Physical_Candidate {
            physical = physical,
            props = props,
            caps = caps,
            queues = queues,
            score = vk_physical_score(physical, props, caps, queues),
        },
        true
}

@(private = "file")
vk_physical_query_features :: proc(
    physical: vk.PhysicalDevice,
    exts: []vk.ExtensionProperties,
) -> (
    caps: Vk_Physical_Capabilities,
    ok: bool,
) {
    assert(physical != nil, "physical must be non-nil")

    // Core Vulkan 1.2/1.3 feature structs (always queried)
    features_13 := vk.PhysicalDeviceVulkan13Features {
        sType = .PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
    }
    features_12 := vk.PhysicalDeviceVulkan12Features {
        sType = .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
        pNext = &features_13,
    }
    features_2 := vk.PhysicalDeviceFeatures2 {
        sType = .PHYSICAL_DEVICE_FEATURES_2,
        pNext = &features_12,
    }

    // Ray-tracing extensions
    has_as_exts :=
        vk_has_extension(exts, vk.KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME) &&
        vk_has_extension(exts, vk.KHR_DEFERRED_HOST_OPERATIONS_EXTENSION_NAME)
    has_rq_ext := has_as_exts && vk_has_extension(exts, vk.KHR_RAY_QUERY_EXTENSION_NAME)
    has_rtp_ext :=
        has_as_exts &&
        vk_has_extension(exts, vk.KHR_RAY_TRACING_PIPELINE_EXTENSION_NAME) &&
        vk_has_extension(exts, vk.KHR_PIPELINE_LIBRARY_EXTENSION_NAME)
    has_pos_fetch_ext :=
        (has_rq_ext || has_rtp_ext) &&
        vk_has_extension(exts, vk.KHR_RAY_TRACING_POSITION_FETCH_EXTENSION_NAME)
    has_maint1_ext :=
        (has_rq_ext || has_rtp_ext) &&
        vk_has_extension(exts, vk.KHR_RAY_TRACING_MAINTENANCE_1_EXTENSION_NAME)

    // Prepend ray-tracing extension feature structs to features_2.pNext
    as_features := vk.PhysicalDeviceAccelerationStructureFeaturesKHR {
        sType = .PHYSICAL_DEVICE_ACCELERATION_STRUCTURE_FEATURES_KHR,
    }
    if has_as_exts {
        as_features.pNext = features_2.pNext
        features_2.pNext = &as_features
    }
    rq_features := vk.PhysicalDeviceRayQueryFeaturesKHR {
        sType = .PHYSICAL_DEVICE_RAY_QUERY_FEATURES_KHR,
    }
    if has_rq_ext {
        rq_features.pNext = features_2.pNext
        features_2.pNext = &rq_features
    }
    rtp_features := vk.PhysicalDeviceRayTracingPipelineFeaturesKHR {
        sType = .PHYSICAL_DEVICE_RAY_TRACING_PIPELINE_FEATURES_KHR,
    }
    if has_rtp_ext {
        rtp_features.pNext = features_2.pNext
        features_2.pNext = &rtp_features
    }
    pos_fetch_features := vk.PhysicalDeviceRayTracingPositionFetchFeaturesKHR {
        sType = .PHYSICAL_DEVICE_RAY_TRACING_POSITION_FETCH_FEATURES_KHR,
    }
    if has_pos_fetch_ext {
        pos_fetch_features.pNext = features_2.pNext
        features_2.pNext = &pos_fetch_features
    }
    maint1_features := vk.PhysicalDeviceRayTracingMaintenance1FeaturesKHR {
        sType = .PHYSICAL_DEVICE_RAY_TRACING_MAINTENANCE_1_FEATURES_KHR,
    }
    if has_maint1_ext {
        maint1_features.pNext = features_2.pNext
        features_2.pNext = &maint1_features
    }

    // Single query populates the entire chain
    vk.GetPhysicalDeviceFeatures2(physical, &features_2)

    has_13 := bool(features_13.dynamicRendering) && bool(features_13.synchronization2)
    has_12 :=
        bool(features_12.timelineSemaphore) &&
        bool(features_12.bufferDeviceAddress) &&
        bool(features_12.descriptorIndexing) &&
        bool(features_12.runtimeDescriptorArray) &&
        bool(features_12.descriptorBindingPartiallyBound) &&
        bool(features_12.descriptorBindingVariableDescriptorCount) &&
        bool(features_12.descriptorBindingSampledImageUpdateAfterBind) &&
        bool(features_12.descriptorBindingStorageImageUpdateAfterBind) &&
        bool(features_12.descriptorBindingStorageBufferUpdateAfterBind) &&
        bool(features_12.shaderSampledImageArrayNonUniformIndexing) &&
        bool(features_12.shaderStorageImageArrayNonUniformIndexing) &&
        bool(features_12.shaderStorageBufferArrayNonUniformIndexing)

    if !has_13 || !has_12 {
        return {}, false
    }

    // Populate capabilities
    as_ok := has_as_exts && bool(as_features.accelerationStructure)
    caps.ray_query = as_ok && has_rq_ext && bool(rq_features.rayQuery)
    caps.ray_tracing_pipeline = as_ok && has_rtp_ext && bool(rtp_features.rayTracingPipeline)
    caps.rt_bindless_as =
        (caps.ray_query || caps.ray_tracing_pipeline) &&
        bool(as_features.descriptorBindingAccelerationStructureUpdateAfterBind)
    caps.rt_position_fetch =
        (caps.ray_query || caps.ray_tracing_pipeline) &&
        has_pos_fetch_ext &&
        bool(pos_fetch_features.rayTracingPositionFetch)
    caps.rt_maintenance1 =
        (caps.ray_query || caps.ray_tracing_pipeline) &&
        has_maint1_ext &&
        bool(maint1_features.rayTracingMaintenance1)
    caps.portability_subset = vk_has_extension(exts, "VK_KHR_portability_subset")

    return caps, true
}

@(private = "file")
vk_physical_select_queues :: proc(
    physical: vk.PhysicalDevice,
    probe_surface: vk.SurfaceKHR,
) -> (
    queues: [Vk_Queue_Kind]Maybe(Vk_Queue),
    ok: bool,
) {
    assert(physical != nil, "physical must be non-nil")
    count: u32
    vk.GetPhysicalDeviceQueueFamilyProperties(physical, &count, nil)
    if count == 0 {
        return {}, false
    }
    families := make([]vk.QueueFamilyProperties, count, context.temp_allocator)
    vk.GetPhysicalDeviceQueueFamilyProperties(physical, &count, raw_data(families))

    // Graphics (prefer a family that also supports presentation on probe_surface)
    for props, i in families {
        if props.queueCount == 0 || .GRAPHICS not_in props.queueFlags {
            continue
        }
        family := Vk_Queue_Family(i)
        if queues[.Graphics] == nil {
            queues[.Graphics] = Vk_Queue {
                family       = family,
                family_props = props,
            }
        }
        if probe_surface != 0 &&
           vk_physical_queue_supports_present(physical, family, probe_surface) {
            queues[.Graphics] = Vk_Queue {
                family       = family,
                family_props = props,
            }
            queues[.Present] = Vk_Queue {
                family       = family,
                family_props = props,
            }
            break
        }
    }
    if queues[.Graphics] == nil {
        return {}, false
    }

    // Present fallback (if graphics family cannot present)
    if probe_surface != 0 && queues[.Present] == nil {
        for props, i in families {
            if props.queueCount == 0 {
                continue
            }
            family := Vk_Queue_Family(i)
            if vk_physical_queue_supports_present(physical, family, probe_surface) {
                queues[.Present] = Vk_Queue {
                    family       = family,
                    family_props = props,
                }
                break
            }
        }
        if queues[.Present] == nil {
            return {}, false
        }
    }

    // Compute (prioritize dedicated queue without .GRAPHICS; fallback to any .COMPUTE)
    for props, i in families {
        if props.queueCount == 0 || .COMPUTE not_in props.queueFlags {
            continue
        }
        dedicated := .GRAPHICS not_in props.queueFlags
        if queues[.Compute] == nil || dedicated {
            queues[.Compute] = Vk_Queue {
                family       = Vk_Queue_Family(i),
                family_props = props,
            }
            if dedicated {
                break
            }
        }
    }

    // Transfer (prioritize dedicated queue without .GRAPHICS/.COMPUTE; fallback to any .TRANSFER or .GRAPHICS)
    // NOTE: Any .GRAPHICS or .COMPUTE family implicitly supports transfer even without .TRANSFER set
    for props, i in families {
        if props.queueCount == 0 {
            continue
        }
        supports_transfer :=
            .TRANSFER in props.queueFlags ||
            .GRAPHICS in props.queueFlags ||
            .COMPUTE in props.queueFlags
        if !supports_transfer {
            continue
        }
        dedicated := .GRAPHICS not_in props.queueFlags && .COMPUTE not_in props.queueFlags
        if queues[.Transfer] == nil || dedicated {
            queues[.Transfer] = Vk_Queue {
                family       = Vk_Queue_Family(i),
                family_props = props,
            }
            if dedicated {
                break
            }
        }
    }

    return queues, true
}

@(private = "file")
vk_physical_score :: proc(
    physical: vk.PhysicalDevice,
    props: vk.PhysicalDeviceProperties,
    caps: Vk_Physical_Capabilities,
    queues: [Vk_Queue_Kind]Maybe(Vk_Queue),
) -> (
    score: u64,
) {
    assert(physical != nil, "physical must be non-nil")

    // Prioritize discrete GPUs over integrated GPUs
    #partial switch props.deviceType {
    case .DISCRETE_GPU:
        score += 10000
    case .INTEGRATED_GPU:
        score += 2000
    case .VIRTUAL_GPU:
        score += 1000
    case .CPU:
        score += 100
    }

    // Device-local VRAM tie-breaker (1 point per 256 MiB, capped so high-VRAM iGPUs can't outweigh dGPUs)
    mem_props: vk.PhysicalDeviceMemoryProperties
    vk.GetPhysicalDeviceMemoryProperties(physical, &mem_props)
    vram_bytes: u64
    for i in 0 ..< mem_props.memoryHeapCount {
        heap := mem_props.memoryHeaps[i]
        if .DEVICE_LOCAL in heap.flags {
            vram_bytes += u64(heap.size)
        }
    }
    score += min(vram_bytes / (256 * 1024 * 1024), 500)

    // Hardware ray-tracing capabilities
    if caps.ray_query {
        score += 500
    }
    if caps.ray_tracing_pipeline {
        score += 250
    }
    if caps.rt_bindless_as {
        score += 100
    }
    if caps.rt_position_fetch {
        score += 50
    }
    if caps.rt_maintenance1 {
        score += 50
    }

    if g, has_g := queues[.Graphics].?; has_g {
        // Bonus for graphics queue that supports presentation
        if p, has_p := queues[.Present].?; has_p && g.family == p.family {
            score += 500
        }
        // Bonus for dedicated compute queue that is not the graphics queue
        c, has_c := queues[.Compute].?
        if has_c && c.family != g.family {
            score += 250
        }
        // Bonus for dedicated transfer queue that is neither the graphics or compute queue
        if t, has_t := queues[.Transfer].?;
           has_t && t.family != g.family && (!has_c || t.family != c.family) {
            score += 100
        }
    }

    return score
}

@(private = "file")
vk_physical_surface_adequate :: proc(physical: vk.PhysicalDevice, surface: vk.SurfaceKHR) -> bool {
    assert(physical != nil, "physical must be non-nil")
    format_count: u32
    if vk.GetPhysicalDeviceSurfaceFormatsKHR(physical, surface, &format_count, nil) != .SUCCESS ||
       format_count == 0 {
        return false
    }
    mode_count: u32
    if vk.GetPhysicalDeviceSurfacePresentModesKHR(physical, surface, &mode_count, nil) !=
           .SUCCESS ||
       mode_count == 0 {
        return false
    }
    return true
}

@(private = "file")
vk_physical_queue_supports_present :: proc(
    physical: vk.PhysicalDevice,
    family: Vk_Queue_Family,
    surface: vk.SurfaceKHR,
) -> bool {
    assert(physical != nil, "physical must be non-nil")
    supported: b32
    if vk.GetPhysicalDeviceSurfaceSupportKHR(physical, u32(family), surface, &supported) !=
       .SUCCESS {
        return false
    }
    return bool(supported)
}

@(private = "file")
vk_physical_available_extensions :: proc(
    physical: vk.PhysicalDevice,
    allocator := context.temp_allocator,
) -> (
    exts: []vk.ExtensionProperties,
    ok: bool,
) {
    assert(physical != nil, "physical must be non-nil")
    count: u32
    if vk.EnumerateDeviceExtensionProperties(physical, nil, &count, nil) != .SUCCESS {
        return nil, false
    }
    if count == 0 {
        return nil, true
    }
    exts = make([]vk.ExtensionProperties, count, allocator)
    if vk.EnumerateDeviceExtensionProperties(physical, nil, &count, raw_data(exts)) != .SUCCESS {
        return nil, false
    }
    return exts, true
}
