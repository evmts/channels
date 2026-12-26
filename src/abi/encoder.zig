/// ABI Encoder - Thin wrapper over Voltaire's AbiEncoding for state-specific patterns.
///
/// This module provides convenience functions for encoding state channel primitives
/// using Ethereum ABI packed encoding. All encoding uses Voltaire's primitives.AbiEncoding.
///
/// For direct access to ABI encoding, import primitives.AbiEncoding directly.
/// This wrapper exists to provide domain-specific helpers and documentation.
const std = @import("std");
const primitives = @import("primitives");

/// Re-export Voltaire's ABI types for convenience
pub const AbiValue = primitives.AbiEncoding.AbiValue;
pub const encodePacked = primitives.AbiEncoding.encodePacked;
pub const addressValue = primitives.AbiEncoding.addressValue;

/// Helper to create address ABI value from 20-byte array
pub fn encodeAddress(addr: [20]u8) AbiValue {
    const prim_addr = primitives.Address.Address{ .bytes = addr };
    return addressValue(prim_addr);
}

/// Helper to create bytes32 ABI value
pub fn encodeBytes32(bytes: [32]u8) AbiValue {
    return AbiValue{ .bytes32 = bytes };
}

/// Helper to create dynamic bytes ABI value
pub fn encodeBytes(bytes: []const u8) AbiValue {
    return AbiValue{ .bytes = bytes };
}

/// Helper to create uint64 ABI value
pub fn encodeUint64(value: u64) AbiValue {
    return AbiValue{ .uint64 = value };
}

/// Helper to create uint32 ABI value
pub fn encodeUint32(value: u32) AbiValue {
    return AbiValue{ .uint32 = value };
}

/// Helper to create uint8 ABI value
pub fn encodeUint8(value: u8) AbiValue {
    return AbiValue{ .uint8 = value };
}

/// Helper to create uint256 ABI value
pub fn encodeUint256(value: u256) AbiValue {
    return AbiValue{ .uint256 = value };
}

/// Helper to create bool ABI value (encoded as uint8)
pub fn encodeBool(value: bool) AbiValue {
    return AbiValue{ .uint8 = if (value) 1 else 0 };
}

const types = @import("../state/types.zig");
const Allocator = std.mem.Allocator;

/// Channels packed v1 (ADR-0005). All returned buffers belong to the caller.
/// Addresses are individual scalar arguments, including each participant.
pub fn encodeFixedPart(fixed: types.FixedPart, a: Allocator) ![]const u8 {
    const values = try a.alloc(AbiValue, fixed.participants.len + 3);
    defer a.free(values);
    putFixed(values, fixed);
    return encodePacked(a, values);
}

pub fn encodeState(state: types.State, a: Allocator) ![]const u8 {
    const fixed_len = state.participants.len + 3;
    const values = try a.alloc(AbiValue, fixed_len + variableLength(state.outcome));
    defer a.free(values);
    putFixed(values[0..fixed_len], state);
    putVariable(values[fixed_len..], state);
    return encodePacked(a, values);
}

pub fn encodeVariablePart(variable: types.VariablePart, a: Allocator) ![]const u8 {
    const values = try a.alloc(AbiValue, variableLength(variable.outcome));
    defer a.free(values);
    putVariable(values, variable);
    return encodePacked(a, values);
}

fn putFixed(values: []AbiValue, fixed: anytype) void {
    const n = fixed.participants.len;
    for (fixed.participants, 0..) |addr, i| values[i] = encodeAddress(addr);
    values[n] = encodeUint64(fixed.channel_nonce);
    values[n + 1] = encodeAddress(fixed.app_definition);
    values[n + 2] = encodeUint32(fixed.challenge_duration);
}

fn variableLength(outcome: types.Outcome) usize {
    return 4 + 4 * outcome.allocations.len;
}

fn putVariable(values: []AbiValue, variable: anytype) void {
    values[0] = encodeBytes(variable.app_data);
    values[1] = encodeAddress(variable.outcome.asset);
    var i: usize = 2;
    for (variable.outcome.allocations) |allocation| {
        values[i] = encodeBytes32(allocation.destination);
        values[i + 1] = encodeUint256(allocation.amount);
        values[i + 2] = encodeUint8(@backingInt(allocation.allocation_type));
        values[i + 3] = encodeBytes(allocation.metadata);
        i += 4;
    }
    values[i] = encodeUint64(variable.turn_num);
    values[i + 1] = encodeBool(variable.is_final);
}
