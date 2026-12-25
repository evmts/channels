//! Glue to the real upstream package: what peers sign, and how a receipt is
//! matched to those signatures. Upstream State, hashState and verifySignature are
//! used unchanged; only the contents of app_data are chosen here.
const std = @import("std");
const channels = @import("channels");
const receipt = @import("receipt.zig");
const game = @import("game.zig");
const types = channels.state.types;

/// app_data = root || event: 52 bytes no matter how large the game state is.
pub fn commitment(gpa: std.mem.Allocator, fixed: types.FixedPart, turn: u64, root: receipt.Hash, event: game.Event) ![32]u8 {
    return stateHash(gpa, fixed, turn, &(root ++ event.encode()));
}

pub fn stateHash(gpa: std.mem.Allocator, fixed: types.FixedPart, turn: u64, app_data: []const u8) ![32]u8 {
    return channels.state.hash.hashState(.{
        .participants = fixed.participants,
        .channel_nonce = fixed.channel_nonce,
        .app_definition = fixed.app_definition,
        .challenge_duration = fixed.challenge_duration,
        .app_data = app_data,
        .outcome = .{ .asset = @splat(0), .allocations = &.{} },
        .turn_num = turn,
        .is_final = false,
    }, gpa);
}

/// Did `who` sign exactly this receipt's claimed result for this event and turn?
pub fn claimSignedBy(gpa: std.mem.Allocator, fixed: types.FixedPart, claim: receipt.Claim, sig: types.Signature, who: types.Address) !bool {
    const h = try commitment(gpa, fixed, claim.turn, claim.claimed, claim.event);
    return channels.crypto.signature.verifySignature(h, sig, who);
}
