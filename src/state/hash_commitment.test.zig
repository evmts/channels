//! What a participant's signature commits to.
//!
//! Relational tests in hash.test.zig cover turn_num, is_final, app_data and amount. A hash that
//! silently dropped any other field (e.g. an allocation's destination) would let one signature
//! authorize a different payout, so every field is checked here.
const std = @import("std");
const testing = std.testing;
const types = @import("types.zig");
const hash_mod = @import("hash.zig");

const Address = types.Address;
const Allocation = types.Allocation;
const State = types.State;

const participants = [_]Address{ @splat(0xA1), @splat(0xB2) };
const allocations = [_]Allocation{
    .{ .destination = @splat(0xC1), .amount = 1000, .allocation_type = .simple, .metadata = "" },
    .{ .destination = @splat(0xC2), .amount = 2000, .allocation_type = .guarantee, .metadata = "meta" },
};

/// Mutable backing storage, so each case can change exactly one field of a fresh state.
const Fixture = struct {
    participants: [2]Address = participants,
    allocations: [2]Allocation = allocations,

    fn state(self: *Fixture) State {
        return .{
            .participants = &self.participants,
            .channel_nonce = 42,
            .app_definition = @splat(0xD1),
            .challenge_duration = 86400,
            .app_data = "app",
            .outcome = .{ .asset = @splat(0xE1), .allocations = &self.allocations },
            .turn_num = 7,
            .is_final = false,
        };
    }
};

const Field = enum {
    none,
    first_participant,
    last_participant,
    channel_nonce,
    app_definition,
    challenge_duration,
    app_data,
    asset,
    first_destination,
    last_destination,
    first_amount,
    last_amount,
    allocation_type,
    metadata,
    swapped_amounts,
    turn_num,
    is_final,
};

fn hashWithChanged(field: Field) !types.Bytes32 {
    var fixture = Fixture{};
    var state = fixture.state();
    switch (field) {
        .none => {},
        .first_participant => fixture.participants[0][19] ^= 1,
        .last_participant => fixture.participants[1][0] ^= 1,
        .channel_nonce => state.channel_nonce += 1,
        .app_definition => state.app_definition[19] ^= 1,
        .challenge_duration => state.challenge_duration += 1,
        .app_data => state.app_data = "apq",
        .asset => state.outcome.asset[0] ^= 1,
        .first_destination => fixture.allocations[0].destination[31] ^= 1,
        .last_destination => fixture.allocations[1].destination[0] ^= 1,
        // High bits: a narrowing cast of the u256 amount would lose this change.
        .first_amount => fixture.allocations[0].amount += 1 << 200,
        .last_amount => fixture.allocations[1].amount += 1,
        .allocation_type => fixture.allocations[1].allocation_type = .simple,
        .metadata => fixture.allocations[1].metadata = "metb",
        .swapped_amounts => std.mem.swap(u256, &fixture.allocations[0].amount, &fixture.allocations[1].amount),
        .turn_num => state.turn_num += 1,
        .is_final => state.is_final = true,
    }
    return hash_mod.hashState(state, testing.allocator);
}

test "hashState - commits to every field of the state" {
    const fields = std.enums.values(Field);
    var hashes: [fields.len]types.Bytes32 = undefined;
    for (fields, 0..) |field, i| {
        hashes[i] = try hashWithChanged(field);
        for (fields[0..i], hashes[0..i]) |other, other_hash| {
            if (std.mem.eql(u8, &hashes[i], &other_hash)) {
                std.debug.print("changing {t} hashes the same as changing {t}\n", .{ field, other });
                return error.FieldNotCommitted;
            }
        }
    }
}

test "hashVariablePart - matches Solidity keccak256(abi.encodePacked(...))" {
    // ADR-0005 cross-implementation vector. Expected value from ethers.js 6.13.4:
    //   ethers.solidityPackedKeccak256(
    //     ["bytes", "address",
    //      "bytes32", "uint256", "uint8", "bytes",
    //      "bytes32", "uint256", "uint8", "bytes",
    //      "uint64", "uint8"],
    //     ["0x0102030405", "0x000102030405060708090a0b0c0d0e0f10111213",
    //      "0x" + "a1".repeat(32), 2n ** 200n + 7n, 0, "0x",
    //      "0x" + "b2".repeat(32), 1000n, 1, "0xdeadbeef",
    //      0x0102030405060708n, 1])
    // Byte-asymmetric values make field order, integer width and endianness all observable.
    var expected: types.Bytes32 = undefined;
    _ = try std.fmt.hexToBytes(&expected, "c0ba0fdbc6bf93f910688c4cae123c5e7b2ddd536f810dae1943d856d299be14");

    var asset: Address = undefined;
    for (&asset, 0..) |*byte, i| byte.* = @intCast(i);
    var allocs = [_]Allocation{
        .{ .destination = @splat(0xA1), .amount = (1 << 200) + 7, .allocation_type = .simple, .metadata = "" },
        .{ .destination = @splat(0xB2), .amount = 1000, .allocation_type = .guarantee, .metadata = "\xde\xad\xbe\xef" },
    };

    const actual = try hash_mod.hashVariablePart(.{
        .app_data = "\x01\x02\x03\x04\x05",
        .outcome = .{ .asset = asset, .allocations = &allocs },
        .turn_num = 0x0102030405060708,
        .is_final = true,
    }, testing.allocator);
    try testing.expectEqualSlices(u8, &expected, &actual);
}
