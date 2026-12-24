package resources

import "base:intrinsics"

// Dead slots are chained into a FIFO linked list by reusing each dead slot's `idx` field.
// Because 0 is a valid array index in `Slot_Map::slots`,
// every free-list link stores `Slot::idx + 1` so that 0 can mean "empty / end of list".
// This also makes a zero-initialized `Slot_Map` automatically start with an empty free-list.
@(private = "file")
FREE_LIST_END :: u32(0)

// Maximum number of slots ever allocated.
// Stops 1 short of `max(u32)` so storing `Slot::idx + 1` in the 1-based free-list never overflows `u32`.
@(private = "file")
MAX_SLOTS :: u32(0xFFFF_FFFE)

// Dense generational slot map that maps typed handles `H` to contiguous values `T`.
//
// How the 3 arrays connect:
//
//   Handle{idx = slot_idx, gen = g}
//       │
//       v
//   slots[slot_idx] ──(idx = value_idx)──> values[value_idx]        (packed live T's)
//       ^                                  back_indices[value_idx]  (same length as `values`)
//       └───────────────────(slot_idx)──────┘
//
// - `slots` never shrinks and entries never move, so handles stay stable forever.
//   Each time a slot is removed, its `gen` increments so old handles fail validation.
// - `values` stays tightly packed with only live values (great for cache-friendly iteration).
// - `back_indices` lets `slot_map_remove` fix up the moved element's slot after swap-remove.
//
// Zero-initialized `Slot_Map` values are valid and default to `context.allocator`.
// Pointers from `slot_map_get` are invalidated by `insert`/`emplace` (array growth) and `remove` (swap-remove).
// odinfmt: disable
Slot_Map :: struct(
    $H, $T: typeid,
) where intrinsics.type_base_type(H) ==
    intrinsics.type_base_type(Handle) {
    // `slots[slot_idx].idx == value_idx`
    slots:        [dynamic]Slot,
    values:       [dynamic]T,
    // Parallel to `values` (maps dense index -> slot index).
    // `back_indices[i]` tells you which slot owns `values[i]`.
    // `slots[slot_idx].idx == value_idx` points forward (slot -> value).
    // `back_indices[value_idx] == slot_idx` points backward (value -> slot).
    back_indices: [dynamic]u32,
    free_head:    u32, // 1-based index of the oldest freed slot (0 means no free slots)
    free_tail:    u32, // 1-based index of the most recently freed slot (0 means no free slots)
    tag:          u8,
}
// odinfmt: enable

@(private = "file")
Slot_Meta :: bit_field u32 {
    gen:   u32  | HANDLE_GEN_BITS,
    alive: bool | 1,
}

@(private = "file")
Slot :: struct {
    idx:  u32,
    meta: Slot_Meta,
}

slot_map_create :: proc(
    $H, $T: typeid,
    tag: u8 = 0,
    allocator := context.allocator,
) -> Slot_Map(H, T) {
    return Slot_Map(H, T) {
        slots = make([dynamic]Slot, 0, 0, allocator),
        values = make([dynamic]T, 0, 0, allocator),
        back_indices = make([dynamic]u32, 0, 0, allocator),
        tag = tag,
    }
}

slot_map_destroy :: proc(m: ^Slot_Map($H, $T)) {
    if m == nil {
        return
    }
    delete(m.slots)
    delete(m.values)
    delete(m.back_indices)
    m^ = {}
}

slot_map_reserve :: proc(m: ^Slot_Map($H, $T), capacity: int) -> Error {
    assert(m != nil, "m must be non-nil")
    if capacity <= 0 {
        return .None
    }
    if reserve(&m.slots, capacity) != .None ||
       reserve(&m.values, capacity) != .None ||
       reserve(&m.back_indices, capacity) != .None {
        return .Out_Of_Memory
    }
    return .None
}

// Allocate a slot for a new zero-initialized `T`, returning both its handle and a pointer.
// This function allows callers to initialize large structs in place without an extra copy.
slot_map_emplace :: proc(m: ^Slot_Map($H, $T)) -> (handle: H, p_value: ^T, err: Error) {
    assert(m != nil, "m must be non-nil")

    // Check capacity before doing any work
    need_new_slot := m.free_head == FREE_LIST_END
    if need_new_slot && len(m.slots) >= int(MAX_SLOTS) {
        return {}, nil, .Pool_Full
    }

    // Reserve before mutating so an OOM leaves the slot map unchanged
    if !ensure_one_more(&m.values) || !ensure_one_more(&m.back_indices) {
        return {}, nil, .Out_Of_Memory
    }
    if need_new_slot && !ensure_one_more(&m.slots) {
        return {}, nil, .Out_Of_Memory
    }

    // New values always get appended to the end of the dense `values` array
    value_idx := u32(len(m.values))
    slot_idx: u32
    gen: u32

    // Acquire a slot
    if !need_new_slot {
        // Recycle oldest dead slot from the FIFO free list

        // Pop the front of the free list, which contains the oldest freed slot
        slot_idx = m.free_head - 1
        slot := &m.slots[slot_idx]

        // Advance the free-list head to the next dead slot stored in `slot.idx`
        m.free_head = slot.idx
        // If that was the last free slot, reset `free_tail` to empty as well
        if m.free_head == FREE_LIST_END {
            m.free_tail = FREE_LIST_END
        }

        // `slot.meta.gen` was already incremented when this slot was removed in `slot_map_remove`,
        // so reuse the generation as-is
        gen = slot.meta.gen
        // Point the slot to the new dense value and mark it as alive
        slot.idx = value_idx
        slot.meta = {
            gen   = gen,
            alive = true,
        }
    } else {
        // Entering this block means the free-list is currently empty
        // Append a new slot at the end of `slots`
        slot_idx = u32(len(m.slots))
        // Generations start at 1 because 0 is reserved for `INVALID_HANDLE`
        gen = 1
        append(&m.slots, Slot{idx = value_idx, meta = {gen = gen, alive = true}})
    }

    // Append the value and its back-reference so `slot_map_remove` knows which slot owns it
    append(&m.values, T{})
    append(&m.back_indices, slot_idx)

    return H(Handle{idx = slot_idx, gen = gen, tag = m.tag}), &m.values[value_idx], .None
}

// Allocate and insert a slot for a new zero-initialized `T`, returning its handle.
// NOTE: This performs a copy operation to get the value into the slot.
// Use `slot_map_emplace` instead to initialize large structs to avoid the copy.
slot_map_insert :: proc(m: ^Slot_Map($H, $T), value: T) -> (handle: H, err: Error) {
    assert(m != nil, "m must be non-nil")
    p_value: ^T
    handle, p_value, err = slot_map_emplace(m)
    if err != .None {
        return {}, err
    }
    p_value^ = value
    return handle, .None
}

slot_map_get :: proc(m: ^Slot_Map($H, $T), handle: H) -> (p_value: ^T, ok: bool) {
    assert(m != nil, "m must be non-nil")
    slot_handle := Handle(handle)
    if slot_handle.tag != m.tag || slot_handle.idx >= u32(len(m.slots)) {
        return nil, false
    }
    slot := m.slots[slot_handle.idx]
    // Check both that the slot is alive and that the handle's generation matches
    if slot.meta != {gen = slot_handle.gen, alive = true} {
        return nil, false
    }
    return &m.values[slot.idx], true
}

slot_map_contains :: proc(m: Slot_Map($H, $T), handle: H) -> bool {
    slot_handle := Handle(handle)
    if slot_handle.tag != m.tag || slot_handle.idx >= u32(len(m.slots)) {
        return false
    }
    return m.slots[slot_handle.idx].meta == {gen = slot_handle.gen, alive = true}
}

slot_map_remove :: proc(m: ^Slot_Map($H, $T), handle: H) -> (value: T, ok: bool) {
    assert(m != nil, "m must be non-nil")
    slot_handle := Handle(handle)
    if slot_handle.tag != m.tag || slot_handle.idx >= u32(len(m.slots)) {
        return {}, false
    }
    slot := &m.slots[slot_handle.idx]
    if slot.meta != {gen = slot_handle.gen, alive = true} {
        return {}, false
    }

    // Grab the value to return before overwriting its spot in `values`
    value_idx := slot.idx
    value = m.values[value_idx]

    // Swap-remove from `values` and `back_indices` so `values` stays densely packed.
    // After these operations, the slot owning the last element of `values`
    // should point to `values[value_idx]` and `back_indices[value_idx]`.
    last_value_idx := u32(len(m.values) - 1)
    if value_idx != last_value_idx {
        m.values[value_idx] = m.values[last_value_idx]
        moved_slot_idx := m.back_indices[last_value_idx]
        m.back_indices[value_idx] = moved_slot_idx
        m.slots[moved_slot_idx].idx = value_idx
    }
    _ = pop(&m.values)
    _ = pop(&m.back_indices)

    // Invalidate removed slot by marking it dead and bumping its generation
    slot.meta = {
        gen   = gen_next(slot_handle.gen),
        alive = false,
    }
    free_list_push(m, slot_handle.idx)
    return value, true
}

slot_map_clear :: proc(m: ^Slot_Map($H, $T)) {
    assert(m != nil, "m must be non-nil")
    for slot_idx in m.back_indices {
        slot := &m.slots[slot_idx]
        slot.meta = {
            gen   = gen_next(slot.meta.gen),
            alive = false,
        }
        free_list_push(m, slot_idx)
    }
    clear(&m.values)
    clear(&m.back_indices)
}

slot_map_len :: proc(m: Slot_Map($H, $T)) -> int {
    return len(m.values)
}

// Return a contiguous slice of all currently live values (order is unstable across removals)
slot_map_values :: proc(m: ^Slot_Map($H, $T)) -> []T {
    assert(m != nil, "m must be non-nil")
    return m.values[:]
}

// Return the handle corresponding to `slot_map_values(m)[value_idx]`
slot_map_handle_at :: proc(m: Slot_Map($H, $T), value_idx: int) -> H {
    slot_idx := m.back_indices[value_idx]
    return H(Handle{idx = slot_idx, gen = m.slots[slot_idx].meta.gen, tag = m.tag})
}

// Advance generation in 1..=HANDLE_GEN_MAX, skipping 0 (reserved for `INVALID_HANDLE`)
@(private = "file")
gen_next :: proc(gen: u32) -> u32 {
    return gen < HANDLE_GEN_MAX ? gen + 1 : 1
}

// Push a dead slot onto the tail of the intrusive FIFO free list
@(private = "file")
free_list_push :: proc(m: ^Slot_Map($H, $T), slot_idx: u32) {
    assert(m != nil, "m must be non-nil")
    // This slot is now the new tail
    m.slots[slot_idx].idx = FREE_LIST_END
    link := slot_idx + 1

    if m.free_tail != FREE_LIST_END {
        // Free-list was non-empty, so point the old tail at this slot
        m.slots[m.free_tail - 1].idx = link
    } else {
        // Free-list was empty, so make this slot the head
        m.free_head = link
    }
    m.free_tail = link
}

// Check if the array has enough capacity to append one more item.
// Expand the capacity of the array if the existing capacity is too small.
// Returns `true` if the array is ready to be appended one more item and `false` otherwise.
@(private = "file")
ensure_one_more :: proc(arr: ^$D/[dynamic]$E) -> bool {
    assert(arr != nil, "arr must be non-nil")
    if len(arr^) < cap(arr^) {
        return true
    }
    return reserve(arr, max(8, cap(arr^) * 2)) == .None
}
