//! Receipt verifier for a spectator's browser: the whole trust base in one module.
const std = @import("std");
const receipt = @import("receipt.zig");
const gpa = std.heap.wasm_allocator;
var last: receipt.Checked = .{ .verdict = .malformed };

export fn alloc(len: usize) ?[*]u8 {
    return (gpa.alloc(u8, @max(len, 1)) catch return null).ptr;
}
/// 1 valid, 0 wrong result, -1 malformed, -2 out of memory.
export fn verify(ptr: [*]const u8, len: usize, log2_pages: u32) i32 {
    if (log2_pages < 3 or log2_pages > 20) return -1;
    last = receipt.verify(gpa, .{ .log2_pages = @intCast(log2_pages) }, ptr[0..len]) catch return -2;
    return @backingInt(last.verdict);
}
export fn computedRoot() [*]const u8 {
    return &last.computed;
}
