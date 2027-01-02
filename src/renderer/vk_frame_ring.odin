#+private package
package renderer

import "core:log"
import "umbward:resources"
import vk "vendor:vulkan"

MAX_FRAMES_IN_FLIGHT :: 2

Vk_Frame :: struct {
    wait_values: [Vk_Queue_Kind]u64, // Timeline values to wait on before reusing this frame slot
    arena:       Vk_Cmd_Arena,
    // TODO: staging_ring: Vk_Staging_Ring
}

// Wrapper around a `Display` with additional metadata for frame management
Vk_Frame_Display :: struct {
    display:        Display,
    acquire_waited: bool, // `true` once a submit has waited on `texture_available_sem`
    touched:        bool, // `true` once a rgraph pass has touched this display
    finalized:      bool, // `true` once transitioned to `PRESENT_SRC_KHR` (+ QFOT) and `render_finished` signaled
}

Vk_Frame_Ring :: struct {
    timelines:       [Vk_Queue_Kind]Vk_Queue_Timeline,
    frames:          [MAX_FRAMES_IN_FLIGHT]Vk_Frame, // The ring
    // Tracks every `Display` acquired during the current active frame alongside per-frame sync state
    active_displays: [dynamic]Vk_Frame_Display,
    frame_count:     u64, // Monotonic; current index/slot = frame_count % MAX_FRAMES_IN_FLIGHT
    frame_active:    bool, // `true` if a frame is active
}

// Identifies a concrete completion point on one queue's timeline
Vk_Sync_Point :: struct {
    queue: Vk_Queue_Kind,
    value: u64, // 0 means already complete/no-op
}

Vk_Timeline_Wait :: struct {
    point: Vk_Sync_Point,
    stage: vk.PipelineStageFlags2,
}

Vk_Binary_Sem_Op :: struct {
    sem:   vk.Semaphore,
    stage: vk.PipelineStageFlags2,
}

Vk_Submit_Desc :: struct {
    rec_cmds:       []Vk_Recorded_Cmd,
    timeline_waits: []Vk_Timeline_Wait,
    binary_waits:   []Vk_Binary_Sem_Op,
    binary_signals: []Vk_Binary_Sem_Op,
}

vk_frame_ring_init :: proc(
    ring: ^Vk_Frame_Ring,
    dev: Vk_Device,
    allocator := context.allocator,
) -> (
    err: Error,
) {
    assert(ring != nil)
    assert(
        ring.timelines[.Graphics].sem == 0 &&
        ring.frames[0].pools[.Graphics] == nil &&
        raw_data(ring.active_displays) == nil,
        "ring must not already be initialized",
    )

    defer if err != .None {
        vk_frame_ring_destroy(ring, dev)
    }

    // Initialize `active_displays` array
    ring^ = {
        active_displays = make([dynamic]Vk_Frame_Display, 0, 4, allocator),
    }

    // Initialize timelines
    for kind in Vk_Queue_Kind {
        if dev.queues[kind] == nil {
            continue
        }
        ring.timelines[kind] = vk_queue_timeline_create(dev) or_return
    }

    // Initialize each frame
    for &frame in ring.frames {
        vk_cmd_arena_init(&frame.arena, dev, allocator) or_return
    }

    return .None
}

vk_frame_ring_destroy :: proc(ring: ^Vk_Frame_Ring, dev: Vk_Device) {
    if ring == nil {
        return
    }

    for &frame in ring.frames {
        vk_cmd_arena_destroy(&frame.arena, dev)
        frame.wait_values = {}
    }

    for &t in ring.timelines {
        vk_queue_timeline_destroy(&t, dev)
    }

    delete(ring.active_displays)
    ring^ = {}
}

// Prepare the current in-flight frame slot for CPU recording.
// This proc is completely headless-safe because it touches zero displays/swapchains.
vk_frame_ring_begin_frame :: proc(ring: ^Vk_Frame_Ring, dev: Vk_Device) -> Error {
    assert(ring != nil)
    assert(
        !ring.frame_active,
        "vk_frame_ring_begin_frame must not be called while a frame is active",
    )

    frame := &ring.frames[ring.frame_count % MAX_FRAMES_IN_FLIGHT]

    // Wait for all GPU work from the previous use of this frame slot to finish
    // before resetting pools or re-arming per-slot binary acquire semaphores
    vk_queue_timelines_wait(ring.timelines, dev, frame.wait_values) or_return
    frame.wait_values = {}

    vk_cmd_arena_reset(&frame.arena, dev) or_return

    // Start the frame
    clear(&ring.active_displays)
    ring.frame_active = true
    return .None
}

// Finalize and present all displays acquired this frame.
// Acquired-but-untouched displays get cleared to black.
// The frame counter gets incremented by 1.
vk_frame_ring_end_frame :: proc(
    ring: ^Vk_Frame_Ring,
    dev: Vk_Device,
    displays: ^resources.Slot_Map(Display, Vk_Display),
) -> Error {
    assert(ring != nil)
    assert(displays != nil)
    assert(ring.frame_active, "vk_frame_ring_end_frame must be called while a frame is active")

    first_err: Error = .None
    slot := vk_frame_ring_get_active_slot(ring^)

    for &fdisp in ring.active_displays {
        // Acquire `Vk_Display` for the frame display
        vk_disp, ok := resources.slot_map_get(displays, fdisp.display)
        if !ok || vk_disp.swapchain.acquired_idx == nil {
            continue
        }

        // Finalize the frame display
        if !fdisp.finalized {
            // This also clears the display to black if it is untouched
            if fin_err := vk_frame_ring_finalize_display(ring, dev, vk_disp, &fdisp, slot);
               fin_err != .None {
                vk_disp.swapchain.acquired_idx = nil
                vk_disp.needs_recreate = true
                if first_err == .None {
                    first_err = fin_err
                }
                continue
            }
        }

        // Present the `Vk_Display` associated with the frame display
        if _, pres_err := vk_display_present(vk_disp, dev);
           pres_err != .None && first_err == .None {
            first_err = pres_err
        }
    }

    // We presented the display, so it's no longer active
    clear(&ring.active_displays)
    ring.frame_active = false
    ring.frame_count += 1
    return first_err
}

// Begin a command recording session on the active frame slot for `queue_kind`
vk_frame_ring_begin_cmd_rec :: proc(
    ring: ^Vk_Frame_Ring,
    dev: Vk_Device,
    queue_kind: Vk_Queue_Kind,
) -> (
    rec: Vk_Cmd_Recorder,
    err: Error,
) {
    assert(ring != nil)
    assert(ring.frame_active)

    frame := vk_frame_ring_get_active_frame(ring)
    return vk_cmd_arena_begin_rec(&frame.arena, dev, queue_kind)
}

// Submit 1..N batches to `queue_kind` in a single `vk.QueueSubmit2` call.
// Each batch advances `timelines[queue_kind]` by 1.
// If `out_syncs` is provided, `out_syncs[i]` receives that batch's `Vk_Sync_Point`.
vk_frame_ring_submit_batch :: proc(
    ring: ^Vk_Frame_Ring,
    dev: Vk_Device,
    queue_kind: Vk_Queue_Kind,
    submits: []Vk_Submit_Desc,
    out_syncs: []Vk_Sync_Point = nil,
) -> (
    last_sync: Vk_Sync_Point,
    err: Error,
) {
    assert(ring != nil)
    assert(ring.frame_active)
    assert(len(submits) > 0)
    assert(len(out_syncs) == 0 || len(out_syncs) == len(submits))

    queue, has_queue := dev.queues[queue_kind].?
    assert(has_queue, "Target queue must be available on device")
    assert(queue.handle != nil)

    timeline := &ring.timelines[queue_kind]
    assert(timeline.sem != 0, "Timeline semaphore must be initialized for target queue")

    // Count totals and allocate flat slices
    total_cmds, total_waits, total_sigs: int
    for s in submits {
        total_cmds += len(s.rec_cmds)
        total_waits += len(s.binary_waits)
        for wait in s.timeline_waits {
            if wait.point.value != 0 {
                total_waits += 1
            }
        }
        total_sigs += len(s.binary_signals) + 1 // + 1 for queue timeline
    }
    vk_submits := make([]vk.SubmitInfo2, len(submits), context.temp_allocator)
    vk_cmds := make([]vk.CommandBufferSubmitInfo, total_cmds, context.temp_allocator)
    vk_waits := make([]vk.SemaphoreSubmitInfo, total_waits, context.temp_allocator)
    vk_sigs := make([]vk.SemaphoreSubmitInfo, total_sigs, context.temp_allocator)
    assert(total_cmds <= len(submits))

    // Populate Vulkan submit structs
    cmd_off, wait_off, sig_off: int
    next_val := timeline.value
    for s, i in submits {
        cmd_start := cmd_off
        for rec in s.rec_cmds {
            assert(rec.buf != nil)
            assert(
                rec.queue_family == queue.family,
                "Recorded commands must match target queue family",
            )
            vk_cmds[cmd_off] = {
            	sType = .COMMAND_BUFFER_SUBMIT_INFO,
             	commandBuffer: rec.buf,
            }
            cmd_off += 1
        }
    }
}

// Acquire the next backbuffer for `disp` in the active frame slot and register `disp`
// by appending it to `active_displays`.
// Returns:
// - stat (`Vk_Display_Acquire_Status`): Metadata from display acquisition
// - err (`Error`): `.None` if this proc succeeded
vk_frame_ring_acquire_display :: proc(
    ring: ^Vk_Frame_Ring,
    dev: Vk_Device,
    displays: ^resources.Slot_Map(Display, Vk_Display),
    disp: Display,
) -> (
    stat: Vk_Display_Acquire_Status,
    err: Error,
) {
    assert(ring != nil)
    assert(displays != nil)
    assert(
        ring.frame_active,
        "vk_frame_ring_acquire_display must be called while a frame is active",
    )

    vk_disp, ok := resources.slot_map_get(displays, disp)
    if !ok {
        return .Out_Of_Date, .Display_Not_Found
    }

    slot := vk_frame_ring_get_active_slot(ring^)
    vk_stat, acq_err := vk_display_acquire(vk_disp, dev, slot)
    if acq_err != .None {
        return .Out_Of_Date, acq_err
    }

    switch vk_stat {
    case .Ok:
        stat = .Ok
    case .Suboptimal:
        stat = .Suboptimal
    case .Minimized:
        // Cannot acquire because display is minimized
        return .Minimized, .None
    case .Out_Of_Date:
        // Cannot acquire because display swapchain is out of date
        return .Out_Of_Date, .None
    }

    // Register the display as an active display
    append(&ring.active_displays, Vk_Frame_Display{display = disp})

    return stat, .None
}

// Retrieve the slot/index of the current/active frame
vk_frame_ring_get_active_slot :: proc(ring: Vk_Frame_Ring) -> u32 {
    assert(ring.frame_active, "Frame must be active (call `vk_frame_ring_begin_frame` first)")
    return u32(ring.frame_count % MAX_FRAMES_IN_FLIGHT)
}

vk_frame_ring_get_active_frame :: proc(ring: ^Vk_Frame_Ring) -> ^Vk_Frame {
    assert(ring != nil)
    assert(ring.frame_active, "Frame must be active (call `vk_frame_ring_begin_frame` first)")
    return &ring.frames[vk_frame_ring_get_active_slot(ring^)]
}

vk_frame_ring_get_active_display :: proc(
    ring: ^Vk_Frame_Ring,
    disp: Display,
) -> (
    fd: ^Vk_Frame_Display,
    ok: bool,
) {
    assert(ring != nil)
    assert(
        ring.frame_active,
        "vk_frame_ring_get_active_display must only be called while a frame is active",
    )

    for &active in ring.active_displays {
        if active.display == disp {
            return &active, true
        }
    }
    return nil, false
}

// Check if all timelines for each `Vk_Queue_Kind` is complete
vk_frame_ring_sync_is_complete :: proc(
    ring: Vk_Frame_Ring,
    dev: Vk_Device,
    token: RGraph_Sync_Token,
) -> bool {
    targets := [Vk_Queue_Kind]u64 {
        .Graphics = token.graphics_value,
        .Compute  = token.compute_value,
        .Transfer = token.transfer_value,
        .Present  = 0,
    }
    for kind in Vk_Queue_Kind {
        if targets[kind] == 0 {
            continue
        }
        if !vk_queue_timeline_is_complete(ring.timelines[kind], dev, targets[kind]) {
            return false
        }
    }
    return true
}

vk_frame_ring_sync_wait :: proc(
    ring: Vk_Frame_Ring,
    dev: Vk_Device,
    token: RGraph_Sync_Token,
) -> Error {
    targets := [Vk_Queue_Kind]u64 {
        .Graphics = token.graphics_value,
        .Compute  = token.compute_value,
        .Transfer = token.transfer_value,
        .Present  = 0,
    }
    return vk_queue_timelines_wait(ring.timelines, dev, targets)
}

// TODO: this proc is a mess and way too big. abstract this out somehow
// TODO: Also abstract barrier transitioning more
// Untouched `disp` gets cleared to black and transitioned to PRESENT_SRC_KHR
// Touched-but-unfinalized display simply gets transitioned to PRESENT_SRC_KHR
@(private = "file")
vk_frame_ring_finalize_display :: proc(
    ring: ^Vk_Frame_Ring,
    dev: Vk_Device,
    disp: ^Vk_Display,
    fdisp: ^Vk_Frame_Display,
    slot: u32,
) -> Error {
    assert(ring != nil)
    assert(disp != nil)
    assert(fdisp != nil)
    assert(ring.frame_active, "Display must only be finalized while a frame is active")

    tex, has_tex := vk_display_get_acquired_texture(disp)
    p_sem, has_p_sem := vk_display_get_present_semaphore(disp^)
    if !has_tex || !has_p_sem {
        return .Invalid_Resource
    }

    g_queue, has_g := dev.queues[.Graphics].?
    p_queue, has_p := dev.queues[.Present].?
    if !has_g || !has_p {
        return .Swapchain_Failed
    }

    // If we have not yet waited on display texture acquisition, wait
    wait_sems: [1]vk.SemaphoreSubmitInfo
    wait_count: u32 = 0
    if !fdisp.acquire_waited {
        acq_sem, has_acq := vk_display_get_acquire_semaphore(disp^, slot)
        if !has_acq {
            return .Invalid_Resource
        }
        wait_sems[0] = {
            sType     = .SEMAPHORE_SUBMIT_INFO,
            semaphore = acq_sem,
            stageMask = {.COLOR_ATTACHMENT_OUTPUT},
        }
        wait_count = 1
    }

    frame := &ring.frames[slot]
    g_pool, has_g_pool := &frame.pools[.Graphics].?
    assert(has_g_pool, "Graphics command pool must be initialized")

    cmd_buf := vk_cmd_pool_alloc(g_pool, dev) or_return
    cmd_rec := vk_cmd_rec_begin(cmd_buf, g_queue) or_return

    needs_qfot := g_queue.family != p_queue.family
    subres_range := vk.ImageSubresourceRange {
        aspectMask     = {.COLOR},
        baseMipLevel   = 0,
        levelCount     = 1,
        baseArrayLayer = 0,
        layerCount     = 1,
    }

    old_layout := tex.state.layout
    src_stage := tex.state.stage
    src_access := tex.state.access

    if !fdisp.touched {
        // Transition acquired display texture from .UNDEFINED to .COLOR_ATTACHMENT_OPTIMAL
        // to prepare for writing to it.
        pre_barrier := [1]vk.ImageMemoryBarrier2 {
            {
                sType = .IMAGE_MEMORY_BARRIER_2,
                srcStageMask = {.COLOR_ATTACHMENT_OUTPUT},
                srcAccessMask = {},
                dstStageMask = {.COLOR_ATTACHMENT_OUTPUT},
                dstAccessMask = {.COLOR_ATTACHMENT_WRITE},
                oldLayout = .UNDEFINED,
                newLayout = .COLOR_ATTACHMENT_OPTIMAL,
                srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
                dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
                image = tex.image,
                subresourceRange = subres_range,
            },
        }
        vk_cmd_rec_barrier(&cmd_rec, {image_barriers = pre_barrier[:]})

        // Clear the display texture and begin rendering
        clear_val: vk.ClearValue
        clear_val.color.float32 = {0.0, 0.0, 0.0, 1.0}
        color_att := [1]vk.RenderingAttachmentInfo {
            {
                sType = .RENDERING_ATTACHMENT_INFO,
                imageView = tex.default_view,
                imageLayout = .COLOR_ATTACHMENT_OPTIMAL,
                loadOp = .CLEAR,
                storeOp = .STORE,
                clearValue = clear_val,
            },
        }
        enc := vk_cmd_rec_begin_render(
            &cmd_rec,
            {
                area = {extent = disp.swapchain.extent},
                layer_count = 1,
                color_attachments = color_att[:],
            },
        )

        // TODO: do some rendering here

        // End rendering
        vk_cmd_rec_end_render(&enc)

        old_layout = .COLOR_ATTACHMENT_OPTIMAL
        src_stage = {.COLOR_ATTACHMENT_OUTPUT}
        src_access = {.COLOR_ATTACHMENT_WRITE}
    }

    // Transition display texture to PRESENT_SRC_KHR and release to presentation queue
    release_barrier := [1]vk.ImageMemoryBarrier2 {
        {
            sType = .IMAGE_MEMORY_BARRIER_2,
            srcStageMask = src_stage,
            srcAccessMask = src_access,
            dstStageMask = {},
            dstAccessMask = {},
            oldLayout = old_layout,
            newLayout = .PRESENT_SRC_KHR,
            srcQueueFamilyIndex = needs_qfot ? u32(g_queue.family) : vk.QUEUE_FAMILY_IGNORED,
            dstQueueFamilyIndex = needs_qfot ? u32(p_queue.family) : vk.QUEUE_FAMILY_IGNORED,
            image = tex.image,
            subresourceRange = subres_range,
        },
    }
    vk_cmd_rec_barrier(&cmd_rec, {image_barriers = release_barrier[:]})
    vk_cmd_rec_end(&cmd_rec) or_return

    // Wait for rendering to finish and signal for presentation
    next_g_val := ring.timelines[.Graphics].value + 1
    sig_sems: [2]vk.SemaphoreSubmitInfo
    sig_count: u32 = 1
    sig_sems[0] = {
        sType     = .SEMAPHORE_SUBMIT_INFO,
        semaphore = ring.timelines[.Graphics].sem,
        value     = next_g_val,
        stageMask = {.ALL_COMMANDS},
    }
    if !needs_qfot {
        sig_sems[1] = {
            sType     = .SEMAPHORE_SUBMIT_INFO,
            semaphore = p_sem,
            stageMask = {.ALL_COMMANDS},
        }
        sig_count = 2
    }
    cmd_info := vk.CommandBufferSubmitInfo {
        sType         = .COMMAND_BUFFER_SUBMIT_INFO,
        commandBuffer = cmd_buf,
    }
    submit_info := vk.SubmitInfo2 {
        sType                    = .SUBMIT_INFO_2,
        waitSemaphoreInfoCount   = wait_count,
        pWaitSemaphoreInfos      = wait_count > 0 ? raw_data(&wait_sems) : nil,
        commandBufferInfoCount   = 1,
        pCommandBufferInfos      = &cmd_info,
        signalSemaphoreInfoCount = sig_count,
        pSignalSemaphoreInfos    = raw_data(&sig_sems),
    }
    if res := vk.QueueSubmit2(g_queue.handle, 1, &submit_info, 0); res != .SUCCESS {
        log.errorf("vk.QueueSubmit2 (finalize display graphics) failed: %v", res)
        return .Submit_Failed
    }
    ring.timelines[.Graphics].value = next_g_val
    frame.wait_values[.Graphics] = max(frame.wait_values[.Graphics], next_g_val)
    fdisp.acquire_waited = true

    // Acquire display texture into the presentation queue and prepare for presentation.
    // This is unnecessary if the queue we present to is the same family as the graphics queue (i.e. `needs_qfot` is `false`)
    if needs_qfot {
        pres_pool, has_pres_pool := &frame.pools[.Present].?
        assert(has_pres_pool, "Present command pool must be initialized")

        p_cmd := vk_cmd_pool_alloc(pres_pool, dev) or_return
        p_rec := vk_cmd_rec_begin(p_cmd, p_queue) or_return

        acq_barrier := [1]vk.ImageMemoryBarrier2 {
            {
                sType               = .IMAGE_MEMORY_BARRIER_2,
                srcStageMask        = {},
                srcAccessMask       = {},
                dstStageMask        = {},
                dstAccessMask       = {},
                oldLayout           = old_layout, // Must match QFOT release oldLayout
                newLayout           = .PRESENT_SRC_KHR,
                srcQueueFamilyIndex = u32(g_queue.family),
                dstQueueFamilyIndex = u32(p_queue.family),
                image               = tex.image,
                subresourceRange    = subres_range,
            },
        }
        vk_cmd_rec_barrier(&p_rec, {image_barriers = acq_barrier[:]})
        vk_cmd_rec_end(&p_rec) or_return

        // Present the display texture
        next_p_val := ring.timelines[.Present].value + 1
        p_wait := vk.SemaphoreSubmitInfo {
            sType     = .SEMAPHORE_SUBMIT_INFO,
            semaphore = ring.timelines[.Graphics].sem,
            value     = next_g_val,
            stageMask = {.ALL_COMMANDS},
        }
        p_sigs := [2]vk.SemaphoreSubmitInfo {
            {
                sType = .SEMAPHORE_SUBMIT_INFO,
                semaphore = ring.timelines[.Present].sem,
                value = next_p_val,
                stageMask = {.ALL_COMMANDS},
            },
            {sType = .SEMAPHORE_SUBMIT_INFO, semaphore = p_sem, stageMask = {.ALL_COMMANDS}},
        }
        p_cmd_info := vk.CommandBufferSubmitInfo {
            sType         = .COMMAND_BUFFER_SUBMIT_INFO,
            commandBuffer = p_cmd,
        }
        p_submit_info := vk.SubmitInfo2 {
            sType                    = .SUBMIT_INFO_2,
            waitSemaphoreInfoCount   = 1,
            pWaitSemaphoreInfos      = &p_wait,
            commandBufferInfoCount   = 1,
            pCommandBufferInfos      = &p_cmd_info,
            signalSemaphoreInfoCount = len(p_sigs),
            pSignalSemaphoreInfos    = raw_data(&p_sigs),
        }
        if res := vk.QueueSubmit2(p_queue.handle, 1, &p_submit_info, 0); res != .SUCCESS {
            log.errorf("vk.QueueSubmit2 (finalize display present QFOT) failed: %v", res)
            return .Submit_Failed
        }
        ring.timelines[.Present].value = next_p_val
        frame.wait_values[.Present] = max(frame.wait_values[.Present], next_p_val)
    }

    tex.state = {
        layout       = .PRESENT_SRC_KHR,
        stage        = {},
        access       = {},
        queue_family = p_queue.family,
    }
    fdisp.finalized = true
    return .None
}

@(private = "file")
vk_frame_ring_submit :: proc(
    ring: ^Vk_Frame_Ring,
    dev: Vk_Device,
    queue_kind: Vk_Queue_Kind,
    cmd_bufs: []vk.CommandBuffer,
)
