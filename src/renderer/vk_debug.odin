#+private package
package renderer

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:strings"
import vk "vendor:vulkan"

vk_device_debug_messenger_init :: proc(dev: ^Vk_Device) -> Error {
    assert(dev != nil, "dev must be non-nil")
    assert(dev.instance != nil, "dev.instance must be non-nil")
    if vk.CreateDebugUtilsMessengerEXT == nil {
        log.error("vk.CreateDebugUtilsMessengerEXT proc not loaded")
        return .Backend_Init_Failed
    }

    create_info := vk_debug_messenger_create_info(&dev.debug_logger)
    if res := vk.CreateDebugUtilsMessengerEXT(
        dev.instance,
        &create_info,
        nil,
        &dev.debug_messenger,
    ); res != .SUCCESS {
        log.errorf("vk.CreateDebugUtilsMessengerEXT failed: %v", res)
        return .Backend_Init_Failed
    }

    return .None
}

vk_debug_messenger_create_info :: proc(
    logger: Maybe(^log.Logger) = nil, // Falls back to stderr if nil
) -> vk.DebugUtilsMessengerCreateInfoEXT {
    return {
        sType = .DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
        messageSeverity = {.WARNING, .ERROR},
        messageType = {.GENERAL, .VALIDATION, .PERFORMANCE},
        pfnUserCallback = vk_debug_messenger_callback,
        pUserData = logger.? or_else nil,
    }
}

@(private = "file")
vk_debug_messenger_callback :: proc "system" (
    message_severity: vk.DebugUtilsMessageSeverityFlagsEXT,
    message_types: vk.DebugUtilsMessageTypeFlagsEXT,
    p_callback_data: ^vk.DebugUtilsMessengerCallbackDataEXT,
    p_user_data: rawptr,
) -> b32 {
    context = runtime.default_context()

    msg :=
        p_callback_data != nil && p_callback_data.pMessage != nil ? p_callback_data.pMessage : "<no message>"

    when ODIN_OS == .Darwin {
        if p_callback_data != nil &&
           vk_debug_should_ignore_message(message_types, p_callback_data) {
            return false
        }
    }

    if logger := (^log.Logger)(p_user_data); logger != nil && logger.procedure != nil {
        context.logger = logger^
        if .ERROR in message_severity {
            log.errorf("[Vulkan] %s", msg)
        } else if .WARNING in message_severity {
            log.warnf("[Vulkan] %s", msg)
        } else if .INFO in message_severity {
            log.infof("[Vulkan] %s", msg)
        } else {
            log.debugf("[Vulkan] %s", msg)
        }
        return false
    }

    // Fallback when no logger was passed (runtime.default_context() has nil/no-op logger)
    level := "DEBUG"
    if .ERROR in message_severity {
        level = "ERROR"
    } else if .WARNING in message_severity {
        level = "WARN"
    } else if .INFO in message_severity {
        level = "INFO"
    }
    fmt.eprintfln("[Vulkan %s] %s", level, msg)

    return false
}

@(private = "file")
vk_debug_should_ignore_message :: proc(
    message_types: vk.DebugUtilsMessageTypeFlagsEXT,
    data: ^vk.DebugUtilsMessengerCallbackDataEXT,
) -> bool {
    assert(data != nil, "data must be non-nil")
    // Early return if no message
    if data.pMessage == nil {
        return false
    }
    msg := string(data.pMessage)
    msg_id := data.pMessageIdName != nil ? string(data.pMessageIdName) : ""

    // Ignore warning claiming "VK_KHR_portability_subset is not a known extension string"
    // because it does exist. The extension is a provisional/beta extension.
    if .VALIDATION in message_types &&
       msg_id == "WARNING-CreateDevice-extension-not-found" &&
       strings.contains(msg, "VK_KHR_portability_subset") {
        return true
    }

    // macOS Vulkan SDK ships an arm64-only KosmicKrisp ICD that the loader skips on Intel Macs
    when ODIN_OS == .Darwin && ODIN_ARCH == .amd64 {
        if .GENERAL in message_types && strings.contains(msg, "libvulkan_kosmickrisp.dylib") {
            return true
        }
    }

    return false
}
