# Umbward Engine

A cross-platform (Windows, Linux, macOS) game and rendering engine written in **Odin** with minimal dependencies (`vendor:vulkan` and `vendor:sdl3`), targeting a **hybrid rasterizer/raytracer** on modern Vulkan 1.3+.

> Currently in early development (building toward the triangle milestone).

- **Modern Vulkan 1.3+:** dynamic rendering, `synchronization2`, timeline semaphores, Buffer Device Address, bindless descriptors, and an immediate-mode render graph.
- **Minimal footprint:** zero third-party build systems—everything builds, checks, and tests through a self-contained Odin build orchestrator.

## Prerequisites

- **[Odin](https://odin-lang.org/)** compiler
- **Vulkan 1.3+ GPU driver** (plus the Vulkan SDK if you want validation layers)
- **SDL3 runtime library** — installed on your system on macOS/Linux; copied automatically from `vendor:sdl3` on Windows

<details>
<summary>Custom Vulkan loader path (<code>VULKAN_SDK</code>)</summary>

If the Vulkan loader is not in a standard system path, set `VULKAN_SDK` to your SDK root:

- **macOS:** `~/VulkanSDK/<version>/macOS`
- **Linux:** `~/VulkanSDK/<version>/x86_64`

</details>

## Building & Running

Run all commands from the repository root. To debug-build and launch the sandbox immediately:

```sh
odin run build
```

### Commands

| Command | Description |
| --- | --- |
| `odin run build -- run` | Debug build and run `sandbox/` (default when no command is given) |
| `odin run build -- build` | Debug build `sandbox/` (`-debug -vet -strict-style`) |
| `odin run build -- release` | Release build `sandbox/` (`-o:speed -no-bounds-check`) |
| `odin run build -- check` | Enforce package boundaries and cross-check Windows, Linux, and macOS |
| `odin run build -- test [odin-args...]` | Run unit tests in `tests/` (`-debug -vet -strict-style`) |
| `odin run build -- example <name>` | Debug build and run `examples/<name>` |
| `odin run build -- clean` | Remove `target/` |

### Static Checks

`check` diagnostics use two prefixes:

- **`[DEP]`** — relative/disallowed imports or an unregistered `src/` package.
- **`[PKG]`** — missing `main`/`@(test)` entry points, missing `#+private` tags, or invalid directory layout.

### Testing

Extra arguments after `test` are forwarded directly to `odin test`.

<details>
<summary>Common <code>odin test</code> examples</summary>

```sh
# Filter to specific tests (quote the argument in PowerShell)
odin run build -- test '-define:ODIN_TEST_NAMES=test_slot_map_insert,test_slot_map_get'

# Fail on memory leaks/bad frees and report memory usage
odin run build -- test \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true

# Single-threaded run, keeping the binary in target/test/ for debugging
odin run build -- test -keep-executable -define:ODIN_TEST_THREADS=1
```

</details>

## Architecture

Dependencies flow strictly along the arrows:

```text
window ──▶ surface ◀── renderer ──▶ resources
```

- **Package boundaries:** `src/` maps to the `umbward` collection (`-collection:umbward=src`, e.g., `import "umbward:renderer"`). `surface` decouples `window` from `renderer`, keeping `renderer` SDL3-free for headless or standalone use.
- **Renderer internals:** Presentation targets (`Display` and swapchains) live inside `renderer`, while the Vulkan implementation remains package-private in `vk_*.odin`.
- **Shaders (planned):** Built-in renderer shaders live in `src/renderer/shaders/` and app/material shaders live in `assets/shaders/`; both compile to SPIR-V (`.spv`) in `target/shaders/` for runtime loading.

## Project Layout

```text
umbward/
├── build/          # Cross-platform build & check orchestrator
├── src/            # Engine libraries (umbward collection)
│   ├── surface/    # Zero-dependency OS surface handles (Win32, X11, Wayland, Cocoa)
│   ├── resources/  # Generational handles, Slot_Map, and GPU resource descriptors
│   ├── window/     # SDL3 windowing, input, events, and native surface extraction
│   └── renderer/   # Backend-agnostic rendering API + Vulkan backend
├── sandbox/        # Active development testbed executable
├── examples/       # Standalone focused demos (examples/<name>/)
├── tests/          # Unit tests
├── assets/         # (planned) Runtime assets (models, textures, fonts, app shaders)
└── target/         # Generated outputs: debug/, release/, test/, shaders/ (.gitignored)
```

## Tooling & Conventions

- [ols.json](ols.json) — Odin Language Server configuration (`umbward` → `src`)
- [odinfmt.json](odinfmt.json) — 4-space code formatting
- [AGENTS.md](AGENTS.md) — detailed architecture invariants and coding conventions
