# AGENTS.md — Umbward Engine

Cross-platform **Odin** game/rendering engine (`vendor:vulkan`, `vendor:sdl3`), targeting a **hybrid rasterizer/raytracer** on Vulkan 1.3+ (dynamic rendering, `synchronization2`, timeline semaphores, BDA, bindless descriptors, render graph).

## Hard Rules

- **Verify every code change:** Run `just check` and `just test` from repo root.
- **No relative imports:** Always use `umbward:<pkg>`; register new `src/` packages in `LIB_RULES` (`build/check_libs.odin`).
- **Backend isolation:**
  - Never import `vendor:sdl3` in `src/renderer/` (headless-safe).
  - Only `src/renderer/vk_*.odin` may import `vendor:vulkan`.
  - Keep deps strictly one-way (`*.odin` -> `vk_*.odin`): never accept or return frontend wrapper types in `vk_*.odin`; pass backend encoders (`Vk_*_Encoder`) to the frontend via dispatch callbacks.
- **Formatting:** 4 spaces, no tabs (`odinfmt.json`); must pass `-vet -strict-style` (no need to run `odinfmt`).
- **Naming bans:**
  - Never prefix struct fields with `_`.
  - Use `Texture` for all project symbols (`Vk_Texture`, `Vk_Swapchain_Texture`, `Vk_Texture_Ref`); reserve `Image` strictly for `vendor:vulkan` types (`vk.Image`, `vk.ImageView`).

## Commands

Run from repo root (without `just`: `mkdir -p target && odin run build -out:target/build -- <cmd>`):

```sh
just check                               # Enforce package/runner rules + cross-check (win/linux/mac) + host-check runners
just test [--asan] [odin-args...]        # Run unit tests in tests/ (forwards extra odin test args)
just run [--release] [--asan]            # Build & run sandbox/ (default for bare `just`)
just build [--release] [--asan]          # Build sandbox/
just example <name> [--release] [--asan] # Build & run examples/<name>
just shaders                             # Compile modified shaders
just clean                               # Clean target/
```

- **Build modes:** Debug default (`-debug -vet -strict-style`); `--release` (`-o:speed -no-bounds-check -disable-assert`); `--asan` (`-sanitize:address`).
- **Tests:** Default `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. Useful flags: `-define:ODIN_TEST_NAMES=a,b`, `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=false`.

## Package & Runner Boundaries

Enforced by `build/check_libs.odin` (`LIB_RULES`, `-collection:umbward=src`) and `build/check_runners.odin` (`RUNNER_ROOTS`):

| Directory               | Allowed non-`core:`/`base:` imports                                        | Role                                                          |
| ----------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------------- |
| `src/surface/`          | _(none)_                                                                   | OS surface handles (Win32/X11/Wayland/Cocoa)                  |
| `src/resources/`        | _(none)_                                                                   | Generational handles, `Slot_Map`, GPU resource descriptors    |
| `src/window/`           | `umbward:surface`, `vendor:sdl3`                                           | SDL3 windowing, input, events, surface extraction             |
| `src/renderer/`         | `umbward:surface`, `umbward:resources`, `vendor:vulkan` (`vk_*.odin` only) | Backend-agnostic API + package-private Vulkan backend         |
| `build/`                | _(none)_                                                                   | Build orchestrator (`main`)                                   |
| `sandbox/`, `examples/` | `umbward:*`                                                                | Executables (`main`)                                          |
| `tests/`                | `umbward:*`                                                                | Test packages (`-no-entry-point`): `>= 1 @(test)`, no `main`  |

- **Runner files** (`build/`, `sandbox/`, `examples/`, `tests/`): every `.odin` file must declare `#+private package` or `#+private file`; `vendor:*` imports are forbidden. With `#+private file`, annotate `main` with `@(private = "package")` (`@(test)` procs do not need it).

## Odin Conventions

- **`odinfmt` caveat:** Keep polymorphic `struct($H, $T: typeid)` headers <100 chars or wrap with `// odinfmt: disable` (`odinfmt` drops the required trailing comma when wrapping).
- **Bit-packed types:** Prefer `bit_field` over manual shifts/masks.
- **Visibility:** `#+private package` on `vk_*.odin`; `@(private = "package")` on internals in public files; `@(private = "file")` **only** for strictly file-local helpers.
- **Naming:**
  - `Ada_Case` types/enums, `snake_case` procs/vars, `SCREAMING_SNAKE_CASE` constants, `vk_`/`Vk_` backend prefix.
  - Procs use `noun_verb` omitting the primary package noun (`renderer.create`, `window.poll_event`).
  - Use `init`/`destroy` for in-place pointer init, `create`/`destroy` for value/handle returns, and `*_Desc` (or `Desc` for a package's primary type) for multi-field descriptors.
- **Parameters:** Pass `^T` **only** when mutated (read-only by value). Order `(subject, deps..., inputs..., allocator)` with `deps` in decreasing scope, or `(manager, handle, inputs..., allocator)` for handle APIs.
- **Optionality (`Maybe`):**
  - Use `Maybe(^T)` for genuinely optional pointers (keep plain `^T` for `*_destroy` receivers and `(^T, bool)` returns).
  - Wrap `*_Desc` value fields in `Maybe(T)` only when omission differs from zero or zero is invalid (e.g., `preferred_surface: Maybe(surface.Handle)`); keep plain zero-is-default fields for counts, names, and enums.
- **Preconditions (`ensure` / `assert` / `if`):** Never return `Error`/`ok` or no-op for caller-bug `nil` pointers or dispatchable handles.
  - **`ensure`:** Public APIs only (skip hot inner loops; **never** use in internal procs).
  - **`assert`:** Internal procs and hot-loop public procs (even when callers already checked or deref would immediately crash)—except already-validated `Vk_Device` handles (see Renderer Invariants).
  - **`if` (exceptions only):** `*_destroy`/teardown helpers, `Maybe(^T)` unwrapping, and fallible FFI/loader/OS returns (`sdl3.*`, dynamic `vk.*` procs, debug callbacks, OS handles).
- **Double-init guards (`*_init`):**
  - Assert primary owning handles/sentinels are zero (e.g., `assert(tex.image == 0 && tex.default_view == 0, "tex must be uninitialized")`).
  - For slices/dynamic arrays, prefer `raw_data(x) == nil` over `cap(x) == 0`.
  - Never use `s^ == {}` or raw byte-zero checks.
- **Messages:**
  - Omit messages on `assert` by default—especially whenever the message merely restates the condition (nil/non-zero, simple bounds, handles, and self-describing predicates; never `assert(x != nil, "x must be non-nil")` or `assert(foo_is_valid(x), "x must be valid")`).
  - Include messages **only** on public `ensure`s (hiding internal fields) and `assert`s whose failure reason is not obvious from the expression itself (e.g., raw-field double-init guards, cross-field state-machine rules, scope legality).
  - Phrase `assert`/`ensure` messages as `"must"` invariants without double negatives (e.g., `"Frame must be active"`, `"Frame must not be active"` — not `"No active frame"`); keep descriptive phrasing for `log.error*`.
- **Errors & cleanup:**
  - Use `Error :: enum u8 { None, ... }`; roll back partial init with named `err: Error`, `defer if err != .None { ..._destroy(...) }`, and `or_return`.
  - **Status+Error pitfall:** Never use `or_return` when returning `(status, err)` whose zero `status` is `.Ok` (e.g., `Vk_Display_Acquire_Status`)—return an explicit failure status.
  - Every `*_destroy` must be nil- and partial-init-safe and zero its target (`s^ = {}`).
- **Allocators:** Pass `allocator := context.allocator` last and use it directly—never fallback-guard `allocator.procedure != nil` except when invoking `.procedure` directly. Use `context.temp_allocator` for scratch.
- **Cross-platform:** Guard OS-specific logic **and** struct field types with `when ODIN_OS == ...` (cross-checked on `windows_amd64`, `linux_amd64`, `darwin_arm64`).
- **Commits:** Conventional Commits (`feat(scope):`, `refactor(scope):`, `test(scope):`, `wip(scope):`, `chore:`, `build:`).

## Renderer Invariants (`src/renderer/`)

- **Narrow parameters:** Pass the narrowest sub-struct (`Vk_Device`, `vk.Instance`); reserve `^Vk_Backend` for `vk_backend_*` procs.
- **Vulkan handles & teardown:**
  - Dispatchable handles (`Instance`, `PhysicalDevice`, `Device`, `Queue`, `CommandBuffer`) compare to `nil`; non-dispatchable handles compare to `0`.
  - Guard `vk.Destroy* != nil` in `*_destroy` procs (partial init may fail before `vk.load_proc_addresses_*`).
- **`Vk_Device` init invariant:** `vk_device_init` validates all required handles once via `vk_device_assert_fully_initialized`. Do **not** assert `dev.logical != nil` (or `dev.physical`/`dev.instance`) in downstream procs; only staged sub-inits inside `vk_device_init` may assert prior stages, and teardown procs keep `if dev.logical != nil` guards.
- **Resource pools:**
  - Register a unique non-zero `Handle_Tag` (`renderer.odin`) and map it in `vk_handle_tag` (`vk_resource_pool.odin`).
  - Always create/emplace via `vk_resource_pool_*` and roll back via `resources.slot_map_remove` on init failure.
  - Never hold `^T` from `slot_map_get` across pool growth or removal.
- **Textures:**
  - Expose swapchain backbuffers as Display-tagged `resources.Texture` handles; wrap swapchain images with `vk_texture_init_external` (`is_external = true`).
  - Sub-views do not support format reinterpretation (no `.MUTABLE_FORMAT`).
- **Swapchain & sync:**
  - Absent queues keep timeline `sem == 0`—skip `target == 0` before `vk_queue_timeline_is_complete`.
  - On `0x0` minimized extents (including `requested == 0` on Wayland when `currentExtent == max(u32)`), zero `Vk_Swapchain` (`handle == 0`) while preserving `Vk_Display.format`.
  - Defer recreation via `needs_recreate` on resize, `SUBOPTIMAL_KHR`, and `OUT_OF_DATE_KHR`.
- **Queues & barriers:**
  - Distinct `Vk_Queue_Kind` slots may alias the same `vk.Queue`/family; keep submissions externally synchronized.
  - Run sequential compute/transfer inline on `.Graphics` (reserve `.Compute`/`.Transfer` for async overlap); enforce scope legality in `vk_cmd_begin_*` via `queueFlags` (`.TRANSFER`/`.GRAPHICS`/`.COMPUTE` for Transfer) rather than `Vk_Queue_Kind` equality.
  - All images (including swapchains) use `sharingMode = .EXCLUSIVE`; the render graph (and fallback display finalization) owns QFOT (`graphics != present`) and `synchronization2` barriers.
  - `vk_display_present` resets `state.stage` and `state.access` (preserving `layout` and `queue_family`), so the first post-acquire barrier **must** include the acquire semaphore wait stage in `srcStageMask`.
- **Graceful fallback:** Optional RT extensions, MoltenVK `VK_KHR_portability_subset`, and validation layers must degrade gracefully when absent.
