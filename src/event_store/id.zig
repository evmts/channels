const std = @import("std");
const Allocator = std.mem.Allocator;
const Hash = @import("crypto").Hash;

/// Payload schemas only use integers. Fractions and exponents have no canonical form here.
pub const CanonicalizeError = Allocator.Error || error{ NonIntegerNumber, NestingTooDeep };

/// Arrays and objects may nest this deep. Payload schemas use a few levels, and the limit keeps
/// hostile input from exhausting the stack.
pub const max_nesting = 64;

/// The caller supplies a hyphenated v1 event name and canonical JSON bytes.
/// This function does not parse, normalize or validate JSON. Use `canonicalizeJson` first.
pub fn deriveEventId(a: std.mem.Allocator, event_name: []const u8, canonical_json: []const u8) ![32]u8 {
    const bytes = try std.mem.concat(a, u8, &.{ "ev1|", event_name, "|", canonical_json });
    defer a.free(bytes);
    return Hash.keccak256(bytes);
}

/// Serialize with object keys sorted by UTF-8 bytes at every level and no whitespace.
/// Array order is kept. Caller owns the returned slice.
/// `value` must come from `std.json`: number text and UTF-8 in hand-built values are not checked.
pub fn canonicalizeJson(allocator: Allocator, value: std.json.Value) CanonicalizeError![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    writeCanonical(allocator, &out.writer, value, max_nesting) catch |err| switch (err) {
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
    levels_left: usize,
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
            if (levels_left == 0) return error.NestingTooDeep;
            try writer.writeByte('[');
            for (array.items, 0..) |item, i| {
                if (i > 0) try writer.writeByte(',');
                try writeCanonical(allocator, writer, item, levels_left - 1);
            }
            try writer.writeByte(']');
        },
        .object => |object| {
            if (levels_left == 0) return error.NestingTooDeep;
            const keys = try allocator.dupe([]const u8, object.keys());
            defer allocator.free(keys);
            std.mem.sort([]const u8, keys, {}, lessThanBytes);

            try writer.writeByte('{');
            for (keys, 0..) |key, i| {
                if (i > 0) try writer.writeByte(',');
                try std.json.Stringify.encodeJsonString(key, .{}, writer);
                try writer.writeByte(':');
                try writeCanonical(allocator, writer, object.get(key).?, levels_left - 1);
            }
            try writer.writeByte('}');
        },
    }
}

fn lessThanBytes(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
