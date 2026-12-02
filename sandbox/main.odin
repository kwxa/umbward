package sandbox

import "core:fmt"
import "core:os"
import "umbward:window"

main :: proc() {
    win, win_err := window.init(
        {title = "Umbward Sandbox", width = 1280, height = 720, resizable = true},
    )
    if win_err != .None {
        fmt.eprintln("Failed to create window: %v", win_err)
        os.exit(1)
    }
    defer window.shutdown(&win)

    should_close := false
    for !should_close {
        defer free_all(context.temp_allocator)

        for ev in window.poll_event(&win) {
            switch e in ev {
            case window.Event_Quit:
                should_close = true
            case window.Event_Resize:
                fmt.printfln("Resized: %dx%d", e.width, e.height)
            case window.Event_Key:
                fmt.printfln("Key: %d", e.keycode)
            }
        }
    }

}
