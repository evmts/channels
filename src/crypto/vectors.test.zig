//! Known answers computed with ethers 6.15.0 and cross-checked with @noble/curves 1.9.7.
//! They pin the bytes participants sign, whichever Voltaire modules build.zig links.
const std = @import("std");
const types = @import("../state/types.zig");
const hash = @import("../state/hash.zig");
const channel_id = @import("../state/channel_id.zig");
const signature = @import("signature.zig");

fn expectHex(comptime expected: []const u8, actual: []const u8) !void {
    var bytes: [expected.len / 2]u8 = undefined;
    try std.testing.expectEqualSlices(u8, try std.fmt.hexToBytes(&bytes, expected), actual);
}

test "channelId, state hashes, signature and signer match ethers" {
    const a = std.testing.allocator;
    var participants = [_]types.Address{ @splat(0x11), @splat(0x22) };
    var allocations = [_]types.Allocation{
        .{ .destination = @splat(0x55), .amount = 1_000_000_000_000_000_000, .allocation_type = .simple, .metadata = "" },
        .{ .destination = @splat(0x66), .amount = std.math.maxInt(u256), .allocation_type = .guarantee, .metadata = &.{ 1, 2 } },
    };
    const state = types.State{
        .participants = &participants,
        .channel_nonce = 42,
        .app_definition = @splat(0x33),
        .challenge_duration = 86400,
        .app_data = &.{ 0xde, 0xad, 0xbe, 0xef },
        .outcome = .{ .asset = @splat(0x44), .allocations = &allocations },
        .turn_num = 3,
        .is_final = true,
    };
    const variable = types.VariablePart{ .app_data = state.app_data, .outcome = state.outcome, .turn_num = 3, .is_final = true };

    const fixed = try state.fixedPart(a);
    defer fixed.deinit(a);
    const digest = try hash.hashState(state, a);
    try expectHex("656620016f592423d92e135227f6dced95fee51948258c4fe1de95c7131dfaf4", &try channel_id.channelId(fixed, a));
    try expectHex("60aae2d6ec938447968924dcb2c597f906b050de5d473604907b9dae7879df41", &digest);
    try expectHex("2d7f180963f5cb2c508bb2b89de21474743116c41e99131829c35b115948a11d", &try hash.hashVariablePart(variable, a));

    var key: types.Bytes32 = undefined;
    for (&key, 1..) |*byte, i| byte.* = @intCast(i);
    const sig = try signature.signHash(digest, key);
    try expectHex("432c55e555687b5eafff827e2ca2a2734da8db5d423c5cf552d361c3c76c3623" ++
        "17748e61e69f514d4911744cfe7927c6beea818a547821f2e9c1cc39fd98ba70" ++ "1c", &sig.toBytes());
    try expectHex("6370ef2f4db3611d657b90667de398a2cc2a370c", &try signature.recoverAddress(digest, sig));
}
