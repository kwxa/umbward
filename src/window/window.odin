package window

import "core:strings"
import "vendor:sdl3"

Error :: enum u8 {
    None,
    Init_Failed,
    Window_Create_Failed,
    Unsupported_Platform,
    Surface_Handle_Failed,
}

Desc :: struct {
    title:     string,
    width:     u32,
    height:    u32,
    resizable: bool,
}

Window_Metal_View :: sdl3.MetalView when ODIN_OS == .Darwin else struct{}

Window :: struct {
    width:      u32, // Pixel width
    height:     u32, // Pixel height
    handle:     ^sdl3.Window,
    metal_view: Window_Metal_View, // Only used on macOS
}

create :: proc(desc: Desc) -> (win: Window, err: Error) {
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

    win.handle = handle
    when ODIN_OS == .Darwin {
        win.metal_view = sdl3.Metal_CreateView(handle)
        if win.metal_view == nil {
            sdl3.DestroyWindow(handle)
            sdl3.Quit()
            return {}, .Window_Create_Failed
        }
    }

    pw, ph: i32
    _ = sdl3.GetWindowSizeInPixels(handle, &pw, &ph)
    win.width = u32(max(pw, 0))
    win.height = u32(max(ph, 0))

    return win, .None
}

destroy :: proc(win: ^Window) {
    if win == nil || win.handle == nil {
        return
    }
    when ODIN_OS == .Darwin {
        if win.metal_view != nil {
            sdl3.Metal_DestroyView(win.metal_view)
        }
    }
    sdl3.DestroyWindow(win.handle)
    sdl3.Quit()
    win^ = {}
}
