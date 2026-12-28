const std = @import("std");
const testing = std.testing;
const types = @import("types.zig");
const channel_id = @import("channel_id.zig");

const Address = types.Address;
const FixedPart = types.FixedPart;
const ChannelId = types.ChannelId;

// Test helpers
fn makeAddress(seed: u8) Address {
    return @as([20]u8, @splat(seed));
}

test "channelId - deterministic for same FixedPart" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    // Create participants
    const participants = try allocator.alloc(Address, 2);
    defer allocator.free(participants);
    participants[0] = makeAddress(0xAA);
    participants[1] = makeAddress(0xBB);

    const fixed = FixedPart{
        .participants = participants,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    // Generate ID multiple times
    const id1 = try channel_id.channelId(fixed, allocator);
    const id2 = try channel_id.channelId(fixed, allocator);
    const id3 = try channel_id.channelId(fixed, allocator);

    // All should be identical
    try testing.expectEqualSlices(u8, &id1, &id2);
    try testing.expectEqualSlices(u8, &id2, &id3);
}

test "channelId - different FixedParts produce different IDs" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    // Fixed Part 1
    const participants1 = try allocator.alloc(Address, 2);
    defer allocator.free(participants1);
    participants1[0] = makeAddress(0xAA);
    participants1[1] = makeAddress(0xBB);

    const fixed1 = FixedPart{
        .participants = participants1,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    // Fixed Part 2 - different nonce
    const participants2 = try allocator.alloc(Address, 2);
    defer allocator.free(participants2);
    participants2[0] = makeAddress(0xAA);
    participants2[1] = makeAddress(0xBB);

    const fixed2 = FixedPart{
        .participants = participants2,
        .channel_nonce = 43, // Different nonce
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    const id1 = try channel_id.channelId(fixed1, allocator);
    const id2 = try channel_id.channelId(fixed2, allocator);

    // Should be different
    try testing.expect(!std.mem.eql(u8, &id1, &id2));
}

test "channelId - different participant order produces different IDs" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    // Participants in order A, B
    const participants1 = try allocator.alloc(Address, 2);
    defer allocator.free(participants1);
    participants1[0] = makeAddress(0xAA);
    participants1[1] = makeAddress(0xBB);

    const fixed1 = FixedPart{
        .participants = participants1,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    // Participants in order B, A
    const participants2 = try allocator.alloc(Address, 2);
    defer allocator.free(participants2);
    participants2[0] = makeAddress(0xBB);
    participants2[1] = makeAddress(0xAA);

    const fixed2 = FixedPart{
        .participants = participants2,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    const id1 = try channel_id.channelId(fixed1, allocator);
    const id2 = try channel_id.channelId(fixed2, allocator);

    // Order matters - should be different
    try testing.expect(!std.mem.eql(u8, &id1, &id2));
}

test "channelId - works with single participant" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    const participants = try allocator.alloc(Address, 1);
    defer allocator.free(participants);
    participants[0] = makeAddress(0xAA);

    const fixed = FixedPart{
        .participants = participants,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    const id = try channel_id.channelId(fixed, allocator);

    // Should produce valid 32-byte hash
    try testing.expect(id.len == 32);
}

test "channelId - works with many participants" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    const participants = try allocator.alloc(Address, 10);
    defer allocator.free(participants);
    for (participants, 0..) |*p, i| {
        p.* = makeAddress(@intCast(i));
    }

    const fixed = FixedPart{
        .participants = participants,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    const id = try channel_id.channelId(fixed, allocator);

    // Should produce valid 32-byte hash
    try testing.expect(id.len == 32);
}

test "channelId - different app_definition produces different IDs" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    const participants1 = try allocator.alloc(Address, 2);
    defer allocator.free(participants1);
    participants1[0] = makeAddress(0xAA);
    participants1[1] = makeAddress(0xBB);

    const fixed1 = FixedPart{
        .participants = participants1,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    const participants2 = try allocator.alloc(Address, 2);
    defer allocator.free(participants2);
    participants2[0] = makeAddress(0xAA);
    participants2[1] = makeAddress(0xBB);

    const fixed2 = FixedPart{
        .participants = participants2,
        .channel_nonce = 42,
        .app_definition = makeAddress(0xFF), // Different app
        .challenge_duration = 86400,
    };

    const id1 = try channel_id.channelId(fixed1, allocator);
    const id2 = try channel_id.channelId(fixed2, allocator);

    try testing.expect(!std.mem.eql(u8, &id1, &id2));
}

test "channelId - different challenge_duration produces different IDs" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    const participants1 = try allocator.alloc(Address, 2);
    defer allocator.free(participants1);
    participants1[0] = makeAddress(0xAA);
    participants1[1] = makeAddress(0xBB);

    const fixed1 = FixedPart{
        .participants = participants1,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    const participants2 = try allocator.alloc(Address, 2);
    defer allocator.free(participants2);
    participants2[0] = makeAddress(0xAA);
    participants2[1] = makeAddress(0xBB);

    const fixed2 = FixedPart{
        .participants = participants2,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 172800, // Different duration
    };

    const id1 = try channel_id.channelId(fixed1, allocator);
    const id2 = try channel_id.channelId(fixed2, allocator);

    try testing.expect(!std.mem.eql(u8, &id1, &id2));
}

test "channelId - no memory leaks with multiple calls" {
    var gpa = std.heap.DebugAllocator(.{ .thread_safe = true }){};
    defer {
        const leaked = gpa.deinit();
        if (leaked == .leak) {
            std.debug.print("WARNING: Memory leak detected\n", .{});
        }
    }
    const allocator = gpa.allocator();

    const participants = try allocator.alloc(Address, 2);
    defer allocator.free(participants);
    participants[0] = makeAddress(0xAA);
    participants[1] = makeAddress(0xBB);

    const fixed = FixedPart{
        .participants = participants,
        .channel_nonce = 42,
        .app_definition = makeAddress(0x00),
        .challenge_duration = 86400,
    };

    // Call multiple times to check for leaks
    var i: usize = 0;
    while (i < 100) : (i += 1) {
        _ = try channel_id.channelId(fixed, allocator);
    }

    // GPA will detect leaks on deinit
}

// TODO: Add cross-implementation test vector when nitro-protocol vectors are found
// Search: https://github.com/statechannels/go-nitro for ChannelId test vectors
// Search: https://github.com/statechannels/nitro-protocol for Solidity test vectors
test "channelId - matches nitro-protocol test vectors (PLACEHOLDER)" {
    // Will be implemented once we find test vectors from nitro-protocol repos
    // For now, we rely on determinism tests above
    return error.SkipZigTest;
}

test "channelId - packed v1 scalar address and uint64 vectors" {
    const a = testing.allocator;
    var participants = [_]Address{ @splat(0x11), @splat(0x22), @splat(0x33) };
    const vectors = [_]struct { count: usize, bytes: []const u8, digest: []const u8 }{
        .{
            .count = 2,
            .bytes = "\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11" ++
                "\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22" ++
                "\x01\x02\x03\x04\x05\x06\x07\x08\x44\x44\x44\x44\x44\x44\x44\x44\x44\x44\x44\x44" ++
                "\x44\x44\x44\x44\x44\x44\x44\x44\x09\x0a\x0b\x0c",
            .digest = "\x72\x6a\x4e\x1f\xa7\xd2\x83\x65\x56\xc3\xde\xb7\xea\xe1\x36\xd9\xf6\x2d\xe8\xac\x94\xe3\xf4\xd6\x21\x6d\x3d\x04\x53\xcc\xd3\x6b",
        },
        .{
            .count = 3,
            .bytes = "\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11" ++
                "\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22" ++
                "\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33\x33" ++
                "\x01\x02\x03\x04\x05\x06\x07\x08\x44\x44\x44\x44\x44\x44\x44\x44\x44\x44\x44\x44" ++
                "\x44\x44\x44\x44\x44\x44\x44\x44\x09\x0a\x0b\x0c",
            .digest = "\x5d\xa7\x4c\xe4\xc5\xa1\xb3\xba\xc4\x34\x24\xc4\xe1\x8b\xa8\xbc\x02\xa6\x35\xc1\x94\xf6\x1e\x39\x95\xf5\x99\x12\x8e\x71\x7d\x06",
        },
    };
    for (vectors) |v| {
        const fixed = FixedPart{
            .participants = participants[0..v.count],
            .channel_nonce = 0x0102030405060708,
            .app_definition = @splat(0x44),
            .challenge_duration = 0x090a0b0c,
        };
        const encoded = try @import("../abi/encoder.zig").encodeFixedPart(fixed, a);
        defer a.free(encoded);
        try testing.expectEqualSlices(u8, v.bytes, encoded);
        const digest = try channel_id.channelId(fixed, a);
        try testing.expectEqualSlices(u8, v.digest, &digest);
    }
}
