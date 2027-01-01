const std = @import("std");
const game = @import("game.zig");
const receipt = @import("receipt.zig");
const ml = @import("match_log.zig");
const MatchLog = ml.MatchLog;
const t = std.testing;
const gpa = t.allocator;

const shape: game.Shape = .{ .log2_pages = 6 };
const no_sigs: [ml.signatures_size]u8 = @splat(0);

pub fn randomEvent(r: std.Random, rounds: u32) game.Event {
    const pick = r.uintLessThan(u32, 100);
    return .{
        .op = if (pick < 55) .move else if (pick < 97) .attack else if (pick < 99) .tick else @fromBackingInt(r.int(u8)),
        .dx = r.int(i8),
        .dy = r.int(i8),
        .actor = r.int(u32),
        .target = r.int(u32),
        .rounds = rounds,
        .salt = r.int(u32),
    };
}

fn play(l: *MatchLog, seed: u64, turns: usize) !void {
    var p = std.Random.DefaultPrng.init(seed);
    for (0..turns) |_| _ = try l.append(randomEvent(p.random(), 20), &no_sigs);
}

fn oracle(l: *const MatchLog, turn: u64, seed: u64) ![]u8 {
    const s = try gpa.alloc(u8, shape.bytes());
    game.genesis(shape, seed, s);
    for (1..turn + 1) |k| try game.step(shape, game.FlatMem{ .bytes = s }, l.eventAt(k));
    return s;
}

test "every turn of every policy equals replay from genesis" {
    const policies = [_]ml.Policy{
        .{ .style = .full, .every = 50 }, .{ .style = .incremental, .every = 1 },
        .{ .style = .incremental, .every = 17 },    .{ .style = .incremental }, // no checkpoints at all
        .{ .style = .incremental, .budget_ns = 0 }, .{ .style = .incremental, .budget_ns = 20_000 },
    };
    const out = try gpa.alloc(u8, shape.bytes());
    defer gpa.free(out);
    for (policies) |pol| {
        var l = try MatchLog.create(gpa, t.io, shape, 9, pol, null);
        defer l.deinit();
        try play(&l, 1, 300);
        for (0..301) |turn| {
            const want = try oracle(&l, turn, 9);
            defer gpa.free(want);
            if (pol.style == .incremental) try l.seekChecked(turn, out) else try l.seek(turn, out);
            try t.expectEqualSlices(u8, want, out);
        }
        try t.expectError(error.NoSuchTurn, l.seek(301, out));
    }
}

test "incremental tree equals rebuilt tree" {
    var l = try MatchLog.create(gpa, t.io, shape, 2, .{ .style = .incremental }, null);
    defer l.deinit();
    var p = std.Random.DefaultPrng.init(5);
    for (0..400) |_| {
        const head = try l.append(randomEvent(p.random(), 3), &no_sigs);
        const fresh = try receipt.Tree.init(gpa, l.live);
        defer fresh.deinit(gpa);
        try t.expectEqual(fresh.root(), head);
    }
}

test "crash: truncation at every byte of the tail keeps every complete turn and can continue" {
    const pol: ml.Policy = .{ .style = .incremental, .every = 5 };
    var l = try MatchLog.create(gpa, t.io, shape, 3, pol, null);
    defer l.deinit();
    try play(&l, 4, 40);
    const start = l.turns.items[33] - 9;
    for (start..l.data.items.len + 1) |cut| {
        var expect: u64 = 0;
        for (l.turns.items) |at| expect += @intFromBool(at + 190 <= cut);
        var r, const rec = try MatchLog.open(gpa, t.io, shape, pol, l.data.items[0..cut], null);
        defer r.deinit();
        try t.expectEqual(expect, rec.turns);
        // Continue the interrupted match with the same moves: identical outcome.
        for (rec.turns + 1..41) |k| _ = try r.append(l.eventAt(k), &no_sigs);
        try t.expectEqual(l.head, r.head);
        const out = try gpa.alloc(u8, shape.bytes());
        defer gpa.free(out);
        try r.seekChecked(39, out);
    }
}

test "damage before intact turns is an error, not silent loss" {
    const pol: ml.Policy = .{ .style = .incremental, .every = 5 };
    var l = try MatchLog.create(gpa, t.io, shape, 3, pol, null);
    defer l.deinit();
    try play(&l, 4, 30);
    const copy = try gpa.dupe(u8, l.data.items);
    defer gpa.free(copy);
    var p = std.Random.DefaultPrng.init(8);
    for (0..200) |_| {
        const at = p.random().uintLessThan(usize, l.turns.items[28]);
        const bit = @as(u8, 1) << p.random().int(u3);
        copy[at] ^= bit;
        defer copy[at] ^= bit;
        try t.expectError(error.Corrupt, MatchLog.open(gpa, t.io, shape, pol, copy, null));
    }
}

test "receipts: every honest turn is valid from the receipt alone" {
    var l = try MatchLog.create(gpa, t.io, shape, 3, .{ .style = .incremental, .every = 10 }, null);
    defer l.deinit();
    try play(&l, 11, 300);
    for (1..301) |turn| {
        const r = try l.receiptFor(turn);
        defer gpa.free(r);
        const c = try receipt.verify(gpa, shape, r);
        try t.expectEqual(.valid, c.verdict);
        try t.expectEqual(turn, c.claim.?.turn);
        if (turn > 1) try t.expectEqual(l.commitmentAt(turn - 1), c.claim.?.pre_root);
    }
}

test "receipts: no single-bit change outside the signed event, truncation or extension stays valid" {
    var l = try MatchLog.create(gpa, t.io, shape, 3, .{ .style = .incremental, .every = 10 }, null);
    defer l.deinit();
    _ = try l.append(.{ .op = .attack, .actor = 3, .target = 9, .rounds = 40, .salt = 77 }, &no_sigs);
    const r = try l.receiptFor(1);
    defer gpa.free(r);
    for (0..r.len * 8) |bit| {
        // A different event can legitimately reach the same state (attack ignores dx/dy),
        // so the event is bound by the peers' signatures instead: see signed.zig.
        if (bit / 8 >= 16 and bit / 8 < 36) continue;
        r[bit / 8] ^= @as(u8, 1) << @intCast(bit % 8);
        defer r[bit / 8] ^= @as(u8, 1) << @intCast(bit % 8);
        const c = try receipt.verify(gpa, shape, r);
        try t.expect(c.verdict != .valid);
    }
    for (0..r.len) |n| try t.expectEqual(.malformed, (try receipt.verify(gpa, shape, r[0..n])).verdict);
    const longer = try std.mem.concat(gpa, u8, &.{ r, &@as([32]u8, @splat(0)) });
    defer gpa.free(longer);
    try t.expectEqual(.malformed, (try receipt.verify(gpa, shape, longer)).verdict);
    try t.expectEqual(.malformed, (try receipt.verify(gpa, .{ .log2_pages = 7 }, r)).verdict);
}

test "a peer running altered rules is located and its turn refuted" {
    const pol: ml.Policy = .{ .style = .incremental, .every = 25 };
    var honest = try MatchLog.create(gpa, t.io, shape, 3, pol, null);
    defer honest.deinit();
    var other = try MatchLog.create(gpa, t.io, shape, 3, pol, null);
    defer other.deinit();
    var p = std.Random.DefaultPrng.init(12);
    for (1..501) |turn| {
        const e = randomEvent(p.random(), 20);
        _ = try honest.append(e, &no_sigs);
        if (turn == 321) {
            other.live[game.page_size + 4] +%= 50; // extra hit points
            other.tree.?.rebuild(other.live);
        }
        _ = try other.append(e, &no_sigs);
    }
    const d = honest.divergence(&other).?;
    try t.expectEqual(321, d.turn);
    try t.expect(d.commitments_compared <= 10);
    // Evidence: honest pre-state pages + the peer's claimed root.
    const r = try honest.receiptFor(d.turn);
    defer gpa.free(r);
    r[68..100].* = other.commitmentAt(d.turn);
    const c = try receipt.verify(gpa, shape, r);
    try t.expectEqual(.wrong_result, c.verdict);
    try t.expectEqual(honest.commitmentAt(d.turn), c.computed);
    try t.expectEqual(null, honest.divergence(&honest));
}
