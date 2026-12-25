//! Deterministic event IDs, as specified in docs/architecture/event-types.md:
//! event_id = keccak256("ev1|" ++ event_name ++ "|" ++ canonical_json(payload))
const std = @import("std");
const crypto_pkg = @import("crypto");

const Allocator = std.mem.Allocator;
const Hash = crypto_pkg.Hash;

/// Payload schemas only use integers. Fractions and exponents have no canonical form here.
pub const CanonicalizeError = Allocator.Error || error{NonIntegerNumber};

/// Hash an event's name and canonical payload. `canonical_json` is used as given,
/// so pass the output of `canonicalizeJson`.
pub fn deriveEventId(
    allocator: Allocator,
    event_name: []const u8,
    canonical_json: []const u8,
) Allocator.Error![32]u8 {
    const preimage = try std.mem.concat(allocator, u8, &.{ "ev1|", event_name, "|", canonical_json });
    defer allocator.free(preimage);
    return Hash.keccak256(preimage);
}

/// Serialize with object keys sorted by UTF-8 bytes at every level and no whitespace.
/// Array order is kept. Caller owns the returned slice.
pub fn canonicalizeJson(allocator: Allocator, value: std.json.Value) CanonicalizeError![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    writeCanonical(allocator, &out.writer, value) catch |err| switch (err) {
        // An allocating writer only fails when it cannot grow.
        error.WriteFailed => return error.OutOfMemory,
        else => |e| return e,
    };
    return out.toOwnedSlice();
}

fn writeCanonical(
    allocator: Allocator,
    writer: *std.Io.Writer,
    value: std.json.Value,
) (CanonicalizeError || std.Io.Writer.Error)!void {
    switch (value) {
        .null => try writer.writeAll("null"),
        .bool => |b| try writer.writeAll(if (b) "true" else "false"),
        .integer => |n| try writer.print("{d}", .{n}),
        // std.json keeps integers beyond i64 as text, e.g. the upper half of the u64 range.
        .number_string => |text| {
            if (!std.json.isNumberFormattedLikeAnInteger(text)) return error.NonIntegerNumber;
            try writer.writeAll(text);
        },
        .float => return error.NonIntegerNumber,
        .string => |text| try std.json.Stringify.encodeJsonString(text, .{}, writer),
        .array => |array| {
            try writer.writeByte('[');
            for (array.items, 0..) |item, i| {
                if (i > 0) try writer.writeByte(',');
                try writeCanonical(allocator, writer, item);
            }
            try writer.writeByte(']');
        },
        .object => |object| {
            const keys = try allocator.dupe([]const u8, object.keys());
            defer allocator.free(keys);
            std.mem.sort([]const u8, keys, {}, lessThanBytes);

            try writer.writeByte('{');
            for (keys, 0..) |key, i| {
                if (i > 0) try writer.writeByte(',');
                try std.json.Stringify.encodeJsonString(key, .{}, writer);
                try writer.writeByte(':');
                try writeCanonical(allocator, writer, object.get(key).?);
            }
            try writer.writeByte('}');
        },
    }
}

fn lessThanBytes(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
