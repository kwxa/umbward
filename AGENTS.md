# AGENTS.md — Umbward Engine

Cross-platform **Odin** game/rendering engine (`vendor:vulkan`, `vendor:sdl3`), targeting a **hybrid rasterizer/raytracer** on Vulkan 1.3+ (dynamic rendering, `synchronization2`, timeline semaphores, BDA, bindless descriptors, render graph).

## Workflow & Hard Rules

- **Verify every code change:** Run `just check` and `just test` from repo root.
- **No relative imports:** Always use `umbward:<pkg>`; register new `src/` packages in `LIB_RULES` (`build/check_libs.odin`).
- **Backend isolation:** Never import `vendor:sdl3` in `src/renderer/` (headless-safe). Only `src/renderer/vk_*.odin` may import `vendor:vulkan`. Keep dependencies strictly one-way (frontend `*.odin` -> `vk_*.odin`); never return or accept frontend wrapper types (e.g., `Render_Encoder`, `Render_Graph` callbacks) from `vk_*.odin`.
- **Formatting:** 4 spaces, no tabs (`odinfmt.json`); must pass `-vet -strict-style`.
- **Naming bans:** Never prefix struct fields with `_`. Use `Texture` for all project symbols (`Vk_Texture`, `Vk_Swapchain_Texture`, `Vk_Texture_Ref`); reserve `Image` strictly for `vendor:vulkan` types (`vk.Image`, `vk.ImageView`).

## Commands

Run from repo root (without `just`: `mkdir -p target && odin run build -out:target/build -- <cmd>`):

```sh
just check                               # Enforce package/runner rules + cross-check src/&build/ + host-check runners
just test [--asan] [odin-args...]        # Run unit tests in tests/ (forwards extra odin test args)
just run [--release] [--asan]            # Build & run sandbox/ (default for bare `just`)
just build [--release] [--asan]          # Build sandbox/
just example <name> [--release] [--asan] # Build & run examples/<name>
just shaders                             # Compile modified shaders
just clean                               # Clean target/
```

- **Build modes:** Debug default (`-debug -vet -strict-style`); `--release` (`-o:speed -no-bounds-check -disable-assert`); `--asan` (`-sanitize:address`).
- **Tests:** Enable `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` by default. Useful flags: `-define:ODIN_TEST_NAMES=test_a,test_b` (filter), `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=false`.

## Package & Runner Boundaries

```text
window ──▶ surface ◀── renderer ──▶ resources
```

Enforced by `build/check_libs.odin` (`LIB_RULES`, `-collection:umbward=src`) and `build/check_runners.odin` (`RUNNER_ROOTS`):

| Directory               | Allowed non-`core:`/`base:` imports                                        | Role & Rules                                                      |
| ----------------------- | -------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| `src/surface/`          | _(none)_                                                                   | OS surface handles (Win32/X11/Wayland/Cocoa)                      |
| `src/resources/`        | _(none)_                                                                   | Generational handles, `Slot_Map`, GPU resource descriptors        |
| `src/window/`           | `umbward:surface`, `vendor:sdl3`                                           | SDL3 windowing, input, events, surface extraction                 |
| `src/renderer/`         | `umbward:surface`, `umbward:resources`, `vendor:vulkan` (`vk_*.odin` only) | Public backend-agnostic API + package-private Vulkan backend      |
| `build/`                | _(none)_                                                                   | Executable (`main`); standalone build orchestrator                |
| `sandbox/`, `examples/` | `umbward:*`                                                                | Executable (`main`); `example <name>` builds `examples/<name>`    |
| `tests/`                | `umbward:*`                                                                | Test packages (`-no-entry-point`): `>= 1 @(test)` proc, no `main` |

Runner file rules (`build/`, `sandbox/`, `examples/`, `tests/`):

- Every `.odin` file must declare `#+private package` or `#+private file`; `vendor:*` imports are forbidden.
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
- **Optionality (`Maybe`):**
  - **Pointers:** Use `Maybe(^T)` (tagless/zero-overhead) instead of raw `^T` for genuinely optional pointer params/fields; keep plain `^T` for `*_destroy` receivers and `(^T, bool)` lookup returns.
  - **`*_Desc` value fields:** Wrap in `Maybe(T)` only when omission differs semantically from zero or must be distinguished from an invalid zero value (e.g., `preferred_surface: Maybe(surface.Handle)` with `union #no_nil`); keep plain zero-is-default fields for counts, names, and enums (`Texture_Desc`, `Texture_Subresource`).
- **Preconditions (`ensure` / `assert` / `if`):** Never return an `Error`/`ok` or silently no-op for caller-bug `nil` pointers or dispatchable handles. Document non-nil preconditions at the top of every proc:
  - **`ensure` (public API):** Use `ensure(...)` in public API procedures to inform users of API misuse (e.g., `display_create`, `frame_begin`, `window.surface_handle`); avoid in hot inner-loop procs (e.g., per-draw encoder calls) and **never** use in internal (package-/file-private) procs.
  - **`assert` (internal):** Use `assert(...)` in internal procedures (and hot-loop public procs) to inform developers of misuse and document invariants—even when callers already checked or deref would immediately crash.
  - **`if` (exceptions only):**
    - `*_destroy` procs and teardown helpers (`vk_device_wait_idle`).
    - `Maybe(^T)` optional pointers — unwrap explicitly with `.?` or `or_else`.
    - Fallible runtime/FFI/loader returns (`sdl3.*`, dynamic `vk.*` proc pointers, Vulkan debug callback data, OS handles).
- **Double-init guards (`*_init`):**
  - Guard in-place `*_init` procs by asserting primary owning handle/sentinel field(s) are zero (e.g., `assert(tex.image == 0 && tex.default_view == 0, "tex must not already be initialized")`, or the target field in staged sub-inits like `dev.logical == nil`).
  - For backing-allocation checks on slices and dynamic arrays, prefer `raw_data(x) == nil` over `cap(x) == 0` (checks the backing pointer directly and works uniformly across `[]T` and `[dynamic]T`).
  - Never use `s^ == {}` or raw byte-zero checks (most structs aren't comparable, padding bytes aren't guaranteed zero, and staged sub-inits receive partially initialized structs).
- **Messages (`assert`/`ensure` vs. `log.error*`):**
  - **Omit** messages on self-explanatory `assert`s (Odin defaults to `#caller_expression`): nil/non-zero checks, simple bounds, handle validity—e.g., `assert(dev != nil)`, `assert(disp.surface != 0)`, `assert(width > 0)` (never `assert(x != nil, "x must be non-nil")`).
  - **Include** messages on public `ensure`/API checks (hide internal fields like `r.backend != nil`) and on `assert`s enforcing non-obvious invariants (state-machine rules, double-init guards, queue/scope legality).
  - **Phrasing:** Write `assert`/`ensure` messages as `"must"` invariants without double negatives—e.g., `"Frame must be active"` (not `"No active frame"`), `"Frame must not be active"` (not `"frame_begin called while a frame is already active"`). Keep descriptive phrasing for `log.error*` (e.g., `"vk.QueueSubmit2 failed: %v"`).
- **Errors & cleanup:**
  - Define `Error :: enum u8 { None, ... }` and return `(res, err)` or `err: Error`.
  - Roll back partial init with named `err: Error`, `defer if err != .None { ..._destroy(...) }`, and `or_return`.
  - **Status+Error pitfall:** When returning `(status, err)` where `status`'s zero value is `.Ok` (e.g., `Vk_Display_Acquire_Status`), never use `or_return`—return an explicit failure status:
    ```odin
    if recreate_err := vk_display_recreate_swapchain(disp, dev); recreate_err != .None {
        return .Out_Of_Date, recreate_err
    }
    ```
  - Make every `*_destroy` nil- and partial-init-safe and zero pointer targets at the end (`s^ = {}`) so `init -> destroy -> init` remains valid.
- **Allocators:** Pass `allocator := context.allocator` last and use it directly—never guard with `allocator.procedure != nil ? allocator : context.allocator`, except when calling `allocator.procedure(...)` directly. Use `context.temp_allocator` for scratch.
- **Cross-platform:** `just check` cross-checks `src/` and `build/` on `windows_amd64`, `linux_amd64`, and `darwin_arm64`. Guard OS-specific logic **and** OS-specific struct field types with `when ODIN_OS == ...` (e.g., `Window_Metal_View` in `src/window/window.odin`).
- **Commits:** Conventional Commits (`feat(scope):`, `refactor(scope):`, `test(scope):`, `wip(scope):`, `chore:`, `build:`).

## Renderer Invariants (Scope: `src/renderer/`)

- **Composition & scope:** `Renderer` owns `^Vk_Backend`, embedding subsystems by value. Keep `Vk_Backend` RHI-level; pass the narrowest sub-struct (`Vk_Device`, `vk.Instance`), reserving `^Vk_Backend` for `vk_backend_*` procs.
- **One-way backend boundary:** Define backend-owned encoders (`Vk_Render_Encoder`, `Vk_Compute_Encoder`, `Vk_Transfer_Encoder`) in `vk_*.odin` and wrap them in frontend files (`encoder.odin`, etc.). Keep backend-driven pass invocation acyclic via a dispatch callback that hands backend encoders to the frontend.
- **Vulkan Odin handle/teardown rules:**
  - Dispatchable handles (`vk.Instance`, `vk.PhysicalDevice`, `vk.Device`, `vk.Queue`, `vk.CommandBuffer`) compare to `nil`; non-dispatchable handles (`vk.SurfaceKHR`, `vk.SwapchainKHR`, `vk.Image`, `vk.ImageView`, `vk.Semaphore`, `vk.Fence`, etc.) compare to `0`.
  - Guard `vk.Destroy* != nil` in `*_destroy` procs—partial init can fail before `vk.load_proc_addresses_*` runs.
- **Handles & `Slot_Map`:**
  - `resources.Handle` is a 64-bit `bit_field` (`idx:32 | gen:24 | tag:8`, `INVALID_HANDLE :: Handle{}`); derived handles are `distinct resources.Handle`.
  - Register a unique non-zero `Handle_Tag` (`renderer.odin`) and map it in `vk_handle_tag` (`vk_resource_pool.odin`) for every resource pool.
  - Always create/emplace pools via `vk_resource_pool_create` / `vk_resource_pool_emplace`, and roll back via `resources.slot_map_remove` if `vk_*_init` fails.
  - Never hold `^T` pointers from `slot_map_get` across pool growth or removal.
- **Textures:**
  - Swapchain backbuffers are exposed as `resources.Texture` via Display-tagged handles (`display_as_texture`, detected by `texture_is_display_backed`, backed by `vk_display_get_acquired_texture`).
  - Wrap externally owned swapchain images with `vk_texture_init_external` (`is_external = true`).
  - Sub-views do not support format reinterpretation yet (no `.MUTABLE_FORMAT`).
- **Display, Swapchain & Sync:**
  - `Vk_Frame_Ring` tracks monotonic `frame_count` (slot = `frame_count % MAX_FRAMES_IN_FLIGHT`), per-`Vk_Queue_Kind` `Vk_Queue_Timeline` semaphores (absent queues keep `sem == 0`, so skip `target == 0` before calling `vk_queue_timeline_is_complete`), and `active_displays`; `frame_end` finalizes unfinalized acquired displays (clearing untouched ones to black + QFOT if `graphics != present`) and presents them.
  - `Vk_Display` owns `vk.SurfaceKHR`, per-frame `texture_available_sems`, and `Vk_Swapchain`; each `Vk_Swapchain_Texture` owns a per-image `render_finished` semaphore.
  - On minimized `0x0` extents (including `requested == 0` when `caps.currentExtent == max(u32)` on Wayland), zero `Vk_Swapchain` (`handle == 0`) while preserving `Vk_Display.format`.
  - Defer swapchain recreation via `needs_recreate` on `vk_display_resize`, `SUBOPTIMAL_KHR`, and `OUT_OF_DATE_KHR`.
- **Queues & Barriers:**
  - **Queue aliasing:** `Vk_Device.queues` maps each `Vk_Queue_Kind` (`.Graphics`, `.Compute`, `.Transfer`, `.Present`) to a dedicated or fallback `Vk_Queue`; distinct slots may share the same `vk.Queue` handle and `Vk_Queue_Family` (keep submissions externally synchronized when handles are shared).
  - **Routing & scope legality:** Run sequential compute/transfer passes inline on `.Graphics` to avoid unnecessary cross-queue submits/QFOTs, reserving `.Compute`/`.Transfer` for async overlap. Enforce scope legality in `vk_cmd_begin_*` via `Vk_Queue.family_props.queueFlags` (`.GRAPHICS`, `.COMPUTE`, and `.TRANSFER`/`.GRAPHICS`/`.COMPUTE` for Transfer) rather than strict `Vk_Queue_Kind` equality.
  - **Ownership & barriers:** All images—including swapchains—use `sharingMode = .EXCLUSIVE`. The render graph (and `Vk_Frame_Ring` fallback display finalization) owns QFOT (`graphics != present`) and `synchronization2` barriers via `Vk_Texture_State`.
  - **Post-acquire barrier invariant:** `vk_display_present` resets `state.stage` and `state.access` (preserving `layout` and `queue_family`), so the first post-acquire barrier **must** include the acquire semaphore wait stage in `srcStageMask`.
- **Capabilities:** Probe optional RT extensions and MoltenVK `VK_KHR_portability_subset` into `Vk_Device.physical_caps`; fall back gracefully when validation layers are absent.
