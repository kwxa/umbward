package build

import "core:fmt"
import "core:os"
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
