const std = @import("std");
const testing = std.testing;
const types = @import("types.zig");

var participants = [_]types.Address{ @splat(0xAA), @splat(0xBB) };
var allocations = [_]types.Allocation{
    .{ .destination = @splat(0xAA), .amount = 1, .allocation_type = .simple, .metadata = "a" },
    .{ .destination = @splat(0xBB), .amount = 2, .allocation_type = .guarantee, .metadata = "b" },
};
const state = types.State{
    .participants = &participants,
    .channel_nonce = 42,
    .app_definition = @splat(0),
    .challenge_duration = 86400,
    .app_data = "app",
    .outcome = .{ .asset = @splat(0xFF), .allocations = &allocations },
    .turn_num = 7,
    .is_final = true,
};

fn copyState(a: std.mem.Allocator) !void {
    const copy = try state.clone(a);
    defer copy.deinit(a);
    try testing.expectEqualDeep(state, copy);
}

fn copyVariablePart(a: std.mem.Allocator) !void {
    const copy = try state.variablePart(a);
    defer copy.deinit(a);
    try testing.expectEqualDeep(state.outcome, copy.outcome);
    try testing.expectEqualStrings(state.app_data, copy.app_data);
    try testing.expectEqual(state.turn_num, copy.turn_num);
    try testing.expectEqual(state.is_final, copy.is_final);
}

test "State copies are complete and free everything when an allocation fails" {
    try testing.checkAllAllocationFailures(testing.allocator, copyState, .{});
    try testing.checkAllAllocationFailures(testing.allocator, copyVariablePart, .{});
}
