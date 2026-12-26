const std = @import("std");
const types = @import("types.zig");
const Hash = @import("crypto").Hash;
const encoder = @import("../abi/encoder.zig");

/// Signing digest over the full Channels packed v1 state (ADR-0005).
pub fn hashState(state: types.State, allocator: std.mem.Allocator) !types.Bytes32 {
    const encoded = try encoder.encodeState(state, allocator);
    defer allocator.free(encoded);
    return Hash.keccak256(encoded);
}

pub fn hashVariablePart(variable: types.VariablePart, allocator: std.mem.Allocator) !types.Bytes32 {
    const encoded = try encoder.encodeVariablePart(variable, allocator);
    defer allocator.free(encoded);
    return Hash.keccak256(encoded);
}
