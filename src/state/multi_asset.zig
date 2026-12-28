//! Multi-asset channel states, hashed and signed the way the Nitro adjudicator does.
//!
//! `types.State` holds one asset and hashes with `abi.encodePacked` (ADR-0005). This module
//! is an additive alternative: one state can allocate several assets (e.g. ETH + ERC20), and
//! its id, hash and signatures match go-nitro and `NitroUtils.sol`:
//!
//!   channelId = keccak256(abi.encode(participants, nonce, appDefinition, challengeDuration))
//!   stateHash = keccak256(abi.encode(channelId, appData, outcome, turnNum, isFinal))
//!   signature = secp256k1 over keccak256("\x19Ethereum Signed Message:\n32" ++ stateHash)
//!
//! The ids and hashes are NOT interchangeable with `channel_id.channelId` / `hash.hashState`.
//! Pick one scheme per channel. See ADR-0018.
const std = @import("std");
const crypto_pkg = @import("crypto");
const types = @import("types.zig");
const signature = @import("../crypto/signature.zig");

const Allocator = std.mem.Allocator;
const Address = types.Address;
const Allocation = types.Allocation;
const Bytes32 = types.Bytes32;
const ChannelId = types.ChannelId;
const FixedPart = types.FixedPart;
const Signature = types.Signature;
const Keccak256 = std.crypto.hash.sha3.Keccak256;

/// Token standard of an exit. Values are fixed by the on-chain ExitFormat library.
pub const AssetType = enum(u8) {
    /// Native asset (zero address) or ERC20.
    default = 0,
    erc721 = 1,
    erc1155 = 2,
    qualified = 3,
};

/// Allocations of a single asset. Order matters: it is hashed and sets payout priority.
pub const AssetExit = struct {
    asset: Address,
    asset_type: AssetType = .default,
    metadata: []const u8 = "",
    allocations: []const Allocation,

    pub fn total(self: AssetExit) error{AmountOverflow}!u256 {
        var sum: u256 = 0;
        for (self.allocations) |alloc| {
            sum = std.math.add(u256, sum, alloc.amount) catch return error.AmountOverflow;
        }
        return sum;
    }

    fn sameAsset(self: AssetExit, other: AssetExit) bool {
        return std.mem.eql(u8, &self.asset, &other.asset) and
            self.asset_type == other.asset_type and
            std.mem.eql(u8, self.metadata, other.metadata);
    }
};

pub const EncodeError = Allocator.Error || error{
    /// The adjudicator stores turn numbers as uint48.
    TurnNumTooLarge,
    /// Guarantees are numbered differently by go-nitro (1) and ExitFormat.sol (2), so no
    /// single encoding suits both. Only simple allocations are supported.
    UnsupportedAllocationType,
};

/// Channel state over any number of assets. Borrows all slices; nothing to deinit.
pub const MultiAssetState = struct {
    fixed: FixedPart,
    app_data: []const u8 = "",
    exits: []const AssetExit,
    turn_num: u64,
    is_final: bool = false,

    /// View a single-asset `State` in this form. `exit` provides storage for the exit and
    /// must outlive the result, as must `state`.
    pub fn fromState(state: types.State, exit: *[1]AssetExit) MultiAssetState {
        exit[0] = .{ .asset = state.outcome.asset, .allocations = state.outcome.allocations };
        return .{
            .fixed = .{
                .participants = state.participants,
                .channel_nonce = state.channel_nonce,
                .app_definition = state.app_definition,
                .challenge_duration = state.challenge_duration,
            },
            .app_data = state.app_data,
            .exits = exit,
            .turn_num = state.turn_num,
            .is_final = state.is_final,
        };
    }

    pub fn channelId(self: MultiAssetState, a: Allocator) Allocator.Error!ChannelId {
        return nitroChannelId(self.fixed, a);
    }

    /// State hash as computed by the adjudicator (before the signed-message prefix).
    pub fn hash(self: MultiAssetState, a: Allocator) EncodeError!Bytes32 {
        if (self.turn_num > std.math.maxInt(u48)) return error.TurnNumTooLarge;

        var enc: Encoder = .{ .a = a };
        defer enc.out.deinit(a);

        try enc.bytes32(try self.channelId(a));
        const app_data_at = try enc.reserve(1);
        const outcome_at = try enc.reserve(1);
        try enc.uint(self.turn_num);
        try enc.uint(@intFromBool(self.is_final));

        enc.link(app_data_at, 0);
        try enc.dynBytes(self.app_data);
        enc.link(outcome_at, 0);
        try enc.exits(self.exits);
        return keccak(enc.out.items);
    }

    /// SECURITY WARNING: uses Voltaire's UNAUDITED signing, see crypto/signature.zig.
    pub fn sign(self: MultiAssetState, private_key: Bytes32, a: Allocator) !Signature {
        return signature.signHash(crypto_pkg.Crypto.hashMessage(&try self.hash(a)), private_key);
    }

    /// Address that produced `sig` over this state. Only v = 27/28 is accepted, as by the
    /// `ecrecover` precompile.
    pub fn recoverSigner(self: MultiAssetState, sig: Signature, a: Allocator) !Address {
        return recover(crypto_pkg.Crypto.hashMessage(&try self.hash(a)), sig);
    }

    /// True if `sigs[i]` is participant i's signature over this state, for every participant.
    pub fn isSignedByAll(self: MultiAssetState, sigs: []const Signature, a: Allocator) EncodeError!bool {
        const digest = crypto_pkg.Crypto.hashMessage(&try self.hash(a));
        const participants = self.fixed.participants;
        if (participants.len == 0 or sigs.len != participants.len) return false;
        for (participants, sigs) |participant, sig| {
            const signer = recover(digest, sig) catch return false;
            if (!std.mem.eql(u8, &signer, &participant)) return false;
        }
        return true;
    }

    /// True if `next` holds the same assets in the same order with unchanged per-asset totals,
    /// i.e. moving to `next` only redistributes funds (such as an in-channel swap).
    pub fn preservesFunds(self: MultiAssetState, next: MultiAssetState) error{AmountOverflow}!bool {
        if (self.exits.len != next.exits.len) return false;
        for (self.exits, next.exits) |before, after| {
            if (!before.sameAsset(after)) return false;
            if (try before.total() != try after.total()) return false;
        }
        return true;
    }
};

/// Channel id as computed by the adjudicator's `getChannelId`.
pub fn nitroChannelId(fixed: FixedPart, a: Allocator) Allocator.Error!ChannelId {
    var enc: Encoder = .{ .a = a };
    defer enc.out.deinit(a);

    const participants_at = try enc.reserve(1);
    try enc.uint(fixed.channel_nonce);
    try enc.address(fixed.app_definition);
    try enc.uint(fixed.challenge_duration);

    enc.link(participants_at, 0);
    try enc.uint(fixed.participants.len);
    for (fixed.participants) |participant| try enc.address(participant);
    return keccak(enc.out.items);
}

fn recover(digest: Bytes32, sig: Signature) !Address {
    if (sig.v != 27 and sig.v != 28) return error.InvalidSignature;
    return signature.recoverAddress(digest, sig);
}

fn keccak(data: []const u8) Bytes32 {
    var digest: Bytes32 = undefined;
    Keccak256.hash(data, &digest, .{});
    return digest;
}

/// Minimal standard-ABI writer. Voltaire's AbiValue flattens tuples, so it cannot express the
/// nested dynamic tuple arrays of an outcome. Dynamic fields are written as a reserved head
/// word that `link` later points at the current end of output, relative to the tuple's `base`.
const Encoder = struct {
    a: Allocator,
    out: std.ArrayList(u8) = .empty,

    /// Append `words` zero words and return the position of the first.
    fn reserve(self: *Encoder, words: usize) Allocator.Error!usize {
        const at = self.out.items.len;
        try self.out.appendNTimes(self.a, 0, words * 32);
        return at;
    }

    fn link(self: *Encoder, head_at: usize, base: usize) void {
        std.mem.writeInt(u256, self.out.items[head_at..][0..32], self.out.items.len - base, .big);
    }

    fn uint(self: *Encoder, value: u256) Allocator.Error!void {
        const at = try self.reserve(1);
        std.mem.writeInt(u256, self.out.items[at..][0..32], value, .big);
    }

    fn bytes32(self: *Encoder, value: Bytes32) Allocator.Error!void {
        try self.out.appendSlice(self.a, &value);
    }

    fn address(self: *Encoder, value: Address) Allocator.Error!void {
        try self.uint(std.mem.readInt(u160, &value, .big));
    }

    fn dynBytes(self: *Encoder, value: []const u8) Allocator.Error!void {
        try self.uint(value.len);
        try self.out.appendSlice(self.a, value);
        const padding = std.mem.alignForward(usize, value.len, 32) - value.len;
        try self.out.appendNTimes(self.a, 0, padding);
    }

    fn exits(self: *Encoder, items: []const AssetExit) EncodeError!void {
        try self.uint(items.len);
        const heads = try self.reserve(items.len);
        for (items, 0..) |item, i| {
            self.link(heads + i * 32, heads);

            const base = self.out.items.len;
            try self.address(item.asset);
            const metadata_at = try self.reserve(1);
            const allocations_at = try self.reserve(1);

            self.link(metadata_at, base);
            const metadata_base = self.out.items.len;
            try self.uint(@backingInt(item.asset_type));
            const metadata_bytes_at = try self.reserve(1);
            self.link(metadata_bytes_at, metadata_base);
            try self.dynBytes(item.metadata);

            self.link(allocations_at, base);
            try self.allocations(item.allocations);
        }
    }

    fn allocations(self: *Encoder, items: []const Allocation) EncodeError!void {
        try self.uint(items.len);
        const heads = try self.reserve(items.len);
        for (items, 0..) |item, i| {
            if (item.allocation_type != .simple) return error.UnsupportedAllocationType;
            self.link(heads + i * 32, heads);

            const base = self.out.items.len;
            try self.bytes32(item.destination);
            try self.uint(item.amount);
            try self.uint(@backingInt(item.allocation_type));
            const metadata_at = try self.reserve(1);
            self.link(metadata_at, base);
            try self.dynBytes(item.metadata);
        }
    }
};
