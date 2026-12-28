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
    for ([_][]const u8{
        "", "-1", "+1", "1.0", " 1", "1_0", "0x1", "1:", "1/", "000000000000000000x", "0000000000000000000x",
        "115792089237316195423570985008687907853269984665640564039457584007913129639936",
    }) |text| try std.testing.expectError(error.InvalidAmount, decimal(text));
}
