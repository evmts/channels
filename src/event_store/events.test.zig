const std = @import("std");
const events = @import("events.zig");
const testing = std.testing;

const Event = events.Event;

test "Event union - basic construction" {
    const obj_id = @as([32]u8, @splat(0xaa));
    const event = Event{
        .objective_created = .{
            .event_version = 1,
            .timestamp_ms = 1704067200000,
            .objective_id = obj_id,
            .objective_type = .DirectFund,
            .channel_id = @as([32]u8, @splat(0xbb)),
            .participants = &[_][20]u8{},
        },
    };

    try testing.expectEqual(std.meta.Tag(Event).objective_created, @as(std.meta.Tag(Event), event));
}

test "Event union - all 20 event types exist" {
    // Verify all event types from Phase 1a are present (20 total)
    const field_count = std.meta.fieldNames(Event).len;
    try testing.expectEqual(20, field_count);

    // Spot check that key event tags exist
    const has_objective_created = @hasField(Event, "objective_created");
    const has_state_signed = @hasField(Event, "state_signed");
    const has_channel_finalized = @hasField(Event, "channel_finalized");

    try testing.expect(has_objective_created);
    try testing.expect(has_state_signed);
    try testing.expect(has_channel_finalized);
}

const Ctx = events.ValidationCtx;
const id: [32]u8 = @splat(1);
const parties = [_][20]u8{ @splat(2), @splat(3) };

test "Event: reject unsupported versions, unavailable data and missing or out-of-phase objectives" {
    var approval = Event{ .objective_approved = .{ .timestamp_ms = 0, .objective_id = id } };
    var ctx = Ctx.init();
    try testing.expectError(error.ValidationUnavailable, approval.validate(&ctx));
    ctx.objectives = &.{};
    try testing.expectError(error.ObjectiveNotFound, approval.validate(&ctx));
    var objectives = [_]Ctx.Objective{.{ .id = id, .status = .Unapproved }};
    ctx.objectives = &objectives;
    try approval.validate(&ctx);
    const crank = events.ObjectiveCrankedEvent{ .timestamp_ms = 1, .objective_id = id, .side_effects_count = 1, .waiting = true };
    try testing.expectError(error.InvalidObjectiveStatus, crank.validate(&ctx));
    objectives[0].status = .Approved;
    try testing.expectError(error.InvalidObjectiveStatus, approval.validate(&ctx));
    try crank.validate(&ctx);
    approval.objective_approved.event_version = 2;
    try testing.expectError(error.UnsupportedEventVersion, approval.validate(&ctx));
    try testing.expectError(error.UnsupportedEventVersion, approval.objective_approved.validate(&ctx));
}

test "Event: require matching channel identity, signer, turn and support" {
    var addresses = parties;
    const fixed = @import("../state/types.zig").FixedPart{
        .participants = &addresses,
        .channel_nonce = 7,
        .app_definition = @splat(4),
        .challenge_duration = 1,
    };
    var creation = events.ChannelCreatedEvent{
        .timestamp_ms = 0,
        .channel_id = try @import("../state/channel_id.zig").channelId(fixed, testing.allocator),
        .participants = fixed.participants,
        .channel_nonce = fixed.channel_nonce,
        .app_definition = fixed.app_definition,
        .challenge_duration = fixed.challenge_duration,
    };
    var ctx = Ctx{ .channels = &.{}, .allocator = testing.allocator };
    try creation.validate(&ctx);
    creation.channel_nonce += 1;
    try testing.expectError(error.WrongChannel, creation.validate(&ctx));
    var signed = events.StateSignedEvent{
        .timestamp_ms = 0,
        .channel_id = id,
        .turn_num = 4,
        .state_hash = id,
        .signer = @splat(5),
        .signature = @splat(0),
        .is_final = false,
    };
    try testing.expectError(error.ChannelNotFound, signed.validate(&ctx));
    ctx.channels = &.{.{
        .id = id,
        .participants = &parties,
        .latest_signed_turn = 1,
        .supported_turn = 1,
        .threshold = 2,
        .support = .{ .turn = 2, .hash = id, .count = 2, .is_final = false },
    }};
    try testing.expectError(error.InvalidTurnProgression, signed.validate(&ctx));
    signed.turn_num = 2;
    try testing.expectError(error.ParticipantNotFound, signed.validate(&ctx));
    var update = events.StateSupportedUpdatedEvent{
        .timestamp_ms = 0,
        .channel_id = id,
        .supported_turn = 2,
        .state_hash = id,
        .num_signatures = 1,
        .prev_supported_turn = 1,
    };
    try testing.expectError(error.InsufficientSignatures, update.validate(&ctx));
    update.num_signatures = 2;
    try update.validate(&ctx);
    update.prev_supported_turn = 0;
    try testing.expectError(error.InvalidTurnProgression, update.validate(&ctx));
    update.prev_supported_turn = 1;
    update.state_hash[0] = 7;
    try testing.expectError(error.WrongState, update.validate(&ctx));
}

test "Event: challenge, withdrawal and acknowledgement require prior observations" {
    var channels = [_]Ctx.Channel{.{ .id = id, .participants = &parties }};
    var ctx = Ctx{ .channels = &channels, .sent_messages = &.{} };
    const clear = events.ChallengeClearedEvent{
        .timestamp_ms = 0,
        .channel_id = id,
        .block_num = 7,
        .tx_index = 0,
        .new_turn_num_record = 4,
    };
    try testing.expectError(error.NoActiveChallenge, clear.validate(&ctx));
    channels[0].challenged_turn = 4;
    try testing.expectError(error.InvalidTurnProgression, clear.validate(&ctx));
    channels[0].challenged_turn = 3;
    try clear.validate(&ctx);
    var withdrawal = events.WithdrawCompletedEvent{
        .timestamp_ms = 0,
        .channel_id = id,
        .block_num = 7,
        .tx_index = 0,
        .recipient = parties[0],
        .asset = @splat(0),
        .amount = "0",
    };
    try testing.expectError(error.ChannelNotConcluded, withdrawal.validate(&ctx));
    channels[0].concluded = true;
    try withdrawal.validate(&ctx);
    withdrawal.amount = "1e2";
    try testing.expectError(error.InvalidAmount, withdrawal.validate(&ctx));
    const ack = events.MessageAckedEvent{ .timestamp_ms = 0, .message_id = id, .peer_id = "alice", .roundtrip_ms = 0 };
    try testing.expectError(error.MessageNotFound, ack.validate(&ctx));
    var sent = [_]events.MessageSentEvent{.{
        .timestamp_ms = 0,
        .message_id = id,
        .peer_id = "bob",
        .objective_id = id,
        .payload_size_bytes = 1,
    }};
    ctx.sent_messages = &sent;
    try testing.expectError(error.MessageNotFound, ack.validate(&ctx));
    sent[0].peer_id = "alice";
    try ack.validate(&ctx);
}

test "Event: decimal strings enforce digits and uint256 bounds" {
    const ctx = Ctx{ .channels = &.{.{ .id = id, .participants = &parties }} };
    var dep = events.DepositDetectedEvent{
        .timestamp_ms = 0,
        .channel_id = id,
        .block_num = 0,
        .tx_index = 0,
        .asset = @splat(0),
        .amount_deposited = "1",
        .now_held = "10",
    };
    try testing.expectError(error.ValidationUnavailable, dep.validate(&ctx));
    for ([_][]const u8{
        "",                                                                               "-1", "1.0", " 1", "+1", "1_0", "0x1",
        "115792089237316195423570985008687907853269984665640564039457584007913129639936",
    }) |bad| {
        dep.amount_deposited = bad;
        try testing.expectError(error.InvalidAmount, dep.validate(&ctx));
    }
    dep.amount_deposited = "1";
    dep.now_held = "";
    try testing.expectError(error.InvalidAmount, dep.validate(&ctx));
    try testing.expectEqual(0, try events.decimal("0"));
    try testing.expectEqual(std.math.maxInt(u256), try events.decimal("115792089237316195423570985008687907853269984665640564039457584007913129639935"));
}

test "Event: DirectFund turn jump is explicit and uses participant count" {
    var channels = [_]Ctx.Channel{.{ .id = id, .participants = &parties, .latest_signed_turn = 0 }};
    const ctx = Ctx{ .channels = &channels };
    var event = events.StateSignedEvent{
        .timestamp_ms = 0,
        .channel_id = id,
        .turn_num = 3,
        .state_hash = id,
        .signer = @splat(5),
        .signature = @splat(0),
        .is_final = false,
    };
    try testing.expectError(error.InvalidTurnProgression, event.validate(&ctx));
    channels[0].direct_fund = true;
    // A valid turn reaches membership validation.
    try testing.expectError(error.ParticipantNotFound, event.validate(&ctx));
    const three = [_][20]u8{ parties[0], parties[1], @splat(4) };
    channels[0].participants = &three;
    try testing.expectError(error.InvalidTurnProgression, event.validate(&ctx));
    event.turn_num = 5;
    try testing.expectError(error.ParticipantNotFound, event.validate(&ctx));
}
