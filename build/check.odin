#+private package
package build

import "core:fmt"
import "core:os"

run_fast_checks :: proc() {
    check_libs()
    check_runners()
}

run_all_checks :: proc() {
    run_fast_checks()
    check_compile()
}

@(private = "file")
check_compile :: proc() {
    targets := []string{"windows_amd64", "linux_amd64", "darwin_arm64"}

    // Cross-check every library package in `src/` across supported desktop targets
    for pkg_dir in collect_package_dirs("src", context.temp_allocator) {
        is_leaf := is_leaf_lib(pkg_dir)

        for target in targets {
            cmd := make([dynamic]string, context.temp_allocator)
            append(&cmd, "odin", "check", pkg_dir)
            if !is_leaf {
                append(&cmd, COLLECTION_FLAG)
            }
            append(
                &cmd,
                "-vet",
                "-strict-style",
                "-no-entry-point",
                fmt.tprintf("-target:%s", target),
            )
            run_cmd(cmd[:])
        }
    }

    // Check every executable package in `sandbox/` and `examples/` on host OS
    for root in ([]string{"sandbox", "examples"}) {
        if !os.exists(root) {
            continue
        }
        for pkg_dir in collect_package_dirs(root, context.temp_allocator) {
            run_cmd({"odin", "check", pkg_dir, COLLECTION_FLAG, "-vet", "-strict-style"})
        }
    }

    // Check every test package in `tests/` on host OS (no `main` entry point)
    if os.exists("tests") {
        for pkg_dir in collect_package_dirs("tests", context.temp_allocator) {
            run_cmd(
                {
                    "odin",
                    "check",
                    pkg_dir,
                    COLLECTION_FLAG,
                    "-vet",
                    "-strict-style",
                    "-no-entry-point",
                },
            )
        }
    }

    // Cross-check `build/` without `-collection:umbward=src` so it stays independent of engine packages
    for target in targets {
        run_cmd(
            {"odin", "check", "build", "-vet", "-strict-style", fmt.tprintf("-target:%s", target)},
        )
    }
}
