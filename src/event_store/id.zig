const std = @import("std");
const Hash = @import("crypto").Hash;

/// The caller supplies a hyphenated v1 event name and canonical JSON bytes.
/// This function does not parse, normalize or validate JSON.
pub fn deriveEventId(a: std.mem.Allocator, event_name: []const u8, canonical_json: []const u8) ![32]u8 {
    const bytes = try std.mem.concat(a, u8, &.{ "ev1|", event_name, "|", canonical_json });
    defer a.free(bytes);
    return Hash.keccak256(bytes);
}
