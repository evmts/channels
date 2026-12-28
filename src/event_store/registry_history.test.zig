const std = @import("std");
const events = @import("events.zig");
const state = @import("../state/types.zig");
const testing = std.testing;

const Ctx = events.ValidationCtx;
const Op = enum { create, approve, reject, crank, complete, send, ack };
const Entry = struct { index: usize, approved: bool = false, goal: ?bool = null };
const id_count = 6;
// One name is a prefix of the other, so a prefix match is not enough.
const peers = [_][]const u8{ "peer", "peer-2" };

const Model = struct {
    objectives: [id_count]?Entry = @splat(null),
    sent: [id_count][peers.len]bool = @splat(@splat(false)),

    fn expected(self: *const Model, op: Op, obj: usize, msg: usize, peer: usize) ?anyerror {
        if (op == .ack) return if (self.sent[msg][peer]) null else error.MessageNotFound;
        const entry = self.objectives[obj] orelse
            return if (op == .create) null else error.ObjectiveNotFound;
        switch (op) {
            .create => return error.ObjectiveAlreadyExists,
            .approve => return if (entry.approved) error.InvalidObjectiveStatus else null,
            .crank => return if (entry.approved) null else error.InvalidObjectiveStatus,
            .complete => {
                if (!entry.approved) return error.InvalidObjectiveStatus;
                const goal = entry.goal orelse return error.ValidationUnavailable;
                return if (goal) null else error.GoalNotAchieved;
            },
            .reject, .send => return null,
            .ack => unreachable,
        }
    }
};

/// IDs differ from a shared pattern in one byte, from the first to the last.
fn makeId(n: usize) [32]u8 {
    var id: [32]u8 = @splat(0xa5);
    id[n * 31 / (id_count - 1)] ^= 1;
    return id;
}

fn makeEvent(op: Op, time: u64, obj: usize, msg: usize, peer: usize, parties: [][20]u8) events.Event {
    const id = makeId(obj);
    return switch (op) {
        .create => .{ .objective_created = .{ .timestamp_ms = time, .objective_id = id, .objective_type = .DirectFund, .channel_id = @splat(9), .participants = parties } },
        .approve => .{ .objective_approved = .{ .timestamp_ms = time, .objective_id = id } },
        .reject => .{ .objective_rejected = .{ .timestamp_ms = time, .objective_id = id, .reason = "declined" } },
        .crank => .{ .objective_cranked = .{ .timestamp_ms = time, .objective_id = id, .side_effects_count = 0, .waiting = true } },
        .complete => .{ .objective_completed = .{ .timestamp_ms = time, .objective_id = id, .success = true } },
        .send => .{ .message_sent = .{ .timestamp_ms = time, .message_id = makeId(msg), .peer_id = peers[peer], .objective_id = id, .payload_size_bytes = 1 } },
        .ack => .{ .message_acked = .{ .timestamp_ms = time, .message_id = makeId(msg), .peer_id = peers[peer], .roundtrip_ms = 0 } },
    };
}

fn outcomeOf(event: *const events.Event, ctx: *const Ctx) ?anyerror {
    event.validate(ctx) catch |err| return err;
    return null;
}

test "registry history: validation matches a keyed model in either projection order" {
    const allocator = testing.allocator;
    const op_count = comptime std.meta.fieldNames(Op).len;
    var accepted: [op_count]usize = @splat(0);
    var refused: [op_count]usize = @splat(0);
    var parties = [_][20]u8{ @splat(1), @splat(2) };

    for (0..8) |seed| {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var model = Model{};
        var objectives: std.ArrayList(Ctx.Objective) = .empty;
        defer objectives.deinit(allocator);
        var sent: std.ArrayList(events.MessageSentEvent) = .empty;
        defer sent.deinit(allocator);

        for (0..300) |step| {
            const op = random.enumValue(Op);
            const obj = random.uintLessThan(usize, id_count);
            const msg = random.uintLessThan(usize, id_count);
            const peer = random.uintLessThan(usize, peers.len);
            errdefer std.debug.print("seed={d} step={d} op={s} obj={d} msg={d} peer={d}\n", .{ seed, step, @tagName(op), obj, msg, peer });

            const event = makeEvent(op, step, obj, msg, peer, &parties);
            const want = model.expected(op, obj, msg, peer);
            const forward = Ctx{ .objectives = objectives.items, .sent_messages = sent.items };
            try testing.expectEqual(want, outcomeOf(&event, &forward));

            const reversed_objectives = try allocator.dupe(Ctx.Objective, objectives.items);
            defer allocator.free(reversed_objectives);
            std.mem.reverse(Ctx.Objective, reversed_objectives);
            const reversed_sent = try allocator.dupe(events.MessageSentEvent, sent.items);
            defer allocator.free(reversed_sent);
            std.mem.reverse(events.MessageSentEvent, reversed_sent);
            const backward = Ctx{ .objectives = reversed_objectives, .sent_messages = reversed_sent };
            try testing.expectEqual(want, outcomeOf(&event, &backward));

            if (want != null) {
                refused[@backingInt(op)] += 1;
                continue;
            }
            accepted[@backingInt(op)] += 1;
            switch (op) {
                .create => {
                    model.objectives[obj] = .{ .index = objectives.items.len };
                    try objectives.append(allocator, .{ .id = makeId(obj), .status = .Unapproved });
                },
                .approve => {
                    model.objectives[obj].?.approved = true;
                    objectives.items[model.objectives[obj].?.index].status = .Approved;
                },
                .crank => {
                    const goals = [_]?bool{ null, false, true };
                    const goal = goals[random.uintLessThan(usize, goals.len)];
                    model.objectives[obj].?.goal = goal;
                    objectives.items[model.objectives[obj].?.index].goal_achieved = goal;
                },
                .send => {
                    model.sent[msg][peer] = true;
                    try sent.append(allocator, event.message_sent);
                },
                .reject, .complete, .ack => {},
            }
        }
    }
    // Every operation must have exercised both outcomes.
    for (accepted, refused) |yes, no| try testing.expect(yes > 0 and no > 0);
}

fn checkSnapshots(allocator: std.mem.Allocator) !void {
    const turns = 4;
    var data: [3]u8 = @splat(0);
    var metadata: [2]u8 = @splat(0);
    var allocations = [_]state.Allocation{
        .{ .destination = @splat(1), .amount = 0, .allocation_type = .simple, .metadata = &metadata },
        .{ .destination = @splat(2), .amount = 0, .allocation_type = .guarantee, .metadata = "" },
    };
    var history = try std.ArrayList(state.VariablePart).initCapacity(allocator, turns);
    defer {
        for (history.items) |part| part.deinit(allocator);
        history.deinit(allocator);
    }
    // The extra pass only overwrites the source after the last snapshot.
    for (0..turns + 1) |turn| {
        data = @splat(@intCast(turn));
        metadata = @splat(@intCast(turn + 100));
        allocations[0].amount = turn;
        allocations[1].amount = std.math.maxInt(u256) - @as(u256, turn);
        if (turn == turns) break;
        const source = state.VariablePart{
            .app_data = &data,
            .outcome = .{ .asset = @splat(7), .allocations = &allocations },
            .turn_num = turn,
            .is_final = turn == turns - 1,
        };
        history.appendAssumeCapacity(try source.clone(allocator));
    }
    for (history.items, 0..) |part, turn| {
        const want_data: [3]u8 = @splat(@intCast(turn));
        const want_metadata: [2]u8 = @splat(@intCast(turn + 100));
        try testing.expectEqual(@as(u64, turn), part.turn_num);
        try testing.expectEqual(turn == turns - 1, part.is_final);
        try testing.expectEqualSlices(u8, &want_data, part.app_data);
        const copied = part.outcome.allocations;
        try testing.expectEqual(allocations.len, copied.len);
        try testing.expectEqual(@as(u256, turn), copied[0].amount);
        try testing.expectEqual(std.math.maxInt(u256) - @as(u256, turn), copied[1].amount);
        try testing.expectEqual(state.Allocation.AllocationType.guarantee, copied[1].allocation_type);
        try testing.expectEqualSlices(u8, &want_metadata, copied[0].metadata);
        try testing.expectEqual(0, copied[1].metadata.len);
    }
}

test "registry history: cloned snapshots stay independent and clean up on allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, checkSnapshots, .{});
}
