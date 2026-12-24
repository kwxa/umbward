package window

import "umbward:surface"
import "vendor:sdl3"

surface_handle :: proc(win: Window) -> (surface.Handle, Error) {
    ensure(win.handle != nil, "Window must be initialized")

    handle: surface.Handle

    when ODIN_OS == .Windows {
        props := sdl3.GetWindowProperties(win.handle)
        handle = surface.Win32_Handle {
            hwnd      = sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil),
            hinstance = sdl3.GetPointerProperty(
                props,
                sdl3.PROP_WINDOW_WIN32_INSTANCE_POINTER,
                nil,
            ),
        }
    } else when ODIN_OS == .Linux {
        props := sdl3.GetWindowProperties(win.handle)
        driver := string(sdl3.GetCurrentVideoDriver())
        switch driver {
        case "wayland":
            handle = surface.Wayland_Handle {
                display = sdl3.GetPointerProperty(
                    props,
                    sdl3.PROP_WINDOW_WAYLAND_DISPLAY_POINTER,
                    nil,
                ),
                surface = sdl3.GetPointerProperty(
                    props,
                    sdl3.PROP_WINDOW_WAYLAND_SURFACE_POINTER,
                    nil,
                ),
            }
        case "x11":
            handle = surface.X11_Handle {
                display = sdl3.GetPointerProperty(
                    props,
                    sdl3.PROP_WINDOW_X11_DISPLAY_POINTER,
                    nil,
                ),
                window  = u64(
                    sdl3.GetNumberProperty(props, sdl3.PROP_WINDOW_X11_WINDOW_NUMBER, 0),
                ),
            }
        case:
            return nil, .Unsupported_Platform
        }
    } else when ODIN_OS == .Darwin {
        ensure(win.metal_view != nil, "Window metal_view must be initialized")
        handle = surface.Cocoa_Handle {
            metal_layer = sdl3.Metal_GetLayer(win.metal_view),
        }
    } else {
        return nil, .Unsupported_Platform
    }

    if !surface.handle_is_valid(handle) {
        return nil, .Surface_Handle_Failed
    }

    return handle, .None
}
