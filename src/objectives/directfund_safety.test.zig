//! DirectFund fund-safety contracts: how much is deposited, for which channel, and what is signed.
//!
//! The happy-path tests check only that *a* transaction or message is emitted. These check its
//! contents, and that events which do not belong to the channel cannot advance the protocol.
//! State is reached only through `crank`.
const std = @import("std");
const testing = std.testing;
const types = @import("types.zig");
const state_types = @import("../state/types.zig");
const DirectFundObjective = @import("directfund.zig").DirectFundObjective;

const Address = state_types.Address;
const Allocation = state_types.Allocation;
const Signature = state_types.Signature;
const CrankResult = types.CrankResult;

const alice: Address = @splat(0xA1);
const bob: Address = @splat(0xB2);
const carol: Address = @splat(0xC3);
const mallory: Address = @splat(0x66);
const asset: Address = @splat(0xEE);
const amounts = [_]u256{ 1000, 2000, 3000 };

const peer_sig = Signature{ .r = @splat(0x11), .s = @splat(0x22), .v = 28 };

fn initObjective(my_index: u8, comptime n: usize) !DirectFundObjective {
    var participants = [_]Address{ alice, bob, carol };
    var allocations: [n]Allocation = undefined;
    for (&allocations, 0..) |*allocation, i| {
        allocation.* = .{
            .destination = @as([12]u8, @splat(0)) ++ participants[i],
            .amount = amounts[i],
            .allocation_type = .simple,
            .metadata = "",
        };
    }
    return DirectFundObjective.init(
        @splat(0x01),
        my_index,
        .{
            .participants = participants[0..n],
            .channel_nonce = 42,
            .app_definition = @splat(0),
            .challenge_duration = 86400,
        },
        .{ .asset = asset, .allocations = &allocations },
        testing.allocator,
    );
}

fn approve(obj: *DirectFundObjective) !CrankResult {
    return obj.crank(.approval_granted, testing.allocator);
}

fn receivePrefund(obj: *DirectFundObjective, channel: state_types.ChannelId, from: Address) !CrankResult {
    const state = try obj.generatePrefundState(testing.allocator);
    defer state.deinit(testing.allocator);
    return obj.crank(.{ .state_received = .{
        .channel_id = channel,
        .turn_num = 0,
        .state = state,
        .signature = peer_sig,
        .from = from,
    } }, testing.allocator);
}

fn detectDeposit(obj: *DirectFundObjective, channel: state_types.ChannelId, depositor: Address, amount: u256) !CrankResult {
    return obj.crank(.{ .deposit_detected = .{
        .channel_id = channel,
        .asset = asset,
        .amount = amount,
        .depositor = depositor,
    } }, testing.allocator);
}

fn expectNoEffects(result: CrankResult) !void {
    defer result.deinit(testing.allocator);
    try testing.expectEqual(0, result.side_effects.len);
}

fn expectOnlyDeposit(result: CrankResult, amount: u256) !void {
    try testing.expectEqual(1, result.side_effects.len);
    try testing.expect(result.side_effects[0] == .submit_tx);
    const tx = result.side_effects[0].submit_tx;
    try testing.expectEqualSlices(u8, &asset, &tx.to);
    try testing.expectEqual(amount, tx.value);
}

test "DirectFund: each participant deposits its own allocation, in order" {
    const a = testing.allocator;

    var alice_obj = try initObjective(0, 2);
    defer alice_obj.deinit(a);
    (try approve(&alice_obj)).deinit(a);
    const alice_turn = try receivePrefund(&alice_obj, alice_obj.channel_id, bob);
    defer alice_turn.deinit(a);
    try expectOnlyDeposit(alice_turn, amounts[0]);

    var bob_obj = try initObjective(1, 2);
    defer bob_obj.deinit(a);
    (try approve(&bob_obj)).deinit(a);
    // Fully signed prefund is not enough: Bob would be exposed if he funded before Alice.
    try expectNoEffects(try receivePrefund(&bob_obj, bob_obj.channel_id, alice));
    const bob_turn = try detectDeposit(&bob_obj, bob_obj.channel_id, alice, amounts[0]);
    defer bob_turn.deinit(a);
    try expectOnlyDeposit(bob_turn, amounts[1]);
    try testing.expect(bob_turn.waiting_for == .my_turn_to_fund);
}

test "DirectFund: events for another channel are rejected without advancing funding" {
    const a = testing.allocator;
    var obj = try initObjective(1, 2);
    defer obj.deinit(a);
    (try approve(&obj)).deinit(a);

    var other_channel = obj.channel_id;
    other_channel[31] ^= 1;

    try testing.expectError(error.WrongChannel, receivePrefund(&obj, other_channel, alice));
    try testing.expect(obj.waitingFor() == .complete_prefund);

    try expectNoEffects(try receivePrefund(&obj, obj.channel_id, alice));

    // Alice funding some other channel must not make Bob pay into this one.
    try testing.expectError(error.WrongChannel, detectDeposit(&obj, other_channel, alice, amounts[0]));
    try testing.expect(!obj.deposits_detected[0]);
    try testing.expect(obj.waitingFor() == .complete_funding);
}

test "DirectFund: non-participants cannot sign or fund" {
    const a = testing.allocator;
    var obj = try initObjective(1, 2);
    defer obj.deinit(a);
    (try approve(&obj)).deinit(a);

    try testing.expectError(error.ParticipantNotFound, receivePrefund(&obj, obj.channel_id, mallory));
    try testing.expect(obj.waitingFor() == .complete_prefund);

    try expectNoEffects(try receivePrefund(&obj, obj.channel_id, alice));
    try testing.expectError(error.ParticipantNotFound, detectDeposit(&obj, obj.channel_id, mallory, amounts[0]));
    try testing.expect(obj.waitingFor() == .complete_funding);
}

test "DirectFund: approval sends the prefund state once, to every peer but not to self" {
    const a = testing.allocator;
    var obj = try initObjective(1, 3);
    defer obj.deinit(a);

    const first = try approve(&obj);
    defer first.deinit(a);
    try testing.expectEqual(1, first.side_effects.len);
    const message = first.side_effects[0].send_message;
    try testing.expectEqualSlices(Address, &.{ alice, carol }, message.to);
    const sent = message.payload.signed_state;
    try testing.expectEqual(0, sent.state.turn_num);
    try testing.expectEqual(0, sent.state.outcome.allocations.len);
    try testing.expectEqualDeep(obj.prefund_signatures[1].?, sent.signature);

    try expectNoEffects(try approve(&obj));
}

test "DirectFund: postfund is sent once, after the last deposit, with the funded outcome" {
    const a = testing.allocator;
    var obj = try initObjective(0, 2);
    defer obj.deinit(a);
    (try approve(&obj)).deinit(a);
    (try receivePrefund(&obj, obj.channel_id, bob)).deinit(a);

    try expectNoEffects(try detectDeposit(&obj, obj.channel_id, alice, amounts[0]));
    try testing.expect(obj.postfund_signatures[0] == null);

    const funded = try detectDeposit(&obj, obj.channel_id, bob, amounts[1]);
    defer funded.deinit(a);
    try testing.expectEqual(1, funded.side_effects.len);
    const message = funded.side_effects[0].send_message;
    try testing.expectEqualSlices(Address, &.{bob}, message.to);
    const sent = message.payload.signed_state.state;
    try testing.expectEqual(3, sent.turn_num);
    try testing.expectEqualSlices(u8, &asset, &sent.outcome.asset);
    try testing.expectEqual(2, sent.outcome.allocations.len);
    for (sent.outcome.allocations, [_]Address{ alice, bob }, amounts[0..2]) |allocation, owner, amount| {
        try testing.expectEqualSlices(u8, &owner, allocation.destination[12..]);
        try testing.expectEqual(amount, allocation.amount);
    }
    try testing.expect(funded.waiting_for == .complete_postfund);

    // Chain watchers can redeliver a log; that must not trigger another postfund.
    try expectNoEffects(try detectDeposit(&obj, obj.channel_id, bob, amounts[1]));
}
