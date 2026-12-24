package window

import "vendor:sdl3"

Event_Quit :: struct {}

Event_Resize :: struct {
    width:  u32,
    height: u32,
}

Event_Key :: struct {
    scancode:     u32, // Physical key code
    keycode:      u32, // Logical key code
    mod_flags:    Key_Mod_Flags,
    action_flags: Key_Action_Flags,
}

Event :: union {
    Event_Quit,
    Event_Resize,
    Event_Key,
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
    assert(win != nil && win.handle != nil, "Window must be non-nil and initialized")

    sdl_ev: sdl3.Event
    for sdl3.PollEvent(&sdl_ev) {
        #partial switch sdl_ev.type {
        case .QUIT, .WINDOW_CLOSE_REQUESTED:
            return Event_Quit{}, true

        case .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_RESTORED:
            pw, ph: i32
            _ = sdl3.GetWindowSizeInPixels(win.handle, &pw, &ph)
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
