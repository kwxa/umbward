# Umbward Engine

A cross-platform game and rendering engine written in **Odin** with minimal dependencies (`vendor:vulkan` + `vendor:sdl3`), targeting a **hybrid rasterizer/raytracer** built on modern Vulkan 1.3+ (dynamic rendering, `synchronization2`, timeline semaphores, Buffer Device Address, bindless descriptors, and an immediate-mode render graph).

## Prerequisites

- [Odin](https://odin-lang.org/) compiler
- Vulkan 1.3+ compatible GPU driver (and the Vulkan SDK for validation layers). If the Vulkan loader isn't installed in a standard system location, set the `VULKAN_SDK` environment variable to your SDK root (e.g., `~/VulkanSDK/<version>/macOS` on macOS or `~/VulkanSDK/<version>/x86_64` on Linux) so the renderer can locate it.
- SDL3 runtime library (on macOS/Linux, installed on the system; on Windows, copied automatically from Odin's `vendor:sdl3`)

## Building & Running

All commands run through the Odin build orchestrator from the repository root:

```sh
odin run build -- run                 # Debug build & run sandbox (default)
odin run build -- build               # Debug build sandbox (-debug -vet -strict-style)
odin run build -- release             # Release build sandbox (-o:speed -no-bounds-check)
odin run build -- check               # Enforce package boundaries & cross-check Win/Linux/macOS
odin run build -- test [odin-args...] # Run odin test on packages in tests/ (-debug -vet -strict-style)
odin run build -- example <name>      # Debug build & run examples/<name>
odin run build -- clean               # Remove target/
```

Check diagnostics use two prefixes:
- `[DEP]` — import and dependency violations (relative or disallowed imports, or an unregistered `src/` package).
- `[PKG]` — package contract violations (missing `main`/`@(test)` entry points, missing `#+private` tags, or invalid directory layout).

Any extra arguments passed after `test` are forwarded directly to `odin test` (both `core:testing` `-define:ODIN_TEST_*` options and compiler flags):

```sh
# Filter to specific tests (comma-separated; quote in PowerShell)
odin run build -- test '-define:ODIN_TEST_NAMES=test_slot_map_insert,test_slot_map_get'

# Fail on memory leaks/bad frees and print memory usage for every test
odin run build -- test -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true

# Run single-threaded and keep the test binary in target/test/ (e.g., for debugging)
odin run build -- test -keep-executable -define:ODIN_TEST_THREADS=1
```

## Directory Structure

```text
umbward/
├── .gitignore
├── AGENTS.md                 # Architecture & coding conventions for AI agents
├── ols.json                  # Odin Language Server config (`umbward` -> `src`)
├── odinfmt.json              # Code formatter config (4-space indentation)
├── README.md
│
├── build/                    # Cross-platform Odin build orchestrator (`odin run build -- <cmd>`)
│   ├── main.odin
│   ├── check.odin
│   ├── check_libs.odin
│   ├── check_runners.odin
│   └── helpers.odin
│
├── src/                      # Engine & library packages (`-collection:umbward=src`)
│   ├── surface/              # Zero-dependency native OS surface handles (Win32, X11, Wayland, Cocoa)
│   │   └── surface.odin
│   ├── resources/            # Shared generational handles, `Slot_Map`, & GPU resource descriptors
│   │   ├── resources.odin    # `Handle` (64-bit `bit_field`), `INVALID_HANDLE`, `handle_is_valid`
│   │   ├── slot_map.odin     # Dense generational `Slot_Map($H, $T)` with per-pool `tag`
│   │   ├── texture.odin      # `Texture` handle, formats, usage flags, descriptors & subresources
│   │   ├── buffer.odin       # `Buffer` handle
│   │   └── sampler.odin      # (planned)
│   ├── window/               # SDL3 windowing, input, events, and native surface extraction
│   │   ├── window.odin
│   │   ├── surface.odin
│   │   ├── events.odin
│   │   └── input.odin
│   └── renderer/             # Backend-agnostic rendering library (Vulkan backend package-private)
│       ├── renderer.odin     # Lifecycle, `Handle_Tag`, resource CRUD, BDA/bindless accessors
│       ├── display.odin      # Public `Display` handle, resize/create API, `display_get_texture`, `is_display_handle`
│       ├── pipeline.odin     # `Pipeline` handle, shaders, graphics & compute pipelines
│       ├── commands.odin     # Pure-data Graphics, Compute, and Transfer command structs
│       ├── rendergraph.odin  # Immediate-mode per-frame render graph
│       ├── vk_backend.odin   # `Vk_Backend` root struct, `Vk_Frame`, resource pools, lifecycle
│       ├── vk_device.odin    # `Vk_Device` struct & device initialization orchestration
│       ├── vk_instance.odin  # Vulkan 1.3 instance creation, extension/layer queries, proc loading
│       ├── vk_debug.odin     # `VkDebugUtilsMessengerEXT` create info & validation callback
│       ├── vk_physical.odin  # Physical device selection/scoring, queue selection, `Vk_Physical_Capabilities`
│       ├── vk_queue.odin     # `Vk_Queue_Kind`, `Vk_Queue_Family`, `Vk_Queue`
│       ├── vk_commands.odin  # `Vk_Cmd_Pool`, `Vk_Cmd_Recorder`, `vk.Cmd*` recording helpers
│       ├── vk_display.odin   # `Vk_Display`, `vk_surface_create/destroy`, acquire/present lifecycle
│       ├── vk_swapchain.odin # `Vk_Swapchain`, `Vk_Swapchain_Texture`, exclusive-mode recreate/destroy
│       ├── vk_memory.odin    # GPU memory sub-allocator & staging ring buffer
│       ├── vk_resources.odin # Buffers, samplers, global bindless heap, deferred deletion
│       ├── vk_texture.odin   # `Vk_Texture`, external image wrapping, sub-view caching, `Vk_Texture_Ref`
│       ├── vk_pipeline.odin  # Shader modules & Vulkan pipeline creation
│       ├── vk_rendergraph.odin # Render graph compilation (barriers/QFOT/transitions) & recording
│       └── shaders/          # (planned) Built-in shared shader includes (bindless/BDA helpers)
│
├── sandbox/                  # Active testbed executable for developing and testing engine features
│   └── main.odin
│
├── examples/                 # Standalone focused demo/test executables (`examples/<name>/`)
│   └── triangle.odin         # Placeholder (planned: `examples/triangle/main.odin`)
│
├── tests/                    # Unit test packages (`odin run build -- test`)
│   └── slot_map_tests.odin   # `Slot_Map` unit tests
│
├── assets/                   # (planned) Runtime assets
│   ├── models/               # .glb / .gltf / .obj
│   ├── textures/             # .png / .ktx2 / .dds / .hdr
│   ├── fonts/                # .ttf / .otf
│   └── shaders/              # App/material shaders (GLSL & Slang)
│
└── target/                   # Generated build outputs (.gitignored)
    ├── shaders/              # Compiled SPIR-V (.spv) shaders
    ├── debug/                # Debug binaries
    ├── release/              # Release binaries
    └── test/                 # Temporary test binaries (kept only with `-keep-executable`)
```

### Layout Notes

- **`src/`** is exposed as the `umbward` Odin collection (`-collection:umbward=src`), allowing clean imports like `import "umbward:renderer"`, `import "umbward:resources"`, `import "umbward:surface"`, and `import "umbward:window"`.
- **Package boundaries & dependencies:**
  ```text
  window ──▶ surface ◀── renderer ──▶ resources
  ```
  - **`src/surface/`** is a zero-dependency leaf package holding native OS surface handles (`Win32`, `X11`, `Wayland`, `Cocoa`), allowing `window` and `renderer` to interoperate without coupling `renderer` to `window` or SDL3.
  - **`src/resources/`** holds shared generational handles (`Handle`, `Texture`, `Buffer`, and planned `Sampler`), `Slot_Map`, and descriptor structs used across engine packages.
  - **`src/renderer/`** stays strictly free of `vendor:sdl3` (supporting headless rendering and standalone library use). Presentation targets (`Display`: surface, swapchain, and acquire/present sync) live inside `src/renderer/` alongside the package-private `vk_*.odin` Vulkan backend, with `Display` handles reinterpretable as `resources.Texture` via `Handle.tag` and all images kept in `.EXCLUSIVE` queue sharing mode for explicit render-graph barriers.
- **`sandbox/`** is the main scratchpad executable used during active engine development, separate from the focused, self-contained demos in **`examples/`**.
- **`tests/`** holds unit tests using the `umbward:` collection, checked with `-no-entry-point` during `check` and executed via `odin run build -- test`.
- **`assets/`** stores runtime data and app/material shaders; compiled SPIR-V outputs and executables go into **`target/`**.
- **Shaders** are split by ownership and build stage:
  - **`src/renderer/shaders/`** holds built-in shader sources required by the renderer itself (e.g., shared headers, default passes, post-processing, debug drawing), keeping the renderer self-contained.
  - **`assets/shaders/`** holds application- and material-specific shader sources used by scenes, games, or demos.
  - **`target/shaders/`** holds the compiled SPIR-V (`.spv`) outputs generated by `build/` from both source locations—the runtime loads only compiled artifacts from here (never raw shader sources directly).
