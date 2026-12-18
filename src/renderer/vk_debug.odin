#+private package
package renderer

import "base:runtime"
import "core:fmt"
import "core:log"
import vk "vendor:vulkan"

vk_device_debug_messenger_init :: proc(dev: ^Vk_Device) -> Error {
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
    logger: ^log.Logger = nil,
) -> vk.DebugUtilsMessengerCreateInfoEXT {
    return {
        sType = .DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
        messageSeverity = {.WARNING, .ERROR},
        messageType = {.GENERAL, .VALIDATION, .PERFORMANCE},
        pfnUserCallback = vk_debug_messenger_callback,
        pUserData = logger,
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
