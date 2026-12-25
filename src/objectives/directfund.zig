const std = @import("std");
const array_list = std.array_list;
const Allocator = std.mem.Allocator;
const types = @import("types.zig");
const State = @import("../state/types.zig").State;
const FixedPart = @import("../state/types.zig").FixedPart;
const VariablePart = @import("../state/types.zig").VariablePart;
const Outcome = @import("../state/types.zig").Outcome;
const Signature = @import("../state/types.zig").Signature;
const Address = @import("../state/types.zig").Address;
const ChannelId = @import("../state/types.zig").ChannelId;
const channel_id = @import("../state/channel_id.zig");

pub const ObjectiveId = types.ObjectiveId;
pub const ObjectiveStatus = types.ObjectiveStatus;
pub const WaitingFor = types.WaitingFor;
pub const SideEffect = types.SideEffect;
pub const CrankResult = types.CrankResult;
pub const ObjectiveEvent = types.ObjectiveEvent;

const Effects = array_list.AlignedManaged(SideEffect, null);

/// DirectFund protocol: Prefund → Deposit → Postfund
/// Establishes funded channel between participants
pub const DirectFundObjective = struct {
    id: ObjectiveId,
    channel_id: ChannelId,
    status: ObjectiveStatus,
    my_index: u8, // Which participant are we (0-indexed)

    // Channel parameters
    fixed: FixedPart,
    funding_outcome: Outcome,

    // Protocol state tracking
    prefund_signatures: []?Signature, // One per participant
    postfund_signatures: []?Signature, // One per participant
    deposits_detected: []bool, // One per participant
    deposit_submitted: bool = false, // Our own deposit tx was already emitted

    allocator: Allocator,

    pub fn init(
        objective_id: ObjectiveId,
        my_index: u8,
        fixed: FixedPart,
        funding_outcome: Outcome,
        a: Allocator,
    ) !DirectFundObjective {
        const n = fixed.participants.len;

        const prefund_sigs = try a.alloc(?Signature, n);
        errdefer a.free(prefund_sigs);
        @memset(prefund_sigs, null);

        const postfund_sigs = try a.alloc(?Signature, n);
        errdefer a.free(postfund_sigs);
        @memset(postfund_sigs, null);

        const deposits = try a.alloc(bool, n);
        errdefer a.free(deposits);
        @memset(deposits, false);

        const cid = try channel_id.channelId(fixed, a);
        const fixed_copy = try fixed.clone(a);
        errdefer fixed_copy.deinit(a);
        const outcome_copy = try funding_outcome.clone(a);

        return DirectFundObjective{
            .id = objective_id,
            .channel_id = cid,
            .status = .Unapproved,
            .my_index = my_index,
            .fixed = fixed_copy,
            .funding_outcome = outcome_copy,
            .prefund_signatures = prefund_sigs,
            .postfund_signatures = postfund_sigs,
            .deposits_detected = deposits,
            .allocator = a,
        };
    }

    pub fn deinit(self: DirectFundObjective, a: Allocator) void {
        self.fixed.deinit(a);
        self.funding_outcome.deinit(a);
        a.free(self.prefund_signatures);
        a.free(self.postfund_signatures);
        a.free(self.deposits_detected);
    }

    /// Compute what we're currently waiting for
    pub fn waitingFor(self: DirectFundObjective) WaitingFor {
        if (self.status == .Unapproved) return .approval;
        if (self.status == .Complete or self.status == .Rejected) return .nothing;

        // Check prefund phase
        if (!self.allPrefundSigned()) return .complete_prefund;

        // Check funding phase
        if (!self.allDepositsDetected()) {
            // Check if it's our turn to deposit
            if (self.isMyTurnToDeposit()) {
                return .my_turn_to_fund;
            }
            return .complete_funding;
        }

        // Check postfund phase
        if (!self.allPostfundSigned()) return .complete_postfund;

        return .nothing;
    }

    /// Pure state transition + side effect computation
    pub fn crank(self: *DirectFundObjective, event: ObjectiveEvent, a: Allocator) !CrankResult {
        var effects = Effects.init(a);
        errdefer {
            for (effects.items) |effect| effect.deinit(a);
            effects.deinit();
        }

        // On failure the effects above are dropped, so undo the steps that emitted them: a retry re-emits.
        const before = self.*;
        const my_prefund = self.prefund_signatures[self.my_index];
        const my_postfund = self.postfund_signatures[self.my_index];
        errdefer {
            self.status = before.status;
            self.deposit_submitted = before.deposit_submitted;
            self.prefund_signatures[self.my_index] = my_prefund;
            self.postfund_signatures[self.my_index] = my_postfund;
        }

        switch (event) {
            .approval_granted => {
                if (self.status == .Unapproved) {
                    self.status = .Approved;
                    self.prefund_signatures[self.my_index] = try self.sendSigned(try self.generatePrefundState(a), &effects, a);
                }
            },

            .state_received => |sr| {
                if (!std.mem.eql(u8, &sr.channel_id, &self.channel_id)) {
                    return error.WrongChannel;
                }

                // Determine if this is prefund or postfund
                if (sr.turn_num == 0) {
                    // Prefund state (turn 0)
                    const signer_idx = try self.findParticipantIndex(sr.from);
                    if (self.prefund_signatures[signer_idx] == null) {
                        self.prefund_signatures[signer_idx] = sr.signature;
                    }
                } else if (sr.turn_num == self.postfundTurn()) {
                    // Postfund state (turn 3 for 2-party)
                    const signer_idx = try self.findParticipantIndex(sr.from);
                    if (self.postfund_signatures[signer_idx] == null) {
                        self.postfund_signatures[signer_idx] = sr.signature;
                    }
                }
            },

            .deposit_detected => |dd| {
                if (!std.mem.eql(u8, &dd.channel_id, &self.channel_id)) {
                    return error.WrongChannel;
                }

                const depositor_idx = try self.findParticipantIndex(dd.depositor);
                self.deposits_detected[depositor_idx] = true;
            },

            .state_signed => {
                // Local state signing - already handled in approval/deposit logic
            },
        }
        try self.advance(&effects, a);

        return CrankResult{
            .side_effects = try effects.toOwnedSlice(),
            .waiting_for = self.waitingFor(),
        };
    }

    /// Take every step past prefund that the evidence recorded so far allows, each exactly once.
    /// Runs after every event because approval, messages and deposits can arrive in any order.
    fn advance(self: *DirectFundObjective, effects: *Effects, a: Allocator) !void {
        if (self.status != .Approved or !self.allPrefundSigned()) return;

        if (self.isMyTurnToDeposit() and !self.deposit_submitted) {
            const deposit_tx = try self.generateDepositTx(a);
            errdefer a.free(deposit_tx.data);
            try effects.append(.{ .submit_tx = deposit_tx });
            self.deposit_submitted = true;
        }
        if (!self.allDepositsDetected()) return;

        if (self.postfund_signatures[self.my_index] == null) {
            self.postfund_signatures[self.my_index] = try self.sendSigned(try self.generatePostfundState(a), effects, a);
        }
        if (self.allPostfundSigned()) self.status = .Complete;
    }

    /// Sign `state` and queue it for all other participants. Takes ownership of `state`.
    fn sendSigned(self: DirectFundObjective, state: State, effects: *Effects, a: Allocator) !Signature {
        errdefer state.deinit(a);
        const sig = try self.signState(state);
        const peers = try self.otherParticipants(a);
        errdefer a.free(peers);
        try effects.append(.{ .send_message = .{
            .to = peers,
            .payload = .{ .signed_state = .{ .state = state, .signature = sig } },
        } });
        return sig;
    }

    // ========== Helper Functions ==========

    fn postfundTurn(self: DirectFundObjective) u64 {
        return self.fixed.participants.len * 2 - 1; // Formula: 2n-1 for n participants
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

    pub fn allDepositsDetected(self: DirectFundObjective) bool {
        for (self.deposits_detected) |deposited| {
            if (!deposited) return false;
        }
        return true;
    }

    pub fn isMyTurnToDeposit(self: DirectFundObjective) bool {
        // Deposit in order of participant index
        // Our turn if all previous participants have deposited
        for (self.deposits_detected, 0..) |deposited, i| {
            if (i < self.my_index and !deposited) return false;
            if (i == self.my_index and !deposited) return true;
        }
        return false; // Already deposited
    }

    pub fn generatePrefundState(self: DirectFundObjective, a: Allocator) !State {
        // Prefund: turn 0, empty allocations (no funds yet)
        const empty_outcome = Outcome{
            .asset = self.funding_outcome.asset,
            .allocations = &[_]@import("../state/types.zig").Allocation{},
        };

        const prefund = State{
            .participants = self.fixed.participants,
            .channel_nonce = self.fixed.channel_nonce,
            .app_definition = self.fixed.app_definition,
            .challenge_duration = self.fixed.challenge_duration,
            .app_data = "",
            .outcome = empty_outcome,
            .turn_num = 0,
            .is_final = false,
        };
        return prefund.clone(a);
    }

    pub fn generatePostfundState(self: DirectFundObjective, a: Allocator) !State {
        // Postfund: turn 3 (2-party), with funded allocations
        const postfund = State{
            .participants = self.fixed.participants,
            .channel_nonce = self.fixed.channel_nonce,
            .app_definition = self.fixed.app_definition,
            .challenge_duration = self.fixed.challenge_duration,
            .app_data = "",
            .outcome = self.funding_outcome,
            .turn_num = self.postfundTurn(),
            .is_final = false,
        };
        return postfund.clone(a);
    }

    fn signState(self: DirectFundObjective, state: State) !Signature {
        // TODO: Real signing via crypto module
        // For now, return mock signature
        _ = self;
        _ = state;
        return Signature{
            .r = @as([32]u8, @splat(0xAA)),
            .s = @as([32]u8, @splat(0xBB)),
            .v = 27,
        };
    }

    fn generateDepositTx(self: DirectFundObjective, a: Allocator) !SideEffect.Transaction {
        // TODO: Real contract encoding
        // For now, mock transaction
        const my_allocation = self.funding_outcome.allocations[self.my_index];

        return SideEffect.Transaction{
            .to = self.funding_outcome.asset, // Asset contract
            .data = try a.dupe(u8, "mock_deposit_call"),
            .value = my_allocation.amount,
        };
    }

    fn findParticipantIndex(self: DirectFundObjective, addr: Address) !u8 {
        for (self.fixed.participants, 0..) |p, i| {
            if (std.mem.eql(u8, &p, &addr)) {
                return @intCast(i);
            }
        }
        return error.ParticipantNotFound;
    }

    fn otherParticipants(self: DirectFundObjective, a: Allocator) ![]Address {
        const n = self.fixed.participants.len;
        const peers = try a.alloc(Address, n - 1);
        var idx: usize = 0;
        for (self.fixed.participants, 0..) |p, i| {
            if (i != self.my_index) {
                peers[idx] = p;
                idx += 1;
            }
        }
        return peers;
    }
};
