const std = @import("std");
const testing = std.testing;
const mocks = @import("mocks.zig");
const DirectFundObjective = @import("directfund.zig").DirectFundObjective;
const ObjectiveEvent = @import("types.zig").ObjectiveEvent;
const WaitingFor = @import("types.zig").WaitingFor;
const SideEffect = @import("types.zig").SideEffect;
const FixedPart = @import("../state/types.zig").FixedPart;
const Outcome = @import("../state/types.zig").Outcome;
const Allocation = @import("../state/types.zig").Allocation;
const Address = @import("../state/types.zig").Address;
const Signature = @import("../state/types.zig").Signature;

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
    obj.services = mocks.services;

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
    obj.services = mocks.services;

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
    obj.services = mocks.services;

    // Approve
    const r1 = try obj.crank(.approval_granted, a);
    defer r1.deinit(a);

    // Receive Bob's prefund signature
    const prefund = try obj.generatePrefundState(a);
    defer prefund.deinit(a);

    const bob_sig = try mocks.sign(null, prefund, makeAddress(0xBB), a);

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
    obj.services = mocks.services;

    // Approve
    const r1 = try obj.crank(.approval_granted, a);
    defer r1.deinit(a);

    // Complete prefund (both sign)
    obj.prefund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };

    // Alice deposits
    obj.confirmed[0] = 1000;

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
    obj.services = mocks.services;

    // Fast-forward to postfund phase
    obj.status = .Approved;
    obj.prefund_signatures[0] = Signature{ .r = @as([32]u8, @splat(0xAA)), .s = @as([32]u8, @splat(0xBB)), .v = 27 };
    obj.prefund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };
    obj.confirmed[0] = 1000;
    obj.confirmed[1] = 2000;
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
            .signature = try mocks.sign(null, postfund, makeAddress(0xBB), a),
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
    obj.services = mocks.services;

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
    obj.confirmed[0] = 1000;
    try testing.expectEqual(.complete_funding, obj.waitingFor());

    // All deposited, no postfund sigs
    obj.confirmed[1] = 2000;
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
    obj.services = mocks.services;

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
    obj.services = mocks.services;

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
    obj.services = mocks.services;

    obj.status = .Approved;
    obj.prefund_signatures[0] = Signature{ .r = @as([32]u8, @splat(0xAA)), .s = @as([32]u8, @splat(0xBB)), .v = 27 };
    obj.prefund_signatures[1] = Signature{ .r = @as([32]u8, @splat(0xCC)), .s = @as([32]u8, @splat(0xDD)), .v = 27 };

    // Bob's turn? No - Alice (index 0) hasn't deposited yet
    try testing.expect(!obj.isMyTurnToDeposit());

    // Alice deposits
    obj.confirmed[0] = 1000;

    // Now it's Bob's turn
    try testing.expect(obj.isMyTurnToDeposit());
}

fn example(a: std.mem.Allocator, index: u8) !DirectFundObjective {
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);
    var obj = try DirectFundObjective.init(makeObjectiveId(1), index, fixed, outcome, a);
    obj.services = mocks.services;
    return obj;
}

fn deposit(obj: DirectFundObjective, index: usize, amount: u256) ObjectiveEvent {
    return .{ .deposit_detected = .{
        .channel_id = obj.channel_id,
        .asset = obj.funding_outcome.asset,
        .depositor = obj.fixed.participants[index],
        .amount = amount,
    } };
}

fn received(obj: DirectFundObjective, state: @import("../state/types.zig").State) !ObjectiveEvent {
    const from = obj.fixed.participants[1 - obj.my_index];
    return .{ .state_received = .{
        .channel_id = obj.channel_id,
        .turn_num = state.turn_num,
        .state = state,
        .signature = try mocks.sign(null, state, from, testing.allocator),
        .from = from,
    } };
}

fn noEffect(obj: *DirectFundObjective, event: ObjectiveEvent, waiting: WaitingFor) !void {
    const result = try obj.crank(event, testing.allocator);
    defer result.deinit(testing.allocator);
    try testing.expectEqual(0, result.side_effects.len);
    try testing.expectEqual(waiting, result.waiting_for);
}

test "DirectFund: early funding observations wait for approval and every prefund" {
    const a = testing.allocator;
    var obj = try example(a, 1);
    defer obj.deinit(a);
    try noEffect(&obj, deposit(obj, 0, 1000), .approval);
    try testing.expect(!obj.isMyTurnToDeposit());
    const approval = try obj.crank(.approval_granted, a);
    defer approval.deinit(a);
    try testing.expect(approval.side_effects.len == 1 and approval.side_effects[0].send_message.payload.signed_state.state.turn_num == 0);
    try noEffect(&obj, deposit(obj, 1, 2000), .complete_prefund);
    const state = try obj.generatePrefundState(a);
    defer state.deinit(a);
    const result = try obj.crank(try received(obj, state), a);
    defer result.deinit(a);
    try testing.expect(result.side_effects.len == 1 and result.side_effects[0].send_message.payload.signed_state.state.turn_num == 3);
    try noEffect(&obj, deposit(obj, 1, 2000), .complete_postfund);

    var rejected = try example(a, 1);
    defer rejected.deinit(a);
    try noEffect(&rejected, .approval_rejected, .nothing);
    try noEffect(&rejected, deposit(rejected, 0, 1000), .nothing);
    try noEffect(&rejected, .approval_granted, .nothing);
    try testing.expectEqual(0, rejected.confirmed[0]);
    try testing.expectEqual(.Rejected, rejected.status);
}

test "DirectFund: either prefund order submits once and only a matching failure retries" {
    const a = testing.allocator;
    for ([_]bool{ false, true }) |approve_first| {
        var obj = try example(a, 0);
        defer obj.deinit(a);
        const state = try obj.generatePrefundState(a);
        defer state.deinit(a);
        const peer = try received(obj, state);
        const first = try obj.crank(if (approve_first) .approval_granted else peer, a);
        defer first.deinit(a);
        try testing.expectEqual(@as(usize, if (approve_first) 1 else 0), first.side_effects.len);
        const second = try obj.crank(if (approve_first) peer else .approval_granted, a);
        defer second.deinit(a);
        try testing.expectEqual(2 - first.side_effects.len, second.side_effects.len);
        const tx = second.side_effects[second.side_effects.len - 1].submit_tx;
        try testing.expectEqual(1000, tx.value);
        try testing.expectEqual(1, tx.attempt);
        try noEffect(&obj, peer, .complete_funding);
        try noEffect(&obj, .approval_granted, .complete_funding);
        try noEffect(&obj, deposit(obj, 0, 100), .complete_funding);
        const failed = ObjectiveEvent{ .deposit_failed = .{ .channel_id = obj.channel_id, .attempt = tx.attempt } };
        const retry = try obj.crank(failed, a);
        defer retry.deinit(a);
        try testing.expectEqual(1, retry.side_effects.len);
        try testing.expectEqual(2, retry.side_effects[0].submit_tx.attempt);
        try testing.expectEqual(900, retry.side_effects[0].submit_tx.value);
        try noEffect(&obj, failed, .complete_funding);
        try noEffect(&obj, deposit(obj, 0, 1000), .complete_funding);
        try testing.expect(!obj.deposit_pending);
    }
}

test "DirectFund: partial, repeated, stale and wrong-asset observations cannot complete funding" {
    const a = testing.allocator;
    var obj = try example(a, 1);
    defer obj.deinit(a);
    const state = try obj.generatePrefundState(a);
    defer state.deinit(a);
    const approval = try obj.crank(.approval_granted, a);
    defer approval.deinit(a);
    try noEffect(&obj, try received(obj, state), .complete_funding);
    var wrong = deposit(obj, 0, 1000);
    wrong.deposit_detected.asset = makeAddress(0xDD);
    try testing.expectError(error.WrongAsset, obj.crank(wrong, a));
    try testing.expectError(error.ExcessDeposit, obj.crank(deposit(obj, 0, 1001), a));
    for ([_]u256{ 0, 1, 500, 500, 100 }) |amount| try noEffect(&obj, deposit(obj, 0, amount), .complete_funding);
    try testing.expectEqual(500, obj.confirmed[0]);
    const result = try obj.crank(deposit(obj, 0, 1000), a);
    defer result.deinit(a);
    try testing.expectEqual(1, result.side_effects.len);
    try testing.expectEqual(2000, result.side_effects[0].submit_tx.value);
    try noEffect(&obj, deposit(obj, 0, 1000), .complete_funding);
    try noEffect(&obj, deposit(obj, 1, 1), .complete_funding);
    try testing.expect(!obj.allDepositsDetected());
    const post = try obj.crank(deposit(obj, 1, 2000), a);
    defer post.deinit(a);
    try testing.expect(post.side_effects.len == 1 and post.side_effects[0] == .send_message);
    try noEffect(&obj, try received(obj, post.side_effects[0].send_message.payload.signed_state.state), .nothing);
    try noEffect(&obj, .approval_rejected, .nothing);
    try testing.expectEqual(.Complete, obj.status);
}

test "DirectFund: reject inconsistent states and signer before recording signatures" {
    const a = testing.allocator;
    var obj = try example(a, 0);
    defer obj.deinit(a);
    const state = try obj.generatePostfundState(a);
    defer state.deinit(a);
    var event = try received(obj, state);
    const sr = &event.state_received;
    sr.state.outcome.allocations[0].amount += 1;
    try testing.expectError(error.WrongState, obj.crank(event, a));
    sr.state.outcome.allocations[0].amount -= 1;
    {
        const original = sr.state.outcome.allocations[1].metadata;
        sr.state.outcome.allocations[1].metadata = "other";
        defer sr.state.outcome.allocations[1].metadata = original;
        try testing.expectError(error.WrongState, obj.crank(event, a));
    }
    sr.state.turn_num = 1;
    try testing.expectError(error.WrongState, obj.crank(event, a));
    sr.state = state;
    sr.state.app_data = "other";
    try testing.expectError(error.WrongState, obj.crank(event, a));
    sr.state = state;
    sr.state.channel_nonce += 1;
    try testing.expectError(error.WrongState, obj.crank(event, a));
    sr.state = state;
    sr.state.is_final = true;
    try testing.expectError(error.WrongState, obj.crank(event, a));
    sr.state = state;
    sr.signature.v += 1;
    try testing.expectError(error.InvalidSignature, obj.crank(event, a));
    sr.from = obj.fixed.participants[0];
    try testing.expectError(error.UnexpectedLocalSigner, obj.crank(event, a));
    try testing.expect(obj.postfund_signatures[0] == null and obj.postfund_signatures[1] == null);
    try testing.expectEqual(.Unapproved, obj.status);
}

test "DirectFund: invalid participant sets and ambiguous allocation layouts fail at init" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);
    const id = makeObjectiveId(1);
    var invalid = fixed;
    invalid.participants = &.{};
    try testing.expectError(error.InsufficientParticipants, DirectFundObjective.init(id, 0, invalid, outcome, a));
    invalid.participants = fixed.participants[0..1];
    try testing.expectError(error.InsufficientParticipants, DirectFundObjective.init(id, 0, invalid, outcome, a));
    var many: [256]Address = undefined;
    invalid.participants = &many;
    try testing.expectError(error.TooManyParticipants, DirectFundObjective.init(id, 0, invalid, outcome, a));
    invalid = fixed;
    invalid.challenge_duration = 0;
    try testing.expectError(error.InvalidChallengeDuration, DirectFundObjective.init(id, 0, invalid, outcome, a));
    try testing.expectError(error.InvalidParticipantIndex, DirectFundObjective.init(id, 2, fixed, outcome, a));
    var missing = outcome;
    missing.allocations = outcome.allocations[0..1];
    try testing.expectError(error.InvalidAllocationCount, DirectFundObjective.init(id, 0, fixed, missing, a));
    fixed.participants[1] = fixed.participants[0];
    try testing.expectError(error.DuplicateParticipant, DirectFundObjective.init(id, 0, fixed, outcome, a));
    fixed.participants[1] = makeAddress(0xBB);
    outcome.allocations[0].allocation_type = .guarantee;
    try testing.expectError(error.InvalidAllocation, DirectFundObjective.init(id, 0, fixed, outcome, a));
    outcome.allocations[0].allocation_type = .simple;
    outcome.allocations[0].amount = std.math.maxInt(u256);
    try testing.expectError(error.FundingOverflow, DirectFundObjective.init(id, 0, fixed, outcome, a));
    outcome.allocations[0].amount = 1000;
    const first = outcome.allocations[0];
    outcome.allocations[0] = outcome.allocations[1];
    outcome.allocations[1] = first;
    try testing.expectError(error.InvalidAllocation, DirectFundObjective.init(id, 0, fixed, outcome, a));
}

test "Generic objective: explicit services, failure rollback and in-place success" {
    const a = testing.allocator;
    const Objective = @import("objective.zig").Objective;
    var obj = Objective{ .DirectFund = try example(a, 0) };
    defer obj.deinit(a);
    obj.DirectFund.services = .{};
    try testing.expectEqual(makeObjectiveId(1), obj.id());
    try testing.expectError(error.UnsupportedOperation, obj.crank(.approval_granted, a));
    try testing.expectEqual(.Unapproved, obj.status());
    try testing.expectEqual(.approval, obj.waitingFor());
    obj.DirectFund.services = mocks.services;
    obj.DirectFund.services.build_deposit = null;
    const state = try obj.DirectFund.generatePrefundState(a);
    defer state.deinit(a);
    try noEffect(&obj.DirectFund, try received(obj.DirectFund, state), .approval);
    try testing.expectError(error.UnsupportedOperation, obj.crank(.approval_granted, a));
    try testing.expectEqual(.Unapproved, obj.status());
    try testing.expect(obj.DirectFund.prefund_signatures[0] == null);
    obj.DirectFund.services = mocks.services;
    const result = try obj.crank(.approval_granted, a);
    defer result.deinit(a);
    try testing.expectEqual(.Approved, obj.status());
    try testing.expectEqual(.complete_funding, obj.waitingFor());
    try testing.expectEqual(2, result.side_effects.len);
}

fn exerciseConstruction(a: std.mem.Allocator) !void {
    const obj = try example(a, 0);
    defer obj.deinit(a);
}

fn exerciseTransition(a: std.mem.Allocator, postfund: bool) !void {
    const base = testing.allocator;
    var obj = try example(base, 0);
    defer obj.deinit(base);
    const state = try obj.generatePrefundState(base);
    defer state.deinit(base);
    try noEffect(&obj, try received(obj, state), .approval);
    var event: ObjectiveEvent = .approval_granted;
    if (postfund) {
        const funded = try obj.crank(.approval_granted, base);
        defer funded.deinit(base);
        try noEffect(&obj, deposit(obj, 1, 2000), .complete_funding);
        event = deposit(obj, 0, 1000);
    }
    const result = obj.crank(event, a) catch |err| {
        try testing.expectEqual(0, obj.confirmed[0]);
        try testing.expectEqual(postfund, obj.deposit_pending);
        try testing.expectEqual(postfund, obj.prefund_signatures[0] != null);
        try testing.expect(obj.postfund_signatures[0] == null);
        const expected: WaitingFor = if (postfund) .complete_funding else .approval;
        try testing.expectEqual(expected, obj.waitingFor());
        const retry = try obj.crank(event, base);
        defer retry.deinit(base);
        try checkTransition(obj, retry, postfund);
        return err;
    };
    defer result.deinit(a);
    try checkTransition(obj, result, postfund);
}

fn checkTransition(obj: DirectFundObjective, result: @import("types.zig").CrankResult, postfund: bool) !void {
    try testing.expectEqual(@as(usize, if (postfund) 1 else 2), result.side_effects.len);
    try testing.expectEqual(@as(u64, if (postfund) 3 else 0), result.side_effects[0].send_message.payload.signed_state.state.turn_num);
    try testing.expectEqual(!postfund, obj.deposit_pending);
    try testing.expectEqual(postfund, obj.allDepositsDetected());
    try testing.expectEqual(postfund, obj.postfund_signatures[0] != null);
    if (!postfund) try testing.expectEqual(1000, result.side_effects[1].submit_tx.value);
}

fn exerciseCopies(a: std.mem.Allocator) !void {
    const base = testing.allocator;
    const obj = try example(base, 0);
    defer obj.deinit(base);
    const state = try obj.generatePostfundState(base);
    defer state.deinit(base);
    const msg = SideEffect{ .send_message = .{
        .to = obj.fixed.participants[1..],
        .payload = .{ .signed_state = .{ .state = state, .signature = try mocks.sign(null, state, obj.fixed.participants[0], base) } },
    } };
    const copy = try msg.clone(a);
    defer copy.deinit(a);
    const evt = SideEffect{ .emit_event = .{ .event_type = "type", .payload = "payload" } };
    const evt_copy = try evt.clone(a);
    defer evt_copy.deinit(a);
    var service = mocks.MockMessageService.init(a);
    defer service.deinit();
    try service.sendMessage(msg.send_message);
    {
        const matches = try service.getMessagesTo(obj.fixed.participants[1]);
        defer a.free(matches);
        try testing.expectEqual(1, matches.len);
        try testing.expectEqual(3, matches[0].payload.signed_state.state.turn_num);
    }
    service.reset();
    try testing.expectEqual(0, service.countSignedStateMessages());
}

test "DirectFund: every allocation failure unwinds and crank is retryable" {
    try testing.checkAllAllocationFailures(testing.allocator, exerciseConstruction, .{});
    try testing.checkAllAllocationFailures(testing.allocator, exerciseTransition, .{false});
    try testing.checkAllAllocationFailures(testing.allocator, exerciseTransition, .{true});
    try testing.checkAllAllocationFailures(testing.allocator, exerciseCopies, .{});
}

test "DirectFund: all observations before approval still require both local phase messages" {
    const a = testing.allocator;
    var obj = try example(a, 0);
    defer obj.deinit(a);
    const pre = try obj.generatePrefundState(a);
    defer pre.deinit(a);
    const post = try obj.generatePostfundState(a);
    defer post.deinit(a);
    try noEffect(&obj, try received(obj, post), .approval);
    try noEffect(&obj, try received(obj, pre), .approval);
    try noEffect(&obj, deposit(obj, 0, 1000), .approval);
    try noEffect(&obj, deposit(obj, 1, 2000), .approval);
    try testing.expect(obj.prefund_signatures[0] == null and obj.postfund_signatures[0] == null);
    const result = try obj.crank(.approval_granted, a);
    defer result.deinit(a);
    try testing.expectEqual(2, result.side_effects.len);
    try testing.expectEqual(0, result.side_effects[0].send_message.payload.signed_state.state.turn_num);
    try testing.expectEqual(3, result.side_effects[1].send_message.payload.signed_state.state.turn_num);
    try testing.expectEqual(.Complete, obj.status);
    try testing.expectEqual(0, obj.deposit_attempt);
}

test "DirectFund: skip zero allocations and roll back peer signature on builder error" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);
    outcome.allocations[0].amount = 0;
    var obj = try DirectFundObjective.init(makeObjectiveId(1), 1, fixed, outcome, a);
    defer obj.deinit(a);
    obj.services = mocks.services;
    obj.services.build_deposit = null;
    const approval = try obj.crank(.approval_granted, a);
    defer approval.deinit(a);
    const state = approval.side_effects[0].send_message.payload.signed_state.state;
    const peer = try received(obj, state);
    try testing.expectError(error.UnsupportedOperation, obj.crank(peer, a));
    try testing.expect(obj.prefund_signatures[0] == null);
    try testing.expectEqual(.complete_prefund, obj.waitingFor());
    obj.services = mocks.services;
    const result = try obj.crank(peer, a);
    defer result.deinit(a);
    try testing.expectEqual(1, result.side_effects.len);
    try testing.expectEqual(2000, result.side_effects[0].submit_tx.value);
}

fn receivedFrom(obj: DirectFundObjective, state: @import("../state/types.zig").State, from: Address) !ObjectiveEvent {
    return .{ .state_received = .{
        .channel_id = obj.channel_id,
        .turn_num = state.turn_num,
        .state = state,
        .signature = try mocks.sign(null, state, from, testing.allocator),
        .from = from,
    } };
}

test "DirectFund: events for another channel or from outsiders change nothing" {
    const a = testing.allocator;
    var obj = try example(a, 0);
    defer obj.deinit(a);
    const outsider = makeAddress(0x66);
    const state = try obj.generatePrefundState(a);
    defer state.deinit(a);
    const approval = try obj.crank(.approval_granted, a);
    defer approval.deinit(a);

    // The state and signature are valid, so only the envelope can cause a rejection.
    var foreign = try received(obj, state);
    foreign.state_received.channel_id[31] ^= 1;
    try testing.expectError(error.WrongChannel, obj.crank(foreign, a));
    try testing.expectError(error.ParticipantNotFound, obj.crank(try receivedFrom(obj, state, outsider), a));
    try testing.expect(obj.prefund_signatures[1] == null);
    try testing.expectEqual(.complete_prefund, obj.waitingFor());

    const funding = try obj.crank(try received(obj, state), a);
    defer funding.deinit(a);
    var other = deposit(obj, 1, 2000);
    other.deposit_detected.channel_id[31] ^= 1;
    try testing.expectError(error.WrongChannel, obj.crank(other, a));
    var stranger = deposit(obj, 1, 2000);
    stranger.deposit_detected.depositor = outsider;
    try testing.expectError(error.ParticipantNotFound, obj.crank(stranger, a));
    try testing.expectEqual(0, obj.confirmed[1]);

    // Another channel's failed deposit must not make us pay twice.
    var failed = ObjectiveEvent{ .deposit_failed = .{ .channel_id = obj.channel_id, .attempt = obj.deposit_attempt } };
    failed.deposit_failed.channel_id[31] ^= 1;
    try testing.expectError(error.WrongChannel, obj.crank(failed, a));
    try testing.expect(obj.deposit_pending);
    try testing.expectEqual(1, obj.deposit_attempt);
}

fn threeParties(a: std.mem.Allocator, my_index: u8) !DirectFundObjective {
    var participants = [_]Address{ makeAddress(0xA1), makeAddress(0xB2), makeAddress(0xC3) };
    var allocations: [3]Allocation = undefined;
    for (&allocations, participants, 1..) |*allocation, participant, i| allocation.* = .{
        .destination = participant ++ @as([12]u8, @splat(0)),
        .amount = 1000 * i,
        .allocation_type = .simple,
        .metadata = "",
    };
    var obj = try DirectFundObjective.init(makeObjectiveId(1), my_index, .{
        .participants = &participants,
        .channel_nonce = 42,
        .app_definition = @splat(0),
        .challenge_duration = 86400,
    }, .{ .asset = makeAddress(0xEE), .allocations = &allocations }, a);
    obj.services = mocks.services;
    return obj;
}

test "DirectFund: three parties message every peer and deposit in turn" {
    const a = testing.allocator;
    var obj = try threeParties(a, 1);
    defer obj.deinit(a);
    const participants = obj.fixed.participants;

    const approval = try obj.crank(.approval_granted, a);
    defer approval.deinit(a);
    try testing.expectEqual(1, approval.side_effects.len);
    try testing.expectEqualSlices(Address, &.{ participants[0], participants[2] }, approval.side_effects[0].send_message.to);

    const pre = approval.side_effects[0].send_message.payload.signed_state.state;
    try noEffect(&obj, try receivedFrom(obj, pre, participants[0]), .complete_prefund);
    try noEffect(&obj, try receivedFrom(obj, pre, participants[2]), .complete_funding);

    // The last participant's deposit does not make it the second one's turn.
    try noEffect(&obj, deposit(obj, 2, 3000), .complete_funding);
    const turn = try obj.crank(deposit(obj, 0, 1000), a);
    defer turn.deinit(a);
    try testing.expectEqual(1, turn.side_effects.len);
    const tx = turn.side_effects[0].submit_tx;
    try testing.expectEqual(2000, tx.value);
    try testing.expectEqual(makeAddress(0xEE), tx.to);
    try testing.expectEqualSlices(u8, &(obj.channel_id ++ participants[1]), tx.data);

    const post = try obj.crank(deposit(obj, 1, 2000), a);
    defer post.deinit(a);
    try testing.expectEqual(1, post.side_effects.len);
    const message = post.side_effects[0].send_message;
    try testing.expectEqualSlices(Address, &.{ participants[0], participants[2] }, message.to);
    try testing.expectEqual(5, message.payload.signed_state.state.turn_num);
}

test "DirectFund: the last of three parties waits for both earlier deposits" {
    const a = testing.allocator;
    var obj = try threeParties(a, 2);
    defer obj.deinit(a);
    const participants = obj.fixed.participants;
    const approval = try obj.crank(.approval_granted, a);
    defer approval.deinit(a);
    const pre = approval.side_effects[0].send_message.payload.signed_state.state;
    try noEffect(&obj, try receivedFrom(obj, pre, participants[0]), .complete_prefund);
    try noEffect(&obj, try receivedFrom(obj, pre, participants[1]), .complete_funding);

    // The party just before this one has paid, but the first has not.
    try noEffect(&obj, deposit(obj, 1, 2000), .complete_funding);
    const turn = try obj.crank(deposit(obj, 0, 1000), a);
    defer turn.deinit(a);
    try testing.expectEqual(1, turn.side_effects.len);
    try testing.expectEqual(3000, turn.side_effects[0].submit_tx.value);
}
