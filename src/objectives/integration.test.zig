const std = @import("std");
const testing = std.testing;
const DirectFundObjective = @import("directfund.zig").DirectFundObjective;
const SideEffect = @import("types.zig").SideEffect;
const MockChainService = @import("mocks.zig").MockChainService;
const MockMessageService = @import("mocks.zig").MockMessageService;
const FixedPart = @import("../state/types.zig").FixedPart;
const Outcome = @import("../state/types.zig").Outcome;
const Allocation = @import("../state/types.zig").Allocation;
const Address = @import("../state/types.zig").Address;

// Test helpers
fn makeAddress(byte: u8) Address {
    return @as([20]u8, @splat(byte));
}

fn makeObjectiveId(byte: u8) [32]u8 {
    return @as([32]u8, @splat(byte));
}

const mocks = @import("mocks.zig");
const CrankResult = @import("types.zig").CrankResult;

fn checkMessage(effects: []const SideEffect, sender: usize, parties: []const Address, turn: u64) !void {
    if (effects.len != 1 or effects[0] != .send_message) return error.MissingMessage;
    const msg = effects[0].send_message;
    if (msg.to.len != parties.len - 1) return error.WrongRecipients;
    var recipient: usize = 0;
    for (parties, 0..) |party, i| {
        if (i == sender) continue;
        if (!std.mem.eql(u8, &party, &msg.to[recipient])) return error.WrongRecipients;
        recipient += 1;
    }
    if (msg.payload != .signed_state or msg.payload.signed_state.state.turn_num != turn) return error.WrongPayload;
}

fn checkDeposit(tx: SideEffect.Transaction, asset: Address, amount: u256) !void {
    if (!std.mem.eql(u8, &tx.to, &asset) or tx.value != amount or tx.attempt != 1) return error.WrongDeposit;
}

fn deliver(obj: *DirectFundObjective, msg: MockMessageService.MessageRecord, sender: Address) !CrankResult {
    const signed = msg.payload.signed_state;
    return obj.crank(.{ .state_received = .{
        .channel_id = obj.channel_id,
        .from = sender,
        .turn_num = signed.state.turn_num,
        .state = signed.state,
        .signature = signed.signature,
    } }, testing.allocator);
}

fn exchange(comptime n: usize) !void {
    const a = testing.allocator;
    var participants: [n]Address = undefined;
    var allocations: [n]Allocation = undefined;
    for (&participants, &allocations, 0..) |*addr, *allocation, i| {
        addr.* = makeAddress(@intCast(0xAA + i));
        allocation.* = .{
            .destination = addr.* ++ @as([12]u8, @splat(0)),
            .amount = (i + 1) * 1000,
            .allocation_type = .simple,
            .metadata = "allocation",
        };
    }
    const fixed = FixedPart{
        .participants = &participants,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x55),
        .challenge_duration = 86400,
    };
    const outcome = Outcome{ .asset = makeAddress(0xFF), .allocations = &allocations };
    var chain = MockChainService.init(a);
    defer chain.deinit();
    var messages = MockMessageService.init(a);
    defer messages.deinit();
    var objects: [n]DirectFundObjective = undefined;
    var initialized: usize = 0;
    defer for (objects[0..initialized]) |obj| obj.deinit(a);

    for (&objects, 0..) |*obj, i| {
        obj.* = try DirectFundObjective.init(makeObjectiveId(1), @intCast(i), fixed, outcome, a);
        initialized += 1;
        obj.services = mocks.services;
        const result = try obj.crank(.approval_granted, a);
        defer result.deinit(a);
        try checkMessage(result.side_effects, i, &participants, 0);
        try testing.expectEqual(.complete_prefund, result.waiting_for);
        try messages.sendMessage(result.side_effects[0].send_message);
    }

    // The stored messages outlive their original CrankResults.
    for (messages.messages.items, 0..) |msg, sender| {
        for (msg.to) |to| {
            for (&objects, participants, 0..) |*obj, addr, i| {
                if (!std.mem.eql(u8, &to, &addr)) continue;
                const result = try deliver(obj, msg, participants[sender]);
                defer result.deinit(a);
                if (i == 0 and sender == n - 1) {
                    try testing.expect(result.side_effects.len == 1 and result.side_effects[0] == .submit_tx);
                    const tx = result.side_effects[0].submit_tx;
                    try checkDeposit(tx, outcome.asset, allocations[i].amount);
                    try chain.submitDeposit(tx, obj.channel_id, addr);
                } else try testing.expectEqual(0, result.side_effects.len);
            }
        }
    }

    for (0..n) |index| {
        try testing.expectEqual(index + 1, chain.deposits.items.len);
        const record = chain.deposits.items[index];
        try testing.expectEqual(participants[index], record.depositor);
        try testing.expectEqual(allocations[index].amount, record.amount);
        try testing.expectEqual(outcome.asset, record.asset);
        for (&objects, 0..) |*obj, i| {
            const result = try obj.crank(.{ .deposit_detected = .{
                .channel_id = record.channel_id,
                .depositor = record.depositor,
                .asset = record.asset,
                .amount = record.amount,
            } }, a);
            defer result.deinit(a);
            if (index == n - 1) {
                try checkMessage(result.side_effects, i, &participants, 2 * n - 1);
                try messages.sendMessage(result.side_effects[0].send_message);
            } else if (i == index + 1) {
                try testing.expect(result.side_effects.len == 1 and result.side_effects[0] == .submit_tx);
                const tx = result.side_effects[0].submit_tx;
                try checkDeposit(tx, outcome.asset, allocations[i].amount);
                try chain.submitDeposit(tx, obj.channel_id, participants[i]);
            } else try testing.expectEqual(0, result.side_effects.len);
        }
    }

    try testing.expectEqual(n, chain.deposits.items.len);
    try testing.expectEqual(2 * n, messages.countSignedStateMessages());
    for (messages.messages.items[n..], 0..) |msg, sender| {
        const state = msg.payload.signed_state.state;
        try testing.expectEqual(n, state.outcome.allocations.len);
        for (state.outcome.allocations, allocations) |actual, expected| {
            try testing.expectEqual(expected.amount, actual.amount);
            try testing.expectEqual(expected.destination, actual.destination);
            try testing.expectEqualStrings(expected.metadata, actual.metadata);
        }
        for (msg.to) |to| {
            for (&objects, participants) |*obj, addr| {
                if (!std.mem.eql(u8, &to, &addr)) continue;
                const result = try deliver(obj, msg, participants[sender]);
                defer result.deinit(a);
                try testing.expectEqual(0, result.side_effects.len);
            }
        }
    }
    for (objects) |obj| {
        try testing.expectEqual(.Complete, obj.status);
        try testing.expectEqual(.nothing, obj.waitingFor());
        try testing.expect(obj.allPrefundSigned() and obj.allDepositsDetected() and obj.allPostfundSigned());
        try testing.expect(!obj.deposit_pending);
    }
}

test "Integration: 2-party channel funding end-to-end" {
    try exchange(2);
}

test "Integration: 3-party funding exchanges actual turn-five messages" {
    try exchange(3);
}

test "Integration: detect missing message, incorrect routing and incorrect value" {
    const parties = [_]Address{ makeAddress(1), makeAddress(2) };
    try testing.expectError(error.MissingMessage, checkMessage(&.{}, 0, &parties, 0));
    const effect = SideEffect{ .send_message = .{
        .to = parties[0..1],
        .payload = .{ .objective_request = .{ .objective_id = makeObjectiveId(1), .objective_type = .DirectFund } },
    } };
    try testing.expectError(error.WrongRecipients, checkMessage(&.{effect}, 0, &parties, 0));
    try testing.expectError(error.WrongDeposit, checkDeposit(.{
        .to = parties[0],
        .value = 1,
        .data = "",
        .attempt = 1,
    }, parties[0], 1000));
}

test "Integration: objective IDs match between participants" {
    const a = testing.allocator;

    const participants = try a.alloc(Address, 2);
    defer a.free(participants);
    participants[0] = makeAddress(0xAA);
    participants[1] = makeAddress(0xBB);

    const fixed = FixedPart{
        .participants = participants,
        .channel_nonce = 123,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    const allocations = try a.alloc(Allocation, 2);
    defer a.free(allocations);
    allocations[0] = Allocation{
        .destination = makeAddress(0xAA) ++ @as([12]u8, @splat(0)),
        .amount = 500,
        .allocation_type = .simple,
        .metadata = "",
    };
    allocations[1] = Allocation{
        .destination = makeAddress(0xBB) ++ @as([12]u8, @splat(0)),
        .amount = 500,
        .allocation_type = .simple,
        .metadata = "",
    };

    const outcome = Outcome{
        .asset = makeAddress(0xFF),
        .allocations = allocations,
    };

    // Use same objective ID (coordinated via protocol)
    const shared_obj_id = makeObjectiveId(0x99);

    const alice = try DirectFundObjective.init(shared_obj_id, 0, fixed, outcome, a);
    defer alice.deinit(a);

    const bob = try DirectFundObjective.init(shared_obj_id, 1, fixed, outcome, a);
    defer bob.deinit(a);

    // Both should derive same channel ID
    try testing.expect(std.mem.eql(u8, &alice.channel_id, &bob.channel_id));
    try testing.expect(std.mem.eql(u8, &alice.id, &bob.id));
}
