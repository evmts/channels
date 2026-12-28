const std = @import("std");

/// Decimal strings carried by v1 deposit, allocation and withdrawal events.
pub fn decimal(value: []const u8) !u256 {
    if (value.len == 0) return error.InvalidAmount;
    // Every 19-digit decimal fits in u64. Check and accumulate common
    // amounts (including 1 ETH in wei) in a single pass.
    if (value.len <= 19) {
        var amount: u64 = 0;
        for (value) |c| {
            if (c < '0' or c > '9') return error.InvalidAmount;
            amount = amount * 10 + (c - '0');
        }
        return amount;
    }
    for (value) |c| {
        if (c < '0' or c > '9') return error.InvalidAmount;
    }
    return std.fmt.parseInt(u256, value, 10) catch return error.InvalidAmount;
}
