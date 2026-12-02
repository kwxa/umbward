package build

import "core:fmt"
import "core:os"

BUILD_OUT_DIR :: "target"
RELEASE_DIR :: BUILD_OUT_DIR + "/release"
DEBUG_DIR :: BUILD_OUT_DIR + "/debug"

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

main :: proc() {
    args := os.args[1:]
    cmd := len(args) > 0 ? args[0] : "run"

    // Clean up any failed runner from last time
    _ = os.remove(BUILD_OUT_DIR + "/build.exe")

    switch cmd {
    case "run":
        exe := build_package("sandbox", "sandbox", .Debug)
        run_cmd({exe})
    case "build":
        build_package("sandbox", "sandbox", .Debug)
    case "release":
        build_package("sandbox", "sandbox", .Release)
    case "example":
        if len(args) < 2 {
            fmt.eprintln("Usage: odin run build.odin -file -- example <name>")
            fail()
        }
        name := args[1]
        package_dir := fmt.tprintf("examples/%s", name)
        if !os.exists(package_dir) {
            fmt.eprintfln("Example not found: %s", package_dir)
            fail()
        }
        exe := build_package(package_dir, name, .Debug)
        run_cmd({exe})
    case "shaders":
        fmt.println("NOT IMPLEMENTED YET")
        fail()
    case "check":
        run_checks()
    case "test":
        fmt.println("NOT IMPLEMENTED YET")
        fail()
    case "clean":
        if os.exists(BUILD_OUT_DIR) {
            if err := os.remove_all(BUILD_OUT_DIR); err != nil {
                fmt.eprintfln("Failed to clean target/: %v", err)
                fail()
            }
            fmt.println("Cleaned target/")
        }
    case "help", "-h", "--help":
        print_usage()
    case:
        fmt.eprintfln("Unknown command: %s", cmd)
        print_usage()
        fail()
    }
}

build_package :: proc(package_dir, target_name: string, mode: Build_Mode) -> (exe_path: string) {
    check_dependencies()

    out_dir := mode == .Release ? RELEASE_DIR : DEBUG_DIR
    ensure_dir(out_dir)
    copy_runtime_libs(out_dir)

    exe_path = fmt.tprintf("%s/%s%s", out_dir, target_name, EXE_EXT)
    out_flag := fmt.tprintf("-out:%s", exe_path)

    cmd := make([dynamic]string, context.temp_allocator)
    append(&cmd, "odin", "build", package_dir, COLLECTION_FLAG, out_flag)

    switch mode {
    case .Debug:
        append(&cmd, "-debug", "-vet", "-strict-style")
    case .Release:
        append(&cmd, "-o:speed", "-no-bounds-check")
    }

    run_cmd(cmd[:])

    return exe_path
}

print_usage :: proc() {
    fmt.println("Usage: odin run build -- <command>")
    fmt.println("  run             Compile shaders, debug build, and run sandbox (default)")
    fmt.println("  build           Compile shaders and debug build sandbox")
    fmt.println("  release         Compile shaders and release build sandbox")
    fmt.println("  example <name>  Build and run examples/<name>")
    fmt.println("  shaders         Compile modified shaders to build/shaders/")
    fmt.println("  check           Run odin check with -vet -strict-style")
    fmt.println("  test            Run odin test on engine packages")
    fmt.println("  clean           Remove target/ directory")
    fmt.println("  help            Print help/usage information")
}
