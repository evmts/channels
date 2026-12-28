const std = @import("std");
const decimal = @import("amount.zig").decimal;

// The original v1 parser is the paired reference.
fn reference(value: []const u8) !u256 {
    if (value.len == 0) return error.InvalidAmount;
    for (value) |c| {
        if (c < '0' or c > '9') return error.InvalidAmount;
    }
    return std.fmt.parseInt(u256, value, 10) catch return error.InvalidAmount;
}

const count = 1024;
const repetitions = 32;
const samples = 9;

fn measure(io: std.Io, comptime parse: anytype, inputs: []const []const u8, expected: u256) !i96 {
    var sum: u256 = 0;
    const start = std.Io.Clock.awake.now(io);
    for (0..repetitions) |_| {
        std.mem.doNotOptimizeAway(inputs.ptr);
        for (inputs) |value| sum += try parse(value);
    }
    std.mem.doNotOptimizeAway(sum);
    const ns = std.Io.Clock.awake.now(io).toNanoseconds() - start.toNanoseconds();
    if (sum != expected * repetitions) return error.WrongAmount;
    return ns;
}

fn run(io: std.Io, base: u256) !void {
    var buffers: [count][78]u8 = undefined;
    var inputs: [count][]const u8 = undefined;
    var expected: u256 = 0;
    for (&inputs, &buffers, 0..) |*input, *buf, i| {
        const n = base + i;
        input.* = try std.fmt.bufPrint(buf, "{d}", .{n});
        if (try decimal(input.*) != n or try reference(input.*) != n) return error.WrongAmount;
        expected += n;
    }
    var old: [samples]i96 = undefined;
    var current: [samples]i96 = undefined;
    for (0..samples + 2) |round| {
        const i = if (round < 2) 0 else round - 2;
        if (round % 2 == 0) {
            old[i] = try measure(io, reference, &inputs, expected);
            current[i] = try measure(io, decimal, &inputs, expected);
        } else {
            current[i] = try measure(io, decimal, &inputs, expected);
            old[i] = try measure(io, reference, &inputs, expected);
        }
    }
    std.debug.print("digits={d} parses={d} reference_ns={any} decimal_ns={any}\n", .{ inputs[0].len, count * repetitions, old, current });
    std.mem.sort(i96, &old, {}, std.sort.asc(i96));
    std.mem.sort(i96, &current, {}, std.sort.asc(i96));
    std.debug.print("median reference_ns={d} decimal_ns={d}\n", .{ old[samples / 2], current[samples / 2] });
}

pub fn main(init: std.process.Init) !void {
    try run(init.io, 1_000_000_000_000_000_000);
    try run(init.io, 1_000_000_000_000_000_000_000_000_000_000_000);
}
