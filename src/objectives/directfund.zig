const std = @import("std");
const Allocator = std.mem.Allocator;
const types = @import("types.zig");
const state_types = @import("../state/types.zig");
const State = state_types.State;
const FixedPart = state_types.FixedPart;
const Outcome = state_types.Outcome;
const Signature = state_types.Signature;
const Address = state_types.Address;
const ChannelId = state_types.ChannelId;
const channel_id = @import("../state/channel_id.zig");
const hashState = @import("../state/hash.zig").hashState;
const verifySignature = @import("../crypto/signature.zig").verifySignature;

pub const ObjectiveId = types.ObjectiveId;
pub const ObjectiveStatus = types.ObjectiveStatus;
pub const WaitingFor = types.WaitingFor;
pub const SideEffect = types.SideEffect;
pub const CrankResult = types.CrankResult;
pub const ObjectiveEvent = types.ObjectiveEvent;

pub const DepositRequest = struct {
    channel_id: ChannelId,
    participant: Address,
    asset: Address,
    amount: u256,
    attempt: u64,
};

/// Callbacks borrow their inputs and must be retryable. The builder returns
/// data owned by the supplied allocator. Only the caller dispatches effects.
pub const Services = struct {
    context: ?*anyopaque = null,
    sign: ?*const fn (?*anyopaque, State, Address, Allocator) anyerror!Signature = null,
    verify: *const fn (?*anyopaque, State, Signature, Address, Allocator) anyerror!bool = verifyState,
    build_deposit: ?*const fn (?*anyopaque, DepositRequest, Allocator) anyerror!SideEffect.Transaction = null,

    fn verifyState(_: ?*anyopaque, state: State, sig: Signature, signer: Address, a: Allocator) !bool {
        return verifySignature(try hashState(state, a), sig, signer);
    }
};

pub fn validateAllocations(participants: []const Address, funding_outcome: Outcome) !void {
    if (funding_outcome.allocations.len != participants.len) return error.InvalidAllocationCount;
    var total: u256 = 0;
    for (participants, funding_outcome.allocations, 0..) |participant, allocation, i| {
        for (participants[0..i]) |previous| {
            if (std.mem.eql(u8, &previous, &participant)) return error.DuplicateParticipant;
        }
        // DirectFund destinations are participant addresses followed by 12 zero bytes.
        const destination = participant ++ @as([12]u8, @splat(0));
        if (allocation.allocation_type != .simple or
            !std.mem.eql(u8, &allocation.destination, &destination)) return error.InvalidAllocation;
        const sum = @addWithOverflow(total, allocation.amount);
        if (sum[1] != 0) return error.FundingOverflow;
        total = sum[0];
    }
}

/// DirectFund protocol: Prefund → Deposit → Postfund
pub const DirectFundObjective = struct {
    id: ObjectiveId,
    channel_id: ChannelId,
    status: ObjectiveStatus,
    my_index: u8,
    fixed: FixedPart,
    funding_outcome: Outcome,
    prefund_signatures: []?Signature,
    postfund_signatures: []?Signature,
    confirmed: []u256,
    deposit_pending: bool = false,
    deposit_attempt: u64 = 0,
    services: Services = .{},
    allocator: Allocator,

    /// Inputs are borrowed. Configure services before cranking. No default
    /// signing key or deposit contract is assumed.
    pub fn init(
        objective_id: ObjectiveId,
        my_index: u8,
        fixed: FixedPart,
        funding_outcome: Outcome,
        a: Allocator,
    ) !DirectFundObjective {
        const n = fixed.participants.len;
        if (n < 2) return error.InsufficientParticipants;
        if (n > 255) return error.TooManyParticipants;
        if (my_index >= n) return error.InvalidParticipantIndex;
        if (fixed.challenge_duration == 0) return error.InvalidChallengeDuration;
        try validateAllocations(fixed.participants, funding_outcome);

        const cid = try channel_id.channelId(fixed, a);
        const prefund = try a.alloc(?Signature, n);
        errdefer a.free(prefund);
        @memset(prefund, null);
        const postfund = try a.alloc(?Signature, n);
        errdefer a.free(postfund);
        @memset(postfund, null);
        const confirmed = try a.alloc(u256, n);
        errdefer a.free(confirmed);
        @memset(confirmed, 0);
        const owned_fixed = try fixed.clone(a);
        errdefer owned_fixed.deinit(a);

        return .{
            .id = objective_id,
            .channel_id = cid,
            .status = .Unapproved,
            .my_index = my_index,
            .fixed = owned_fixed,
            .funding_outcome = try funding_outcome.clone(a),
            .prefund_signatures = prefund,
            .postfund_signatures = postfund,
            .confirmed = confirmed,
            .allocator = a,
        };
    }

    pub fn deinit(self: DirectFundObjective, a: Allocator) void {
        self.fixed.deinit(a);
        self.funding_outcome.deinit(a);
        a.free(self.prefund_signatures);
        a.free(self.postfund_signatures);
        a.free(self.confirmed);
    }

    pub fn waitingFor(self: DirectFundObjective) WaitingFor {
        if (self.status == .Unapproved) return .approval;
        if (self.status != .Approved) return .nothing;
        if (!self.allPrefundSigned()) return .complete_prefund;
        if (!self.allDepositsDetected()) {
            return if (self.isMyTurnToDeposit()) .my_turn_to_fund else .complete_funding;
        }
        return if (self.allPostfundSigned()) .nothing else .complete_postfund;
    }

    fn unchanged(self: DirectFundObjective) CrankResult {
        return .{ .side_effects = &.{}, .waiting_for = self.waitingFor() };
    }

    /// Borrow the event and mutate in place on success. Each observation is
    /// rolled back if preparing any of its effects fails.
    pub fn crank(self: *DirectFundObjective, event: ObjectiveEvent, a: Allocator) !CrankResult {
        if (self.status == .Rejected or self.status == .Complete) return self.unchanged();
        switch (event) {
            .approval_granted => {
                if (self.status != .Unapproved) return self.unchanged();
                self.status = .Approved;
                errdefer self.status = .Unapproved;
                return try self.advance(a);
            },
            .approval_rejected => {
                self.status = .Rejected;
                return self.unchanged();
            },
            .state_received => |sr| {
                if (!std.mem.eql(u8, &sr.channel_id, &self.channel_id)) return error.WrongChannel;
                const index = try self.findParticipantIndex(sr.from);
                if (index == self.my_index) return error.UnexpectedLocalSigner;
                if ((sr.turn_num != 0 and sr.turn_num != self.postfundTurn()) or
                    !self.matchesState(sr.state, sr.turn_num)) return error.WrongState;
                if (!try self.services.verify(self.services.context, sr.state, sr.signature, sr.from, a))
                    return error.InvalidSignature;
                const slots = if (sr.turn_num == 0) self.prefund_signatures else self.postfund_signatures;
                if (slots[index] != null) return self.unchanged();
                slots[index] = sr.signature;
                errdefer slots[index] = null;
                return try self.advance(a);
            },
            .deposit_detected => |dd| {
                if (!std.mem.eql(u8, &dd.channel_id, &self.channel_id)) return error.WrongChannel;
                if (!std.mem.eql(u8, &dd.asset, &self.funding_outcome.asset)) return error.WrongAsset;
                const index = try self.findParticipantIndex(dd.depositor);
                if (dd.amount > self.required(index)) return error.ExcessDeposit;
                const previous = self.confirmed[index];
                if (dd.amount <= previous) return self.unchanged();
                self.confirmed[index] = dd.amount;
                errdefer self.confirmed[index] = previous;
                return try self.advance(a);
            },
            .deposit_failed => |failure| {
                if (!std.mem.eql(u8, &failure.channel_id, &self.channel_id)) return error.WrongChannel;
                if (!self.deposit_pending or failure.attempt != self.deposit_attempt) return self.unchanged();
                self.deposit_pending = false;
                errdefer self.deposit_pending = true;
                return try self.advance(a);
            },
            // This implementation uses synchronous signing through Services.
            .state_signed => return error.UnsupportedOperation,
        }
    }

    fn advance(self: *DirectFundObjective, a: Allocator) !CrankResult {
        if (self.status != .Approved) return self.unchanged();

        // Approval can enable two actions at once. Prepare all owned effects
        // before committing local signatures, submission or completion.
        var staged: [2]SideEffect = undefined;
        var count: usize = 0;
        errdefer for (staged[0..count]) |effect| effect.deinit(a);
        const me = self.my_index;
        if (self.prefund_signatures[me] == null) {
            staged[count] = try self.signedMessage(0, a);
            count += 1;
        }
        var prefunded = true;
        for (self.prefund_signatures, 0..) |sig, i| {
            if (i != me and sig == null) prefunded = false;
        }
        if (prefunded) {
            if (self.depositDue()) {
                const build = self.services.build_deposit orelse return error.UnsupportedOperation;
                if (self.deposit_attempt == std.math.maxInt(u64)) return error.AttemptOverflow;
                const attempt = self.deposit_attempt + 1;
                var tx = try build(self.services.context, .{
                    .channel_id = self.channel_id,
                    .participant = self.fixed.participants[me],
                    .asset = self.funding_outcome.asset,
                    .amount = self.required(me) - self.confirmed[me],
                    .attempt = attempt,
                }, a);
                tx.attempt = attempt;
                staged[count] = .{ .submit_tx = tx };
                count += 1;
            } else if (self.allDepositsDetected() and self.postfund_signatures[me] == null) {
                staged[count] = try self.signedMessage(self.postfundTurn(), a);
                count += 1;
            }
        }

        const effects = try a.dupe(SideEffect, staged[0..count]);
        for (effects) |effect| switch (effect) {
            .send_message => |msg| {
                const signed = msg.payload.signed_state;
                const slots = if (signed.state.turn_num == 0) self.prefund_signatures else self.postfund_signatures;
                slots[me] = signed.signature;
            },
            .submit_tx => |tx| {
                self.deposit_pending = true;
                self.deposit_attempt = tx.attempt;
            },
            .emit_event => unreachable,
        };
        if (self.confirmed[me] == self.required(me)) self.deposit_pending = false;
        if (prefunded and self.allDepositsDetected() and self.allPostfundSigned()) self.status = .Complete;
        return .{ .side_effects = effects, .waiting_for = self.waitingFor() };
    }

    pub fn allPrefundSigned(self: DirectFundObjective) bool {
        for (self.prefund_signatures) |sig| {
            if (sig == null) return false;
        }
        return true;
    }

    pub fn allPostfundSigned(self: DirectFundObjective) bool {
        for (self.postfund_signatures) |sig| {
            if (sig == null) return false;
        }
        return true;
    }

    fn required(self: DirectFundObjective, index: usize) u256 {
        return self.funding_outcome.allocations[index].amount;
    }

    pub fn allDepositsDetected(self: DirectFundObjective) bool {
        for (self.confirmed, 0..) |amount, i| {
            if (amount != self.required(i)) return false;
        }
        return true;
    }

    pub fn isMyTurnToDeposit(self: DirectFundObjective) bool {
        return self.status == .Approved and self.allPrefundSigned() and self.depositDue();
    }

    fn depositDue(self: DirectFundObjective) bool {
        if (self.deposit_pending or self.confirmed[self.my_index] == self.required(self.my_index)) return false;
        for (self.confirmed[0..self.my_index], 0..) |amount, i| {
            if (amount != self.required(i)) return false;
        }
        return true;
    }

    pub fn postfundTurn(self: DirectFundObjective) u64 {
        return self.fixed.participants.len * 2 - 1;
    }

    // Internal borrowed template. Only owned clones leave the objective.
    fn expectedState(self: DirectFundObjective, turn: u64) State {
        return .{
            .participants = self.fixed.participants,
            .channel_nonce = self.fixed.channel_nonce,
            .app_definition = self.fixed.app_definition,
            .challenge_duration = self.fixed.challenge_duration,
            .app_data = "",
            .outcome = if (turn == 0) .{ .asset = self.funding_outcome.asset, .allocations = &.{} } else self.funding_outcome,
            .turn_num = turn,
            .is_final = false,
        };
    }

    pub fn generatePrefundState(self: DirectFundObjective, a: Allocator) !State {
        return self.expectedState(0).clone(a);
    }

    pub fn generatePostfundState(self: DirectFundObjective, a: Allocator) !State {
        return self.expectedState(self.postfundTurn()).clone(a);
    }

    fn matchesState(self: DirectFundObjective, state: State, turn: u64) bool {
        const expected = self.expectedState(turn);
        if (state.turn_num != turn or state.is_final or state.app_data.len != 0 or
            state.channel_nonce != expected.channel_nonce or state.challenge_duration != expected.challenge_duration or
            !std.mem.eql(u8, &state.app_definition, &expected.app_definition) or
            state.participants.len != expected.participants.len or
            !std.mem.eql(u8, &state.outcome.asset, &expected.outcome.asset) or
            state.outcome.allocations.len != expected.outcome.allocations.len) return false;
        for (state.participants, expected.participants) |actual, agreed| {
            if (!std.mem.eql(u8, &actual, &agreed)) return false;
        }
        for (state.outcome.allocations, expected.outcome.allocations) |actual, agreed| {
            if (actual.amount != agreed.amount or actual.allocation_type != agreed.allocation_type or
                !std.mem.eql(u8, &actual.destination, &agreed.destination) or
                !std.mem.eql(u8, actual.metadata, agreed.metadata)) return false;
        }
        return true;
    }

    fn signedMessage(self: DirectFundObjective, turn: u64, a: Allocator) !SideEffect {
        const sign = self.services.sign orelse return error.UnsupportedOperation;
        const state = try self.expectedState(turn).clone(a);
        errdefer state.deinit(a);
        const signer = self.fixed.participants[self.my_index];
        const sig = try sign(self.services.context, state, signer, a);
        if (!try self.services.verify(self.services.context, state, sig, signer, a)) return error.InvalidSignature;
        const peers = try a.alloc(Address, self.fixed.participants.len - 1);
        var idx: usize = 0;
        for (self.fixed.participants, 0..) |participant, i| {
            if (i != self.my_index) {
                peers[idx] = participant;
                idx += 1;
            }
        }
        return .{ .send_message = .{
            .to = peers,
            .payload = .{ .signed_state = .{ .state = state, .signature = sig } },
        } };
    }

    pub fn findParticipantIndex(self: DirectFundObjective, addr: Address) !usize {
        for (self.fixed.participants, 0..) |p, i| {
            if (std.mem.eql(u8, &p, &addr)) return i;
        }
        return error.ParticipantNotFound;
    }
};
