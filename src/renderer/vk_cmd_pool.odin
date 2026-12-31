#+private package
package renderer

import "base:intrinsics"
import "core:log"
import vk "vendor:vulkan"

Vk_Cmd_Pool :: struct {
    pool:         vk.CommandPool,
    queue_family: Vk_Queue_Family,
    queue_flags:  vk.QueueFlags,
    bufs:         [dynamic]vk.CommandBuffer, // Allocated on demand and reused across frames
    next_buf_idx: u32, // Bump-allocator index into `bufs` for next buffer to hand out
}

vk_cmd_pool_init :: proc(
    cmd_pool: ^Vk_Cmd_Pool,
    dev: Vk_Device,
    queue: Vk_Queue,
    allocator := context.allocator,
) -> (
    err: Error,
) {
    assert(!vk_cmd_pool_is_initialized(cmd_pool))
    assert(queue.handle != nil)

    defer if err != .None {
        vk_cmd_pool_destroy(cmd_pool, dev)
    }

    pool_ci := vk.CommandPoolCreateInfo {
        sType            = .COMMAND_POOL_CREATE_INFO,
        flags            = {.TRANSIENT},
        queueFamilyIndex = u32(queue.family),
    }

    pool: vk.CommandPool
    if res := vk.CreateCommandPool(dev.logical, &pool_ci, nil, &pool); res != .SUCCESS {
        log.errorf("vk.CreateCommandPool failed: %v", res)
        return .Command_Failed
    }

    // Successfully created `Vk_Cmd_Pool`
    cmd_pool^ = {
        pool         = pool,
        queue_family = queue.family,
        queue_flags  = queue.family_props.queueFlags,
        bufs         = make([dynamic]vk.CommandBuffer, 0, 4, allocator),
        next_buf_idx = 0,
    }
    assert(vk_cmd_pool_is_initialized(cmd_pool))
    return .None
}

vk_cmd_pool_destroy :: proc(cmd_pool: ^Vk_Cmd_Pool, dev: Vk_Device) {
    if cmd_pool == nil {
        return
    }

    if dev.logical != nil && cmd_pool.pool != 0 && vk.DestroyCommandPool != nil {
        vk.DestroyCommandPool(dev.logical, cmd_pool.pool, nil)
    }

    delete(cmd_pool.bufs)
    cmd_pool^ = {}
}

vk_cmd_pool_reset :: proc(cmd_pool: ^Vk_Cmd_Pool, dev: Vk_Device) -> Error {
    assert(vk_cmd_pool_is_valid(cmd_pool))

    // Early return if pool has already been reset or was just initialized
    if cmd_pool.next_buf_idx == 0 {
        return .None
    }

    if res := vk.ResetCommandPool(dev.logical, cmd_pool.pool, {}); res != .SUCCESS {
        log.errorf("vk.ResetCommandPool failed: %v", res)
        return .Command_Failed
    }
    cmd_pool.next_buf_idx = 0
    return .None
}

vk_cmd_pool_begin :: proc(
    cpool: ^Vk_Cmd_Pool,
    dev: Vk_Device,
) -> (
    rec: Vk_Cmd_Recorder,
    err: Error,
) {
    assert(vk_cmd_pool_is_valid(cpool))

    buf := vk_cmd_pool_alloc(cpool, dev) or_return
    return vk_cmd_rec_begin(buf, cpool.queue_family, cpool.queue_flags)
}

@(private = "file")
vk_cmd_pool_alloc :: proc(
    cpool: ^Vk_Cmd_Pool,
    dev: Vk_Device,
) -> (
    buf: vk.CommandBuffer,
    err: Error,
) {
    assert(vk_cmd_pool_is_valid(cpool))

    // Simple case: return the next buffer if it already exists in the pool
    if idx := int(cpool.next_buf_idx); idx < len(cpool.bufs) {
        cpool.next_buf_idx += 1
        return cpool.bufs[idx], .None
    }

    // Otherwise allocate a new buffer and return it
    alloc_info := vk.CommandBufferAllocateInfo {
        sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
        commandPool        = cpool.pool,
        level              = .PRIMARY,
        commandBufferCount = 1,
    }
    if res := vk.AllocateCommandBuffers(dev.logical, &alloc_info, &buf); res != .SUCCESS {
        log.errorf("vk.AllocateCommandBuffers failed: %v", res)
        return nil, .Command_Failed
    }
    // Remember to add the new buffer to the buffers array
    append(&cpool.bufs, buf)
    cpool.next_buf_idx += 1
    return buf, .None
}

@(private = "file")
vk_cmd_pool_is_initialized :: proc(cmd_pool: ^Vk_Cmd_Pool) -> bool {
    // Fails to compile if a new field is added to Vk_Cmd_Pool without updating the checks below
    #assert(intrinsics.type_struct_field_count(Vk_Cmd_Pool) == 5)

    return(
        cmd_pool != nil &&
        cmd_pool.pool != 0 &&
        cmd_pool.queue_family != Vk_Queue_Family(vk.QUEUE_FAMILY_IGNORED) &&
        raw_data(cmd_pool.bufs) != nil &&
        cmd_pool.bufs.allocator.procedure != nil \
    )
}

@(private = "file")
vk_cmd_pool_is_valid :: proc(cmd_pool: ^Vk_Cmd_Pool) -> bool {
    // Fails to compile if a new field is added to Vk_Cmd_Pool without updating the checks below
    #assert(intrinsics.type_struct_field_count(Vk_Cmd_Pool) == 5)

    return vk_cmd_pool_is_initialized(cmd_pool) && int(cmd_pool.next_buf_idx) <= len(cmd_pool.bufs)
}
