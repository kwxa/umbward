#+private package
package build

import "core:fmt"
import "core:os"
import "core:strings"

BUILD_OUT_DIR :: "target"
RELEASE_DIR :: BUILD_OUT_DIR + "/release"
DEBUG_DIR :: BUILD_OUT_DIR + "/debug"
DEBUG_ASAN_DIR :: BUILD_OUT_DIR + "/debug-asan"
TEST_DIR :: BUILD_OUT_DIR + "/test"

COLLECTION_FLAG :: "-collection:umbward=src"

when ODIN_OS == .Windows {
    EXE_EXT :: ".exe"
} else {
    EXE_EXT :: ""
}

Build_Mode :: enum {
    Debug,
    Release,
}

Build_Options :: struct {
    mode: Build_Mode,
    asan: bool, // Enable address sanitizer
}

main :: proc() {
    args := os.args[1:]
    cmd := len(args) > 0 ? args[0] : "run"

    switch cmd {
    case "run":
        opts := parse_build_options(args[1:], "Usage: odin run build -- run [--release] [--asan]")
        exe := build_package("sandbox", "sandbox", opts)
        run_cmd({exe})
    case "build":
        opts := parse_build_options(
            args[1:],
            "Usage: odin run build -- build [--release] [--asan]",
        )
        build_package("sandbox", "sandbox", opts)
    case "example":
        name, opts := parse_example_args(args[1:])
        package_dir := fmt.tprintf("examples/%s", name)
        if !os.exists(package_dir) {
            fmt.eprintfln("Example not found: %s", package_dir)
            fail()
        }
        exe := build_package(package_dir, name, opts)
        run_cmd({exe})
    case "shaders":
        fmt.println("NOT IMPLEMENTED YET")
        fail()
    case "check":
        run_all_checks()
    case "test":
        run_tests(args[1:])
    case "clean":
        clean_build_out_dir()
    case "help", "-h", "--help":
        print_usage()
    case:
        fmt.eprintfln("Unknown command: %s", cmd)
        print_usage()
        fail()
    }
}

@(private = "file")
build_package :: proc(
    package_dir, target_name: string,
    opts: Build_Options,
) -> (
    exe_path: string,
) {
    run_fast_checks()

    out_dir: string
    switch opts.mode {
    case .Debug:
        out_dir = opts.asan ? DEBUG_ASAN_DIR : DEBUG_DIR
    case .Release:
        out_dir = RELEASE_DIR
    }
    ensure_dir(out_dir)
    copy_runtime_libs(out_dir)

    exe_path = fmt.tprintf("%s/%s%s", out_dir, target_name, EXE_EXT)
    out_flag := fmt.tprintf("-out:%s", exe_path)

    cmd := make([dynamic]string, context.temp_allocator)
    append(&cmd, "odin", "build", package_dir, COLLECTION_FLAG, out_flag)

    switch opts.mode {
    case .Debug:
        append(&cmd, "-debug", "-vet", "-strict-style")
    case .Release:
        append(&cmd, "-o:speed", "-no-bounds-check", "-disable-assert")
    }
    if opts.asan {
        append(&cmd, "-sanitize:address")
    }

    run_cmd(cmd[:])

    return exe_path
}

@(private = "file")
run_tests :: proc(extra_args: []string) {
    run_fast_checks()

    if !os.exists("tests") {
        fmt.println("No tests/ directory found")
        return
    }

    test_pkgs := collect_package_dirs("tests", context.temp_allocator)
    if len(test_pkgs) == 0 {
        fmt.println("No test packages found under tests/")
        return
    }

    ensure_dir(TEST_DIR)

    asan := false
    has_bad_mem_define := false
    has_asan_flag := false
    forwarded_args := make([dynamic]string, 0, len(extra_args), context.temp_allocator)
    for arg in extra_args {
        if arg == "--asan" {
            asan = true
            continue
        }
        if strings.has_prefix(arg, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=") {
            has_bad_mem_define = true
        }
        if arg == "-sanitize:address" {
            has_asan_flag = true
        }
        append(&forwarded_args, arg)
    }

    for pkg_dir in test_pkgs {
        out_name, _ := strings.replace_all(pkg_dir, "/", "_", context.temp_allocator)
        out_flag := fmt.tprintf("-out:%s/%s%s", TEST_DIR, out_name, EXE_EXT)

        cmd := make([dynamic]string, context.temp_allocator)
        append(
            &cmd,
            "odin",
            "test",
            pkg_dir,
            COLLECTION_FLAG,
            out_flag,
            "-debug",
            "-vet",
            "-strict-style",
        )

        // Optionally define sanitize:address unless the user already specified otherwise
        if asan && !has_asan_flag {
            append(&cmd, "-sanitize:address")
        }

        // Define ODIN_TEST_FAIL_ON_BAD_MEMORY by default unless the user already specified otherwise
        if !has_bad_mem_define {
            append(&cmd, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true")
        }

        append(&cmd, ..forwarded_args[:])

        run_cmd(cmd[:])
    }
}

// Remove `BUILD_OUT_DIR`, or clear its entries safely when running from inside it.
@(private = "file")
clean_build_out_dir :: proc() {
    if !os.exists(BUILD_OUT_DIR) {
        return
    }

    running_from_target := false
    exe_info: os.File_Info
    if exe_path, exe_err := os.get_executable_path(context.temp_allocator); exe_err == nil {
        if info, stat_err := os.stat(exe_path, context.temp_allocator); stat_err == nil {
            exe_info = info
            target_info, target_err := os.stat(BUILD_OUT_DIR, context.temp_allocator)
            exe_dir_info, dir_err := os.stat(os.dir(exe_path), context.temp_allocator)
            running_from_target =
                target_err == nil && dir_err == nil && os.same_file(exe_dir_info, target_info)
        }
    }

    if !running_from_target {
        if err := os.remove_all(BUILD_OUT_DIR); err != nil {
            fmt.eprintfln("Failed to clean target/: %v", err)
            fail()
        }
        fmt.println("Cleaned target/")
        return
    }

    // Running from inside `target/` (e.g., via `-out:target/build`): delete every entry
    // except the currently running executable so Windows does not fail on a locked `.exe`.
    // `odin run` deletes the runner itself when this process exits.
    entries, read_err := os.read_all_directory_by_path(BUILD_OUT_DIR, context.temp_allocator)
    if read_err != nil {
        fmt.eprintfln("Failed to read target/: %v", read_err)
        fail()
    }
    for entry in entries {
        if os.same_file(entry, exe_info) {
            continue
        }
        if err := os.remove_all(entry.fullpath); err != nil {
            fmt.eprintfln("Failed to remove %s: %v", entry.fullpath, err)
            fail()
        }
    }
    fmt.println("Cleaned target/")
}

// Parse optional `--release` and `--asan` flags for build/run commands (defaults to `.Debug`).
@(private = "file")
parse_build_options :: proc(args: []string, usage: string) -> Build_Options {
    opts := Build_Options {
        mode = .Debug,
    }
    for arg in args {
        switch arg {
        case "--release":
            opts.mode = .Release
        case "--asan":
            opts.asan = true
        case:
            fmt.eprintfln("Unknown option: %s", arg)
            fmt.eprintln(usage)
            fail()
        }
    }
    if opts.mode == .Release && opts.asan {
        fmt.eprintln("Cannot combine --release and --asan")
        fmt.eprintln(usage)
        fail()
    }
    return opts
}

// Parse example name and optional `--release`/`--asan` flags in any order (defaults to `.Debug`).
@(private = "file")
parse_example_args :: proc(args: []string) -> (name: string, opts: Build_Options) {
    USAGE :: "Usage: odin run build -- example <name> [--release] [--asan]"
    opts.mode = .Debug
    for arg in args {
        if arg == "--release" {
            opts.mode = .Release
        } else if arg == "--asan" {
            opts.asan = true
        } else if strings.has_prefix(arg, "-") {
            fmt.eprintfln("Unknown option: %s", arg)
            fmt.eprintln(USAGE)
            fail()
        } else if len(name) == 0 {
            name = arg
        } else {
            fmt.eprintfln("Unexpected argument: %s", arg)
            fmt.eprintln(USAGE)
            fail()
        }
    }
    if len(name) == 0 {
        fmt.eprintln(USAGE)
        fail()
    }
    if opts.mode == .Release && opts.asan {
        fmt.eprintln("Cannot combine --release and --asan")
        fmt.eprintln(USAGE)
        fail()
    }
    return name, opts
}

@(private = "file")
print_usage :: proc() {
    fmt.println("Usage: odin run build -- <command>")
    fmt.println("  run [--release] [--asan]             Build and run sandbox (default: debug)")
    fmt.println("  build [--release] [--asan]           Build sandbox (default: debug)")
    fmt.println(
        "  example <name> [--release] [--asan]  Build and run examples/<name> (default: debug)",
    )
    fmt.println(
        "  shaders                              Compile shaders to target/shaders/ (not implemented yet)",
    )
    fmt.println(
        "  check                                Run package checks and cross-platform odin check",
    )
    fmt.println("  test [--asan] [odin-args...]         Run unit tests in tests/")
    fmt.println("  clean                                Remove target/ directory")
    fmt.println("  help                                 Print help/usage information")
}
