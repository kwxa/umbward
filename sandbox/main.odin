#+private file
package sandbox

import "core:fmt"
import "core:log"
import "core:os"
import "umbward:renderer"
import "umbward:window"

@(private = "package")
main :: proc() {
    context.logger = log.create_console_logger()
    defer log.destroy_console_logger(context.logger)

    // Create window
    win, win_err := window.create(
        {title = "Umbward Sandbox", width = 1280, height = 720, resizable = true},
    )
    if win_err != .None {
        fmt.eprintfln("Failed to create window: %v", win_err)
        os.exit(1)
    }
    defer window.destroy(&win)

    // Create surface
    surf, surf_err := window.surface_handle(win)
    if surf_err != .None {
        fmt.eprintfln("Failed to obtain surface handle from window: %v", surf_err)
        os.exit(1)
    }

    // Create renderer
    rend, rend_err := renderer.create(
        {app_name = "Umbward Sandbox", validation_layers = true, preferred_surface = surf},
    )
    if rend_err != .None {
        fmt.eprintfln("Failed to create renderer: %v", rend_err)
        os.exit(1)
    }
    defer renderer.destroy(&rend)

    // Create display
    disp, disp_err := renderer.display_create(
        &rend,
        {surface = surf, width = win.width, height = win.height, present_mode = .Mailbox},
    )
    if disp_err != .None {
        fmt.eprintfln("Failed to create display: %v", disp_err)
        os.exit(1)
    }
    defer renderer.display_destroy(&rend, disp)

    should_close := false
    for !should_close {
        defer free_all(context.temp_allocator)

        renderer.frame_begin(&rend)
        renderer.display_acquire(&rend, disp)
        renderer.frame_end(&rend)

        for ev in window.poll_event(&win) {
            switch e in ev {
            case window.Event_Quit:
                should_close = true

            case window.Event_Resize:
                fmt.printfln("Resized: %dx%d", e.width, e.height)
                renderer.display_resize(&rend, disp, e.width, e.height)

            case window.Event_Key:
                fmt.printfln("Key: %d", e.keycode)
            }
        }
    }

}
