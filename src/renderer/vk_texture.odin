#+private package
package renderer

import "core:log"
import "umbward:resources"
import vk "vendor:vulkan"

Vk_Texture_State :: struct {
    layout:       vk.ImageLayout,
    stage:        vk.PipelineStageFlags2,
    access:       vk.AccessFlags2,
    queue_family: Vk_Queue_Family,
}

// Non-owning, ephemeral reference to a resolved GPU texture.
// This can be either a normal Vk_Texture or a Display's currently acquired swapchain image.
// This is valid only for the current frame/recording scope; do not store across frames or resizes.
Vk_Texture_Ref :: struct {
    image:  vk.Image,
    view:   vk.ImageView,
    format: vk.Format,
    extent: vk.Extent2D,
    aspect: vk.ImageAspectFlags,
    state:  ^Vk_Texture_State,
}

Vk_Texture :: struct {
    image:        vk.Image,
    default_view: vk.ImageView,
    allocation:   Vk_Allocation,
    desc:         resources.Texture_Desc,
    format:       vk.Format,
    bindless_idx: Maybe(Bindless_Index),
    state:        Vk_Texture_State,

    // Lazily populated only when a pass requests a non-default mip/layer/format view
    sub_views:    map[resources.Texture_Subresource]vk.ImageView,
    is_external:  bool, // true for swapchain-owned images (should not be freed by gpu allocator)
}

// Initialize a GPU-owned texture in place
vk_texture_init :: proc(
    tex: ^Vk_Texture,
    dev: Vk_Device,
    gpu_alloc: ^Vk_Gpu_Allocator,
    desc: resources.Texture_Desc,
    allocator := context.allocator,
) -> (
    err: Error,
) {
    assert(tex != nil, "tex must be non-nil")
    assert(dev.logical != nil, "dev.logical must be non-nil")
    assert(gpu_alloc != nil, "gpu_alloc must be non-nil")

    normalized, valid := vk_texture_normalize_desc(desc)
    if !valid {
        log.errorf("Invalid Texture_Desc: %v", desc)
        return .Invalid_Resource
    }

    vk_format := vk_texture_format_to_vk(normalized.format)
    vk_usage := vk_texture_usage_to_vk(normalized.usage)
    if vk_format == .UNDEFINED || vk_usage == {} {
        return .Invalid_Resource
    }

    defer if err != .None {
        vk_texture_destroy(tex, dev, gpu_alloc)
    }

    tex^ = {
        desc        = normalized,
        format      = vk_format,
        state       = vk_texture_initial_state(),
        sub_views   = make(map[resources.Texture_Subresource]vk.ImageView, 0, allocator),
        is_external = false,
    }

    flags: vk.ImageCreateFlags
    if normalized.dimension == .Cube {
        flags += {.CUBE_COMPATIBLE}
    }

    image_ci := vk.ImageCreateInfo {
        sType = .IMAGE_CREATE_INFO,
        flags = flags,
        imageType = vk_texture_image_type(normalized.dimension),
        format = vk_format,
        extent = {
            width = normalized.width,
            height = normalized.height,
            depth = normalized.dimension == .D3 ? normalized.depth : 1,
        },
        mipLevels = normalized.mip_levels,
        arrayLayers = vk_texture_layer_count(normalized),
        samples = {._1},
        tiling = .OPTIMAL,
        usage = vk_usage,
        sharingMode = .EXCLUSIVE,
        initialLayout = .UNDEFINED,
    }
    if res := vk.CreateImage(dev.logical, &image_ci, nil, &tex.image); res != .SUCCESS {
        log.errorf("vk.CreateImage failed: %v", res)
        return .Out_Of_Memory
    }

    // TODO: Wire up Vk_Gpu_Allocator

    full_sub := vk_texture_full_subresource(normalized)
    tex.default_view = vk_texture_create_view(tex^, dev, full_sub) or_return

    // TODO: Register with Vk_Bindless_Heap if .Sampled or .Storage in normalized.usage
    // TODO: If len(normalized.name) > 0, tag tex.image and tex.default_view via vk_debug_set_object_name

    return .None
}

// Wrap an externally owned `vk.Image` (e.g. a swapchain image) in a `Vk_Texture`
vk_texture_init_external :: proc(
    tex: ^Vk_Texture, // `Vk_Texture` to initialize
    dev: Vk_Device,
    ext_img: vk.Image, // Externally-owned Vulkan image
    ext_fmt: vk.Format,
    ext_width, ext_height: u32,
    ext_usage: resources.Texture_Usage_Flags,
    allocator := context.allocator,
) -> (
    err: Error,
) {
    assert(tex != nil, "tex must be non-nil")
    assert(dev.logical != nil, "dev.logical must be non-nil")
    tex_fmt := vk_texture_format_from_vk(ext_fmt)
    if ext_img == 0 || tex_fmt == .Undefined || ext_width == 0 || ext_height == 0 {
        return .Invalid_Resource
    }

    // Initialize texture
    defer if err != .None {
        vk_texture_destroy(tex, dev, nil)
    }
    tex^ = {
        image = ext_img,
        desc = {
            width = ext_width,
            height = ext_height,
            depth = 1,
            mip_levels = 1,
            format = tex_fmt,
            dimension = .D2,
            usage = ext_usage,
        },
        format = ext_fmt,
        state = vk_texture_initial_state(),
        sub_views = make(map[resources.Texture_Subresource]vk.ImageView, 0, allocator),
        is_external = true,
    }
    full_sub := vk_texture_full_subresource(tex.desc)
    tex.default_view = vk_texture_create_view(tex^, dev, full_sub) or_return

    return .None
}

vk_texture_destroy :: proc(
    tex: ^Vk_Texture,
    dev: Vk_Device,
    gpu_alloc: Maybe(^Vk_Gpu_Allocator), // nil for externally owned textures (`is_external == true`)
) {
    if tex == nil {
        return
    }

    // TODO: free bindless heap

    if dev.logical != nil && vk.DestroyImageView != nil {
        for _, view in tex.sub_views {
            if view != 0 {
                vk.DestroyImageView(dev.logical, view, nil)
            }
        }
        if tex.default_view != 0 {
            vk.DestroyImageView(dev.logical, tex.default_view, nil)
        }
    }
    delete(tex.sub_views)

    if !tex.is_external {
        if dev.logical != nil && tex.image != 0 && vk.DestroyImage != nil {
            vk.DestroyImage(dev.logical, tex.image, nil)
        }
        // TODO: free gpu allocator allocations
    }

    tex^ = {}
}

/*
Resolve a public `resources.Texture` handle into an ephemeral `Vk_Texture_Ref`
containing concrete Vulkan handles, subresource view, extent, and mutable sync
state needed to emit barriers, configure rendering attachments, or record transfer commands.

Handles both regular GPU textures and Display swapchain proxy handles returned by `display_get_texture`.
For Display-tagged handles, resolves to the swapchain image acquired for the current frame.

Inputs:
- dev (`Vk_Device`): Logical device used if a non-default subresource `vk.ImageView` must be lazily created.
- displays (`Maybe(^Slot_Map(Display, Vk_Display))`): Display pool queried when `handle` is Display-tagged (nil if headless)
- textures (`Maybe(^Slot_Map(Texture, Vk_Texture))`): Texture pool queried for regular texture handles
- handle (`Texture`): Public texture handle (can be regular texture or Display proxy)
- sub (`Texture_Subresource`): Target mip/layer slice; defaults to `{}` (the full texture's `default_view`)

Returns:
- ref (`Vk_Texture_Ref`): Non-owning reference borrowing into `displays`/`textures`,
  valid only for the current frame/recording scope.
- err (`Error`):
  - `.None` on success
  - `.Display_Not_Found` if a Display handle is unknown
  - `.Invalid_Resource` if a texture handle is unknown
  - `.Invalid_Resource` if display is minimized or unacquired
  - `.Invalid_Resource` if `sub` is invalid
  - `.Out_Of_Memory` if creating a cached sub-view fails
*/
vk_texture_resolve :: proc(
    dev: Vk_Device,
    displays: Maybe(^resources.Slot_Map(Display, Vk_Display)), // nil when resolving without a display pool (e.g. headless)
    textures: Maybe(^resources.Slot_Map(resources.Texture, Vk_Texture)), // nil when resolving without a texture pool
    handle: resources.Texture,
    sub: resources.Texture_Subresource = {},
) -> (
    ref: Vk_Texture_Ref,
    err: Error,
) {
    tex: ^Vk_Texture
    // If the handle's texture is backed by a `Display` ...
    if texture_is_display_backed(handle) {
        disp_pool, has_displays := displays.?
        if !has_displays {
            return {}, .Display_Not_Found
        }
        disp, ok := resources.slot_map_get(disp_pool, Display(handle))
        if !ok {
            return {}, .Display_Not_Found
        }
        tex, ok = vk_display_get_current_texture(disp) // Acquired this frame
        if !ok {
            return {}, .Invalid_Resource
        }
    } else {
        tex_pool, has_textures := textures.?
        if !has_textures {
            return {}, .Invalid_Resource
        }
        ok: bool
        tex, ok = resources.slot_map_get(tex_pool, handle)
        if !ok {
            return {}, .Invalid_Resource
        }
    }

    view := vk_texture_get_view(tex, dev, sub) or_return
    return {
            image = tex.image,
            view = view,
            format = tex.format,
            extent = {
                width = max(tex.desc.width >> sub.base_mip, 1),
                height = max(tex.desc.height >> sub.base_mip, 1),
            },
            aspect = vk_texture_aspect_mask(tex.desc.format),
            state = &tex.state,
        },
        .None
}

// Return a vk.ImageView covering `sub`
vk_texture_get_view :: proc(
    tex: ^Vk_Texture,
    dev: Vk_Device,
    sub: resources.Texture_Subresource = {},
) -> (
    view: vk.ImageView,
    err: Error,
) {
    assert(tex != nil, "tex must be non-nil")
    if tex.image == 0 {
        return 0, .Invalid_Resource
    }
    if sub == {} {
        return tex.default_view, .None
    }

    canonical, ok := vk_texture_normalize_subresource(tex.desc, sub)
    if !ok {
        return 0, .Invalid_Resource
    }
    if canonical == vk_texture_full_subresource(tex.desc) {
        return tex.default_view, .None
    }

    if cached, found := tex.sub_views[canonical]; found {
        return cached, .None
    }

    view = vk_texture_create_view(tex^, dev, canonical) or_return
    tex.sub_views[canonical] = view
    return view, .None
}

// =============================================================================
// Helpers
// =============================================================================

// Create a vk.ImageView for an already-canonicalized, bounds-checked `sub`
@(private = "file")
vk_texture_create_view :: proc(
    tex: Vk_Texture,
    dev: Vk_Device,
    sub: resources.Texture_Subresource,
) -> (
    view: vk.ImageView,
    err: Error,
) {
    assert(dev.logical != nil, "dev.logical must be non-nil")
    format := sub.format != .Undefined ? vk_texture_format_to_vk(sub.format) : tex.format
    if format == .UNDEFINED {
        return 0, .Invalid_Resource
    }

    aspect_fmt := sub.format != .Undefined ? sub.format : tex.desc.format
    view_ci := vk.ImageViewCreateInfo {
        sType = .IMAGE_VIEW_CREATE_INFO,
        image = tex.image,
        viewType = vk_texture_view_type(tex.desc.dimension, sub.layer_count),
        format = format,
        components = {r = .IDENTITY, g = .IDENTITY, b = .IDENTITY, a = .IDENTITY},
        subresourceRange = {
            aspectMask = vk_texture_view_aspect_mask(aspect_fmt, tex.desc.usage),
            baseMipLevel = sub.base_mip,
            levelCount = sub.mip_count,
            baseArrayLayer = sub.base_layer,
            layerCount = sub.layer_count,
        },
    }

    if res := vk.CreateImageView(dev.logical, &view_ci, nil, &view); res != .SUCCESS {
        log.errorf("vk.CreateImageView failed: %v", res)
        return 0, .Out_Of_Memory
    }

    return view, .None
}

// Return the initial tracking state for a newly created image
@(private = "file")
vk_texture_initial_state :: proc() -> Vk_Texture_State {
    return {
        layout = .UNDEFINED,
        stage = {},
        access = {},
        queue_family = Vk_Queue_Family(vk.QUEUE_FAMILY_IGNORED),
    }
}

// Validate `desc` and fill in zero-valued defaults (e.g. `mip_levels` -> 1 and `depth` -> 1)
// so downstream code can assume all dimensions and counts are explicit and nonzero
@(private = "file")
vk_texture_normalize_desc :: proc(
    desc: resources.Texture_Desc,
) -> (
    out: resources.Texture_Desc,
    ok: bool,
) {
    out = desc
    if out.width == 0 || out.height == 0 || out.format == .Undefined || out.usage == {} {
        return {}, false
    }
    if out.mip_levels == 0 {
        out.mip_levels = 1
    }
    switch out.dimension {
    case .D2:
        out.depth = 1
    case .D3:
        if out.depth == 0 {
            out.depth = 1
        }
    case .Cube:
        if out.width != out.height {
            return {}, false
        }
        out.depth = 1
    }

    // Validate mip levels
    max_dim := max(out.width, out.height, out.depth)
    max_mips: u32 = 1
    for max_dim > 1 {
        // Halve the texture dimension
        max_dim >>= 1
        max_mips += 1
    }
    if out.mip_levels > max_mips {
        return {}, false
    }

    return out, true
}

// Return the total number of Vulkan array layers for `desc` (6 for Cube, 1 for 2D/3D)
@(private = "file")
vk_texture_layer_count :: proc(desc: resources.Texture_Desc) -> u32 {
    switch desc.dimension {
    case .D2, .D3:
        return 1
    case .Cube:
        return 6
    }
    return 1
}

// Return the canonical Texture_Subresource representing the entire texture.
// Used both to create `default_view` and to detect when a requested subresource
// matches `default_view` after canonicalization.
@(private = "file")
vk_texture_full_subresource :: proc(
    desc: resources.Texture_Desc,
) -> resources.Texture_Subresource {
    return {
        base_mip = 0,
        mip_count = desc.mip_levels,
        base_layer = 0,
        layer_count = vk_texture_layer_count(desc),
        format = desc.format,
    }
}

// Validate `sub` against `desc` and replace shorthand wildcards (`0` counts, `.Undefined` format)
// with explicit values.
// Logically equivalent subresources will hash to the same `sub_views` key.
@(private = "file")
vk_texture_normalize_subresource :: proc(
    desc: resources.Texture_Desc,
    sub: resources.Texture_Subresource,
) -> (
    out: resources.Texture_Subresource,
    ok: bool,
) {
    // Mips
    total_mips := desc.mip_levels
    total_layers := vk_texture_layer_count(desc)
    if sub.base_mip >= total_mips || sub.base_layer >= total_layers {
        return {}, false
    }
    mip_count := sub.mip_count == 0 ? total_mips - sub.base_mip : sub.mip_count
    layer_count := sub.layer_count == 0 ? total_layers - sub.base_layer : sub.layer_count
    if mip_count > total_mips - sub.base_mip || layer_count > total_layers - sub.base_layer {
        return {}, false
    }

    // Format
    if sub.format != .Undefined && sub.format != desc.format {
        // Handle case where Vulkan forbids creating `vk.ImageView` with different format than `vk.Image`
        // unless `.MUTABLE_FORMAT` was set at texture creation.
        return {}, false
    }
    format := sub.format == .Undefined ? desc.format : sub.format

    return {
            base_mip = sub.base_mip,
            mip_count = mip_count,
            base_layer = sub.base_layer,
            layer_count = layer_count,
            format = format,
        },
        true
}

vk_texture_format_to_vk :: proc(format: resources.Texture_Format) -> vk.Format {
    switch format {
    case .Undefined:
        return .UNDEFINED
    case .R8_UNorm:
        return .R8_UNORM
    case .RG8_UNorm:
        return .R8G8_UNORM
    case .RGBA8_UNorm:
        return .R8G8B8A8_UNORM
    case .RGBA8_SRGB:
        return .R8G8B8A8_SRGB
    case .BGRA8_UNorm:
        return .B8G8R8A8_UNORM
    case .BGRA8_SRGB:
        return .B8G8R8A8_SRGB
    case .R16_Float:
        return .R16_SFLOAT
    case .RG16_Float:
        return .R16G16_SFLOAT
    case .RGBA16_Float:
        return .R16G16B16A16_SFLOAT
    case .R32_Float:
        return .R32_SFLOAT
    case .RG32_Float:
        return .R32G32_SFLOAT
    case .RGBA32_Float:
        return .R32G32B32A32_SFLOAT
    case .R32_UInt:
        return .R32_UINT
    case .D32_Float:
        return .D32_SFLOAT
    case .D24_UNorm_S8_UInt:
        return .D24_UNORM_S8_UINT
    }
    return .UNDEFINED
}

vk_texture_format_from_vk :: proc(format: vk.Format) -> resources.Texture_Format {
    #partial switch format {
    case .R8_UNORM:
        return .R8_UNorm
    case .R8G8_UNORM:
        return .RG8_UNorm
    case .R8G8B8A8_UNORM:
        return .RGBA8_UNorm
    case .R8G8B8A8_SRGB:
        return .RGBA8_SRGB
    case .B8G8R8A8_UNORM:
        return .BGRA8_UNorm
    case .B8G8R8A8_SRGB:
        return .BGRA8_SRGB
    case .R16_SFLOAT:
        return .R16_Float
    case .R16G16_SFLOAT:
        return .RG16_Float
    case .R16G16B16A16_SFLOAT:
        return .RGBA16_Float
    case .R32_SFLOAT:
        return .R32_Float
    case .R32G32_SFLOAT:
        return .RG32_Float
    case .R32G32B32A32_SFLOAT:
        return .RGBA32_Float
    case .R32_UINT:
        return .R32_UInt
    case .D32_SFLOAT:
        return .D32_Float
    case .D24_UNORM_S8_UINT:
        return .D24_UNorm_S8_UInt
    }
    return .Undefined
}

@(private = "file")
vk_texture_usage_to_vk :: proc(
    usage: resources.Texture_Usage_Flags,
) -> (
    flags: vk.ImageUsageFlags,
) {
    if .Sampled in usage {flags += {.SAMPLED}}
    if .Storage in usage {flags += {.STORAGE}}
    if .Color_Target in usage {flags += {.COLOR_ATTACHMENT}}
    if .Depth_Target in usage {flags += {.DEPTH_STENCIL_ATTACHMENT}}
    if .Transfer_Src in usage {flags += {.TRANSFER_SRC}}
    if .Transfer_Dst in usage {flags += {.TRANSFER_DST}}
    return flags
}

// Return all Vulkan aspect bits belonging to `format` (use for barriers, clears, and copies)
@(private = "file")
vk_texture_aspect_mask :: proc(format: resources.Texture_Format) -> vk.ImageAspectFlags {
    #partial switch format {
    case .D32_Float:
        return {.DEPTH}
    case .D24_UNorm_S8_UInt:
        return {.DEPTH, .STENCIL}
    case:
        return {.COLOR}
    }
}

// Return the aspect mask for vk.ImageView creation.
// For combined depth-stencil formats that can be sampled or used as storage,
// the returned mask restricts the view to `.DEPTH` only because
// Vulkan forbids binding a DEPTH|STENCIL view to descriptors.
@(private = "file")
vk_texture_view_aspect_mask :: proc(
    format: resources.Texture_Format,
    usage: resources.Texture_Usage_Flags,
) -> vk.ImageAspectFlags {
    if format == .D24_UNorm_S8_UInt && (.Sampled in usage || .Storage in usage) {
        return {.DEPTH}
    }
    return vk_texture_aspect_mask(format)
}

@(private = "file")
vk_texture_image_type :: proc(dim: resources.Texture_Dimension) -> vk.ImageType {
    switch dim {
    case .D2, .Cube:
        return .D2
    case .D3:
        return .D3
    }
    return .D2
}

@(private = "file")
vk_texture_view_type :: proc(
    dim: resources.Texture_Dimension,
    layer_count: u32,
) -> vk.ImageViewType {
    switch dim {
    case .D2:
        return layer_count > 1 ? .D2_ARRAY : .D2
    case .D3:
        return .D3
    case .Cube:
        if layer_count == 6 {return .CUBE}
        if layer_count > 6 && layer_count % 6 == 0 {return .CUBE_ARRAY}
        return layer_count > 1 ? .D2_ARRAY : .D2
    }
    return .D2
}
