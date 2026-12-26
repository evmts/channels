const std = @import("std");
const types = @import("types.zig");
const testing = std.testing;

fn exerciseOwnership(a: std.mem.Allocator) !void {
    var participants = [_]types.Address{ @splat(1), @splat(2) };
    var allocations = [_]types.Allocation{
        .{ .destination = @splat(1), .amount = 10, .allocation_type = .simple, .metadata = "first" },
        .{ .destination = @splat(2), .amount = 20, .allocation_type = .simple, .metadata = "second" },
    };
    const borrowed = types.State{
        .participants = &participants,
        .channel_nonce = 1,
        .app_definition = @splat(3),
        .challenge_duration = 1,
        .app_data = "data",
        .outcome = .{ .asset = @splat(4), .allocations = &allocations },
        .turn_num = 3,
        .is_final = false,
    };
    const outcome = try borrowed.outcome.clone(a);
    defer outcome.deinit(a);
    const fixed = blk: {
        const owned = try borrowed.clone(a);
        defer owned.deinit(a);
        const variable = try owned.variablePart(a);
        defer variable.deinit(a);
        const copy = try variable.clone(a);
        defer copy.deinit(a);
        try testing.expectEqualStrings("second", copy.outcome.allocations[1].metadata);
        break :blk try owned.fixedPart(a);
    };
    defer fixed.deinit(a);
    try testing.expectEqual(participants[1], fixed.participants[1]);
}

test "State: independent fixed part and deep clone cleanup at every allocation" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseOwnership, .{});
}
