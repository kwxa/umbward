#+private file
package tests

import "core:testing"

import "umbward:resources"

Test_Handle :: distinct resources.Handle

INSERTED_VAL :: 123
MUTATED_VAL :: 456

@(test)
test_slot_map_insert :: proc(t: ^testing.T) {
    m := resources.slot_map_create(Test_Handle, int, tag = 1)
    defer resources.slot_map_destroy(&m)

    // Slot map should start with 0 slots
    testing.expect_value(t, resources.slot_map_len(m), 0)

    // `slot_map_insert` should insert a single slot
    h0, err := resources.slot_map_insert(&m, INSERTED_VAL)
    testing.expect_value(t, err, resources.Error.None)
    testing.expect(t, resources.handle_is_valid(h0))
    testing.expect_value(t, h0.tag, 1)
    testing.expect_value(t, h0.gen, 1)
    testing.expect_value(t, resources.slot_map_len(m), 1)

    // Subsequent inserts should allocate distinct handles and increment length
    h1, err1 := resources.slot_map_insert(&m, INSERTED_VAL + 1)
    testing.expect_value(t, err1, resources.Error.None)
    testing.expect(t, resources.handle_is_valid(h1))
    testing.expect(t, h1 != h0)
    testing.expect_value(t, resources.slot_map_len(m), 2)
}

@(test)
test_slot_map_contains :: proc(t: ^testing.T) {
    m := resources.slot_map_create(Test_Handle, int, tag = 1)
    defer resources.slot_map_destroy(&m)

    // `slot_map_contains` should return false for INVALID_HANDLE
    testing.expect(t, !resources.slot_map_contains(m, Test_Handle(resources.INVALID_HANDLE)))

    h, err := resources.slot_map_insert(&m, INSERTED_VAL)
    testing.expect_value(t, err, resources.Error.None)

    // `slot_map_contains` should return true if it contains the handle
    testing.expect(t, resources.slot_map_contains(m, h))

    // `slot_map_contains` should return false if it does not contain the handle (different idx)
    foreign_handle := h
    foreign_handle.idx += 1
    testing.expect(t, !resources.slot_map_contains(m, foreign_handle))

    // `slot_map_contains` should return false if it does not contain the handle (different gen)
    foreign_handle = h
    foreign_handle.gen += 1
    testing.expect(t, !resources.slot_map_contains(m, foreign_handle))

    // `slot_map_contains` should return false if it does not contain the handle (different tag)
    foreign_handle = h
    foreign_handle.tag += 1
    testing.expect(t, !resources.slot_map_contains(m, foreign_handle))

    // `slot_map_contains` should work even after mutating value
    if p, ok := resources.slot_map_get(&m, h); testing.expect(t, ok && p != nil) {
        p^ = MUTATED_VAL
    }
    testing.expect(t, resources.slot_map_contains(m, h))
}

@(test)
test_slot_map_get :: proc(t: ^testing.T) {
    m := resources.slot_map_create(Test_Handle, int, tag = 1)
    defer resources.slot_map_destroy(&m)

    h, err := resources.slot_map_insert(&m, INSERTED_VAL)
    testing.expect_value(t, err, resources.Error.None)

    // `slot_map_get` should return mutable pointer
    p, ok := resources.slot_map_get(&m, h)
    testing.expect(t, ok)
    if testing.expect(t, p != nil) {
        testing.expect_value(t, p^, INSERTED_VAL)
        p^ = MUTATED_VAL
    }

    // `slot_map_get` should return mutated value
    p, ok = resources.slot_map_get(&m, h)
    testing.expect(t, ok)
    if testing.expect(t, p != nil) {
        testing.expect_value(t, p^, MUTATED_VAL)
    }

    // `slot_map_get` should fail for INVALID_HANDLE
    p, ok = resources.slot_map_get(&m, Test_Handle(resources.INVALID_HANDLE))
    testing.expect(t, !ok && p == nil)

    // `slot_map_get` should fail for mismatched idx
    foreign_handle := h
    foreign_handle.idx += 1
    p, ok = resources.slot_map_get(&m, foreign_handle)
    testing.expect(t, !ok && p == nil)

    // `slot_map_get` should fail for mismatched gen
    foreign_handle = h
    foreign_handle.gen += 1
    p, ok = resources.slot_map_get(&m, foreign_handle)
    testing.expect(t, !ok && p == nil)

    // `slot_map_get` should fail for mismatched tag
    foreign_handle = h
    foreign_handle.tag += 1
    p, ok = resources.slot_map_get(&m, foreign_handle)
    testing.expect(t, !ok && p == nil)
}
