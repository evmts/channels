//! Side-by-side comparison on identical event streams.
//!   bench table           all workloads
//!   bench demo <dir>      crash, resume, locate and refute; writes receipts for demo.mjs
const std = @import("std");
const channels = @import("channels");
const game = @import("game.zig");
const receipt = @import("receipt.zig");
const ml = @import("match_log.zig");
const signed = @import("signed.zig");
const MatchLog = ml.MatchLog;
const Io = std.Io;
const Allocator = std.mem.Allocator;

const no_sigs: [ml.signatures_size]u8 = @splat(0);

const Workload = struct {
    name: []const u8,
    log2_pages: u5,
    turns: u32,
    rounds: u32,
    tick_every: u32, // 0 = never; 1 = every turn rewrites every unit (adverse)
    replay_samples: u32,
};

const workloads = [_]Workload{
    .{ .name = "duel: 4 KiB, 1k turns, light rules", .log2_pages = 5, .turns = 1000, .rounds = 50, .tick_every = 0, .replay_samples = 50 },
    .{ .name = "tactics: 256 KiB, 10k turns, light rules", .log2_pages = 11, .turns = 10_000, .rounds = 50, .tick_every = 0, .replay_samples = 50 },
    .{ .name = "tactics: 256 KiB, 5k turns, heavy rules", .log2_pages = 11, .turns = 5000, .rounds = 1_000_000, .tick_every = 0, .replay_samples = 6 },
    .{ .name = "world: 1 MiB, 100k turns, light rules", .log2_pages = 13, .turns = 100_000, .rounds = 50, .tick_every = 0, .replay_samples = 20 },
    .{ .name = "ADVERSE: 256 KiB, 2k turns, every turn rewrites all units", .log2_pages = 11, .turns = 2000, .rounds = 50, .tick_every = 1, .replay_samples = 20 },
};

const Lane = struct { name: []const u8, policy: ml.Policy };
const lanes = [_]Lane{
    .{ .name = "today: replay from genesis", .policy = .{ .style = .full } },
    .{ .name = "ADR-0001: snapshot/1000", .policy = .{ .style = .full, .every = 1000 } },
    .{ .name = "ADR-0001: snapshot/100", .policy = .{ .style = .full, .every = 100 } },
    .{ .name = "best current: snapshot/5ms debt", .policy = .{ .style = .full, .budget_ns = 5_000_000 } },
    .{ .name = "candidate: pages/5ms debt", .policy = .{ .style = .incremental, .budget_ns = 5_000_000 } },
};

const Stats = struct {
    p50: f64,
    p95: f64,
    max: f64,
    fn of(ns: []u64) Stats {
        std.mem.sort(u64, ns, {}, std.sort.asc(u64));
        const f = struct {
            fn us(v: u64) f64 {
                return @as(f64, @floatFromInt(v)) / 1000;
            }
        }.us;
        return .{ .p50 = f(ns[ns.len / 2]), .p95 = f(ns[ns.len * 95 / 100]), .max = f(ns[ns.len - 1]) };
    }
};

fn since(io: Io, t0: Io.Timestamp) u64 {
    return @intCast(t0.untilNow(io, .awake).toNanoseconds());
}

fn event(r: std.Random, w: Workload, turn: usize) game.Event {
    return .{
        .op = if (w.tick_every != 0 and turn % w.tick_every == 0) .tick else if (r.boolean()) .move else .attack,
        .dx = r.intRangeAtMost(i8, -3, 3),
        .dy = r.intRangeAtMost(i8, -3, 3),
        .actor = r.int(u32),
        .target = r.int(u32),
        .rounds = w.rounds,
        .salt = r.int(u32),
    };
}

fn table(gpa: Allocator, io: Io, out: *Io.Writer) !void {
    for (workloads) |w| {
        const shape: game.Shape = .{ .log2_pages = w.log2_pages };
        try out.print("\n## {s}\n", .{w.name});
        // Ground truth from one uninterrupted pass, independent of the log code.
        const samples = 200;
        var picks: [samples]u64 = undefined;
        var sp = std.Random.DefaultPrng.init(42);
        for (&picks) |*p| p.* = sp.random().intRangeAtMost(u64, 1, w.turns);
        var truth: [samples]u64 = undefined;
        {
            const s = try gpa.alloc(u8, shape.bytes());
            defer gpa.free(s);
            game.genesis(shape, 1, s);
            var p = std.Random.DefaultPrng.init(7);
            for (1..w.turns + 1) |turn| {
                try game.step(shape, game.FlatMem{ .bytes = s }, event(p.random(), w, turn));
                for (picks, &truth) |k, *h| if (k == turn) {
                    h.* = std.hash.Wyhash.hash(0, s);
                };
            }
        }
        try out.print("{s:<33}{s:>10}{s:>10}{s:>10}{s:>10}{s:>10}{s:>10}{s:>10}{s:>9}\n", .{ "lane", "turn p50", "turn p99", "log MB", "seek p50", "seek p95", "seek max", "resume", "correct" });
        try out.print("{s:<33}{s:>10}{s:>10}{s:>10}{s:>10}{s:>10}{s:>10}{s:>10}\n", .{ "", "us", "us", "", "us", "us", "us", "ms" });
        for (lanes, 0..) |lane, li| {
            // Snapshots alone would exceed 1 GB; report the arithmetic instead of running it.
            if (lane.policy.style == .full and lane.policy.every < w.turns) {
                const total = w.turns / lane.policy.every * shape.bytes();
                if (total > 500 << 20) {
                    try out.print("{s:<33} not run: snapshots alone need {d:.0} MB\n", .{ lane.name, mb(total) });
                    continue;
                }
            }
            var l = try MatchLog.create(gpa, io, shape, 1, lane.policy, null);
            defer l.deinit();
            const live = try gpa.alloc(u64, w.turns);
            defer gpa.free(live);
            var p = std.Random.DefaultPrng.init(7);
            for (live, 1..) |*ns, turn| {
                const e = event(p.random(), w, turn);
                const t0 = Io.Timestamp.now(io, .awake);
                _ = try l.append(e, &no_sigs);
                ns.* = since(io, t0);
            }
            const state = try gpa.alloc(u8, shape.bytes());
            defer gpa.free(state);
            const n = if (li == 0) w.replay_samples else samples;
            var ok: u32 = 0;
            var ns: [samples]u64 = undefined;
            for (0..n) |i| {
                const t0 = Io.Timestamp.now(io, .awake);
                try l.seek(picks[i], state);
                ns[i] = since(io, t0);
                ok += @intFromBool(std.hash.Wyhash.hash(0, state) == truth[i]);
            }
            const seek = Stats.of(ns[0..n]);
            const t0 = Io.Timestamp.now(io, .awake);
            var again, _ = try MatchLog.open(gpa, io, shape, lane.policy, l.data.items, null);
            const resume_ns = since(io, t0);
            if (!std.mem.eql(u8, again.live, l.live)) return error.ResumeMismatch;
            again.deinit();
            const turn_stats = Stats.of(live);
            const p99 = @as(f64, @floatFromInt(live[live.len * 99 / 100])) / 1000;
            try out.print("{s:<33}{d:>10.1}{d:>10.1}{d:>10.2}{d:>10.1}{d:>10.1}{d:>10.1}{d:>10.1}{d:>5}/{d}\n", .{
                lane.name, turn_stats.p50, p99, mb(l.data.items.len), seek.p50, seek.p95, seek.max, @as(f64, @floatFromInt(resume_ns)) / 1e6, ok, n,
            });
            try out.flush();
            if (lane.policy.style == .incremental) try evidence(gpa, io, out, &l, w, &picks);
        }
    }
    try signingCost(gpa, io, out);
}

/// Bytes and time to settle "was turn t played by the rules?" for a third party.
fn evidence(gpa: Allocator, io: Io, out: *Io.Writer, l: *const MatchLog, w: Workload, picks: []const u64) !void {
    const state = try gpa.alloc(u8, l.shape.bytes());
    defer gpa.free(state);
    const n = 100;
    var checked: [n]u64 = undefined;
    var build: [n]u64 = undefined;
    var verify: [n]u64 = undefined;
    var size: [n]u64 = undefined;
    var valid: u32 = 0;
    var refuted: u32 = 0;
    for (0..n) |i| {
        const turn = picks[i];
        var t0 = Io.Timestamp.now(io, .awake);
        try l.seekChecked(turn, state);
        checked[i] = since(io, t0);
        t0 = Io.Timestamp.now(io, .awake);
        const r = try l.receiptFor(turn);
        defer gpa.free(r);
        build[i] = since(io, t0);
        size[i] = r.len * 1000; // Stats divides by 1000
        t0 = Io.Timestamp.now(io, .awake);
        const c = try receipt.verify(gpa, l.shape, r);
        verify[i] = since(io, t0);
        valid += @intFromBool(c.verdict == .valid);
        r[70] ^= 1; // negative control: a different claimed result
        refuted += @intFromBool((try receipt.verify(gpa, l.shape, r)).verdict == .wrong_result);
    }
    const sz = Stats.of(&size);
    const b = Stats.of(&build);
    const v = Stats.of(&verify);
    const c = Stats.of(&checked);
    try out.print("  root-checked seek p50/max {d:.0}/{d:.0} us; pages checkpoints {d}\n", .{ c.p50, c.max, l.checkpoints.items.len });
    try out.print("  receipt bytes p50/max {d:.0}/{d:.0}; build p50/max {d:.0}/{d:.0} us; verify p50/max {d:.0}/{d:.0} us; valid {d}/{d}; altered claim refuted {d}/{d}\n", .{ sz.p50, sz.max, b.p50, b.max, v.p50, v.max, valid, n, refuted, n });
    try out.print("  other evidence for the same median turn: full pre-state {d} bytes; whole event log {d} bytes; snapshot/1000 + events up to {d} bytes\n", .{ l.shape.bytes(), w.turns / 2 * game.event_size, l.shape.bytes() + 999 * game.event_size });
}

const participants = 2;
const key_a: [32]u8 = @splat(0x11); // published test keys, never real accounts
const key_b: [32]u8 = @splat(0x22);

fn addressOf(key: [32]u8) ![20]u8 {
    const h: [32]u8 = @splat(0x5a);
    return channels.crypto.signature.recoverAddress(h, try channels.crypto.signature.signHash(h, key));
}

fn fixedPart(who: *[participants][20]u8) !channels.state.types.FixedPart {
    who.* = .{ try addressOf(key_a), try addressOf(key_b) };
    return .{ .participants = who, .channel_nonce = 1, .app_definition = @splat(0), .challenge_duration = 3600 };
}

/// What the unmodified upstream functions cost per turn for each thing one could sign.
fn signingCost(gpa: Allocator, io: Io, out: *Io.Writer) !void {
    var who: [participants][20]u8 = undefined;
    const fixed = try fixedPart(&who);
    try out.print("\n## Upstream hashState per turn (real package code), by what app_data holds\n", .{});
    const cases = [_]struct { []const u8, usize }{
        .{ "candidate root+event, any state size", 52 },
        .{ "message log after 1k turns", 1000 * 20 },
        .{ "message log after 100k turns", 100_000 * 20 },
        .{ "full state 4 KiB", 4 << 10 },
        .{ "full state 256 KiB", 256 << 10 },
        .{ "full state 1 MiB", 1 << 20 },
    };
    for (cases) |c| {
        const data = try gpa.alloc(u8, c[1]);
        defer gpa.free(data);
        @memset(data, 0x33);
        var ns: [50]u64 = undefined;
        for (&ns, 0..) |*x, i| {
            const t0 = Io.Timestamp.now(io, .awake);
            std.mem.doNotOptimizeAway(try signed.stateHash(gpa, fixed, i, data));
            x.* = since(io, t0);
        }
        const s = Stats.of(&ns);
        try out.print("{s:<40} p50 {d:>9.1} us  p95 {d:>9.1} us\n", .{ c[0], s.p50, s.p95 });
    }
    var ns: [20]u64 = undefined;
    for (&ns, 0..) |*x, i| {
        const h: [32]u8 = @splat(@intCast(i + 1));
        const t0 = Io.Timestamp.now(io, .awake);
        std.mem.doNotOptimizeAway(try channels.crypto.signature.signHash(h, key_a));
        x.* = since(io, t0);
    }
    const s = Stats.of(&ns);
    try out.print("{s:<40} p50 {d:>9.1} us  p95 {d:>9.1} us (same in every lane)\n", .{ "signHash", s.p50, s.p95 });
}

fn mb(n: usize) f64 {
    return @as(f64, @floatFromInt(n)) / 1e6;
}

fn demo(gpa: Allocator, io: Io, out: *Io.Writer, dir_path: []const u8) !void {
    const shape: game.Shape = .{ .log2_pages = 11 };
    const pol: ml.Policy = .{ .style = .incremental, .budget_ns = 5_000_000 };
    var dir = try Io.Dir.cwd().openDir(io, dir_path, .{});
    defer dir.close(io);
    var who: [participants][20]u8 = undefined;
    const fixed = try fixedPart(&who);
    const w: Workload = .{ .name = "", .log2_pages = 11, .turns = 600, .rounds = 2000, .tick_every = 0, .replay_samples = 0 };

    // Alice's device writes a real file; every turn is on disk before we go on.
    const file = try dir.createFile(io, "alice.match", .{});
    var alice = try MatchLog.create(gpa, io, shape, 1, pol, file);
    defer alice.deinit();
    var bob = try MatchLog.create(gpa, io, shape, 1, pol, null);
    defer bob.deinit();
    var p = std.Random.DefaultPrng.init(7);
    var durable: [600]u64 = undefined;
    for (1..601) |turn| {
        const e = event(p.random(), w, turn);
        const t0 = Io.Timestamp.now(io, .awake);
        _ = try alice.append(e, &no_sigs);
        try alice.sync();
        durable[turn - 1] = since(io, t0);
        if (turn == 417) { // Bob's modified client grants a unit 50 hit points
            bob.live[game.page_size + 4] +%= 50;
            bob.tree.?.rebuild(bob.live);
        }
        _ = try bob.append(e, &no_sigs);
    }
    file.close(io);
    const d50 = Stats.of(&durable);
    try out.print("1. 600 turns played, each fsynced: p50 {d:.0} us, p95 {d:.0} us\n", .{ d50.p50, d50.p95 });

    const bytes = try dir.readFileAlloc(io, "alice.match", gpa, .unlimited);
    defer gpa.free(bytes);
    const torn = bytes[0 .. alice.turns.items[599] + 60]; // power lost inside turn 600
    const t0 = Io.Timestamp.now(io, .awake);
    var back, const rec = try MatchLog.open(gpa, io, shape, pol, torn, null);
    defer back.deinit();
    try out.print("2. Power lost mid-write of turn 600: resumed at turn {d} in {d:.1} ms, {d} torn bytes dropped\n", .{ rec.turns, @as(f64, @floatFromInt(since(io, t0))) / 1e6, rec.dropped_bytes });
    if (rec.turns != 599) return error.LostTurns;

    const d = back.divergence(&bob).?;
    try out.print("3. Bob's result differs: first disputed turn {d}, found by exchanging {d} roots\n", .{ d.turn, d.commitments_compared });
    if (d.turn != 417) return error.WrongTurn;
    const honest = try back.receiptFor(d.turn);
    defer gpa.free(honest);
    const dispute = try gpa.dupe(u8, honest);
    defer gpa.free(dispute);
    dispute[68..100].* = bob.commitmentAt(d.turn);
    const c = try receipt.verify(gpa, shape, dispute);
    const claim = c.claim.?;
    const bob_sig = try channels.crypto.signature.signHash(try signed.commitment(gpa, fixed, claim.turn, claim.claimed, claim.event), key_b);
    // The pre-state must also be one Bob signed, or it proves nothing about him.
    const prev = back.eventAt(d.turn - 1);
    const pre_claim: receipt.Claim = .{ .turn = d.turn - 1, .event = prev, .pre_root = @splat(0), .claimed = claim.pre_root };
    const bob_pre = try channels.crypto.signature.signHash(try signed.commitment(gpa, fixed, d.turn - 1, bob.commitmentAt(d.turn - 1), prev), key_b);
    var other_event = claim;
    other_event.event.salt ^= 1;
    const pre_ok = try signed.claimSignedBy(gpa, fixed, pre_claim, bob_pre, who[1]);
    const post_ok = try signed.claimSignedBy(gpa, fixed, claim, bob_sig, who[1]);
    const not_alice = !try signed.claimSignedBy(gpa, fixed, claim, bob_sig, who[0]);
    const not_other = !try signed.claimSignedBy(gpa, fixed, other_event, bob_sig, who[1]);
    try out.print("4. {d}-byte receipt (state is {d} bytes): {s}; Bob signed the pre-state {}, signed the result {}\n   controls: rejected as Alice's signature {}, rejected for a different event {}\n", .{ dispute.len, shape.bytes(), @tagName(c.verdict), pre_ok, post_ok, not_alice, not_other });
    if (c.verdict != .wrong_result or !pre_ok or !post_ok or !not_alice or !not_other) return error.DemoFailed;
    try dir.writeFile(io, .{ .sub_path = "honest.receipt", .data = honest });
    try dir.writeFile(io, .{ .sub_path = "disputed.receipt", .data = dispute });
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.smp_allocator;
    var buffer: [4096]u8 = undefined;
    var fw = Io.File.stdout().writer(init.io, &buffer);
    const out = &fw.interface;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 3 and std.mem.eql(u8, args[1], "demo")) {
        try demo(gpa, init.io, out, args[2]);
    } else if (args.len == 2 and std.mem.eql(u8, args[1], "table")) {
        try table(gpa, init.io, out);
    } else return error.Usage;
    try out.flush();
}
