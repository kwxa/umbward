#+private package
package build

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:slice"
import "core:strings"

@(private = "file")
Scoped_Import :: struct {
    file_prefix: string,
    import_path: string,
}

@(private = "file")
Lib_Rule :: struct {
    package_dir:             string,
    import_whitelist:        []string, // Allowed `umbward:*` and `vendor:*` imports
    scoped_import_whitelist: []Scoped_Import,
}

// Single source of truth for Umbward's package dependency DAG:
//   window ──▶ surface ◀── renderer ──▶ resources
@(private = "file")
LIB_RULES := []Lib_Rule {
    {package_dir = "src/surface", import_whitelist = {}},
    {package_dir = "src/resources", import_whitelist = {}},
    {package_dir = "src/window", import_whitelist = {"umbward:surface", "vendor:sdl3"}},
    {
        package_dir = "src/renderer",
        import_whitelist = {"umbward:surface", "umbward:resources"},
        scoped_import_whitelist = {{file_prefix = "vk_", import_path = "vendor:vulkan"}},
    },
}

check_libs :: proc() {
    violations := 0

    // Check `src`
    for pkg_dir in collect_package_dirs("src", context.temp_allocator) {
        rule, ok := find_lib_rule(pkg_dir)
        if !ok {
            fmt.eprintfln(
                "[DEP] Unregistered package %q - add it to LIB_RULES in %s",
                pkg_dir,
                #file,
            )
            violations += 1
            continue
        }

        pkg_violations := check_lib_package(rule)
        if pkg_violations == 0 {
            fmt.printfln("Library check for package %q passed.", pkg_dir)
        }
        violations += pkg_violations
    }

    if violations > 0 {
        fmt.eprintfln("Library checks failed with %d violation(s).", violations)
        fail()
    }
    fmt.println("All library checks passed.")
}

is_leaf_lib :: proc(pkg_dir: string) -> bool {
    rule, ok := find_lib_rule(pkg_dir)
    return ok && len(rule.import_whitelist) == 0 && len(rule.scoped_import_whitelist) == 0
}

@(private = "file")
check_lib_package :: proc(rule: Lib_Rule) -> (violations: int) {
    entries, err := os.read_all_directory_by_path(rule.package_dir, context.temp_allocator)
    if err != nil {
        fmt.eprintfln("Failed to read directory %s: %v", rule.package_dir, err)
        fail()
    }

    for entry in entries {
        if entry.type == .Directory || !strings.has_suffix(entry.name, ".odin") {
            continue
        }
        violations += check_lib_file(entry, rule)
    }
    return violations
}

@(private = "file")
check_lib_file :: proc(file_info: os.File_Info, rule: Lib_Rule) -> (violations: int) {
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
        if !check_lib_import(imp, rule, file_info.name, file_info.fullpath) {
            violations += 1
        }
    }
    return violations
}

@(private = "file")
check_lib_import :: proc(
    imp: ^ast.Import_Decl,
    rule: Lib_Rule,
    file_name: string,
    file_fullpath: string,
) -> (
    valid_import: bool,
) {
    assert(imp != nil, "imp must be non-nil")
    imp_path := strings.trim(imp.fullpath, "\"`")

    // Reject relative imports like "../window"
    collection, sep, _ := strings.partition(imp_path, ":")
    if sep == "" {
        fmt.eprintfln(
            "[DEP] %s:%d: relative import %q is not allowed; use `umbward:` collection",
            file_fullpath,
            imp.pos.line,
            imp_path,
        )
        return false
    }

    // Always allow standard library imports
    if collection == "core" || collection == "base" {
        return true
    }

    // Package-wide import whitelist
    if slice.contains(rule.import_whitelist, imp_path) {
        return true
    }

    // Scoped import whitelist (e.g. `vk_*.odin` -> `vendor:vulkan`)
    if req_prefix, found := find_scoped_import_prefix(rule, imp_path); found {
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
find_scoped_import_prefix :: proc(
    rule: Lib_Rule,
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
Look up the `Lib_Rule` in `LIB_RULES` matching `package_dir`.

Inputs:
- package_dir: Forward-slash-delimited package directory path (e.g. `"src/window"`).

Returns:
- rule: The matching `Lib_Rule`, or a zero value if none was found.
- ok: `true` if a rule exists for `package_dir` and `false` otherwise.
*/
@(private = "file")
find_lib_rule :: proc(package_dir: string) -> (rule: Lib_Rule, ok: bool) {
    for r in LIB_RULES {
        if r.package_dir == package_dir {
            return r, true
        }
    }

    return {}, false
}
