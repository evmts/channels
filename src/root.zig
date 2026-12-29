//! By convention, root.zig is the root source file when making a library.
const std = @import("std");

// Event store modules
pub const event_store = struct {
    pub const events = @import("event_store/events.zig");
    pub const directfund = @import("event_store/directfund.zig");
    pub const id = @import("event_store/id.zig");
    /// v1 has no general JSON codec yet. `id.canonicalizeJson` takes parsed JSON.
    pub const has_json_codec = false;
    // pub const store = @import("event_store/store.zig");
    // pub const reconstructor = @import("event_store/reconstructor.zig");
    // pub const snapshots = @import("event_store/snapshots.zig");
};

// State modules
pub const state = struct {
    pub const types = @import("state/types.zig");
    pub const channel_id = @import("state/channel_id.zig");
    pub const hash = @import("state/hash.zig");
    pub const multi_asset = @import("state/multi_asset.zig");
};

// Crypto modules
pub const crypto = struct {
    pub const signature = @import("crypto/signature.zig");
};

// ABI encoding modules
pub const abi = struct {
    pub const encoder = @import("abi/encoder.zig");
};

// Objectives modules
pub const objectives = struct {
    pub const types = @import("objectives/types.zig");
    pub const objective = @import("objectives/objective.zig");
    pub const directfund = @import("objectives/directfund.zig");
    pub const mocks = @import("objectives/mocks.zig");
};

pub fn bufferedPrint(io: std.Io) !void {
    // Stdout is for the actual output of your application, for example if you
    // are implementing gzip, then only the compressed bytes should be sent to
    // stdout, not any debugging messages.
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &stdout_buffer);
    const stdout = &stdout_writer.interface;

    try stdout.print("Run `zig build test` to run the tests.\n", .{});

    try stdout.flush(); // Don't forget to flush!
}

pub fn add(a: i32, b: i32) i32 {
    return a + b;
}

test "basic add functionality" {
    try std.testing.expect(add(3, 7) == 10);
}

test "channels test module uses the requested optimization mode" {
    try std.testing.expectEqualStrings(@import("channels_test_options").optimization, @tagName(@import("builtin").mode));
}

// Import all tests
test {
    @import("std").testing.refAllDecls(@This());
    _ = @import("event_store/events.test.zig");
    _ = @import("event_store/amount.test.zig");
    _ = @import("event_store/id.test.zig");
    _ = @import("event_store/registry_history.test.zig");
    _ = @import("state/types.test.zig");
    _ = @import("state/channel_id.test.zig");
    _ = @import("state/hash.test.zig");
    _ = @import("state/multi_asset.test.zig");
    _ = @import("crypto/signature.test.zig");
    _ = @import("crypto/vectors.test.zig");
    _ = @import("objectives/directfund.test.zig");
    _ = @import("objectives/integration.test.zig");
    _ = @import("integration.test.zig");
}
