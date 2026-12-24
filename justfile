set windows-shell := ["cmd.exe", "/c"]

exe_ext := if os_family() == "windows" { ".exe" } else { "" }
runner := "target/build" + exe_ext

# Build and run sandbox (default; pass --release for release mode)
run *args: _ensure-target
    @odin run build -out:{{runner}} -- run {{args}}

# Build sandbox (pass --release for release mode)
build *args: _ensure-target
    @odin run build -out:{{runner}} -- build {{args}}

# Build and run examples/<name> (pass --release for release mode)
example name *args: _ensure-target
    @odin run build -out:{{runner}} -- example {{name}} {{args}}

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
