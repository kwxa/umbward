package build

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:slice"
import "core:strings"

Scoped_Import :: struct {
    file_prefix: string,
    import_path: string,
}

Package_Rule :: struct {
    package_dir:             string,
    import_whitelist:        []string, // Allowed `umbward:*` and `vendor:*` imports
    scoped_import_whitelist: []Scoped_Import,
}

// Single source of truth for Umbward's package dependency DAG:
//   window ──▶ surface ◀── renderer ──▶ resources
DEP_RULES := []Package_Rule {
    {package_dir = "src/surface", import_whitelist = {}},
    {package_dir = "src/resources", import_whitelist = {}},
    {package_dir = "src/window", import_whitelist = {"umbward:surface", "vendor:sdl3"}},
    {
        package_dir = "src/renderer",
        import_whitelist = {"umbward:surface", "umbward:resources"},
        scoped_import_whitelist = {{file_prefix = "vk_", import_path = "vendor:vulkan"}},
    },
}

run_checks :: proc() {
    check_dependencies()
    check_compile()
}

@(private)
check_dependencies :: proc() {
    violations := 0

    pkg_dirs := collect_package_dirs("src", context.temp_allocator)
    for pkg_dir in pkg_dirs {
        rule, ok := find_rule(pkg_dir)
        if !ok {
            fmt.eprintfln(
                "[DEP] Unregistered package %q - add it to DEP_RULES in %s",
                pkg_dir,
                #file,
            )
            violations += 1
            continue
        }

        pkg_violations := check_package_imports(rule)
        if pkg_violations == 0 {
            fmt.printfln("Dependency check for package %q passed.", pkg_dir)
        }
        violations += pkg_violations
    }

    if violations > 0 {
        fmt.eprintfln("Dependency check failed with %d violation(s).", violations)
        fail()
    }
    fmt.println("All dependency checks passed.")
}

@(private = "file")
check_package_imports :: proc(rule: Package_Rule) -> (violations: int) {
    entries, err := os.read_all_directory_by_path(rule.package_dir, context.temp_allocator)
    if err != nil {
        fmt.eprintfln("Failed to read directory %s: %v", rule.package_dir, err)
        fail()
    }

    for entry in entries {
        if entry.type == .Directory || !strings.has_suffix(entry.name, ".odin") {
            continue
        }
        violations += check_file_imports(entry, rule)
    }
    return violations
}

@(private = "file")
check_file_imports :: proc(file_info: os.File_Info, rule: Package_Rule) -> (violations: int) {
    file_bytes, err := os.read_entire_file_from_path(file_info.fullpath, context.temp_allocator)
    if err != nil {
        fmt.eprintfln("Failed to read file %s: %v", file_info.fullpath, err)
        fail()
    }

    file := ast.File {
        fullpath = file_info.fullpath,
        src      = string(file_bytes),
    }
    p := parser.default_parser()
    parser.parse_file(&p, &file)

    for imp in file.imports {
        if !check_import(imp, rule, file_info.name, file_info.fullpath) {
            violations += 1
        }
    }
    return violations
}

@(private = "file")
check_import :: proc(
    imp: ^ast.Import_Decl,
    rule: Package_Rule,
    file_name: string,
    file_fullpath: string,
) -> (
    valid_import: bool,
) {
    imp_path := strings.trim(imp.fullpath, "\"`")

    // Always allow standard library imports
    if strings.has_prefix(imp_path, "core:") || strings.has_prefix(imp_path, "base:") {
        return true
    }

    // Reject relative imports like "../window"
    if !strings.contains(imp_path, ":") {
        fmt.eprintfln(
            "[DEP] %s:%d: relative import %q is not allowed; use `umbward:` collection",
            file_fullpath,
            imp.pos.line,
            imp_path,
        )
        return false
    }

    // Package-wide import whitelist
    if slice.contains(rule.import_whitelist, imp_path) {
        return true
    }

    // Scoped import whitelist (e.g. `vk_*.odin` -> `vendor:vulkan`)
    if req_prefix, found := find_file_import_prefix(rule, imp_path); found {
        if strings.has_prefix(file_name, req_prefix) {
            return true
        }
        fmt.eprintfln(
            "[DEP] %s:%d: only %s*.odin files in %q may import %q",
            file_fullpath,
            imp.pos.line,
            req_prefix,
            rule.package_dir,
            imp_path,
        )
        return false
    }

    fmt.eprintfln(
        "[DEP] %s:%d: package %q is not allowed to import %q",
        file_fullpath,
        imp.pos.line,
        rule.package_dir,
        imp_path,
    )
    return false
}

@(private = "file")
find_file_import_prefix :: proc(
    rule: Package_Rule,
    imp_path: string,
) -> (
    file_prefix: string,
    ok: bool,
) {
    for entry in rule.scoped_import_whitelist {
        if entry.import_path == imp_path {
            return entry.file_prefix, true
        }
    }
    return "", false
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
@(private = "file")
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

/*
Look up the `Package_Rule` in `DEP_RULES` matching `package_dir`.

Inputs:
- package_dir: Forward-slash-delimited package directory path (e.g. `"src/window"`).

Returns:
- rule: The matching `Package_Rule`, or a zero value if none was found.
- ok: `true` if a rule exists for `package_dir` and `false` otherwise.
*/
@(private = "file")
find_rule :: proc(package_dir: string) -> (rule: Package_Rule, ok: bool) {
    for r in DEP_RULES {
        if r.package_dir == package_dir {
            return r, true
        }
    }

    return {}, false
}

@(private = "file")
check_compile :: proc() {
    targets := []string{"windows_amd64", "linux_amd64", "darwin_arm64"}

    // Cross-check every library package in `src/` across supported desktop targets
    for pkg_dir in collect_package_dirs("src", context.temp_allocator) {
        rule, _ := find_rule(pkg_dir)
        is_leaf := len(rule.import_whitelist) == 0 && len(rule.scoped_import_whitelist) == 0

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

    // Cross-check `build/` without `-collection:umbward=src` so it stays independent of engine packages
    for target in targets {
        run_cmd(
            {"odin", "check", "build", "-vet", "-strict-style", fmt.tprintf("-target:%s", target)},
        )
    }
}
