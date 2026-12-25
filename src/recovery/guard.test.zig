const std = @import("std");
const t = std.testing;
const a = t.allocator;
const types = @import("../state/types.zig");
const signature = @import("../crypto/signature.zig");
const DirectFund = @import("../objectives/directfund.zig").DirectFundObjective;
const SigningGuard = @import("guard.zig").SigningGuard;

/// Starts a client on file "h", restores it from `peer` (empty in a new channel) and funds
/// the channel up to the postfund signature. Returns the client's history.
fn fund(dir: std.Io.Dir, peer: []const u8, mine: u256) ![]u8 {
    const key: types.Bytes32 = @splat(1);
    var parts = [_]types.Address{ try signature.recoverAddress(@splat(7), try signature.signHash(@splat(7), key)), @splat(2) };
    const fixed: types.FixedPart = .{ .participants = &parts, .channel_nonce = 7, .app_definition = @splat(0), .challenge_duration = 60 };
    var allocations: [2]types.Allocation = @splat(.{ .destination = @splat(1), .amount = mine, .allocation_type = .simple, .metadata = "" });
    var g = try SigningGuard.open(t.io, dir, "h", fixed, parts[0], key, a);
    defer g.deinit();
    try t.expectError(error.WouldBlock, SigningGuard.open(t.io, dir, "h", fixed, parts[0], key, a));
    var o = try DirectFund.init(@splat(9), 0, fixed, .{ .asset = @splat(0), .allocations = &allocations }, a);
    defer o.deinit(a);
    o.signer = &g;
    try t.expectError(error.NoAnswer, g.restore(&.{}));
    try t.expectError(error.RestoreRequired, o.crank(.approval_granted, a));
    try g.restore(&.{if (peer.len > 0) peer else &o.channel_id});
    (try o.crank(.approval_granted, a)).deinit(a);
    for (parts) |depositor| (try o.crank(.{ .deposit_detected = .{ .channel_id = o.channel_id, .asset = @splat(0), .amount = mine, .depositor = depositor } }, a)).deinit(a);
    return a.dupe(u8, g.history.items);
}

fn restart(dir: std.Io.Dir, own: []const u8, peer: []const u8) !void {
    try dir.writeFile(t.io, .{ .sub_path = "h", .data = own });
    try t.expectError(error.AlreadySigned, fund(dir, peer, 150));
    const again = try fund(dir, peer, 100);
    defer a.free(again);
    try t.expectEqualSlices(u8, peer, again);
}

test "guard: a restarted DirectFund cannot sign a second postfund state" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const full = try fund(tmp.dir, "", 100);
    defer a.free(full);
    const last = full.len - 125;
    // The client's own file is intact, old, lost or cut during a write.
    for (0..full.len + 1) |len| {
        if (len % 9 == 0 or len % 125 == 32) try restart(tmp.dir, full[0..len], full);
    }
    // Space was reserved for the last record, but its bytes never arrived.
    const bad = try a.dupe(u8, full);
    defer a.free(bad);
    @memset(bad[last..], 0);
    try restart(tmp.dir, bad, full);
    @memset(bad[last - 9 ..], 0);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "h", .data = bad });
    try t.expectError(error.DamagedHistory, fund(tmp.dir, full, 100));

    try tmp.dir.writeFile(t.io, .{ .sub_path = "h", .data = "" });
    try t.expectError(error.InvalidHistory, fund(tmp.dir, full[0..200], 100));
    full[last + 40] ^= 1;
    try t.expectError(error.InvalidSignature, fund(tmp.dir, full, 100));
}
