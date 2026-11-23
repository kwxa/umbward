package window

import "vendor:sdl3"

// =============================================================================
// Types
// =============================================================================

Error :: enum u8 {
    None,
    Init_Failed,
    Window_Create_Failed,
    Unsupported_Platform,
}

Desc :: struct {
    title:     string,
    width:     u32,
    height:    u32,
    resizable: bool,
}

Window :: struct {
    width:       u32, // Pixel width
    height:      u32, // Pixel height
    _handle:     ^sdl3.Window,
    _metal_view: sdl3.MetalView, // Only used on macOS
}

// =============================================================================
// Platform-specific handles to be passed into graphics backends
// =============================================================================

Win32_Handle :: struct {
    hwnd:      rawptr,
    hinstance: rawptr,
}
X11_Handle :: struct {
    display: rawptr,
    window:  u64,
}
Wayland_Handle :: struct {
    display: rawptr,
    surface: rawptr,
}
Cocoa_Handle :: struct {
    metal_layer: rawptr,
}

Native_Handle :: union {
    Win32_Handle,
    X11_Handle,
    Wayland_Handle,
    Cocoa_Handle,
}

// =============================================================================
// Keys
// =============================================================================

Key_Action :: enum u8 {
    Press,
    Release,
}

Key_Action_Flags :: bit_set[Key_Action;u8]

Key_Mod :: enum u8 {
    Shift,
    Ctrl,
    Alt,
    Super,
}

Key_Mod_Flags :: bit_set[Key_Mod;u8]

// =============================================================================
// Events
// =============================================================================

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
