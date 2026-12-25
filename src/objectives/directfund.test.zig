const std = @import("std");
const testing = std.testing;
const DirectFundObjective = @import("directfund.zig").DirectFundObjective;
const ObjectiveEvent = @import("types.zig").ObjectiveEvent;
const WaitingFor = @import("types.zig").WaitingFor;
const SideEffect = @import("types.zig").SideEffect;
const FixedPart = @import("../state/types.zig").FixedPart;
const Outcome = @import("../state/types.zig").Outcome;
const Allocation = @import("../state/types.zig").Allocation;
const Address = @import("../state/types.zig").Address;
const Signature = @import("../state/types.zig").Signature;
const State = @import("../state/types.zig").State;

// Test helpers
fn makeAddress(byte: u8) Address {
    return @as([20]u8, @splat(byte));
}

fn makeObjectiveId(byte: u8) [32]u8 {
    return @as([32]u8, @splat(byte));
}

fn makeFixedPart(a: std.mem.Allocator) !FixedPart {
    const participants = try a.alloc(Address, 2);
    participants[0] = makeAddress(0xAA);
    participants[1] = makeAddress(0xBB);

    return FixedPart{
        .participants = participants,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };
}

fn makeOutcome(a: std.mem.Allocator) !Outcome {
    const allocations = try a.alloc(Allocation, 2);
    allocations[0] = Allocation{
        .destination = makeAddress(0xAA) ++ @as([12]u8, @splat(0)),
        .amount = 1000,
        .allocation_type = .simple,
        .metadata = "",
    };
    allocations[1] = Allocation{
        .destination = makeAddress(0xBB) ++ @as([12]u8, @splat(0)),
        .amount = 2000,
        .allocation_type = .simple,
        .metadata = "",
    };

    return Outcome{
        .asset = makeAddress(0xFF),
        .allocations = allocations,
    };
}

// ========== Tests ==========

test "DirectFund: initial state is Unapproved" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0, // Alice
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    try testing.expectEqual(.Unapproved, obj.status);
    try testing.expectEqual(.approval, obj.waitingFor());
}

test "DirectFund: approval triggers prefund state" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0,
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    // Crank with approval
    const result = try obj.crank(.approval_granted, a);
    defer result.deinit(a);

    try testing.expectEqual(.Approved, obj.status);
    try testing.expect(result.side_effects.len == 1);
    try testing.expect(result.side_effects[0] == .send_message);

    // Should have signed our prefund
    try testing.expect(obj.prefund_signatures[0] != null);
}

test "DirectFund: receiving prefund signatures completes prefund phase" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0,
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    // Approve
    const r1 = try obj.crank(.approval_granted, a);
    defer r1.deinit(a);

    // Receive Bob's prefund signature
    const prefund = try obj.generatePrefundState(a);
    defer prefund.deinit(a);

    const bob_sig = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };

    const prefund_clone = try prefund.clone(a);
    defer prefund_clone.deinit(a);

    const r2 = try obj.crank(
        .{ .state_received = .{
            .channel_id = obj.channel_id,
            .turn_num = 0,
            .state = prefund_clone,
            .signature = bob_sig,
            .from = makeAddress(0xBB),
        } },
        a,
    );
    defer r2.deinit(a);

    // Both signatures should be present
    try testing.expect(obj.prefund_signatures[0] != null);
    try testing.expect(obj.prefund_signatures[1] != null);
    try testing.expect(obj.allPrefundSigned());
}

test "DirectFund: deposit detected after prefund triggers postfund" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0,
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    // Approve
    const r1 = try obj.crank(.approval_granted, a);
    defer r1.deinit(a);

    // Complete prefund (both sign)
    obj.prefund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };

    // Alice deposits
    obj.deposits_detected[0] = true;

    // Bob deposits
    const r2 = try obj.crank(
        .{ .deposit_detected = .{
            .channel_id = obj.channel_id,
            .asset = outcome.asset,
            .amount = 2000,
            .depositor = makeAddress(0xBB),
        } },
        a,
    );
    defer r2.deinit(a);

    // Should emit postfund message
    try testing.expect(r2.side_effects.len == 1);
    try testing.expect(r2.side_effects[0] == .send_message);

    // Should have signed our postfund
    try testing.expect(obj.postfund_signatures[0] != null);
}

test "DirectFund: all postfund signatures complete objective" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0,
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    // Fast-forward to postfund phase
    obj.status = .Approved;
    obj.prefund_signatures[0] = Signature{ .r = @as([32]u8, @splat(0xAA)), .s = @as([32]u8, @splat(0xBB)), .v = 27 };
    obj.prefund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };
    obj.deposits_detected[0] = true;
    obj.deposits_detected[1] = true;
    obj.postfund_signatures[0] = Signature{ .r = @as([32]u8, @splat(0xEE)), .s = @as([32]u8, @splat(0xFF)), .v = 27 };

    // Receive Bob's postfund
    const postfund = try obj.generatePostfundState(a);
    defer postfund.deinit(a);

    const postfund_clone = try postfund.clone(a);
    defer postfund_clone.deinit(a);

    const r = try obj.crank(
        .{ .state_received = .{
            .channel_id = obj.channel_id,
            .turn_num = 3,
            .state = postfund_clone,
            .signature = Signature{ .r = @as([32]u8, @splat(0x11)), .s = @as([32]u8, @splat(0x22)), .v = 27 },
            .from = makeAddress(0xBB),
        } },
        a,
    );
    defer r.deinit(a);

    try testing.expectEqual(.Complete, obj.status);
    try testing.expectEqual(.nothing, obj.waitingFor());
}

test "DirectFund: WaitingFor tracks protocol phases correctly" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0,
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    // Unapproved
    try testing.expectEqual(.approval, obj.waitingFor());

    // Approved but no prefund sigs
    obj.status = .Approved;
    obj.prefund_signatures[0] = Signature{ .r = @as([32]u8, @splat(0xAA)), .s = @as([32]u8, @splat(0xBB)), .v = 27 };
    try testing.expectEqual(.complete_prefund, obj.waitingFor());

    // Prefund complete, no deposits
    obj.prefund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };
    try testing.expectEqual(.my_turn_to_fund, obj.waitingFor());

    // Alice deposited, waiting for Bob
    obj.deposits_detected[0] = true;
    try testing.expectEqual(.complete_funding, obj.waitingFor());

    // All deposited, no postfund sigs
    obj.deposits_detected[1] = true;
    try testing.expectEqual(.complete_postfund, obj.waitingFor());

    // Alice signed postfund
    obj.postfund_signatures[0] = Signature{ .r = @as([32]u8, @splat(0xEE)), .s = @as([32]u8, @splat(0xFF)), .v = 27 };
    try testing.expectEqual(.complete_postfund, obj.waitingFor());

    // Complete
    obj.postfund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0x11)), .s = @as([32]u8, @splat(0x22)), .v = 27 };
    obj.status = .Complete;
    try testing.expectEqual(.nothing, obj.waitingFor());
}

test "DirectFund: prefund state has turn 0 and empty outcome" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0,
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    const prefund = try obj.generatePrefundState(a);
    defer prefund.deinit(a);

    try testing.expectEqual(@as(u64, 0), prefund.turn_num);
    try testing.expect(prefund.outcome.allocations.len == 0);
    try testing.expect(!prefund.is_final);
}

test "DirectFund: postfund state has correct turn and funded outcome" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        0,
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    const postfund = try obj.generatePostfundState(a);
    defer postfund.deinit(a);

    const n = fixed.participants.len;
    const expected_turn = (n * 2) - 1; // 2*2-1 = 3 for 2 participants

    try testing.expectEqual(@as(u64, expected_turn), postfund.turn_num);
    try testing.expect(postfund.outcome.allocations.len == 2);
    try testing.expectEqual(@as(u256, 1000), postfund.outcome.allocations[0].amount);
    try testing.expectEqual(@as(u256, 2000), postfund.outcome.allocations[1].amount);
}

test "DirectFund: deposit ordering - second participant waits" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);

    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    // Bob is participant 1
    var obj = try DirectFundObjective.init(
        makeObjectiveId(0x01),
        1, // Bob
        fixed,
        outcome,
        a,
    );
    defer obj.deinit(a);

    obj.status = .Approved;
    obj.prefund_signatures[0] = Signature{ .r = @as([32]u8, @splat(0xAA)), .s = @as([32]u8, @splat(0xBB)), .v = 27 };
    obj.prefund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };

    // Bob's turn? No - Alice (index 0) hasn't deposited yet
    try testing.expect(!obj.isMyTurnToDeposit());

    // Alice deposits
    obj.deposits_detected[0] = true;

    // Now it's Bob's turn
    try testing.expect(obj.isMyTurnToDeposit());
}

// ========== Event ordering, redelivery and retry ==========

fn peerPrefund(obj: DirectFundObjective, state: State) ObjectiveEvent {
    return .{ .state_received = .{
        .channel_id = obj.channel_id,
        .turn_num = 0,
        .state = state,
        .signature = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 },
        .from = obj.fixed.participants[1 - obj.my_index],
    } };
}

fn depositBy(obj: DirectFundObjective, index: usize) ObjectiveEvent {
    return .{ .deposit_detected = .{
        .channel_id = obj.channel_id,
        .asset = obj.funding_outcome.asset,
        .amount = obj.funding_outcome.allocations[index].amount,
        .depositor = obj.fixed.participants[index],
    } };
}

/// Cranks `event` and checks exactly which side effects come out, in order.
fn expectEffects(
    obj: *DirectFundObjective,
    event: ObjectiveEvent,
    expected: []const std.meta.Tag(SideEffect),
) !void {
    const result = try obj.crank(event, testing.allocator);
    defer result.deinit(testing.allocator);

    try testing.expectEqual(expected.len, result.side_effects.len);
    for (expected, result.side_effects) |tag, effect| {
        try testing.expectEqual(tag, std.meta.activeTag(effect));
    }
}

test "DirectFund: approval after the peer's prefund emits our deposit" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var alice = try DirectFundObjective.init(makeObjectiveId(0x01), 0, fixed, outcome, a);
    defer alice.deinit(a);
    const prefund = try alice.generatePrefundState(a);
    defer prefund.deinit(a);

    // Bob approved first, so his prefund is here before our own approval
    try expectEffects(&alice, peerPrefund(alice, prefund), &.{});
    try expectEffects(&alice, .approval_granted, &.{ .send_message, .submit_tx });
}

test "DirectFund: no deposit before approval and a complete prefund" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var bob = try DirectFundObjective.init(makeObjectiveId(0x01), 1, fixed, outcome, a);
    defer bob.deinit(a);
    const prefund = try bob.generatePrefundState(a);
    defer prefund.deinit(a);

    // Alice's deposit shows up on-chain before anything else
    try expectEffects(&bob, depositBy(bob, 0), &.{});
    try expectEffects(&bob, .approval_granted, &.{.send_message});
    try testing.expectEqual(.complete_prefund, bob.waitingFor());

    // Her prefund was the last missing piece
    try expectEffects(&bob, peerPrefund(bob, prefund), &.{.submit_tx});
}

test "DirectFund: redelivered events do not emit a second deposit" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var alice = try DirectFundObjective.init(makeObjectiveId(0x01), 0, fixed, outcome, a);
    defer alice.deinit(a);
    var bob = try DirectFundObjective.init(makeObjectiveId(0x01), 1, fixed, outcome, a);
    defer bob.deinit(a);
    const prefund = try alice.generatePrefundState(a);
    defer prefund.deinit(a);

    // Alice deposits when the prefund completes
    try expectEffects(&alice, .approval_granted, &.{.send_message});
    try expectEffects(&alice, peerPrefund(alice, prefund), &.{.submit_tx});
    try expectEffects(&alice, peerPrefund(alice, prefund), &.{});

    // Bob deposits when Alice's deposit is detected
    try expectEffects(&bob, .approval_granted, &.{.send_message});
    try expectEffects(&bob, peerPrefund(bob, prefund), &.{});
    try expectEffects(&bob, depositBy(bob, 0), &.{.submit_tx});
    try expectEffects(&bob, depositBy(bob, 0), &.{});
    try expectEffects(&bob, peerPrefund(bob, prefund), &.{});
}

test "DirectFund: rejected objective emits nothing and stays rejected" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var bob = try DirectFundObjective.init(makeObjectiveId(0x01), 1, fixed, outcome, a);
    defer bob.deinit(a);
    const prefund = try bob.generatePrefundState(a);
    defer prefund.deinit(a);

    try expectEffects(&bob, .approval_granted, &.{.send_message});
    bob.status = .Rejected;

    try expectEffects(&bob, peerPrefund(bob, prefund), &.{});
    try expectEffects(&bob, depositBy(bob, 0), &.{});
    try expectEffects(&bob, depositBy(bob, 1), &.{});
    try testing.expectEqual(.Rejected, bob.status);
}

/// Fails each allocation of cranking `event` in turn, retries, and checks that
/// the retry still emits everything. Leaves `obj` as after one successful crank.
fn expectRetryKeepsEffects(
    obj: *DirectFundObjective,
    event: ObjectiveEvent,
    expected: []const std.meta.Tag(SideEffect),
) !void {
    // Arena-backed: this checks what a retry emits, not leaks on the error path
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();

    const status = obj.status;
    const prefund_signed = obj.prefund_signatures[obj.my_index] != null;
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        // No in-place resizes, so handing out the effects can fail as well
        var failing = testing.FailingAllocator.init(arena.allocator(), .{
            .fail_index = fail_index,
            .resize_fail_index = 0,
        });
        if (obj.crank(event, failing.allocator())) |result| {
            try testing.expectEqual(expected.len, result.side_effects.len);
            for (expected, result.side_effects) |tag, effect| {
                try testing.expectEqual(tag, std.meta.activeTag(effect));
            }
            break;
        } else |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqual(status, obj.status);
            try testing.expectEqual(prefund_signed, obj.prefund_signatures[obj.my_index] != null);
        }
    }
    try testing.expect(fail_index > 0);
}

test "DirectFund: failed crank can be retried without losing side effects" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);

    var alice = try DirectFundObjective.init(makeObjectiveId(0x01), 0, fixed, outcome, a);
    defer alice.deinit(a);
    const prefund = try alice.generatePrefundState(a);
    defer prefund.deinit(a);

    try expectEffects(&alice, peerPrefund(alice, prefund), &.{});
    try expectRetryKeepsEffects(&alice, .approval_granted, &.{ .send_message, .submit_tx });
    try expectEffects(&alice, depositBy(alice, 0), &.{});
    try expectRetryKeepsEffects(&alice, depositBy(alice, 1), &.{.send_message});
}
