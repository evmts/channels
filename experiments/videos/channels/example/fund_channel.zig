//! Funds one two-party channel by driving the repository's DirectFund objective.
//! The repository has no engine yet, so `main` plays that part: it turns each side effect
//! into the event the peer (or the chain watcher) would see. No network, chain or real funds.
const std = @import("std");
const channels = @import("channels");

const T = channels.state.types;
const Obj = channels.objectives.types;
const DirectFund = channels.objectives.directfund.DirectFundObjective;
const hash = channels.state.hash;
const signature = channels.crypto.signature;

const Delivery = struct { to: usize, event: Obj.ObjectiveEvent };
const names = [2][]const u8{ "alice", "bob" };

fn addr(byte: u8) T.Address {
    return @splat(byte);
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    var buffer: [4096]u8 = undefined;
    var file = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &file.interface;
    defer out.flush() catch {};

    var people = [2]T.Address{ addr(0xAA), addr(0xBB) };
    var allocations = [2]T.Allocation{
        .{ .destination = people[0] ++ @as([12]u8, @splat(0)), .amount = 1000, .allocation_type = .simple, .metadata = "" },
        .{ .destination = people[1] ++ @as([12]u8, @splat(0)), .amount = 2000, .allocation_type = .simple, .metadata = "" },
    };
    const fixed = T.FixedPart{
        .participants = &people,
        .channel_nonce = 42,
        .app_definition = addr(0),
        .challenge_duration = 86400,
    };
    const outcome = T.Outcome{ .asset = addr(0xFF), .allocations = &allocations };

    var parties = [2]DirectFund{
        try .init(@splat(1), 0, fixed, outcome, a),
        try .init(@splat(1), 1, fixed, outcome, a),
    };

    const args = try init.minimal.args.toSlice(a);
    if (args.len > 1 and std.mem.eql(u8, args[1], "bench")) return bench(init.io, out, &parties[0], fixed, outcome);

    try out.print("channel | {x}\n", .{&parties[0].channel_id});

    var queue: std.ArrayList(Delivery) = .empty;
    try queue.append(a, .{ .to = 0, .event = .approval_granted });
    try queue.append(a, .{ .to = 1, .event = .approval_granted });

    var step: usize = 0;
    var deposited: u256 = 0;
    while (step < queue.items.len) : (step += 1) {
        const d = queue.items[step];
        const result = try parties[d.to].crank(d.event, a);
        try out.print("{d:>2} | {s:<5} | {s:<16} | {s:<16} |", .{
            step + 1, names[d.to], @tagName(d.event), @tagName(result.waiting_for),
        });
        for (result.side_effects) |effect| switch (effect) {
            .send_message => |m| {
                const s = m.payload.signed_state;
                try out.print(" send_message turn {d}", .{s.state.turn_num});
                try queue.append(a, .{ .to = 1 - d.to, .event = .{ .state_received = .{
                    .channel_id = parties[d.to].channel_id,
                    .turn_num = s.state.turn_num,
                    .state = s.state,
                    .signature = s.signature,
                    .from = people[d.to],
                } } });
            },
            .submit_tx => |tx| {
                try out.print(" submit_tx {d}", .{tx.value});
                deposited += tx.value;
                for (0..2) |watcher| try queue.append(a, .{ .to = watcher, .event = .{ .deposit_detected = .{
                    .channel_id = parties[d.to].channel_id,
                    .asset = tx.to,
                    .amount = tx.value,
                    .depositor = people[d.to],
                } } });
            },
            .emit_event => try out.print(" emit_event", .{}),
        };
        try out.print("\n", .{});
    }

    try out.print("final | alice {s} | bob {s} | same id {} | deposited {d}\n", .{
        @tagName(parties[0].status),                                     @tagName(parties[1].status),
        std.mem.eql(u8, &parties[0].channel_id, &parties[1].channel_id), deposited,
    });

    // Negative check: an event for a different channel must be refused.
    const stray = parties[0].crank(.{ .deposit_detected = .{
        .channel_id = @splat(0),
        .asset = outcome.asset,
        .amount = 1000,
        .depositor = people[0],
    } }, a);
    try out.print("stray event | {s}\n", .{if (stray) |_| "accepted" else |err| @errorName(err)});
}

/// Median nanoseconds per call for the functions named in the Engineering video.
fn bench(io: std.Io, out: *std.Io.Writer, alice: *DirectFund, fixed: T.FixedPart, outcome: T.Outcome) !void {
    const a = std.heap.smp_allocator;
    const key: T.Bytes32 = @splat(1); // public throwaway test key
    const state = try alice.generatePostfundState(a);
    const digest = try hash.hashState(state, a);
    const sig = try signature.signHash(digest, key);
    const signer = try signature.recoverAddress(digest, sig);

    const names_ = [_][]const u8{ "crank", "channelId", "hashState", "signHash", "verifySignature" };
    inline for (names_, 0..) |name, which| {
        var samples: [301]i96 = undefined;
        for (&samples) |*sample| {
            const inner: usize = if (which < 3) 100 else 1;
            // Objectives are single use, so build them outside the timed region.
            var objs: [100]DirectFund = undefined;
            if (which == 0) for (&objs) |*o| {
                o.* = try DirectFund.init(@splat(1), 0, fixed, outcome, a);
            };
            const start = std.Io.Timestamp.now(io, .awake);
            for (0..inner) |i| switch (which) {
                0 => (try objs[i].crank(.approval_granted, a)).deinit(a),
                1 => std.mem.doNotOptimizeAway(try channels.state.channel_id.channelId(fixed, a)),
                2 => std.mem.doNotOptimizeAway(try hash.hashState(state, a)),
                3 => std.mem.doNotOptimizeAway(try signature.signHash(digest, key)),
                else => if (!try signature.verifySignature(digest, sig, signer)) return error.BadSignature,
            };
            sample.* = @divTrunc(start.untilNow(io, .awake).toNanoseconds(), @as(i96, @intCast(inner)));
            if (which == 0) for (&objs) |*o| o.deinit(a);
        }
        std.mem.sort(i96, &samples, {}, std.sort.asc(i96));
        try out.print("{s} | {d} | {d} | {d}\n", .{ name, samples[30], samples[150], samples[270] });
    }
}
