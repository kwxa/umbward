#+private package
package renderer

// Per-frame-slot collection of command pools across active queues.
Vk_Cmd_Arena :: struct {
    pools: [Vk_Queue_Kind]Maybe(Vk_Cmd_Pool),
}

vk_cmd_arena_create :: proc(dev: Vk_Device, allocator := context.allocator) -> (err: Error) {
    assert(dev.logical != nil)

    arena: Vk_Cmd_Arena
    defer if err != .None {
        vk_cmd_arena_destroy(arena, dev)
    }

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

// TODO: vk_cmd_arena_reset
// TODO: vk_cmd_arena_begin
