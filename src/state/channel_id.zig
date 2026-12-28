const std = @import("std");
const types = @import("types.zig");
const Hash = @import("crypto").Hash;
const encoder = @import("../abi/encoder.zig");

/// Keccak256 of the Channels packed v1 fixed part (ADR-0006).
pub fn channelId(fixed: types.FixedPart, allocator: std.mem.Allocator) !types.ChannelId {
    const encoded = try encoder.encodeFixedPart(fixed, allocator);
    defer allocator.free(encoded);
    return Hash.keccak256(encoded);
}
