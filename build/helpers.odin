package build

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

ensure_dir :: proc(dir: string) {
    if err := os.make_directory_all(dir); err != nil && err != .Exist {
        fmt.eprintfln("Failed to create directory %s %v", dir, err)
        os.exit(1)
    }
}

run_cmd :: proc(command: []string) {
    fmt.printfln("> %s", strings.join(command, " ", context.temp_allocator))

    p, start_err := os.process_start(
        {command = command, stdout = os.stdout, stderr = os.stderr, stdin = os.stdin},
    )
    if start_err != nil {
        fmt.eprintfln("Failed to start '%s': %v", command[0], start_err)
        os.exit(1)
    }

    state, wait_err := os.process_wait(p)
    if wait_err != nil {
        fmt.eprintfln("Failed waiting on '%s': :%v", command[0], wait_err)
        os.exit(1)
    }
    if !state.exited || state.exit_code != 0 {
        os.exit(state.exit_code != 0 ? state.exit_code : 1)
    }
}

copy_runtime_libs :: proc(out_dir: string) {
    when ODIN_OS == .Windows {
        src, _ := filepath.join({ODIN_ROOT, "vendor", "sdl3", "SDL3.dll"}, context.temp_allocator)
        dst, _ := filepath.join({out_dir, "SDL3.dll"}, context.temp_allocator)
    }

    // Do not copy if the lib already exists
    if os.exists(dst) {
        return
    }
    if !os.exists(src) {
        fmt.eprintfln("Could not find SDL3.dll at %s", src)
        os.exit(1)
    }
    if err := os.copy_file(dst, src); err != nil {
        fmt.eprintfln("Failed to copy SDL3.dll to %s: %v", dst, err)
        os.exit(1)
    }
}
