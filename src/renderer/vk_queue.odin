#+private package
package renderer

import "core:log"
import vk "vendor:vulkan"

Vk_Queue_Kind :: enum {
    Graphics,
    Compute,
    Transfer,
    Present,
}

Vk_Queue_Family :: distinct u32

Vk_Queue :: struct {
    handle:       vk.Queue,
    family:       Vk_Queue_Family,
    family_props: vk.QueueFamilyProperties,
}

Vk_Queue_Timeline :: struct {
    sem:   vk.Semaphore, // VK_SEMAPHORE_TYPE_TIMELINE (initialValue = 0)
    value: u64, // Last submitted monotonic signal value
}

vk_queue_timeline_create :: proc(dev: Vk_Device) -> (timeline: Vk_Queue_Timeline, err: Error) {
    assert(dev.logical != nil)

    type_ci := vk.SemaphoreTypeCreateInfo {
        sType         = .SEMAPHORE_TYPE_CREATE_INFO,
        semaphoreType = .TIMELINE,
        initialValue  = 0,
    }
    sem_ci := vk.SemaphoreCreateInfo {
        sType = .SEMAPHORE_CREATE_INFO,
        pNext = &type_ci,
    }

    sem: vk.Semaphore
    if res := vk.CreateSemaphore(dev.logical, &sem_ci, nil, &sem); res != .SUCCESS {
        log.errorf("vk.CreateSemaphore (timeline) failed: %v", res)
        return {}, .Sync_Failed
    }

    return {sem = sem, value = 0}, .None
}

vk_queue_timeline_destroy :: proc(timeline: ^Vk_Queue_Timeline, dev: Vk_Device) {
    if timeline == nil {
        return
    }
    if dev.logical != nil && timeline.sem != 0 && vk.DestroySemaphore != nil {
        vk.DestroySemaphore(dev.logical, timeline.sem, nil)
    }
    timeline^ = {}
}

// A `Vk_Queue_Timeline` is considered complete if its semaphore counter value meets or exceeds `target`
vk_queue_timeline_is_complete :: proc(
    timeline: Vk_Queue_Timeline,
    dev: Vk_Device,
    target: u64,
) -> bool {
    assert(dev.logical != nil)
    assert(timeline.sem != 0)

    if target == 0 {
        return true
    }

    current: u64
    if res := vk.GetSemaphoreCounterValue(dev.logical, timeline.sem, &current); res != .SUCCESS {
        log.errorf("vk.GetSemaphoreCounterValue failed: %v", res)
        return false
    }
    return current >= target
}

// Wait on all non-zero values in `targets` in a single `vk.WaitSemaphores` call.
vk_queue_timelines_wait :: proc(
    timelines: [Vk_Queue_Kind]Vk_Queue_Timeline,
    dev: Vk_Device,
    targets: [Vk_Queue_Kind]u64,
) -> Error {
    assert(dev.logical != nil)

    sems: [len(Vk_Queue_Kind)]vk.Semaphore
    vals: [len(Vk_Queue_Kind)]u64
    count: u32 = 0

    for kind in Vk_Queue_Kind {
        target := targets[kind]
        // No target, so don't wait
        if target == 0 {
            continue
        }
        assert(timelines[kind].sem != 0)
        sems[count] = timelines[kind].sem
        vals[count] = target
        count += 1
    }

    // No timelines to wait on, so don't wait
    if count == 0 {
        return .None
    }

    wait_info := vk.SemaphoreWaitInfo {
        sType          = .SEMAPHORE_WAIT_INFO,
        semaphoreCount = count,
        pSemaphores    = raw_data(&sems),
        pValues        = raw_data(&vals),
    }
    if res := vk.WaitSemaphores(dev.logical, &wait_info, max(u64)); res != .SUCCESS {
        log.errorf("vk.WaitSemaphores failed: %v", res)
        return .Sync_Failed
    }
    return .None
}
