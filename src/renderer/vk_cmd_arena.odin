#+private package
package renderer

// Per-frame-slot collection of command pools across active queues.
Vk_Cmd_Arena :: struct {
    pools: [Vk_Queue_Kind]Maybe(Vk_Cmd_Pool),
}

vk_cmd_arena_init :: proc(
    arena: ^Vk_Cmd_Arena,
    dev: Vk_Device,
    allocator := context.allocator,
) -> (
    err: Error,
) {
    assert(arena != nil)

    defer if err != .None {
        vk_cmd_arena_destroy(arena, dev)
    }

    // Initialize command pools for each valid `Vk_Queue_Kind`
    for kind in Vk_Queue_Kind {
        q, ok := dev.queues[kind].?
        if !ok {
            continue
        }
        pool: Vk_Cmd_Pool
        vk_cmd_pool_init(&pool, dev, q, allocator) or_return
        arena.pools[kind] = pool
    }

    return .None
}

vk_cmd_arena_destroy :: proc(arena: ^Vk_Cmd_Arena, dev: Vk_Device) {
    if arena == nil {
        return
    }

    for &pool_opt in arena.pools {
        if pool, ok := &pool_opt.?; ok {
            vk_cmd_pool_destroy(pool, dev)
        }
        pool_opt = nil
    }
    cmd_alloc^ = {}
}

vk_cmd_arena_reset :: proc(arena: ^Vk_Cmd_Arena, dev: Vk_Device) -> Error {
    assert(arena != nil)

    for &pool_opt in arena.pools {
        if pool, ok := &pool_opt.?; ok {
            vk_cmd_pool_reset(pool, dev) or_return
        }
    }

    return .None
}

vk_cmd_arena_begin_rec :: proc(
    arena: ^Vk_Cmd_Arena,
    dev: Vk_Device,
    queue_kind: Vk_Queue_Kind,
) -> (
    rec: Vk_Cmd_Recorder,
    err: Error,
) {
    assert(arena != nil)

    pool, has_pool = &arena.pools[queue_kind].?
    assert(has_pool, "Command pool must be initialized for target queue")

    return vk_cmd_pool_begin(pool, dev)
}
