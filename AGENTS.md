# AGENTS.md — Umbward Engine

Cross-platform **Odin** game/rendering engine (`vendor:vulkan`, `vendor:sdl3`), targeting a **hybrid rasterizer/raytracer** on Vulkan 1.3+ (dynamic rendering, `synchronization2`, timeline semaphores, BDA, bindless descriptors, render graph).

## Workflow & Hard Rules

- **Verify every code change:** Run `just check` and `just test` from repo root (fallback without `just`: `mkdir -p target && odin run build -out:target/build -- <cmd>`). `test` enables `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` by default.
- **No relative imports:** Always use `umbward:<pkg>`; register new `src/` packages in `LIB_RULES` (`build/check_libs.odin`).
- **Backend isolation:** Never import `vendor:sdl3` in `src/renderer/` (headless-safe). Only `src/renderer/vk_*.odin` may import `vendor:vulkan`.
- **Formatting:** 4 spaces, no tabs (`odinfmt.json`); must pass `-vet -strict-style`.
- **Naming bans:** Never prefix struct fields with `_`. Use `Texture` for all project symbols (`Vk_Texture`, `Vk_Swapchain_Texture`, `Vk_Texture_Ref`); reserve `Image` strictly for `vendor:vulkan` types (`vk.Image`, `vk.ImageView`).

## Commands

Run from repository root (`justfile` wraps `odin run build -out:target/build[.exe] -- <cmd>`, keeping the temporary runner binary out of the repo root; without `just`, ensure `target/` exists and invoke `odin run build -out:target/build -- <cmd>` directly):

```sh
just check                               # LIB_RULES + RUNNER_ROOTS + cross-check src/&build/ (win/linux/darwin) + host-check runners
just test [--asan] [odin-args...]        # Run unit tests in tests/ (-debug -vet -strict-style -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true; --asan adds -sanitize:address; forwards extra args)
just run [--release] [--asan]            # Build & run sandbox/ (default for bare `just`; debug: -debug -vet -strict-style, --release: -o:speed -no-bounds-check -disable-assert, --asan: -sanitize:address)
just build [--release] [--asan]          # Build sandbox/ (debug by default; --release for optimized build; --asan for AddressSanitizer)
just example <name> [--release] [--asan] # Build & run examples/<name> (debug by default; --release for optimized build; --asan for AddressSanitizer)
just clean                               # Clean target/ (clears entries safely when invoked from target/build[.exe])
```

Test flags: `-define:ODIN_TEST_NAMES=test_a,test_b` (filter), `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true` (always print memory stats), `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=false` (override default leak/bad-free failure).

## Package & Runner Boundaries

```text
window ──▶ surface ◀── renderer ──▶ resources
```

Enforced by `build/check_libs.odin` (`LIB_RULES`, `-collection:umbward=src`) and `build/check_runners.odin` (`RUNNER_ROOTS`):

| Directory               | Allowed non-`core:`/`base:` imports                                        | Role & Rules                                                                                                     |
| ----------------------- | -------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `src/surface/`          | _(none)_                                                                   | OS surface handles (Win32/X11/Wayland/Cocoa)                                                                     |
| `src/resources/`        | _(none)_                                                                   | Generational handles, `Slot_Map`, GPU resource descriptors                                                       |
| `src/window/`           | `umbward:surface`, `vendor:sdl3`                                           | SDL3 windowing, input, events, surface extraction                                                                |
| `src/renderer/`         | `umbward:surface`, `umbward:resources`, `vendor:vulkan` (`vk_*.odin` only) | Public backend-agnostic API + package-private Vulkan backend                                                     |
| `build/`                | _(none)_                                                                   | Executable (`main`); standalone build orchestrator                                                               |
| `sandbox/`, `examples/` | `umbward:*`                                                                | Executable (`main`); `examples/` has `require_subdirs = false`, though `example <name>` builds `examples/<name>` |
| `tests/`                | `umbward:*`                                                                | Test packages (`-no-entry-point`): `>= 1 @(test)` proc, no `main`                                                |

Runner file rules (`build/`, `sandbox/`, `examples/`, `tests/`):

- Every `.odin` file must declare `#+private package` or `#+private file`; relative and `vendor:*` imports are forbidden.
- With `#+private file`, annotate `main` with `@(private = "package")` (`@(test)` procs do **not** need it).

## Odin Conventions

- **`odinfmt` caveat:** Keep polymorphic `struct($H, $T: typeid)` headers <100 chars or wrap with `// odinfmt: disable` (`odinfmt` drops the required trailing comma when wrapping).
- **Bit-packed types:** Prefer `bit_field` over manual shifts/masks.
- **Visibility:** `#+private package` on `vk_*.odin`; `@(private = "package")` on internal items in public files (`renderer.odin`, `display.odin`); `@(private = "file")` **only** for strictly file-local helpers—never cross-file helpers (`vk_surface_*`, `vk_texture_format_*`).
- **Naming:** `Ada_Case` types/enums, `snake_case` procs/vars, `SCREAMING_SNAKE_CASE` constants, `vk_`/`Vk_` backend prefix.
  - Procs: `noun_verb`, omitting primary package noun (`renderer.create`, `window.poll_event`).
  - Lifecycle: `init`/`destroy` for in-place pointer init (`vk_device_init`); `create`/`destroy` for returning values/handles (`display_create`).
  - Multi-field creation/init procs take `*_Desc` (or `Desc` for a package's primary type, e.g., `window.Desc`).
- **Parameters:** Pass `^T` **only** when mutated (read-only by value). Order `(subject, deps..., inputs..., allocator)` with `deps` in decreasing scope, or `(manager, handle, inputs..., allocator)` for handle APIs:
  ```odin
  vk_texture_init :: proc(tex: ^Vk_Texture, dev: Vk_Device, gpu_alloc: ^Vk_Gpu_Allocator, desc: resources.Texture_Desc, allocator := context.allocator) -> (err: Error)
  ```
- **Pointer & handle preconditions (`assert` / `ensure` / `if`):** Never return an `Error`/`ok` or silently no-op for caller-bug `nil` pointers or dispatchable handles. Document non-nil preconditions at the top of every proc:
  - **`assert` (default):** Use `assert(x != nil, "<param> must be non-nil")` across all public and private procs—including containers, getters, polling, and internal `vk_*` constructors/helpers—even when callers already checked or deref would immediately crash.
  - **`ensure` (rare):** Use `ensure(x != nil, "<clear message>")` **only** at non-hot public lifecycle/FFI boundaries (`display_create`, `display_resize`, `renderer.wait_idle`, `window.surface_handle`). **Never** use `ensure` in package-private/file-private procs or hot per-frame procs.
  - **`if` (exceptions only):**
    - `*_destroy` procs and teardown helpers (`vk_device_wait_idle`) — must stay nil- and partial-init-safe.
    - `Maybe(^T)` optional pointers — unwrap explicitly with `.?` or `or_else`.
    - Fallible runtime/FFI/loader returns (`sdl3.*`, dynamic `vk.*` proc pointers, Vulkan debug callback data, OS handles).
- **Optionality (`Maybe`):**
  - **Pointers:** Use `Maybe(^T)` (tagless/zero-overhead) instead of raw `^T` for genuinely optional pointer params/fields; keep plain `^T` for `*_destroy` receivers and `(^T, bool)` lookup returns.
  - **`*_Desc` value fields:** Wrap in `Maybe(T)` only when omission differs semantically from zero or must be distinguished from an invalid zero value (e.g., `preferred_surface: Maybe(surface.Handle)` with `union #no_nil`); keep plain zero-is-default fields for counts, names, and enums (`Texture_Desc`, `Texture_Subresource`).
- **Errors & cleanup:**
  - Define `Error :: enum u8 { None, ... }` and return `(res, err)` or `err: Error`.
  - Roll back partial init with named `err: Error`, `defer if err != .None { ..._destroy(...) }`, and `or_return`.
  - **Status+Error pitfall:** When returning `(status, err)` where `status`'s zero value is `.Ok` (e.g., `Vk_Display_Acquire_Status`), never use `or_return`—return an explicit failure status:
    ```odin
    if recreate_err := vk_display_recreate_swapchain(disp, dev); recreate_err != .None {
        return .Out_Of_Date, recreate_err
    }
    ```
  - Make every `*_destroy` nil-/partial-init-safe and zero pointer targets at the end (`s^ = {}`).
- **Allocators:** Pass `allocator := context.allocator` last and use it directly—never guard with `allocator.procedure != nil ? allocator : context.allocator`, except when calling `allocator.procedure(...)` directly. Use `context.temp_allocator` for scratch.
- **Cross-platform:** `check` cross-checks `src/` and `build/` on `windows_amd64`, `linux_amd64`, and `darwin_arm64`. Guard OS-specific logic **and** OS-specific struct field types with `when ODIN_OS == ...` (e.g., `Window_Metal_View` in `src/window/window.odin`).
- **Commits:** Conventional Commits (`feat(scope):`, `refactor(scope):`, `test(scope):`, `wip(scope):`, `chore:`, `build:`).

## Renderer Invariants (Scope: `src/renderer/`)

- **Composition & scope:** `Renderer` owns `^Vk_Backend`, embedding subsystems by value. Keep `Vk_Backend` RHI-level; pass the narrowest sub-struct (`Vk_Device`, `vk.Instance`), reserving `^Vk_Backend` for `vk_backend_*` procs.
- **Stubbed subsystems (not yet wired up):** commands, render graph, GPU allocator (`vk_memory.odin`), buffers/bindless/deletion (`vk_resources.odin`), pipelines (`vk_pipeline.odin`), and `vk_frames_*`.
- **Vulkan Odin handle/teardown rules:**
  - Dispatchable handles (`vk.Instance`, `vk.PhysicalDevice`, `vk.Device`, `vk.Queue`, `vk.CommandBuffer`) compare to `nil`; non-dispatchable handles (`vk.SurfaceKHR`, `vk.SwapchainKHR`, `vk.Image`, `vk.ImageView`, `vk.Semaphore`, `vk.Fence`, etc.) compare to `0`.
  - Guard `vk.Destroy* != nil` in `*_destroy` procs—partial init can fail before `vk.load_proc_addresses_*` runs.
- **Handles & `Slot_Map`:**
  - `resources.Handle` is a 64-bit `bit_field` (`idx:32 | gen:24 | tag:8`, `INVALID_HANDLE :: Handle{}`); derived handles are `distinct resources.Handle`.
  - Register a unique non-zero `Handle_Tag` in `renderer.odin` and map it in `vk_handle_tag` (`vk_backend.odin`) for every resource pool.
  - Always create/emplace pools via `vk_resource_pool_create` / `vk_resource_pool_emplace` (`vk_backend.odin`), and roll back via `resources.slot_map_remove` if `vk_*_init` fails.
  - Never hold `^T` pointers from `slot_map_get` across pool growth or removal.
- **Textures:**
  - Swapchain backbuffers are exposed as `resources.Texture` via Display-tagged handles (`display_get_texture`, detected by `texture_is_display_backed`, backed by `vk_display_get_current_texture`).
  - Wrap externally owned swapchain images with `vk_texture_init_external` (`is_external = true`).
  - Sub-views do not support format reinterpretation yet (no `.MUTABLE_FORMAT`).
- **Display, Swapchain & Sync:**
  - `Vk_Backend.frame_count` is monotonic `u64` (frame slot = `frame_count % MAX_FRAMES_IN_FLIGHT`).
  - `Vk_Display` owns `vk.SurfaceKHR`, per-frame `texture_available_sems`, and `Vk_Swapchain`; each `Vk_Swapchain_Texture` owns a per-image `render_finished` semaphore.
  - On minimized `0x0` extents (including `requested == 0` when `caps.currentExtent == max(u32)` on Wayland), zero `Vk_Swapchain` (`handle == 0`) while preserving `Vk_Display.format`.
  - Defer swapchain recreation via `needs_recreate` on `vk_display_resize`, `SUBOPTIMAL_KHR`, and `OUT_OF_DATE_KHR`.
- **Queues & Barriers:**
  - All images—including swapchains—use `sharingMode = .EXCLUSIVE`.
  - The render graph _(stubbed)_ owns QFOT (`graphics != present`) and `synchronization2` barriers via `Vk_Texture_State`.
  - **Post-acquire barrier invariant:** `vk_display_present` resets `state.stage` and `state.access` (preserving `layout` and `queue_family`), so the first post-acquire barrier **must** include the acquire semaphore wait stage in `srcStageMask`.
- **Capabilities:** Probe optional RT extensions and MoltenVK `VK_KHR_portability_subset` into `Vk_Device.physical_caps`; fall back gracefully when validation layers are absent.
