#+private package
package build

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:strings"

Runner_Kind :: enum {
    Executable, // Must define `main` proc
    Test, // Must define >= 1 `@(test)` and have no `main` proc
}

Runner_Root :: struct {
    root_dir:        string,
    kind:            Runner_Kind,
    require_subdirs: bool, // e.g. `examples/<name>/` so there are no loose .odin files in `examples/`
    allow_umbward:   bool,
}

@(private = "file")
Runner_Summary :: struct {
    has_main:   bool,
    test_count: int,
}

RUNNER_ROOTS := []Runner_Root {
    {root_dir = "build", kind = .Executable, allow_umbward = false},
    {root_dir = "sandbox", kind = .Executable, allow_umbward = true},
    {root_dir = "examples", kind = .Executable, require_subdirs = false, allow_umbward = true},
    {root_dir = "tests", kind = .Test, allow_umbward = true},
}

check_runners :: proc() {
    violations := 0

    // Check roots
    for root in RUNNER_ROOTS {
        if !os.exists(root.root_dir) {
            continue
        }
        for pkg_dir in collect_package_dirs(root.root_dir, context.temp_allocator) {
            if root.require_subdirs && pkg_dir == root.root_dir {
                fmt.eprintfln(
                    "[PKG] %q must only contain runnable subdirectories, not loose .odin files",
                    root.root_dir,
                )
                violations += 1
                continue
            }
            pkg_violations := check_runner_package(pkg_dir, root)
            if pkg_violations == 0 {
                fmt.printfln("Runner check for package %q passed.", pkg_dir)
            }
            violations += pkg_violations
        }
    }

    if violations > 0 {
        fmt.eprintfln("Runner checks failed with %d violation(s).", violations)
        fail()
    }
    fmt.println("All runner checks passed.")
}

@(private = "file")
check_runner_package :: proc(pkg_dir: string, root: Runner_Root) -> (violations: int) {
    entries, err := os.read_all_directory_by_path(pkg_dir, context.temp_allocator)
    if err != nil {
        fmt.eprintfln("Failed to read directory %s: %v", pkg_dir, err)
        fail()
    }

    summary := Runner_Summary{}
    for entry in entries {
        if entry.type == .Directory || !strings.has_suffix(entry.name, ".odin") {
            continue
        }
        violations += check_runner_file(entry, root, &summary)
    }

    switch root.kind {
    case .Executable:
        if !summary.has_main {
            fmt.eprintfln("[PKG] Executable package %q must define `main` proc", pkg_dir)
            violations += 1
        }
    case .Test:
        if summary.test_count == 0 {
            fmt.eprintfln("[PKG] Test package %q must define at least one `@(test)` proc", pkg_dir)
            violations += 1
        }
    }

    return violations
}

@(private = "file")
check_runner_file :: proc(
    file_info: os.File_Info,
    root: Runner_Root,
    summary: ^Runner_Summary,
) -> (
    violations: int,
) {
    assert(summary != nil, "summary must be non-nil")
    file_bytes, err := os.read_entire_file_from_path(file_info.fullpath, context.temp_allocator)
    if err != nil {
        fmt.eprintfln("Failed to read file %s: %v", file_info.fullpath, err)
        fail()
    }

    // Parse file
    file := ast.File {
        fullpath = file_info.fullpath,
        src      = string(file_bytes),
    }
    p := parser.default_parser()
    parser.parse_file(&p, &file)

    // Check imports
    for imp in file.imports {
        if !check_runner_import(imp, root.allow_umbward, file_info.fullpath) {
            violations += 1
        }
    }

    // Check tags
    file_tags := parser.parse_file_tags(file, context.temp_allocator)
    if file_tags.private == .Public {
        fmt.eprintfln(
            "[PKG] %s: runner files must declare `#+private file` or `#+private package`",
            file_info.fullpath,
        )
        violations += 1
    }

    // Check declarations
    violations += check_runner_decls(file.decls[:], root.kind, file_info.fullpath, summary)

    return violations
}

@(private = "file")
check_runner_import :: proc(
    imp: ^ast.Import_Decl,
    allow_umbward: bool,
    file_fullpath: string,
) -> bool {
    assert(imp != nil, "imp must be non-nil")
    imp_path := strings.trim(imp.fullpath, "\"`")

    // Disallow relative imports
    collection, sep, _ := strings.partition(imp_path, ":")
    if sep == "" {
        fmt.eprintfln(
            "[DEP] %s:%d: relative import %q is not allowed",
            file_fullpath,
            imp.pos.line,
            imp_path,
        )
        return false
    }

    switch collection {
    // Allow `core` and `base` packages
    case "core", "base":
        return true
    // Conditionally allow `umbward` packages
    case "umbward":
        if allow_umbward {
            return true
        }
    }

    // Fail otherwise
    fmt.eprintfln(
        "[DEP] %s:%d: runner package is not allowed to import %q",
        file_fullpath,
        imp.pos.line,
        imp_path,
    )
    return false
}

@(private = "file")
check_runner_decls :: proc(
    decls: []^ast.Stmt,
    kind: Runner_Kind,
    file_fullpath: string,
    summary: ^Runner_Summary,
) -> (
    violations: int,
) {
    assert(summary != nil, "summary must be non-nil")
    for decl in decls {
        violations += check_runner_stmt(decl, kind, file_fullpath, summary)
    }
    return violations
}

@(private = "file")
check_runner_stmt :: proc(
    stmt: ^ast.Stmt, // Optional: nil for absent AST sub-nodes (e.g. When_Stmt.else_stmt)
    kind: Runner_Kind,
    file_fullpath: string,
    summary: ^Runner_Summary,
) -> (
    violations: int,
) {
    assert(summary != nil, "summary must be non-nil")
    if stmt == nil {
        return 0
    }

    #partial switch s in stmt.derived {
    // If this is a block statement, check all declarations inside
    case ^ast.Block_Stmt:
        return check_runner_decls(s.stmts, kind, file_fullpath, summary)

    // If this is a when statement, check each block separately and sum together
    case ^ast.When_Stmt:
        violations += check_runner_stmt(s.body, kind, file_fullpath, summary)
        violations += check_runner_stmt(s.else_stmt, kind, file_fullpath, summary)
        return violations

    // If this is any named declaration (variables, constants, procedures, structs, enums, type aliases)
    case ^ast.Value_Decl:
        is_test := has_attr(s.attributes[:], "test")

        // Check identifiers
        for name_expr in s.names {
            ident, ok := name_expr.derived.(^ast.Ident)
            if !ok {
                continue
            }
            // Violation if `main` proc found in test file
            if ident.name == "main" {
                summary.has_main = true
                if kind == .Test {
                    fmt.eprintfln(
                        "[PKG] %s:%d: test package must not define `main`",
                        file_fullpath,
                        ident.pos.line,
                    )
                    violations += 1
                }
                continue
            }

            if is_test {
                summary.test_count += 1
            }
        }
    }

    return violations
}

@(private = "file")
has_attr :: proc(attrs: []^ast.Attribute, name: string) -> bool {
    for attr in attrs {
        for elem in attr.elems {
            #partial switch e in elem.derived {
            case ^ast.Ident:
                if e.name == name {
                    return true
                }

            case ^ast.Field_Value:
                if field, ok := e.field.derived.(^ast.Ident); ok && field.name == name {
                    return true
                }
            }
        }
    }
    return false
}
