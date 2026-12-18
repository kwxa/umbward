#+private package
package build

import "core:fmt"
import "core:os"
import "core:strings"

ensure_dir :: proc(dir: string) {
    if err := os.make_directory_all(dir); err != nil && err != .Exist {
        fmt.eprintfln("Failed to create directory %s %v", dir, err)
        fail()
    }
}

run_cmd :: proc(command: []string) {
    fmt.printfln("> %s", strings.join(command, " ", context.temp_allocator))

    p, start_err := os.process_start(
        {command = command, stdout = os.stdout, stderr = os.stderr, stdin = os.stdin},
    )
    if start_err != nil {
        fmt.eprintfln("Failed to start '%s': %v", command[0], start_err)
        fail()
    }

    state, wait_err := os.process_wait(p)
    if wait_err != nil {
        fmt.eprintfln("Failed waiting on '%s': :%v", command[0], wait_err)
        fail()
    }
    if !state.exited || state.exit_code != 0 {
        fail(state.exit_code != 0 ? state.exit_code : 1)
    }
}

copy_runtime_libs :: proc(out_dir: string) {
    when ODIN_OS == .Windows {
        src := fmt.tprintf("%s/vendor/sdl3/SDL3.dll", ODIN_ROOT)
        dst := fmt.tprintf("%s/SDL3.dll", out_dir)

        // Do not copy if the lib already exists
        if os.exists(dst) {
            return
        }
        if !os.exists(src) {
            fmt.eprintfln("Could not find SDL3.dll at %s", src)
            fail()
        }
        if err := os.copy_file(dst, src); err != nil {
            fmt.eprintfln("Failed to copy SDL3.dll to %s: %v", dst, err)
            fail()
        }
    }
}

fail :: proc(code := 1) -> ! {
    // `odin run` skips deleting the compiled `build` runner on nonzero exit codes.
    if !strings.contains(os.args[0], BUILD_OUT_DIR) {
        when ODIN_OS == .Windows {
            // On Windows, move the running exe out of the repo root into `target/`
            if err := os.make_directory_all(BUILD_OUT_DIR); err != nil && err != .Exist {
                fmt.eprintfln("Failed to create directory %s %v", BUILD_OUT_DIR, err)
                os.exit(1)
            }
            dst := BUILD_OUT_DIR + "/build.exe"
            _ = os.remove(dst)
            _ = os.rename(os.args[0], dst)
        } else {
            // On Linux or macOS, unlink the exe directly
            _ = os.remove(os.args[0])
        }
    }
    os.exit(code)
}

/*
Recursively walk `root_dir` and collect every directory that contains at least one
`.odin` file.

Inputs:
- root_dir: Root directory path to search (e.g. `"src"`).
- allocator: Allocator used for the returned array and path strings (default: `context.allocator`).

Returns:
- A dynamic array of forward-slash-delimited directory paths relative to `root_dir`
*/
collect_package_dirs :: proc(root_dir: string, allocator := context.allocator) -> [dynamic]string {
    dirs := make([dynamic]string, allocator)

    pending_dirs := make([dynamic]string, context.temp_allocator)
    append(&pending_dirs, root_dir)
    for len(pending_dirs) > 0 {
        dir := pop(&pending_dirs)

        entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
        if err != nil {
            fmt.eprintfln("Failed to read directory %s: %v", dir, err)
            fail()
        }

        // Append all subdirectories to `pending_dirs`
        has_odin_file := false
        for entry in entries {
            if entry.type == .Directory {
                append(&pending_dirs, fmt.tprintf("%s/%s", dir, entry.name))
            } else if strings.has_suffix(entry.name, ".odin") {
                has_odin_file = true
            }
        }

        // Mark this as a package directory
        if has_odin_file {
            append(&dirs, strings.clone(dir, allocator))
        }
    }

    return dirs
}
