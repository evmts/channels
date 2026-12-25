const std = @import("std");
const testing = std.testing;
const types = @import("types.zig");
const multi_asset = @import("multi_asset.zig");
const legacy_id = @import("channel_id.zig");
const legacy_hash = @import("hash.zig");

const a = testing.allocator;
const Address = types.Address;
const Allocation = types.Allocation;
const AssetExit = multi_asset.AssetExit;
const MultiAssetState = multi_asset.MultiAssetState;
const Signature = types.Signature;

fn hex(comptime s: []const u8) [s.len / 2]u8 {
    var out: [s.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, s) catch unreachable;
    return out;
}

// Channel parameters, keys and `nitro_*` values are the public fixture of go-nitro
// (channel/state/test-fixtures.go and state_test.go at 64c4ee9a). The `swap_*` and
// `metadata_hash` values were produced by calling go-nitro's State.Hash and State.Sign on
// the same states.
const alice = hex("f5a1bb5607c9d079e46d1b3dc33f257d937b43bd");
const bob = hex("760bf27cd45036a6c486802d30b5d90cffbe31fe");
const alice_key = hex("caab404f975b4620747174a75f08d98b4e5a7053b691b41bcfc0d839d48b7634");
const bob_key = hex("62ecd49c4ccb41a70ad46532aed63cf815de15864bc415c87d507afd6a5e8da2");
const app_definition = hex("5e29e5ab8ef33f050c7cc10b5a0456d975c5f88d");
const native: Address = @splat(0);
const token: Address = @splat(0x11);

const nitro_channel_id = hex("3f9dfeabcc41d1618dd0711102018ab6c1a1d7c25111a425401c2e524eb073a2");
const nitro_state_hash = hex("8e20f2e5f2cd3b3d4805eb3b98d2cf2945631042f4cb69fc629425dd28efe184");
const nitro_alice_sig = Signature.fromBytes(hex("2873c05a6ecebca3d2fde93ea3332b4423bbd2a60a973ec61b8abfe16294f69e59ddb5b57c79924b57db6d928a0f3ef657c6e0e9879d2bf387364ace6d3284fd1b"));

const swap_before_hash = hex("62c2baad82e2c2009a367dfa6fb59104cb2060f72d50c998cca3700e60d24b32");
const swap_after_hash = hex("b38de0eded2adb61523b5be9ea9e58dd4425a89bb23713b7525a5ae92107552f");
const metadata_hash = hex("e57e89debc294c6c8b6e379644224c663a6b6cd874b299c1c2f178bbb3c4c03c");
const swap_sigs = [2]Signature{
    Signature.fromBytes(hex("58f689da36bbb131755be55b5212e0c215aebb548eb61cba63b769b9b38292423741d2bdb58c346d29adddeab7fc5dfa61e104668bac0ba5bd1e4cff9a68d9d51c")),
    Signature.fromBytes(hex("0e961d2d07d39731b9d58f62c53b5c2078b29e9d5f6b0d6d24960d1b0c2001d90e7ecaf6affc32a4cb473508fdc70cfb030c983ad9eb431f1b58bf9b077703a91b")),
};

var participants = [_]Address{ alice, bob };
const fixed: types.FixedPart = .{
    .participants = &participants,
    .channel_nonce = 37140676580,
    .app_definition = app_definition,
    .challenge_duration = 60,
};

fn pay(to: Address, amount: u256) Allocation {
    var destination: types.Bytes32 = @splat(0);
    destination[12..].* = to;
    return .{ .destination = destination, .amount = amount, .allocation_type = .simple, .metadata = "" };
}

/// Alice and Bob hold ETH and a token in one channel; Alice sells 10 ETH for 2000 tokens.
const swap_before: MultiAssetState = .{
    .fixed = fixed,
    .app_data = "swap",
    .exits = &.{
        .{ .asset = native, .allocations = &.{ pay(alice, 10), pay(bob, 0) } },
        .{ .asset = token, .allocations = &.{ pay(alice, 0), pay(bob, 2000) } },
    },
    .turn_num = 4,
};
const swap_after: MultiAssetState = .{
    .fixed = fixed,
    .app_data = "swap",
    .exits = &.{
        .{ .asset = native, .allocations = &.{ pay(alice, 0), pay(bob, 10) } },
        .{ .asset = token, .allocations = &.{ pay(alice, 2000), pay(bob, 0) } },
    },
    .turn_num = 5,
    .is_final = true,
};

fn nitroFixture(allocations: []Allocation) types.State {
    return .{
        .participants = &participants,
        .channel_nonce = fixed.channel_nonce,
        .app_definition = app_definition,
        .challenge_duration = 60,
        .app_data = "",
        .outcome = .{ .asset = native, .allocations = allocations },
        .turn_num = 5,
        .is_final = false,
    };
}

test "fromState - existing State matches go-nitro's published fixture" {
    var allocations = [_]Allocation{ pay(alice, 5), pay(hex("ee18ff1575055691009aa246ae608132c57a422c"), 5) };
    const state = nitroFixture(&allocations);
    var exit: [1]AssetExit = undefined;
    const view = MultiAssetState.fromState(state, &exit);

    try testing.expectEqual(nitro_channel_id, try view.channelId(a));
    try testing.expectEqual(nitro_state_hash, try view.hash(a));
    try testing.expectEqual(nitro_alice_sig, try view.sign(alice_key, a));
    try testing.expectEqual(alice, try view.recoverSigner(nitro_alice_sig, a));

    // Control: the packed scheme yields values the Nitro adjudicator would not recognize.
    try testing.expect(!std.mem.eql(u8, &nitro_channel_id, &try legacy_id.channelId(fixed, a)));
    try testing.expect(!std.mem.eql(u8, &nitro_state_hash, &try legacy_hash.hashState(state, a)));
}

test "swap - two-asset states match go-nitro hashes and signatures" {
    try testing.expect(try swap_before.preservesFunds(swap_after));
    try testing.expectEqual(swap_before_hash, try swap_before.hash(a));
    try testing.expectEqual(swap_after_hash, try swap_after.hash(a));
    try testing.expectEqual(swap_sigs[0], try swap_after.sign(alice_key, a));
    try testing.expectEqual(swap_sigs[1], try swap_after.sign(bob_key, a));
    try testing.expect(try swap_after.isSignedByAll(&swap_sigs, a));
}

test "hash - ERC1155 metadata, multi-word allocation metadata and max amount match go-nitro" {
    var token_id: [32]u8 = @splat(0);
    token_id[31] = 7;
    var allocation = pay(alice, std.math.maxInt(u256));
    allocation.metadata = "metadata longer than one ABI word";
    const state: MultiAssetState = .{
        .fixed = fixed,
        .exits = &.{.{ .asset = token, .asset_type = .erc1155, .metadata = &token_id, .allocations = &.{allocation} }},
        .turn_num = 6,
    };
    try testing.expectEqual(metadata_hash, try state.hash(a));
}

test "isSignedByAll - rejects missing, reordered, foreign and altered signatures" {
    try testing.expect(!try swap_after.isSignedByAll(swap_sigs[0..1], a));
    try testing.expect(!try swap_after.isSignedByAll(&.{ swap_sigs[1], swap_sigs[0] }, a));
    try testing.expect(!try swap_after.isSignedByAll(&.{ swap_sigs[0], swap_sigs[0] }, a));
    // Signatures over the final state do not carry over to any other state.
    try testing.expect(!try swap_before.isSignedByAll(&swap_sigs, a));

    // Signatures cover the second asset, not just the first.
    var altered = swap_after;
    altered.exits = &.{
        swap_after.exits[0],
        .{ .asset = token, .allocations = &.{ pay(alice, 1999), pay(bob, 1) } },
    };
    try testing.expect(!try altered.isSignedByAll(&swap_sigs, a));

    var raw_v = swap_sigs;
    raw_v[0].v -= 27;
    try testing.expect(!try swap_after.isSignedByAll(&raw_v, a));
    try testing.expectError(error.InvalidSignature, swap_after.recoverSigner(raw_v[0], a));

    var nobody = swap_after;
    nobody.fixed.participants = &.{};
    try testing.expect(!try nobody.isSignedByAll(&.{}, a));
}

test "preservesFunds - rejects changed totals, assets and order" {
    var next = swap_after;

    next.exits = &.{ swap_after.exits[0], .{ .asset = token, .allocations = &.{pay(alice, 2001)} } };
    try testing.expect(!try swap_before.preservesFunds(next));

    next.exits = swap_after.exits[0..1];
    try testing.expect(!try swap_before.preservesFunds(next));

    next.exits = &.{ swap_after.exits[1], swap_after.exits[0] };
    try testing.expect(!try swap_before.preservesFunds(next));

    next.exits = &.{ swap_after.exits[0], .{ .asset = token, .asset_type = .erc1155, .allocations = swap_after.exits[1].allocations } };
    try testing.expect(!try swap_before.preservesFunds(next));

    next.exits = &.{ swap_after.exits[0], .{ .asset = token, .allocations = &.{ pay(alice, std.math.maxInt(u256)), pay(bob, 2001) } } };
    try testing.expectError(error.AmountOverflow, swap_before.preservesFunds(next));
}

test "hash - rejects states the adjudicator cannot represent" {
    var state = swap_after;
    state.turn_num = std.math.maxInt(u48);
    _ = try state.hash(a);
    state.turn_num += 1;
    try testing.expectError(error.TurnNumTooLarge, state.hash(a));

    var guarantee = pay(alice, 1);
    guarantee.allocation_type = .guarantee;
    state = swap_after;
    state.exits = &.{.{ .asset = native, .allocations = &.{guarantee} }};
    try testing.expectError(error.UnsupportedAllocationType, state.hash(a));
}

test "hash - does not leak on allocation failure" {
    try testing.checkAllAllocationFailures(a, struct {
        fn run(failing: std.mem.Allocator) !void {
            _ = try swap_after.hash(failing);
        }
    }.run, .{});
}
