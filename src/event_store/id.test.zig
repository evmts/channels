const std = @import("std");
const testing = std.testing;
const id = @import("id.zig");

fn expectCanonical(expected: []const u8, json: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const actual = try id.canonicalizeJson(testing.allocator, parsed.value);
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

fn expectEventId(expected_hex: []const u8, event_name: []const u8, canonical_json: []const u8) !void {
    const event_id = try id.deriveEventId(testing.allocator, event_name, canonical_json);
    var buffer: [66]u8 = undefined;
    try testing.expectEqualStrings(expected_hex, try std.fmt.bufPrint(&buffer, "0x{x}", .{&event_id}));
}

test "event id - fixture payloads canonicalize to their published bytes and ids" {
    const Fixture = struct {
        event_name: []const u8,
        payload: std.json.Value,
        canonical_json: []const u8,
        expected_id: []const u8,
    };
    inline for (.{ "deposit-detected", "message-dropped", "objective-created", "state-signed" }) |name| {
        errdefer std.debug.print("fixture: {s}\n", .{name});
        const fixture = try std.json.parseFromSlice(Fixture, testing.allocator, @embedFile(name ++ ".golden.json"), .{});
        defer fixture.deinit();

        const canonical = try id.canonicalizeJson(testing.allocator, fixture.value.payload);
        defer testing.allocator.free(canonical);
        try testing.expectEqualStrings(fixture.value.canonical_json, canonical);
        try expectEventId(fixture.value.expected_id, fixture.value.event_name, canonical);
    }
}

test "event id - documented example is independent of field order and whitespace" {
    const canonical = "{\"channel_id\":\"0x1234\",\"event_version\":1,\"turn_num\":5}";
    try expectCanonical(canonical, "{\"turn_num\": 5, \"channel_id\": \"0x1234\", \"event_version\": 1}");
    try expectCanonical(canonical, canonical);
    try expectEventId("0x7422c885ccee40618dd25eab8d052a57a23ece0fb24691ec94d11a8efdb69f88", "state-signed", canonical);
}

test "event id - depends on event name and payload" {
    const base = try id.deriveEventId(testing.allocator, "state-signed", "{\"turn_num\":5}");
    const other_name = try id.deriveEventId(testing.allocator, "state-received", "{\"turn_num\":5}");
    const other_payload = try id.deriveEventId(testing.allocator, "state-signed", "{\"turn_num\":6}");
    try testing.expect(!std.mem.eql(u8, &base, &other_name));
    try testing.expect(!std.mem.eql(u8, &base, &other_payload));
}

test "canonical json - sorts nested keys and keeps array order" {
    try expectCanonical(
        "{\"a\":[{\"x\":null,\"y\":true},3,-1,[]],\"ab\":{},\"b\":false}",
        "{\"b\": false, \"ab\": {}, \"a\": [{\"y\": true, \"x\": null}, 3, -1, []]}",
    );
}

test "canonical json - escapes strings and leaves UTF-8 unescaped" {
    const canonical = "{\"peer_id\":\"p\\\"\\\\\\n\\r\\t\\u0001\\u001f\x7f\u{e9}|\",\"z\":1}";
    try expectCanonical(canonical, "{\"z\":1,\"peer_id\":\"p\\u0022\\u005C\\u000a\\u000D\\u0009\\u0001\\u001F\\u007f\\u00e9|\"}");
    // Expected id computed with viem 2.21.0 (JSON.stringify + keccak256).
    try expectEventId("0x51d434d0a260819f4d716d3e3caf6d78389e1a28dc83eeb09604d7ba98433e0d", "message-dropped", canonical);
    // schemas/events_test.py checks the same text.
    try expectCanonical("\"\\b\\f\\u0000\"", "\"\\u0008\\u000C\\u0000\"");
}

test "canonical json - rejects nesting beyond the limit instead of exhausting the stack" {
    for ([_]usize{ id.max_nesting, id.max_nesting + 1, 1_000_000 }) |depth| {
        const arrays = try testing.allocator.alloc(u8, 2 * depth);
        defer testing.allocator.free(arrays);
        @memset(arrays[0..depth], '[');
        @memset(arrays[depth..], ']');
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, arrays, .{});
        defer parsed.deinit();
        if (depth > id.max_nesting) {
            try testing.expectError(error.NestingTooDeep, id.canonicalizeJson(testing.allocator, parsed.value));
        } else try expectCanonical(arrays, arrays);
    }

    const open: [id.max_nesting + 1][5]u8 = @splat("{\"a\":".*);
    const close: [id.max_nesting + 1]u8 = @splat('}');
    const objects = try std.mem.concat(testing.allocator, u8, &.{ std.mem.asBytes(&open), "1", &close });
    defer testing.allocator.free(objects);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, objects, .{});
    defer parsed.deinit();
    try testing.expectError(error.NestingTooDeep, id.canonicalizeJson(testing.allocator, parsed.value));
}

test "canonical json - keeps the full u64 range exact" {
    try expectCanonical(
        "{\"channel_nonce\":18446744073709551615,\"turn_num\":9007199254740993}",
        "{\"turn_num\":9007199254740993,\"channel_nonce\":18446744073709551615}",
    );
}

test "canonical json - rejects numbers that are not plain integers" {
    for ([_][]const u8{ "1.5", "1.0", "1e2", "-0", "[1e999]" }) |json| {
        // Unparsed numbers reach the canonicalizer as text and must be rejected as well.
        for ([_]bool{ true, false }) |parse_numbers| {
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{ .parse_numbers = parse_numbers });
            defer parsed.deinit();
            try testing.expectError(error.NonIntegerNumber, id.canonicalizeJson(testing.allocator, parsed.value));
        }
    }
}

fn canonicalizeAndDerive(allocator: std.mem.Allocator, value: std.json.Value) !void {
    const canonical = try id.canonicalizeJson(allocator, value);
    defer allocator.free(canonical);
    _ = try id.deriveEventId(allocator, "state-signed", canonical);
}

test "event id - reports allocation failure without leaking" {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"b\":[{\"d\":1,\"c\":2}],\"a\":\"x\"}", .{});
    defer parsed.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, canonicalizeAndDerive, .{parsed.value});
}
