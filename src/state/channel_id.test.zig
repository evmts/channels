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

// Vector: go-nitro channel/state/state_test.go (correctChannelId), input from
// channel/state/test-fixtures.go (TestState), at commit
// 64c4ee9a17f38939b393c647fb771313e7749043. Generated by Nitro's TypeScript package.
test "channelId - matches go-nitro test vector" {
    var participants: [2]Address = undefined;
    _ = try std.fmt.hexToBytes(&participants[0], "F5A1BB5607C9D079E46d1B3Dc33f257d937b43BD");
    _ = try std.fmt.hexToBytes(&participants[1], "760bf27cd45036a6C486802D30B5D90CfFBE31FE");
    var app_definition: Address = undefined;
    _ = try std.fmt.hexToBytes(&app_definition, "5e29E5Ab8EF33F050c7cc10B5a0456D975C5F88d");
    var expected: ChannelId = undefined;
    _ = try std.fmt.hexToBytes(&expected, "3f9dfeabcc41d1618dd0711102018ab6c1a1d7c25111a425401c2e524eb073a2");

    const id = try channel_id.channelId(.{
        .participants = &participants,
        .channel_nonce = 37140676580,
        .app_definition = app_definition,
        .challenge_duration = 60,
    }, testing.allocator);

    try testing.expectEqualSlices(u8, &expected, &id);
}
