//! Page commitments and single-turn receipts. Freestanding-safe (also built to WASM).
//! Hashing is std.crypto's Keccak256; nothing cryptographic is implemented here.
const std = @import("std");
const game = @import("game.zig");
const Keccak256 = std.crypto.hash.sha3.Keccak256;
const Allocator = std.mem.Allocator;
const page_size = game.page_size;

pub const Hash = [32]u8;

pub fn hashLeaf(page: *const [page_size]u8) Hash {
    var h = Keccak256.init(.{});
    h.update(&.{0});
    h.update(page);
    var out: Hash = undefined;
    h.final(&out);
    return out;
}

pub fn hashNode(l: *const Hash, r: *const Hash) Hash {
    var h = Keccak256.init(.{});
    h.update(&.{1});
    h.update(l);
    h.update(r);
    var out: Hash = undefined;
    h.final(&out);
    return out;
}

/// Heap-ordered complete tree: nodes[1] is the root, leaves start at nodes[pages].
pub const Tree = struct {
    nodes: []Hash,

    pub fn init(gpa: Allocator, state: []const u8) !Tree {
        const t: Tree = .{ .nodes = try gpa.alloc(Hash, state.len / page_size * 2) };
        t.rebuild(state);
        return t;
    }
    pub fn deinit(t: Tree, gpa: Allocator) void {
        gpa.free(t.nodes);
    }
    pub fn rebuild(t: Tree, state: []const u8) void {
        const n = t.nodes.len / 2;
        for (0..n) |i| t.nodes[n + i] = hashLeaf(state[i * page_size ..][0..page_size]);
        var i = n;
        while (i > 1) {
            i -= 1;
            t.nodes[i] = hashNode(&t.nodes[2 * i], &t.nodes[2 * i + 1]);
        }
    }
    /// `dirty`: ascending unique page numbers. Used as scratch and clobbered.
    pub fn update(t: Tree, state: []const u8, dirty: []u32) void {
        const n = t.nodes.len / 2;
        for (dirty) |*d| {
            t.nodes[n + d.*] = hashLeaf(state[@as(usize, d.*) * page_size ..][0..page_size]);
            d.* += @intCast(n);
        }
        var level = dirty;
        while (level.len > 0 and level[0] > 1) {
            var k: usize = 0;
            for (level) |i| {
                const p = i / 2;
                if (k > 0 and level[k - 1] == p) continue;
                t.nodes[p] = hashNode(&t.nodes[2 * p], &t.nodes[2 * p + 1]);
                level[k] = p;
                k += 1;
            }
            level = level[0..k];
        }
    }
    pub fn root(t: Tree) Hash {
        return t.nodes[1];
    }
};

/// Live accessor: remembers which pages a step read or wrote.
pub const TrackMem = struct {
    bytes: []u8,
    touched: *std.DynamicBitSetUnmanaged,
    written: *std.DynamicBitSetUnmanaged,

    fn mark(set: *std.DynamicBitSetUnmanaged, at: usize, len: usize) void {
        var p = at / page_size;
        while (p <= (at + len - 1) / page_size) : (p += 1) set.set(p);
    }
    pub fn read(m: TrackMem, at: usize, out: []u8) !void {
        mark(m.touched, at, out.len);
        @memcpy(out, m.bytes[at..][0..out.len]);
    }
    pub fn write(m: TrackMem, at: usize, in: []const u8) !void {
        mark(m.touched, at, in.len);
        mark(m.written, at, in.len);
        @memcpy(m.bytes[at..][0..in.len], in);
    }
};

/// Verifier accessor: only the pages carried by the receipt exist.
const WitnessMem = struct {
    index: []const u32,
    pages: []u8,

    fn slot(m: WitnessMem, page: usize) !usize {
        var lo: usize = 0;
        var hi = m.index.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (m.index[mid] < page) lo = mid + 1 else hi = mid;
        }
        if (lo == m.index.len or m.index[lo] != page) return error.MissingPage;
        return lo;
    }
    pub fn read(m: WitnessMem, at: usize, out: []u8) !void {
        for (out, at..) |*b, a| b.* = m.pages[try m.slot(a / page_size) * page_size + a % page_size];
    }
    pub fn write(m: WitnessMem, at: usize, in: []const u8) !void {
        for (in, at..) |b, a| m.pages[try m.slot(a / page_size) * page_size + a % page_size] = b;
    }
};

const magic = "TRN1".*;
pub const header_size = 4 + 4 + 8 + game.event_size + 32 + 32 + 4;

/// Build the receipt for one turn. `state` holds the pre-state and is advanced.
pub fn build(gpa: Allocator, shape: game.Shape, state: []u8, turn: u64, event: game.Event, claimed: Hash) ![]u8 {
    const n = shape.pages();
    const tree = try Tree.init(gpa, state);
    defer tree.deinit(gpa);
    const before = try gpa.dupe(u8, state);
    defer gpa.free(before);
    var touched = try std.DynamicBitSetUnmanaged.initEmpty(gpa, n);
    defer touched.deinit(gpa);
    var written = try std.DynamicBitSetUnmanaged.initEmpty(gpa, n);
    defer written.deinit(gpa);
    try game.step(shape, TrackMem{ .bytes = state, .touched = &touched, .written = &written }, event);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, &magic);
    try appendInt(gpa, &out, u32, shape.log2_pages);
    try appendInt(gpa, &out, u64, turn);
    try out.appendSlice(gpa, &event.encode());
    try out.appendSlice(gpa, &tree.root());
    try out.appendSlice(gpa, &claimed);
    const count = touched.count();
    try appendInt(gpa, &out, u32, @intCast(count));

    const level = try gpa.alloc(u32, count);
    defer gpa.free(level);
    var it = touched.iterator(.{});
    for (level) |*slot| {
        slot.* = @intCast(it.next().?);
        try appendInt(gpa, &out, u32, slot.*);
    }
    for (level) |p| try out.appendSlice(gpa, before[@as(usize, p) * page_size ..][0..page_size]);
    // Sibling hashes, bottom-up, left-to-right, omitting any the verifier derives.
    for (level) |*p| p.* += @intCast(n);
    var cur = level;
    while (cur[0] > 1) {
        var k: usize = 0;
        var i: usize = 0;
        while (i < cur.len) {
            const x = cur[i];
            if (x & 1 == 0 and i + 1 < cur.len and cur[i + 1] == x + 1) {
                i += 2;
            } else {
                try out.appendSlice(gpa, &tree.nodes[x ^ 1]);
                i += 1;
            }
            cur[k] = x / 2;
            k += 1;
        }
        cur = cur[0..k];
    }
    return out.toOwnedSlice(gpa);
}

fn appendInt(gpa: Allocator, out: *std.ArrayList(u8), comptime T: type, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try out.appendSlice(gpa, &b);
}

pub const Verdict = enum(i32) {
    /// The rules, applied to the committed pre-state, give exactly the claimed root.
    valid = 1,
    /// Well-formed receipt, but the claimed root is not what the rules give.
    wrong_result = 0,
    /// Not evidence of anything: bad encoding, or pages do not match the pre-root.
    malformed = -1,
};

pub const Claim = struct { turn: u64, event: game.Event, pre_root: Hash, claimed: Hash };
pub const Checked = struct { verdict: Verdict, claim: ?Claim = null, computed: Hash = @splat(0) };

/// Needs only the receipt: no log, no state, no network. Never trusts lengths.
/// The caller must separately check that the peers signed pre_root and claimed.
pub fn verify(gpa: Allocator, expected: game.Shape, r: []const u8) error{OutOfMemory}!Checked {
    const bad: Checked = .{ .verdict = .malformed };
    if (r.len < header_size or !std.mem.eql(u8, r[0..4], &magic)) return bad;
    if (std.mem.readInt(u32, r[4..8], .little) != expected.log2_pages) return bad;
    const claim: Claim = .{
        .turn = std.mem.readInt(u64, r[8..16], .little),
        .event = .decode(r[16..36]),
        .pre_root = r[36..68].*,
        .claimed = r[68..100].*,
    };
    // Encoding must be canonical, so a signed event maps to one byte string.
    if (!std.mem.eql(u8, r[16..36], &claim.event.encode())) return bad;
    const count = std.mem.readInt(u32, r[100..104], .little);
    const n = expected.pages();
    if (count == 0 or count > n) return bad;
    const c: usize = count;
    if (r.len < header_size + c * (4 + page_size)) return bad;

    const index = try gpa.alloc(u32, c);
    defer gpa.free(index);
    for (index, 0..) |*x, i| {
        x.* = std.mem.readInt(u32, r[header_size + i * 4 ..][0..4], .little);
        if (x.* >= n or (i > 0 and x.* <= index[i - 1])) return bad;
    }
    const pages = try gpa.dupe(u8, r[header_size + c * 4 ..][0 .. c * page_size]);
    defer gpa.free(pages);
    const siblings = r[header_size + c * (4 + page_size) ..];

    const pre = try fold(gpa, n, index, pages, siblings) orelse return bad;
    if (!std.mem.eql(u8, &pre, &claim.pre_root)) return bad;
    game.step(expected, WitnessMem{ .index = index, .pages = pages }, claim.event) catch return bad;
    if (index[0] != 0 or game.turnOf(pages[0..page_size]) != claim.turn) return bad;
    const post = (try fold(gpa, n, index, pages, siblings)).?;
    return .{
        .verdict = if (std.mem.eql(u8, &post, &claim.claimed)) .valid else .wrong_result,
        .claim = claim,
        .computed = post,
    };
}

/// Root from the given pages plus sibling hashes; null unless siblings fit exactly.
fn fold(gpa: Allocator, n: usize, index: []const u32, pages: []const u8, siblings: []const u8) !?Hash {
    const at = try gpa.alloc(u32, index.len);
    defer gpa.free(at);
    const hs = try gpa.alloc(Hash, index.len);
    defer gpa.free(hs);
    for (index, at, hs, 0..) |p, *a, *h, i| {
        a.* = p + @as(u32, @intCast(n));
        h.* = hashLeaf(pages[i * page_size ..][0..page_size]);
    }
    var used: usize = 0;
    var len = index.len;
    while (at[0] > 1) {
        var k: usize = 0;
        var i: usize = 0;
        while (i < len) : (k += 1) {
            const x = at[i];
            if (x & 1 == 0 and i + 1 < len and at[i + 1] == x + 1) {
                hs[k] = hashNode(&hs[i], &hs[i + 1]);
                i += 2;
            } else {
                if (siblings.len < used + 32) return null;
                const s = siblings[used..][0..32];
                used += 32;
                hs[k] = if (x & 1 == 0) hashNode(&hs[i], s) else hashNode(s, &hs[i]);
                i += 1;
            }
            at[k] = x / 2;
        }
        len = k;
    }
    if (used != siblings.len) return null;
    return hs[0];
}
