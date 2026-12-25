//! Original deterministic toy application used as the channel's state-transition
//! function. State is a flat byte image so any accessor (flat, tracked, witness)
//! can host the same rules. No floats, no allocation, no clock: pure f(state, event).
const std = @import("std");

pub const page_size = 128;
pub const event_size = 20;
const unit_size = 32;

pub const Op = enum(u8) { move = 0, attack = 1, tick = 2, _ };

pub const Event = struct {
    op: Op,
    dx: i8 = 0,
    dy: i8 = 0,
    actor: u32 = 0,
    target: u32 = 0,
    /// Simulation length of an attack. This is the CPU cost knob of the workload.
    rounds: u32 = 0,
    salt: u32 = 0,

    pub fn encode(e: Event) [event_size]u8 {
        var b: [event_size]u8 = @splat(0);
        b[0] = @backingInt(e.op);
        b[1] = @bitCast(e.dx);
        b[2] = @bitCast(e.dy);
        std.mem.writeInt(u32, b[4..8], e.actor, .little);
        std.mem.writeInt(u32, b[8..12], e.target, .little);
        std.mem.writeInt(u32, b[12..16], e.rounds, .little);
        std.mem.writeInt(u32, b[16..20], e.salt, .little);
        return b;
    }

    pub fn decode(b: *const [event_size]u8) Event {
        return .{
            .op = @fromBackingInt(b[0]),
            .dx = @bitCast(b[1]),
            .dy = @bitCast(b[2]),
            .actor = std.mem.readInt(u32, b[4..8], .little),
            .target = std.mem.readInt(u32, b[8..12], .little),
            .rounds = std.mem.readInt(u32, b[12..16], .little),
            .salt = std.mem.readInt(u32, b[16..20], .little),
        };
    }
};

/// Geometry derived only from the page count (a power of two, >= 8 pages).
pub const Shape = struct {
    log2_pages: u5,

    pub fn pages(s: Shape) usize {
        return @as(usize, 1) << s.log2_pages;
    }
    pub fn bytes(s: Shape) usize {
        return s.pages() * page_size;
    }
    /// Page 0 is the header; units fill the rest of the first quarter.
    pub fn units(s: Shape) u32 {
        return @intCast((s.bytes() / 4 - page_size) / unit_size);
    }
    fn mapBits(s: Shape) u5 {
        return s.log2_pages + 6; // terrain = second half, one byte per tile
    }
    fn width(s: Shape) u32 {
        return @as(u32, 1) << (s.mapBits() / 2);
    }
    fn height(s: Shape) u32 {
        return @as(u32, 1) << (s.mapBits() - s.mapBits() / 2);
    }
    fn tileAddr(s: Shape, x: u32, y: u32) usize {
        return s.bytes() / 2 + @as(usize, y % s.height()) * s.width() + (x % s.width());
    }
};

const Unit = struct {
    x: u16,
    y: u16,
    hp: u32,
    xp: u32,
    cooldown: u32,
    rest: [16]u8,

    fn addr(i: u32) usize {
        return page_size + @as(usize, i) * unit_size;
    }
    fn load(mem: anytype, i: u32) !Unit {
        var b: [unit_size]u8 = undefined;
        try mem.read(addr(i), &b);
        return .{
            .x = std.mem.readInt(u16, b[0..2], .little),
            .y = std.mem.readInt(u16, b[2..4], .little),
            .hp = std.mem.readInt(u32, b[4..8], .little),
            .xp = std.mem.readInt(u32, b[8..12], .little),
            .cooldown = std.mem.readInt(u32, b[12..16], .little),
            .rest = b[16..32].*,
        };
    }
    fn store(u: Unit, mem: anytype, i: u32) !void {
        var b: [unit_size]u8 = undefined;
        std.mem.writeInt(u16, b[0..2], u.x, .little);
        std.mem.writeInt(u16, b[2..4], u.y, .little);
        std.mem.writeInt(u32, b[4..8], u.hp, .little);
        std.mem.writeInt(u32, b[8..12], u.xp, .little);
        std.mem.writeInt(u32, b[12..16], u.cooldown, .little);
        b[16..32].* = u.rest;
        try mem.write(addr(i), &b);
    }
};

pub fn mix(x: u64) u64 {
    var z = x +% 0x9E3779B97F4A7C15;
    z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
    z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
    return z ^ (z >> 31);
}

pub fn genesis(shape: Shape, seed: u64, out: []u8) void {
    std.debug.assert(out.len == shape.bytes());
    @memset(out, 0);
    std.mem.writeInt(u64, out[8..16], seed, .little);
    var i: u32 = 0;
    while (i < shape.units()) : (i += 1) {
        const r = mix(seed ^ i);
        const b = out[Unit.addr(i)..][0..unit_size];
        std.mem.writeInt(u16, b[0..2], @intCast(r % shape.width()), .little);
        std.mem.writeInt(u16, b[2..4], @intCast((r >> 20) % shape.height()), .little);
        std.mem.writeInt(u32, b[4..8], 100, .little);
        std.mem.writeInt(u64, b[16..24], mix(r), .little);
    }
    for (out[shape.bytes() / 2 ..], 0..) |*t, k| t.* = @truncate(mix(seed +% 7 +% k) % 9);
}

pub fn turnOf(header: *const [page_size]u8) u64 {
    return std.mem.readInt(u64, header[0..8], .little);
}

/// The rules. Total over every possible Event value, so a replica never has to
/// guess how a peer handled an odd input. Errors only come from the accessor.
pub fn step(shape: Shape, mem: anytype, e: Event) !void {
    var h: [16]u8 = undefined;
    try mem.read(0, &h);
    const turn = std.mem.readInt(u64, h[0..8], .little) +% 1;
    var rng = std.mem.readInt(u64, h[8..16], .little);
    const n = shape.units();

    switch (e.op) {
        .move => {
            const a = e.actor % n;
            var u = try Unit.load(mem, a);
            const nx = (@as(u32, u.x) +% @as(u32, @bitCast(@as(i32, e.dx)))) % shape.width();
            const ny = (@as(u32, u.y) +% @as(u32, @bitCast(@as(i32, e.dy)))) % shape.height();
            var tile: [1]u8 = undefined;
            try mem.read(shape.tileAddr(nx, ny), &tile);
            u.x = @intCast(nx);
            u.y = @intCast(ny);
            u.cooldown = tile[0];
            try u.store(mem, a);
        },
        .attack => {
            const a = e.actor % n;
            const t = e.target % n;
            var att = try Unit.load(mem, a);
            // Local 8x8 terrain window: row-major, so it spans several pages.
            var patch: [64]u8 = undefined;
            for (0..8) |r| {
                const row = shape.tileAddr(att.x & ~@as(u16, 7), att.y +% @as(u32, @intCast(r)));
                try mem.read(row, patch[r * 8 ..][0..8]);
            }
            // Fixed-point projectile bouncing over the window.
            var px: u32 = @truncate(rng);
            var py: u32 = e.salt;
            var vx: u32 = @truncate(rng >> 32);
            var vy: u32 = e.salt *% 0x9E3779B1;
            var damage: u32 = 0;
            for (0..e.rounds) |_| {
                px +%= vx;
                py +%= vy;
                const c: u32 = patch[(py >> 29) * 8 + (px >> 29)];
                vx = (vx ^ (c *% 0x85EBCA6B)) +% (vy >> 3);
                vy = std.math.rotl(u32, vy, 5) +% c;
                damage +%= c;
            }
            damage = damage % 20 + 1;
            att.xp +%= damage;
            att.cooldown = 3;
            try att.store(mem, a);
            var def = try Unit.load(mem, t); // after store: self-target is well defined
            def.hp = if (def.hp > damage) def.hp - damage else 100;
            try def.store(mem, t);
            rng ^= damage;
        },
        .tick => {
            var i: u32 = 0;
            while (i < n) : (i += 1) {
                var u = try Unit.load(mem, i);
                u.cooldown -|= 1;
                u.hp = @min(u.hp +% 1, 200);
                u.xp +%= 1;
                try u.store(mem, i);
            }
        },
        _ => {}, // unknown op is a defined no-op turn
    }
    std.mem.writeInt(u64, h[0..8], turn, .little);
    std.mem.writeInt(u64, h[8..16], mix(rng ^ e.salt), .little);
    try mem.write(0, &h);
}

pub const FlatMem = struct {
    bytes: []u8,
    pub inline fn read(m: FlatMem, at: usize, out: []u8) !void {
        @memcpy(out, m.bytes[at..][0..out.len]);
    }
    pub inline fn write(m: FlatMem, at: usize, in: []const u8) !void {
        @memcpy(m.bytes[at..][0..in.len], in);
    }
};
