const std = @import("std");
const types = @import("types.zig");
const primitives = @import("primitives");
const crypto_pkg = @import("crypto");

const ChannelId = types.ChannelId;
const FixedPart = types.FixedPart;
const Hash = crypto_pkg.Hash;
const abi = primitives.AbiEncoding;

/// Generate deterministic ChannelId from FixedPart:
/// ChannelId = keccak256(abi.encode(participants, nonce, appDef, challengeDuration))
///
/// Matches Nitro Protocol `NitroUtils.getChannelId` and docs/prd.md §7.2.
/// Standard ABI encoding (`abi.encode`), NOT `abi.encodePacked`.
///
/// Encoding order (CRITICAL - must match Solidity):
/// 1. participants (address[])
/// 2. channel_nonce (uint64)
/// 3. app_definition (address)
/// 4. challenge_duration (uint32; Nitro declares uint48, same 32-byte ABI word)
///
/// Order change breaks L1 adjudicator compatibility!
pub fn channelId(fixed: FixedPart, allocator: std.mem.Allocator) !ChannelId {
    const participants = try allocator.alloc(primitives.Address.Address, fixed.participants.len);
    defer allocator.free(participants);
    for (participants, fixed.participants) |*dst, src| dst.* = .{ .bytes = src };

    const encoded = try abi.encodeAbiParameters(allocator, &.{
        .{ .@"address[]" = participants },
        .{ .uint64 = fixed.channel_nonce },
        abi.addressValue(.{ .bytes = fixed.app_definition }),
        .{ .uint32 = fixed.challenge_duration },
    });
    defer allocator.free(encoded);

    return Hash.keccak256(encoded);
}
