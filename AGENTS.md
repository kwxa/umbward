# AGENTS.md — Umbward Engine

## Overview

**Umbward** is a cross-platform game/rendering engine in **Odin** (`vendor:vulkan`, `vendor:sdl3`), targeting a **hybrid rasterizer/raytracer** (raster + compute/hardware RT on Vulkan 1.3+: dynamic rendering, `synchronization2`, timeline semaphores, BDA, bindless descriptors, render graph). Currently in early development (triangle milestone) while building toward that architecture.

## Layout & Package Boundaries

- `build/` — standalone Odin build orchestrator (`odin run build -- <cmd>`). No `umbward:*` imports.
- `src/surface/` — zero-dependency native OS surface handles (Win32, X11, Wayland, Cocoa). `core:`/`base:` only.
- `src/resources/` — zero-dependency generational handles, `Slot_Map`, GPU resource descriptors. `core:`/`base:` only.
- `src/window/` — SDL3 windowing, input, events, surface extraction (`umbward:surface`, `vendor:sdl3`).
- `src/renderer/` — backend-agnostic API + package-private Vulkan backend (`umbward:surface`, `umbward:resources`). **Only `vk_*.odin` may import `vendor:vulkan`**; strictly free of `vendor:sdl3` (supports headless).
- `sandbox/`, `examples/` — testbed & focused demos. `tests/` — unit tests (`package tests`, checked with `-no-entry-point`). `target/` — gitignored build outputs.
- Planned shaders: `src/renderer/shaders/` (built-in), `assets/shaders/` (app), `target/shaders/` (compiled `.spv`).

Enforced in `build/check_libs.odin` (`LIB_RULES`): `window ──▶ surface ◀── renderer ──▶ resources` (register any new `src/` package here; never use relative imports—always use `-collection:umbward=src`).
Enforced in `build/check_runners.odin` (`RUNNER_ROOTS`): every file in `build/`, `sandbox/`, `examples/`, and `tests/` must declare `#+private package` or `#+private file` (with `@(private = "package")` on `main` if `#+private file`), avoid relative/`vendor:*` imports, and define `main` (executables) or `>= 1 @(test)` without `main` (tests).

## Build & Check

```sh
odin run build -- check               # LIB_RULES + runner checks + cross-target odin check (-vet -strict-style)
odin run build -- test [odin-args...] # Run odin test on tests/ (-debug -vet -strict-style; forwards extra args)
odin run build -- run                 # Debug build & run sandbox (default)
odin run build -- build               # Debug build sandbox (-debug -vet -strict-style)
odin run build -- release             # Release build sandbox (-o:speed -no-bounds-check)
odin run build -- example <name>      # Debug build & run examples/<name>
odin run build -- clean               # Remove target/
```
_(Note: the `shaders` subcommand in `build/main.odin` is a stub.)_

Check diagnostics: `[DEP]` = import/dependency violation (relative or disallowed imports, unregistered `src/` package in `LIB_RULES`); `[PKG]` = package contract violation (missing `main`/`@(test)`, `main` in tests, missing `#+private`, or loose files in `require_subdirs` roots).

## Renderer Architecture

- **Composition & scope:** `Renderer` owns `^Vk_Backend`, which embeds subsystems by value (`Vk_Device`, `Vk_Gpu_Allocator`, `Vk_Bindless_Heap`, `frames`, resource pools). Pass the narrowest handle/sub-struct (`Vk_Device`, `vk.Instance`), not `^Vk_Backend`. Keep `Vk_Backend` RHI-level.
- **Handles & `Slot_Map`:** `resources.Handle` is a 64-bit `bit_field` (`idx:32 | gen:24 | tag:8`, `INVALID_HANDLE :: Handle{}`); derived handles use `distinct resources.Handle`. `resources.Slot_Map($H, $T)` stamps/checks `tag` per pool (`Handle_Tag` in `renderer.odin` uses non-zero tags `Display=1`, `Texture=2`, `Buffer=3`, `Pipeline=4` so `INVALID_HANDLE` never matches a pool and cross-pool casts are rejected). In `src/renderer/`, always create/emplace pools via `vk_resource_pool_create` and `vk_resource_pool_emplace` (`vk_backend.odin`, backed by `vk_handle_tag($H)` assertions) and roll back via `slot_map_remove` if subsequent `vk_*_init` fails; `^T` pointers from `slot_map_get` invalidate on growth or removal.
- **Textures vs. Images:** Public APIs use `resources.Texture` (including swapchain backbuffers via `display_get_texture`, detected by `is_display_handle` in `display.odin` and resolved via `vk_texture_resolve` + `vk_display_get_current_texture`). Project-defined Vulkan texture symbols use `Texture` (`Vk_Texture`, `Vk_Swapchain_Texture`, `Vk_Texture_Ref`); reserve `Image` strictly for raw `vendor:vulkan` types (`vk.Image`, `vk.ImageView`, etc.). Swapchain images are wrapped with `vk_texture_init_external` (`is_external = true`). `vk_texture_normalize_desc` validates `mip_levels` against `floor(log2(max_dim)) + 1`, and `vk_texture_normalize_subresource` rejects `sub.format != desc.format` (no `.MUTABLE_FORMAT` flag yet).
- **Display, Swapchain & Sync:** `Vk_Backend.frame_count` is monotonic `u64` (`frame_count % MAX_FRAMES_IN_FLIGHT`). `Vk_Display` owns `vk.SurfaceKHR`, per-frame acquire semaphores (`texture_available_sems[MAX_FRAMES_IN_FLIGHT]`), and `Vk_Swapchain`; each `Vk_Swapchain_Texture` owns a per-image `render_finished` semaphore. `vk_surface_create`/`vk_surface_destroy` live in `vk_display.odin` (package-private, reused by `vk_device.odin` for the startup probe surface). Minimized surfaces (`0x0` extent, including `requested == 0` when `caps.currentExtent == max(u32)` on Wayland) cleanly zero `Vk_Swapchain` (`handle == 0`) while preserving `Vk_Display.format`; recreation is deferred via `needs_recreate` (`vk_display_resize`, `SUBOPTIMAL_KHR`, `OUT_OF_DATE_KHR`).
- **Exclusive queues & explicit barriers:** All images—including swapchains—use `sharingMode = .EXCLUSIVE`. Queue-family ownership transfers (when graphics != present queue family) and `synchronization2` layout/memory barriers are handled explicitly by the render graph via `Vk_Texture_State`. Because `vk_display_present` resets `state.stage`/`access` (preserving `layout` and `queue_family`), the first post-acquire barrier must include the acquire semaphore wait stage in `srcStageMask`.
- **Capabilities & cross-platform:** Optional RT extensions and MoltenVK `VK_KHR_portability_subset` are probed into `Vk_Device.physical_caps`; validation layers fall back gracefully when absent. All `src/` and `build/` packages are checked against `windows_amd64`, `linux_amd64`, and `darwin_arm64`. Guard OS-specific code with `when ODIN_OS == ...`.

## Coding Style & Conventions

- **Formatting & checks:** 4 spaces, no tabs (`odinfmt.json`); must pass `odin run build -- check` (`-vet -strict-style`). Keep polymorphic `struct($H, $T: typeid)` headers under 100 chars or wrap with `// odinfmt: disable` (`odinfmt` strips the required trailing comma when wrapping).
- **Bit-packed types:** Prefer Odin `bit_field` over manual shifts/masks.
- **Visibility:** Use `#+private package` on internal `vk_*.odin` files, `@(private="package")` for internal items in public-API files (`renderer.odin`, `display.odin`), and `@(private="file")` only for strictly file-local helpers (not helpers shared across `vk_*.odin` like `vk_surface_*` or `vk_texture_format_*`). Never prefix struct fields with `_`.
- **Naming:** `Ada_Case` types/enums, `snake_case` procs/vars, `SCREAMING_SNAKE_CASE` constants, `vk_`/`Vk_` backend prefix. Procs are `noun_verb` (primary package type omits package noun, e.g. `renderer.create`). Use `init`/`destroy` for in-place pointer initialization (`vk_device_init`), `create`/`destroy` for returning values/handles (`display_create`).
- **Parameters:** Pass `^T` *only* when mutated; pass read-only values by value. Order subject-first: `(subject, deps..., inputs..., allocator)` for in-place struct procs (matching `<noun>` in `<noun>_<verb>`), and `(manager, handle, inputs..., allocator)` for handle-based APIs. Order dependencies in decreasing scope (e.g., `dev` before `gpu_alloc`) so defaulted inputs and `allocator` sit cleanly at the end. Multi-field creation/init procs take a `*_Desc` struct.
- **Errors & cleanup:** Define `Error :: enum u8 { None, ... }` and return `(res, err)` or `err: Error`. Use named `err: Error` with `defer if err != .None { ..._destroy(...) }` and `or_return` for rollback (watch out for zero-valued named status returns when using `or_return` alongside status enums—return an explicit error status instead). Make `*_destroy` nil- and partial-init-safe and zero pointer targets at the end (`s^ = {}`).
- **Allocators:** Pass `allocator := context.allocator` last and use it directly—do **not** guard with `allocator.procedure != nil ? allocator : context.allocator` unless necessary (e.g., calling `allocator.procedure(...)` directly); let nil allocators fail. (Only optional `allocator` fields on `*_Desc` structs may default on `procedure == nil`.) Use `context.temp_allocator` for ephemeral scratch.
- **Commits:** Conventional Commits (`feat(scope):`, `refactor(scope):`, `test(scope):`, `wip(scope):`, `chore:`, `build:`).
