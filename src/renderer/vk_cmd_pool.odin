#+private package
package renderer

import "core:log"
import vk "vendor:vulkan"

Vk_Cmd_Pool :: struct {
    pool:         vk.CommandPool,
    queue_family: Vk_Queue_Family,
    queue_flags:  vk.QueueFlags,
    bufs:         [dynamic]vk.CommandBuffer, // Allocated on demand and reused across frames
    next_buf_idx: u32, // Bump-allocator index into `bufs` for next buffer to hand out
}

vk_cmd_pool_begin :: proc(
    cpool: ^Vk_Cmd_Pool,
    dev: Vk_Device,
) -> (
    ctx: Vk_Cmd_Context,
    err: Error,
) {
    assert(cpool != nil)
    buf := vk_cmd_pool_alloc(cpool, dev) or_return
    return vk_cmd_begin(buf, cpool.queue_family, cpool.queue_flags)
}

vk_cmd_pool_init :: proc(
    cmd_pool: ^Vk_Cmd_Pool,
    dev: Vk_Device,
    queue: Vk_Queue,
    allocator := context.allocator,
) -> (
    err: Error,
) {
    assert(cmd_pool != nil)
    assert(dev.logical != nil)
    assert(queue.handle != nil)
    assert(
        cmd_pool.pool == 0 && raw_data(cmd_pool.bufs) == nil,
        "cmd_pool must not already be initialized",
    )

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
    assert(cmd_pool != nil)
    assert(dev.logical != nil)
    assert(cmd_pool.pool != 0)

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

@(private = "file")
vk_cmd_pool_alloc :: proc(
    cpool: ^Vk_Cmd_Pool,
    dev: Vk_Device,
) -> (
    buf: vk.CommandBuffer,
    err: Error,
) {
    assert(cpool != nil)
    assert(dev.logical != nil)
    assert(cpool.pool != 0)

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
