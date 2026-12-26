const std = @import("std");
const testing = std.testing;
const channels = @import("root.zig");
const store = channels.event_store;
const events = store.events;
const funding = channels.objectives.directfund;
const mocks = channels.objectives.mocks;
const types = channels.state.types;

test "Event IDs: exported API matches all four canonical JSON fixtures" {
    const a = testing.allocator;
    const Fixture = struct { event_name: []const u8, canonical_json: []const u8, expected_id: []const u8 };
    inline for (.{ "deposit-detected", "message-dropped", "objective-created", "state-signed" }) |name| {
        const parsed = try std.json.parseFromSlice(Fixture, a, @embedFile(name ++ ".golden.json"), .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        const fixture = parsed.value;
        try testing.expectEqualStrings(name, fixture.event_name);
        const actual = try store.id.deriveEventId(a, name, fixture.canonical_json);
        try testing.expectEqual(66, fixture.expected_id.len);
        try testing.expectEqualStrings("0x", fixture.expected_id[0..2]);
        for (actual, 0..) |byte, i| {
            try testing.expectEqual(try std.fmt.parseInt(u8, fixture.expected_id[2 + i * 2 ..][0..2], 16), byte);
        }
    }
}

fn recordLocal(obj: funding.DirectFundObjective, result: channels.objectives.types.CrankResult) !events.Event {
    const signed = result.side_effects[0].send_message.payload.signed_state;
    return .{ .state_signed = .{
        .timestamp_ms = 1,
        .channel_id = obj.channel_id,
        .turn_num = signed.state.turn_num,
        .state_hash = try channels.state.hash.hashState(signed.state, testing.allocator),
        .signer = obj.fixed.participants[obj.my_index],
        .signature = signed.signature.toBytes(),
        .is_final = signed.state.is_final,
    } };
}

fn receiveAndRecord(obj: *funding.DirectFundObjective, expected: types.State, slot: *events.Event) !channels.objectives.types.CrankResult {
    const a = testing.allocator;
    const peer = obj.fixed.participants[1];
    const sig = try mocks.sign(null, expected, peer, a);
    slot.* = .{ .state_received = .{
        .timestamp_ms = 1,
        .channel_id = obj.channel_id,
        .turn_num = expected.turn_num,
        .state_hash = try channels.state.hash.hashState(expected, a),
        .signer = peer,
        .signature = sig.toBytes(),
        .is_final = expected.is_final,
    } };
    return obj.crank(.{ .state_received = .{
        .channel_id = obj.channel_id,
        .turn_num = expected.turn_num,
        .state = expected,
        .signature = sig,
        .from = peer,
    } }, a);
}

test "DirectFund: recover pending and completed objectives from typed records after teardown" {
    const a = testing.allocator;
    var participants = [_]types.Address{ @splat(1), @splat(2) };
    var allocations = [_]types.Allocation{
        .{ .destination = participants[0] ++ @as([12]u8, @splat(0)), .amount = 10, .allocation_type = .simple, .metadata = "first" },
        .{ .destination = participants[1] ++ @as([12]u8, @splat(0)), .amount = 10, .allocation_type = .simple, .metadata = "second" },
    };
    const fixed = types.FixedPart{
        .participants = &participants,
        .channel_nonce = 7,
        .app_definition = @splat(0),
        .challenge_duration = 10,
    };
    const outcome = types.Outcome{ .asset = @splat(9), .allocations = &allocations };
    const cid = try channels.state.channel_id.channelId(fixed, a);
    const id: [32]u8 = @splat(8);
    const channel = events.ChannelCreatedEvent{
        .timestamp_ms = 0,
        .channel_id = cid,
        .participants = &participants,
        .channel_nonce = fixed.channel_nonce,
        .app_definition = fixed.app_definition,
        .challenge_duration = fixed.challenge_duration,
    };
    const creation = events.ObjectiveCreatedEvent{
        .timestamp_ms = 0,
        .objective_id = id,
        .objective_type = .DirectFund,
        .channel_id = cid,
        .participants = &participants,
        .my_index = 0,
        .funding_outcome = outcome,
    };
    var history: [9]events.Event = undefined;
    {
        var live = try funding.DirectFundObjective.init(id, 0, fixed, outcome, a);
        defer live.deinit(a);
        live.services = mocks.services;
        history[0] = .{ .objective_approved = .{ .timestamp_ms = 1, .objective_id = id } };
        const approval = try live.crank(.approval_granted, a);
        defer approval.deinit(a);
        history[1] = try recordLocal(live, approval);
        const prefund = approval.side_effects[0].send_message.payload.signed_state.state;
        const submit = try receiveAndRecord(&live, prefund, &history[2]);
        defer submit.deinit(a);
        history[3] = .{ .objective_cranked = .{
            .timestamp_ms = 1,
            .objective_id = id,
            .waiting = true,
            .side_effects_count = 1,
            .deposit_attempt = submit.side_effects[0].submit_tx.attempt,
        } };
        try testing.expect(live.deposit_pending);
        for (participants, 0..) |party, i| {
            history[4 + i] = .{ .deposit_detected = .{
                .timestamp_ms = 1,
                .channel_id = cid,
                .asset = outcome.asset,
                .block_num = 1,
                .tx_index = @intCast(i),
                .depositor = party,
                .depositor_total = "10",
                .amount_deposited = "10",
                .now_held = if (i == 0) "10" else "20",
            } };
            const result = try live.crank(.{ .deposit_detected = .{
                .channel_id = cid,
                .asset = outcome.asset,
                .depositor = party,
                .amount = 10,
            } }, a);
            defer result.deinit(a);
            if (i == 1) {
                history[6] = try recordLocal(live, result);
                const postfund = result.side_effects[0].send_message.payload.signed_state.state;
                const done = try receiveAndRecord(&live, postfund, &history[7]);
                defer done.deinit(a);
                try testing.expectEqual(.Complete, live.status);
            }
        }
        history[8] = .{ .objective_completed = .{ .timestamp_ms = 1, .objective_id = id, .success = true } };
    }

    // No signer or transaction builder is available during recovery.
    const services = funding.Services{ .verify = mocks.services.verify };
    const pending = try store.directfund.restore(channel, creation, history[0..4], services, a);
    defer pending.deinit(a);
    try testing.expect(pending.deposit_pending and pending.deposit_attempt == 1);
    try testing.expectEqual(.complete_funding, pending.waitingFor());
    const restored = try store.directfund.restore(channel, creation, &history, services, a);
    defer restored.deinit(a);
    try testing.expectEqual(.Complete, restored.status);
    try testing.expectEqual(.nothing, restored.waitingFor());
    try testing.expect(!restored.deposit_pending);
    for (allocations, 0..) |allocation, i| {
        try testing.expectEqual(allocation.amount, restored.confirmed[i]);
        try testing.expectEqualStrings(allocation.metadata, restored.funding_outcome.allocations[i].metadata);
        const pre_sig = if (i == 0) history[1].state_signed.signature else history[2].state_received.signature;
        const post_sig = if (i == 0) history[6].state_signed.signature else history[7].state_received.signature;
        try testing.expectEqual(pre_sig, restored.prefund_signatures[i].?.toBytes());
        try testing.expectEqual(post_sig, restored.postfund_signatures[i].?.toBytes());
    }
    try testing.expectError(error.IncompleteHistory, store.directfund.restore(channel, creation, history[0..3], services, a));
    var legacy = creation;
    legacy.funding_outcome = null;
    try testing.expectError(error.IncompleteFundingTerms, store.directfund.restore(channel, legacy, &history, services, a));
    history[4].deposit_detected.depositor = null;
    try testing.expectError(error.IncompleteDeposit, store.directfund.restore(channel, creation, &history, services, a));
    history[2].state_received.state_hash[0] ^= 1;
    try testing.expectError(error.WrongState, store.directfund.restore(channel, creation, &history, services, a));
}

test "Integration: general channel state reconstruction requires the event store" {
    return error.SkipZigTest;
}
