package renderer

// Lightweight GPU completion receipt returned by `rgraph_execute`.
// It snapshots the timeline semaphore values submitted by the graph execution.
RGraph_Sync_Token :: struct {
    graphics_value: u64,
    compute_value:  u64,
    transfer_value: u64,
}

// Frame-local virtual handles (1-based so zero value `{}` is always invalid)
RGraph_Texture :: distinct u32
RGraph_Buffer :: distinct u32
RGraph_Accel_Struct :: distinct u32
RGraph_Pass :: distinct u32

Pass_Kind :: enum u8 {
    Render,
    Compute,
    Transfer,
    Ray_Trace,
}

Pass_Queue :: enum u8 {
    Auto, // Compiler picks Graphics (Render) or Graphics/Compute (Compute/RT)
    Graphics,
    Async_Compute, // Falls back to Graphics if no dedicate compute family exists
    Transfer, // Falls back to Graphics if no dedicated transfer family exists
}

// Abstract usages translated by the backend into stage/access/layout flags
Texture_Access :: enum u8 {
    Sampled_Read, // Shader read in current pass's pipeline stages
    Storage_Read,
    Storage_Write,
    Storage_Read_Write,
    Color_Target_Write,
    Depth_Target_Read, // Read-only depth/stencil attachment (e.g. shadow/Z-prepass consumer)
    Depth_Target_Write,
    Transfer_Src,
    Transfer_Dst,
}

Buffer_Access :: enum u8 {
    Vertex_Read,
    Index_Read,
    Indirect_Read,
    Uniform_Read,
    Storage_Read,
    Storage_Write,
    Storage_Read_Write,
    Accel_Struct_Read, // Ray tracing / inline ray query TLAS/BLAS read
    Accel_Struct_Write, // TLAS/BLAS build or refit output
    Scratch_Write, // AS build scratch buffer
    Transfer_Src,
    Transfer_Dst,
}

Load_Op :: enum u8 {
    Load,
    Clear,
    Dont_Care,
}

Store_Op :: enum u8 {
    Store,
    Dont_Care,
}

Clear_Color :: union {
    [4]f32,
    [4]i32,
    [4]u32,
}

Clear_Depth_Stencil :: struct {
    depth:   f32,
    stencil: u32,
}
