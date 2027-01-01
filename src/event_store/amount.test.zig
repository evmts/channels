const std = @import("std");
const decimal = @import("amount.zig").decimal;

test "amounts on both sides of the small decimal cutoff" {
    for ([_]u256{ 0, 1, 1_000_000_000_000_000_000, 9_999_999_999_999_999_999, 10_000_000_000_000_000_000, std.math.maxInt(u64), std.math.maxInt(u256) }) |n| {
        var buf: [78]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "{d}", .{n});
        try std.testing.expectEqual(n, try decimal(text));
    }
    try std.testing.expectEqual(1, try decimal("00000000000000000001"));
}

test "invalid digits and overflow are rejected in both paths" {
    const overflow = "115792089237316195423570985008687907853269984665640564039457584007913129639936";
    for ([_][]const u8{
        "", "-1", "+1", "1.0", " 1", "1_0", "0x1", "1:", "1/", "000000000000000000x", "0000000000000000000x", overflow,
    }) |text| try std.testing.expectError(error.InvalidAmount, decimal(text));
}

// Independent place-value model for the nonempty inputs below. Even 79 nines
// fit in u512, so only the final conversion can overflow the wire type.
fn byPlaceValue(text: []const u8) ?u256 {
    if (std.mem.findNone(u8, text, "0123456789") != null) return null;
    var total: u512 = 0;
    var place: u512 = 1;
    for (0..text.len) |offset| {
        const digit = text[text.len - 1 - offset] - '0';
        total += digit * place;
        place *= 10;
    }
    return std.math.cast(u256, total);
}

test "every single-byte substitution at the decimal cutoff and uint256 limit" {
    const max = "115792089237316195423570985008687907853269984665640564039457584007913129639935";
    for ([_][]const u8{ "9876543210123456789", "18446744073709551616", max, "0" ++ max }) |seed| {
        var buf: [79]u8 = undefined;
        const text = buf[0..seed.len];
        @memcpy(text, seed);
        for (seed, 0..) |original, i| {
            defer text[i] = original;
            for (0..256) |byte| {
                if (byte == original) continue;
                text[i] = @intCast(byte);
                errdefer std.debug.print("seed {s}, index {d}, byte 0x{x}\n", .{ seed, i, byte });
                if (byPlaceValue(text)) |expected| {
                    try std.testing.expectEqual(expected, try decimal(text));
                } else {
                    try std.testing.expectError(error.InvalidAmount, decimal(text));
                }
            }
        }
    }
}
