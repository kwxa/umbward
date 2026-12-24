package surface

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

Handle :: union #no_nil {
    Win32_Handle,
    X11_Handle,
    Wayland_Handle,
    Cocoa_Handle,
}

handle_is_valid :: proc(h: Handle) -> bool {
    switch v in h {
    case Win32_Handle:
        return v.hwnd != nil && v.hinstance != nil
    case X11_Handle:
        return v.display != nil && v.window != 0
    case Wayland_Handle:
        return v.display != nil && v.surface != nil
    case Cocoa_Handle:
        return v.metal_layer != nil
    }
    return false
}
