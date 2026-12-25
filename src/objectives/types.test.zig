const std = @import("std");
const testing = std.testing;
const SideEffect = @import("types.zig").SideEffect;
const Address = @import("../state/types.zig").Address;

fn copyEffect(a: std.mem.Allocator, effect: SideEffect) !void {
    const copy = try effect.clone(a);
    defer copy.deinit(a);
    try testing.expectEqualDeep(effect, copy);
}

test "SideEffect.clone is complete and frees everything when an allocation fails" {
    var participants = [_]Address{ @splat(0xAA), @splat(0xBB) };
    const effects = [_]SideEffect{
        .{ .send_message = .{
            .to = participants[1..],
            .payload = .{ .signed_state = .{
                .state = .{
                    .participants = &participants,
                    .channel_nonce = 42,
                    .app_definition = @splat(0),
                    .challenge_duration = 86400,
                    .app_data = "app",
                    .outcome = .{ .asset = @splat(0xFF), .allocations = &.{} },
                    .turn_num = 0,
                    .is_final = false,
                },
                .signature = .{ .r = @splat(1), .s = @splat(2), .v = 27 },
            } },
        } },
        .{ .submit_tx = .{ .to = @splat(0xFF), .data = "deposit", .value = 1000 } },
        .{ .emit_event = .{ .event_type = "type", .payload = "payload" } },
    };
    for (effects) |effect| try testing.checkAllAllocationFailures(testing.allocator, copyEffect, .{effect});
}
