package window

import "core:strings"
import "umward:surface"
import "vendor:sdl3"

init :: proc(desc: Desc) -> (win: Window, err: Error) {
    if !sdl3.Init({.VIDEO}) {
        return {}, .Init_Failed
    }

    flags: sdl3.WindowFlags
    if desc.resizable {
        flags += {.RESIZABLE}
    }
    when ODIN_OS == .Darwin {
        flags += {.METAL}
    }

    c_title := strings.clone_to_cstring(desc.title, context.temp_allocator)
    w := desc.width
    h := desc.height

    handle := sdl3.CreateWindow(c_title, i32(w), i32(h), flags)
    if handle == nil {
        sdl3.Quit()
        return {}, .Window_Create_Failed
    }

    win._handle = handle
    when ODIN_OS == .Darwin {
        win._metal_view = sdl3.Metal_CreateView(handle)
    }

    pw, ph: i32
    _ = sdl3.GetWindowSizeInPixels(handle, &pw, &ph)
    win.width = u32(max(pw, 0))
    win.height = u32(max(ph, 0))

    return win, .None
}

shutdown :: proc(win: ^Window) {
    when ODIN_OS == .Darwin {
        if win._metal_view != nil {
            sdl3.Metal_DestroyView(win._metal_view)
        }
    }
    if win._handle != nil {
        sdl3.DestroyWindow(win._handle)
        win._handle = nil
    }
    sdl3.Quit()
}

/*
Poll the next pending window event and update `win.width`/`win.height`
when the window is resized or minimized.

Unrecognized OS events are skipped internally until a supported `Event` is
available or the event queue is empty.

Inputs:
- win: The window whose event queue and dimensions are updated.

Returns:
- ev: The next `Event` or `nil` when there are no more events in the queue.
- ok: `true` if an event was returned and `false` when the queue is empty.

Example:

    for ev in window.poll_event(&win) {
        switch e in ev {
        case window.Event_Quit:
            // ...
        case window.Event_Resize:
            // ...
        case window.Event_Key:
            // ...
        // ...
        }
    }
*/
poll_event :: proc(win: ^Window) -> (ev: Event, ok: bool) {
    sdl_ev: sdl3.Event
    for sdl3.PollEvent(&sdl_ev) {
        #partial switch sdl_ev.type {
        case .QUIT, .WINDOW_CLOSE_REQUESTED:
            return Event_Quit{}, true

        case .WINDOW_PIXEL_SIZE_CHANGED:
            pw, ph: i32
            _ = sdl3.GetWindowSizeInPixels(win._handle, &pw, &ph)
            win.width = u32(max(pw, 0))
            win.height = u32(max(ph, 0))
            return Event_Resize{width = win.width, height = win.height}, true

        case .WINDOW_MINIMIZED:
            win.width = 0
            win.height = 0
            return Event_Resize{width = 0, height = 0}, true

        case .KEY_DOWN, .KEY_UP:
            // Modification keys
            sdl_mod_flags := sdl_ev.key.mod
            mod_flags: Key_Mod_Flags = {}
            if .LSHIFT in sdl_mod_flags || .RSHIFT in sdl_mod_flags {
                mod_flags += {.Shift}
            }
            if .LCTRL in sdl_mod_flags || .RCTRL in sdl_mod_flags {
                mod_flags += {.Ctrl}
            }
            if .LALT in sdl_mod_flags || .RALT in sdl_mod_flags {
                mod_flags += {.Alt}
            }
            if .LGUI in sdl_mod_flags || .RGUI in sdl_mod_flags {
                mod_flags += {.Super}
            }

            // Key actions
            action_flags: Key_Action_Flags
            if sdl_ev.type == .KEY_DOWN {
                action_flags += {.Press}
            } else if sdl_ev.type == .KEY_UP {
                action_flags += {.Release}
            } else {
                panic("Unknown event type")
            }

            return Event_Key {
                    scancode = u32(sdl_ev.key.scancode),
                    keycode = u32(sdl_ev.key.key),
                    mod_flags = mod_flags,
                    action_flags = action_flags,
                },
                true
        }
    }
    return nil, false
}

surface_handle :: proc(win: ^Window) -> (surface.Handle, Error) {
    when ODIN_OS == .Windows {
        props := sdl3.GetWindowProperties(win._handle)
        return surface.Win32_Handle {
                hwnd = sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil),
                hinstance = sdl3.GetPointerProperty(
                    props,
                    sdl3.PROP_WINDOW_WIN32_INSTANCE_POINTER,
                    nil,
                ),
            },
            .None
    } else when ODIN_OS == .Linux {
        props := sdl3.GetWindowProperties(win._handle)
        driver := string(sdl3.GetCurrentVideoDriver())
        switch driver {
        case "wayland":
            return surface.Wayland_Handle {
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
                },
                .None
        case "x11":
            return surface.X11_Handle {
                    display = sdl3.GetPointerProperty(
                        props,
                        sdl3.PROP_WINDOW_X11_DISPLAY_POINTER,
                        nil,
                    ),
                    window = u64(
                        sdl3.GetNumberProperty(props, sdl3.PROP_WINDOW_X11_WINDOW_NUMBER, 0),
                    ),
                },
                .None
        }
        return nil, .Unsupported_Platform
    } else when ODIN_OS == .Darwin {
        return surface.Cocoa_Handle{metal_layer = sdl3.Metal_GetLayer(win._metal_view)}, .None
    } else {
        return nil, .Unsupported_Platform
    }
}
