set windows-shell := ["cmd.exe", "/c"]

exe_ext := if os_family() == "windows" { ".exe" } else { "" }
runner := "target/build" + exe_ext

# Debug build and run sandbox (default)
run: _ensure-target
    @odin run build -out:{{runner}} -- run

# Debug build sandbox
build: _ensure-target
    @odin run build -out:{{runner}} -- build

# Release build sandbox
release: _ensure-target
    @odin run build -out:{{runner}} -- release

# Debug build and run examples/<name>
example name: _ensure-target
    @odin run build -out:{{runner}} -- example {{name}}

# Compile modified shaders
shaders: _ensure-target
    @odin run build -out:{{runner}} -- shaders

# Enforce package boundaries and cross-check all targets
check: _ensure-target
    @odin run build -out:{{runner}} -- check

# Run unit tests in tests/ (forwards extra odin test args)
test *args: _ensure-target
    @odin run build -out:{{runner}} -- test {{args}}

# Remove build artifacts in target/
clean: _ensure-target
    @odin run build -out:{{runner}} -- clean

# Print build orchestrator usage
help: _ensure-target
    @odin run build -out:{{runner}} -- help

[unix]
_ensure-target:
    @mkdir -p target

[windows]
_ensure-target:
    @if not exist target mkdir target
