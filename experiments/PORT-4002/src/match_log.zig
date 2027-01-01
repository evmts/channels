//! Append-only match log that can be opened at any turn.
//!
//! One implementation hosts both sides of the comparison so framing, checksums,
//! file IO and replay are identical:
//!   .full        ADR-0001 hybrid: whole-state snapshots + event replay
//!   .incremental candidate: only pages changed since the last checkpoint, plus a
//!                per-turn Merkle root of the derived state
//! Events stay the source of truth. Checkpoints are a cache; dropping them all
//! changes speed, never results.
const std = @import("std");
const game = @import("game.zig");
const receipt = @import("receipt.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Hash = receipt.Hash;
const page_size = game.page_size;

pub const signatures_size = 130; // two 65-byte upstream signatures, opaque here
const Kind = enum(u8) { turn = 1, pages = 2, full = 3 };
const frame_header = 9; // len u32, crc u32, kind u8
const turn_payload = 8 + game.event_size + 32 + signatures_size;

pub const Policy = struct {
    style: enum { full, incremental },
    /// Checkpoint after this many turns.
    every: u64 = std.math.maxInt(u64),
    /// Checkpoint once replaying since the last one would cost this long.
    budget_ns: u64 = std.math.maxInt(u64),
};

const Version = struct { turn: u64, at: u64 };

pub const Recovery = struct { turns: u64, dropped_bytes: u64 };

pub const MatchLog = struct {
    gpa: Allocator,
    io: Io,
    shape: game.Shape,
    policy: Policy,
    file: ?Io.File,
    data: std.ArrayList(u8) = .empty,
    turns: std.ArrayList(u64) = .empty, // turns[t-1] = payload offset
    checkpoints: std.ArrayList(Version) = .empty,
    versions: []std.ArrayList(Version),
    live: []u8,
    tree: ?receipt.Tree,
    head: Hash,
    touched: std.DynamicBitSetUnmanaged,
    written: std.DynamicBitSetUnmanaged,
    unsaved: std.DynamicBitSetUnmanaged,
    dirty: std.ArrayList(u32) = .empty,
    debt_ns: u64 = 0,
    since: u64 = 0,

    fn bare(gpa: Allocator, io: Io, shape: game.Shape, policy: Policy, file: ?Io.File) !MatchLog {
        const n = shape.pages();
        const versions = try gpa.alloc(std.ArrayList(Version), n);
        @memset(versions, .empty);
        return .{
            .gpa = gpa,
            .io = io,
            .shape = shape,
            .policy = policy,
            .file = file,
            .versions = versions,
            .live = try gpa.alloc(u8, shape.bytes()),
            .tree = null,
            .head = @splat(0),
            .touched = try .initEmpty(gpa, n),
            .written = try .initEmpty(gpa, n),
            .unsaved = try .initEmpty(gpa, n),
        };
    }

    pub fn create(gpa: Allocator, io: Io, shape: game.Shape, seed: u64, policy: Policy, file: ?Io.File) !MatchLog {
        var l = try bare(gpa, io, shape, policy, file);
        errdefer l.deinit();
        game.genesis(shape, seed, l.live);
        if (policy.style == .incremental) l.tree = try .init(gpa, l.live);
        l.head = if (l.tree) |t| t.root() else l.head;
        try l.checkpointFull(0);
        return l;
    }

    pub fn deinit(l: *MatchLog) void {
        const gpa = l.gpa;
        l.data.deinit(gpa);
        l.turns.deinit(gpa);
        l.checkpoints.deinit(gpa);
        for (l.versions) |*v| v.deinit(gpa);
        gpa.free(l.versions);
        gpa.free(l.live);
        if (l.tree) |t| t.deinit(gpa);
        l.touched.deinit(gpa);
        l.written.deinit(gpa);
        l.unsaved.deinit(gpa);
        l.dirty.deinit(gpa);
    }

    pub fn len(l: *const MatchLog) u64 {
        return l.turns.items.len;
    }

    // ---- writing ----

    /// Apply one event and return the commitment the peers sign for this turn.
    /// With a file the turn has reached the OS on return; call sync() for the disk.
    pub fn append(l: *MatchLog, event: game.Event, signatures: *const [signatures_size]u8) !Hash {
        const t0 = Io.Timestamp.now(l.io, .awake);
        if (l.tree) |tree| {
            l.touched.unsetAll();
            l.written.unsetAll();
            try game.step(l.shape, receipt.TrackMem{ .bytes = l.live, .touched = &l.touched, .written = &l.written }, event);
            l.debt_ns +|= @intCast(t0.untilNow(l.io, .awake).toNanoseconds());
            l.unsaved.setUnion(l.written);
            try collect(l.gpa, &l.dirty, &l.written);
            tree.update(l.live, l.dirty.items);
            l.head = tree.root();
        } else {
            try game.step(l.shape, game.FlatMem{ .bytes = l.live }, event);
            l.debt_ns +|= @intCast(t0.untilNow(l.io, .awake).toNanoseconds());
            l.head = chain(l.head, event);
        }
        const turn = l.len() + 1;
        const at = try l.beginFrame(turn_payload);
        const p = l.data.items[at..][0..turn_payload];
        std.mem.writeInt(u64, p[0..8], turn, .little);
        p[8..28].* = event.encode();
        p[28..60].* = l.head;
        p[60..].* = signatures.*;
        try l.endFrame(at, .turn);
        try l.turns.append(l.gpa, at);
        l.since += 1;
        if (l.since >= l.policy.every or l.debt_ns >= l.policy.budget_ns) switch (l.policy.style) {
            .full => try l.checkpointFull(turn),
            .incremental => try l.checkpointPages(turn),
        };
        return l.head;
    }

    pub fn sync(l: *MatchLog) !void {
        if (l.file) |f| try f.sync(l.io);
    }

    fn beginFrame(l: *MatchLog, size: usize) !usize {
        const start = l.data.items.len;
        _ = try l.data.addManyAsSlice(l.gpa, frame_header + size);
        return start + frame_header;
    }

    fn endFrame(l: *MatchLog, at: usize, kind: Kind) !void {
        const f = l.data.items[at - frame_header ..];
        std.mem.writeInt(u32, f[0..4], @intCast(f.len - frame_header), .little);
        f[8] = @backingInt(kind);
        std.mem.writeInt(u32, f[4..8], frameCrc(f), .little);
        if (l.file) |file| try file.writeStreamingAll(l.io, f);
    }

    fn checkpointFull(l: *MatchLog, turn: u64) !void {
        const at = try l.beginFrame(8 + l.live.len);
        std.mem.writeInt(u64, l.data.items[at..][0..8], turn, .little);
        @memcpy(l.data.items[at + 8 ..], l.live);
        try l.endFrame(at, .full);
        try l.indexCheckpoint(at, .full);
    }

    fn checkpointPages(l: *MatchLog, turn: u64) !void {
        try collect(l.gpa, &l.dirty, &l.unsaved);
        const n = l.dirty.items.len;
        const at = try l.beginFrame(8 + n * (4 + page_size));
        std.mem.writeInt(u64, l.data.items[at..][0..8], turn, .little);
        for (l.dirty.items, 0..) |pg, i| {
            const rec = l.data.items[at + 8 + i * (4 + page_size) ..][0 .. 4 + page_size];
            std.mem.writeInt(u32, rec[0..4], pg, .little);
            @memcpy(rec[4..], l.live[@as(usize, pg) * page_size ..][0..page_size]);
        }
        try l.endFrame(at, .pages);
        try l.indexCheckpoint(at, .pages);
    }

    fn indexCheckpoint(l: *MatchLog, at: usize, kind: Kind) !void {
        const p = l.payload(at);
        const turn = std.mem.readInt(u64, p[0..8], .little);
        try l.checkpoints.append(l.gpa, .{ .turn = turn, .at = at });
        if (l.policy.style == .incremental) {
            if (kind == .full) {
                for (l.versions, 0..) |*v, i| try v.append(l.gpa, .{ .turn = turn, .at = at + 8 + i * page_size });
            } else {
                var o: usize = 8;
                while (o < p.len) : (o += 4 + page_size) {
                    const pg = std.mem.readInt(u32, p[o..][0..4], .little);
                    if (pg >= l.versions.len) return error.Corrupt;
                    try l.versions[pg].append(l.gpa, .{ .turn = turn, .at = at + o + 4 });
                }
            }
        }
        l.unsaved.unsetAll();
        l.debt_ns = 0;
        l.since = 0;
    }

    fn payload(l: *const MatchLog, at: usize) []const u8 {
        return l.data.items[at..][0..std.mem.readInt(u32, l.data.items[at - frame_header ..][0..4], .little)];
    }

    // ---- reading ----

    pub fn eventAt(l: *const MatchLog, turn: u64) game.Event {
        return .decode(l.data.items[l.turns.items[turn - 1] + 8 ..][0..game.event_size]);
    }

    pub fn commitmentAt(l: *const MatchLog, turn: u64) Hash {
        return l.data.items[l.turns.items[turn - 1] + 28 ..][0..32].*;
    }

    /// Turn of the newest checkpoint at or before `turn`.
    pub fn checkpointBefore(l: *const MatchLog, turn: u64) Version {
        return l.checkpoints.items[newest(l.checkpoints.items, turn)];
    }

    /// Write the exact state after `turn` (0 = genesis) into `out`.
    pub fn seek(l: *const MatchLog, turn: u64, out: []u8) !void {
        if (turn > l.len()) return error.NoSuchTurn;
        const cp = l.checkpointBefore(turn);
        switch (l.policy.style) {
            .full => @memcpy(out, l.data.items[cp.at + 8 ..][0..out.len]),
            .incremental => for (l.versions, 0..) |v, i| {
                const at = v.items[newest(v.items, cp.turn)].at;
                @memcpy(out[i * page_size ..][0..page_size], l.data.items[at..][0..page_size]);
            },
        }
        var t = cp.turn;
        while (t < turn) {
            t += 1;
            try game.step(l.shape, game.FlatMem{ .bytes = out }, l.eventAt(t));
        }
    }

    /// seek() plus proof that the result matches the root recorded for that turn.
    pub fn seekChecked(l: *const MatchLog, turn: u64, out: []u8) !void {
        try l.seek(turn, out);
        if (turn == 0) return;
        const t = try receipt.Tree.init(l.gpa, out);
        defer t.deinit(l.gpa);
        if (!std.mem.eql(u8, &t.root(), &l.commitmentAt(turn))) return error.RootMismatch;
    }

    /// Self-contained evidence for one turn (incremental logs only).
    pub fn receiptFor(l: *const MatchLog, turn: u64) ![]u8 {
        std.debug.assert(l.tree != null);
        if (turn == 0 or turn > l.len()) return error.NoSuchTurn;
        const state = try l.gpa.alloc(u8, l.shape.bytes());
        defer l.gpa.free(state);
        try l.seek(turn - 1, state);
        return receipt.build(l.gpa, l.shape, state, turn, l.eventAt(turn), l.commitmentAt(turn));
    }

    pub const Divergence = struct { turn: u64, commitments_compared: u32 };

    /// First-disagreement boundary: peers agree on turn-1 and disagree on turn.
    /// Only log2(turns) commitments need to cross the network.
    pub fn divergence(a: *const MatchLog, b: *const MatchLog) ?Divergence {
        const end = @min(a.len(), b.len());
        if (end == 0) return null;
        const same = struct {
            fn f(x: *const MatchLog, y: *const MatchLog, t: u64) bool {
                return std.mem.eql(u8, &x.commitmentAt(t), &y.commitmentAt(t));
            }
        }.f;
        if (same(a, b, end)) return null;
        var n: u32 = 1;
        var lo: u64 = 0; // agreed (shared genesis)
        var hi = end; // disagreed
        while (hi - lo > 1) : (n += 1) {
            const mid = lo + (hi - lo) / 2;
            if (same(a, b, mid)) lo = mid else hi = mid;
        }
        return .{ .turn = hi, .commitments_compared = n };
    }

    // ---- recovery ----

    /// Reopen from bytes left by a crashed process. A torn final frame is dropped;
    /// damage before intact frames is reported, never silently truncated.
    pub fn open(gpa: Allocator, io: Io, shape: game.Shape, policy: Policy, bytes: []const u8, file: ?Io.File) !struct { MatchLog, Recovery } {
        var l = try bare(gpa, io, shape, policy, file);
        errdefer l.deinit();
        try l.data.appendSlice(gpa, bytes);
        var pos: usize = 0;
        while (validFrame(bytes[pos..])) |size| : (pos += size) {
            const at = pos + frame_header;
            switch (@as(Kind, @fromBackingInt(bytes[pos + 8]))) {
                .turn => {
                    if (size != frame_header + turn_payload or std.mem.readInt(u64, bytes[at..][0..8], .little) != l.len() + 1)
                        return error.Corrupt;
                    try l.turns.append(gpa, at);
                },
                .full => {
                    if (size != frame_header + 8 + shape.bytes()) return error.WrongShape;
                    try l.indexCheckpoint(at, .full);
                },
                .pages => {
                    if (policy.style == .full or (size - frame_header - 8) % (4 + page_size) != 0) return error.Corrupt;
                    try l.indexCheckpoint(at, .pages);
                },
            }
        }
        for (pos..bytes.len) |q| if (validFrame(bytes[q..]) != null) return error.Corrupt;
        if (l.checkpoints.items.len == 0) return error.Corrupt;
        l.data.shrinkRetainingCapacity(pos);
        try l.seek(l.len(), l.live);
        if (policy.style == .incremental) {
            l.tree = try .init(gpa, l.live);
            l.head = l.tree.?.root();
            if (l.len() > 0 and !std.mem.eql(u8, &l.head, &l.commitmentAt(l.len()))) return error.RootMismatch;
            // Everything replayed past the checkpoint is not in it yet.
            const cp = l.checkpointBefore(l.len());
            const base = try gpa.alloc(u8, shape.bytes());
            defer gpa.free(base);
            try l.seek(cp.turn, base);
            for (0..shape.pages()) |i| {
                const r = i * page_size;
                if (!std.mem.eql(u8, base[r..][0..page_size], l.live[r..][0..page_size])) l.unsaved.set(i);
            }
            l.since = l.len() - cp.turn;
        } else if (l.len() > 0) l.head = l.commitmentAt(l.len());
        return .{ l, .{ .turns = l.len(), .dropped_bytes = bytes.len - pos } };
    }
};

fn validFrame(b: []const u8) ?usize {
    if (b.len < frame_header or b[8] < 1 or b[8] > 3) return null;
    const n = std.mem.readInt(u32, b[0..4], .little);
    if (n < 8 or n > b.len - frame_header) return null;
    const f = b[0 .. frame_header + n];
    return if (frameCrc(f) == std.mem.readInt(u32, b[4..8], .little)) f.len else null;
}

fn frameCrc(f: []const u8) u32 {
    var c = std.hash.Crc32.init();
    c.update(f[0..4]);
    c.update(f[8..]);
    return c.final();
}

/// Event-log commitment for the snapshot baseline: constant cost, but it commits
/// to inputs only, so a wrong derived state is invisible in it.
pub fn chain(prev: Hash, event: game.Event) Hash {
    var h = std.crypto.hash.sha3.Keccak256.init(.{});
    h.update(&prev);
    h.update(&event.encode());
    var out: Hash = undefined;
    h.final(&out);
    return out;
}

/// Index of the last version with turn <= t; the genesis entry guarantees one.
fn newest(v: []const Version, t: u64) usize {
    var lo: usize = 0;
    var hi = v.len;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (v[mid].turn <= t) lo = mid else hi = mid;
    }
    return lo;
}

fn collect(gpa: Allocator, out: *std.ArrayList(u32), set: *const std.DynamicBitSetUnmanaged) !void {
    out.clearRetainingCapacity();
    var it = set.iterator(.{});
    while (it.next()) |i| try out.append(gpa, @intCast(i));
}
