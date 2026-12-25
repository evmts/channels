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

// ========== Properties ==========

/// Honest parties driven only through crank(). Messages arrive in any order and may be redelivered;
/// each party sees chain deposits in block order.
const Sim = struct {
    const Mail = struct { to: usize, from: usize, postfund: bool };
    const Step = union(enum) { approve: usize, deliver: usize, observe: usize };

    a: std.mem.Allocator,
    parties: std.ArrayList(DirectFundObjective) = .empty,
    mail: std.ArrayList(Mail) = .empty, // Undelivered messages
    chain: std.ArrayList(usize) = .empty, // Depositor index per block
    seen: [5]usize = @splat(0), // Blocks observed per party
    fail_allocations: bool = false, // Fail each allocation of every crank once, then retry

    fn init(a: std.mem.Allocator, n: usize) !Sim {
        var participants: [5]Address = undefined;
        var allocations: [5]Allocation = undefined;
        for (0..n) |i| {
            participants[i] = makeAddress(@intCast(i + 1));
            allocations[i] = .{ .destination = @splat(@intCast(i + 1)), .amount = 1000 * (i + 1), .allocation_type = .simple, .metadata = "" };
        }
        const fixed = FixedPart{ .participants = participants[0..n], .channel_nonce = 42, .app_definition = makeAddress(0), .challenge_duration = 86400 };
        const outcome = Outcome{ .asset = makeAddress(0xFF), .allocations = allocations[0..n] };

        var sim = Sim{ .a = a };
        errdefer sim.deinit();
        try sim.parties.ensureTotalCapacity(a, n);
        for (0..n) |i| sim.parties.appendAssumeCapacity(try DirectFundObjective.init(makeObjectiveId(1), @intCast(i), fixed, outcome, a));
        return sim;
    }

    fn deinit(self: *Sim) void {
        for (self.parties.items) |party| party.deinit(self.a);
        self.parties.deinit(self.a);
        self.mail.deinit(self.a);
        self.chain.deinit(self.a);
    }

    fn crank(self: *Sim, i: usize, event: ObjectiveEvent) !void {
        const party = &self.parties.items[i];
        var fail_index: usize = if (self.fail_allocations) 0 else std.math.maxInt(usize);
        const result = while (true) : (fail_index += 1) {
            var failing = testing.FailingAllocator.init(self.a, .{ .fail_index = fail_index });
            break party.crank(event, failing.allocator()) catch |err| {
                try testing.expectEqual(error.OutOfMemory, err);
                continue;
            };
        };
        defer result.deinit(self.a);

        for (result.side_effects) |effect| switch (effect) {
            .submit_tx => |tx| {
                try testing.expect(party.status == .Approved and party.allPrefundSigned());
                try testing.expect(std.mem.indexOfScalar(usize, self.chain.items, i) == null); // Never deposit twice
                try testing.expectEqual(party.funding_outcome.allocations[i].amount, tx.value);
                try self.chain.append(self.a, i);
            },
            .send_message => |msg| for (msg.to) |to| {
                try self.mail.append(self.a, .{ .to = to[0] - 1, .from = i, .postfund = msg.payload.signed_state.state.turn_num != 0 });
            },
            .emit_event => return error.UnexpectedEffect,
        };
    }

    fn step(self: *Sim, s: Step, redeliver: bool) !void {
        switch (s) {
            .approve => |i| try self.crank(i, .approval_granted),
            .deliver => |k| {
                const m = if (redeliver) self.mail.items[k] else self.mail.orderedRemove(k);
                const sender = self.parties.items[m.from];
                const state = if (m.postfund) try sender.generatePostfundState(self.a) else try sender.generatePrefundState(self.a);
                defer state.deinit(self.a);
                try self.crank(m.to, .{ .state_received = .{
                    .channel_id = sender.channel_id,
                    .turn_num = state.turn_num,
                    .state = state,
                    .signature = .{ .r = @splat(0xAA), .s = @splat(0xBB), .v = 27 },
                    .from = makeAddress(@intCast(m.from + 1)),
                } });
            },
            .observe => |i| {
                const depositor = self.chain.items[self.seen[i]];
                self.seen[i] += 1;
                try self.crank(i, .{ .deposit_detected = .{
                    .channel_id = self.parties.items[i].channel_id,
                    .asset = makeAddress(0xFF),
                    .amount = 1000 * (depositor + 1),
                    .depositor = makeAddress(@intCast(depositor + 1)),
                } });
            },
        }
    }

    /// Take seeded random steps until nothing is left to do, then require that everyone completed.
    fn run(self: *Sim, seed: u64) !void {
        errdefer std.debug.print("DirectFund property failed: n={d} seed={d}\n", .{ self.parties.items.len, seed });
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var redeliveries: usize = 2;
        var steps: std.ArrayList(Step) = .empty;
        defer steps.deinit(self.a);
        while (true) {
            steps.clearRetainingCapacity();
            for (self.parties.items, 0..) |party, i| {
                if (party.status == .Unapproved) try steps.append(self.a, .{ .approve = i });
                if (self.seen[i] < self.chain.items.len) try steps.append(self.a, .{ .observe = i });
            }
            for (0..self.mail.items.len) |k| try steps.append(self.a, .{ .deliver = k });
            if (steps.items.len == 0) break;

            const s = steps.items[random.uintLessThan(usize, steps.items.len)];
            const redeliver = s == .deliver and redeliveries > 0 and random.boolean();
            if (redeliver) redeliveries -= 1;
            try self.step(s, redeliver);
        }
        for (self.parties.items) |party| try testing.expectEqual(.Complete, party.status);
        try testing.expectEqual(self.parties.items.len, self.chain.items.len);
    }
};

test "DirectFund: approving after the peer's prefund arrived still deposits" {
    var sim = try Sim.init(testing.allocator, 2);
    defer sim.deinit();
    try sim.step(.{ .approve = 1 }, false);
    try sim.step(.{ .deliver = 0 }, false);
    try sim.step(.{ .approve = 0 }, false);
    try testing.expectEqualSlices(usize, &.{0}, sim.chain.items);
}

test "DirectFund: a peer deposit seen before the peer's prefund waits for the prefund" {
    var sim = try Sim.init(testing.allocator, 2);
    defer sim.deinit();
    try sim.step(.{ .approve = 0 }, false);
    try sim.step(.{ .approve = 1 }, false);
    try sim.step(.{ .deliver = 1 }, false); // Alice has both prefunds and deposits
    try sim.step(.{ .observe = 1 }, false);
    try testing.expectEqualSlices(usize, &.{0}, sim.chain.items);
    try sim.step(.{ .deliver = 0 }, false);
    try testing.expectEqualSlices(usize, &.{ 0, 1 }, sim.chain.items);
}

test "DirectFund: every arrival order deposits once and completes" {
    for ([_]usize{ 2, 3, 5 }) |n| for (0..100) |seed| {
        var sim = try Sim.init(testing.allocator, n);
        defer sim.deinit();
        try sim.run(seed);
    };
}

test "DirectFund: a crank that ran out of memory can be retried" {
    for ([_]usize{ 2, 3 }) |n| for (0..10) |seed| {
        var sim = try Sim.init(testing.allocator, n);
        defer sim.deinit();
        sim.fail_allocations = true;
        try sim.run(seed);
    };
}

fn initOnce(a: std.mem.Allocator, fixed: FixedPart, outcome: Outcome) !void {
    const obj = try DirectFundObjective.init(makeObjectiveId(0x01), 0, fixed, outcome, a);
    obj.deinit(a);
}

test "DirectFund: init frees everything when an allocation fails" {
    const a = testing.allocator;
    const fixed = try makeFixedPart(a);
    defer fixed.deinit(a);
    const outcome = try makeOutcome(a);
    defer outcome.deinit(a);
    try testing.checkAllAllocationFailures(a, initOnce, .{ fixed, outcome });
}
