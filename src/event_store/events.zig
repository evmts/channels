const std = @import("std");

const state = @import("../state/types.zig");
const channelId = @import("../state/channel_id.zig").channelId;
const ObjectiveStatus = @import("../objectives/types.zig").ObjectiveStatus;
const verifySignature = @import("../crypto/signature.zig").verifySignature;

fn version(value: u8) !void {
    if (value != 1) return error.UnsupportedEventVersion;
}

pub fn decimal(value: []const u8) !u256 {
    if (value.len == 0) return error.InvalidAmount;
    for (value) |c| {
        if (c < '0' or c > '9') return error.InvalidAmount;
    }
    return std.fmt.parseInt(u256, value, 10) catch return error.InvalidAmount;
}

fn validateParticipants(participants: []const state.Address) !void {
    if (participants.len < 2) return error.InsufficientParticipants;
    if (participants.len > 255) return error.TooManyParticipants;
    for (participants, 0..) |party, i| {
        for (participants[0..i]) |prior| {
            if (std.mem.eql(u8, &party, &prior)) return error.DuplicateParticipant;
        }
    }
}

/// Objective lifecycle events
pub const ObjectiveCreatedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    objective_id: [32]u8,
    objective_type: ObjectiveType,
    channel_id: [32]u8,
    participants: [][20]u8,
    // Optional v1 extensions, required together for DirectFund replay.
    my_index: ?u8 = null,
    funding_outcome: ?state.Outcome = null,

    pub const ObjectiveType = enum {
        DirectFund,
        DirectDefund,
        VirtualFund,
        VirtualDefund,
    };

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        try validateParticipants(self.participants);
        if ((self.my_index == null) != (self.funding_outcome == null)) return error.IncompleteFundingTerms;
        if (self.my_index) |index| {
            if (self.objective_type != .DirectFund or index >= self.participants.len) return error.InvalidFundingTerms;
            try @import("../objectives/directfund.zig").validateAllocations(self.participants, self.funding_outcome.?);
        }
        if (try ctx.objectiveExists(self.objective_id)) return error.ObjectiveAlreadyExists;
    }
};

pub const ObjectiveApprovedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    objective_id: [32]u8,
    approver: ?[20]u8 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        if ((try ctx.objective(self.objective_id)).status != .Unapproved) return error.InvalidObjectiveStatus;
    }
};

pub const ObjectiveRejectedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    objective_id: [32]u8,
    reason: []const u8,
    error_code: ?[]const u8 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        _ = try ctx.objective(self.objective_id);
    }
};

pub const ObjectiveCrankedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    objective_id: [32]u8,
    side_effects_count: u32,
    waiting: bool,
    /// Record the emitted transaction attempt on submission and retry.
    deposit_attempt: ?u64 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        if ((try ctx.objective(self.objective_id)).status != .Approved) return error.InvalidObjectiveStatus;
        if (self.deposit_attempt) |attempt| {
            if (attempt == 0 or self.side_effects_count == 0) return error.InvalidDepositAttempt;
        }
    }
};

pub const ObjectiveCompletedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    objective_id: [32]u8,
    success: bool,
    final_channel_state: ?[32]u8 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const obj = try ctx.objective(self.objective_id);
        if (obj.status != .Approved) return error.InvalidObjectiveStatus;
        if (!(obj.goal_achieved orelse return error.ValidationUnavailable)) return error.GoalNotAchieved;
    }
};

/// Channel state events
pub const ChannelCreatedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    participants: [][20]u8,
    channel_nonce: u64,
    app_definition: [20]u8,
    challenge_duration: u32,

    /// Owned by the event. Used internally for identity checks.
    fn fixedPart(self: *const @This()) state.FixedPart {
        return .{
            .participants = self.participants,
            .channel_nonce = self.channel_nonce,
            .app_definition = self.app_definition,
            .challenge_duration = self.challenge_duration,
        };
    }

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        try validateParticipants(self.participants);
        if (self.challenge_duration == 0) return error.InvalidChallengeDuration;
        const derived = try channelId(self.fixedPart(), ctx.allocator orelse return error.ValidationUnavailable);
        if (!std.mem.eql(u8, &derived, &self.channel_id)) return error.WrongChannel;
        if (try ctx.channelExists(self.channel_id)) return error.ChannelAlreadyExists;
    }
};

pub const StateSignedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    turn_num: u64,
    state_hash: [32]u8,
    signer: [20]u8,
    signature: [65]u8,
    is_final: bool,
    app_data_hash: ?[32]u8 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const channel = try ctx.channel(self.channel_id);
        const next: u64 = if (channel.latest_signed_turn) |turn| blk: {
            if (channel.direct_fund and turn == 0) break :blk channel.participants.len * 2 - 1;
            if (turn == std.math.maxInt(u64)) return error.InvalidTurnProgression;
            break :blk turn + 1;
        } else 0;
        if (self.turn_num != next) return error.InvalidTurnProgression;
        try channel.validateSigner(self.signer, self.state_hash, self.signature);
    }
};

pub const StateReceivedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    turn_num: u64,
    state_hash: [32]u8,
    signer: [20]u8,
    signature: [65]u8,
    is_final: bool,
    peer_id: ?[]const u8 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const channel = try ctx.channel(self.channel_id);
        try channel.validateSigner(self.signer, self.state_hash, self.signature);
    }
};

pub const StateSupportedUpdatedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    supported_turn: u64,
    state_hash: [32]u8,
    num_signatures: u32,
    prev_supported_turn: u64,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const channel = try ctx.channel(self.channel_id);
        if (self.prev_supported_turn != channel.supported_turn or self.supported_turn <= self.prev_supported_turn)
            return error.InvalidTurnProgression;
        const threshold = channel.threshold orelse return error.ValidationUnavailable;
        if (threshold == 0 or threshold > channel.participants.len) return error.InvalidThreshold;
        if (self.num_signatures < threshold) return error.InsufficientSignatures;
        const support = try channel.supportFor(self.supported_turn, self.state_hash);
        if (self.num_signatures != support.count) return error.SignatureCountMismatch;
        if (support.is_final and support.count < channel.participants.len) return error.InsufficientSignatures;
    }
};

pub const ChannelFinalizedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    final_turn: u64,
    final_state_hash: [32]u8,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const channel = try ctx.channel(self.channel_id);
        const support = try channel.supportFor(self.final_turn, self.final_state_hash);
        if (!support.is_final or support.count != channel.participants.len) return error.NotFinal;
    }
};

/// Chain bridge events
pub const DepositDetectedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    block_num: u64,
    tx_index: u32,
    tx_hash: ?[32]u8 = null,
    asset: [20]u8,
    amount_deposited: []const u8, // decimal string
    now_held: []const u8, // decimal string
    depositor: ?state.Address = null,
    depositor_total: ?[]const u8 = null, // cumulative, required for DirectFund replay

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const amount = try decimal(self.amount_deposited);
        const held = try decimal(self.now_held);
        if (amount > held) return error.InvalidAmount;
        if ((self.depositor == null) != (self.depositor_total == null)) return error.IncompleteDeposit;
        if (self.depositor_total) |total| {
            const confirmed = try decimal(total);
            if (confirmed < amount or confirmed > held) return error.InvalidAmount;
        }
        _ = try ctx.channel(self.channel_id);
        const observed = ctx.observed_deposit orelse return error.ValidationUnavailable;
        if (!observed(self)) return error.UnobservedDeposit;
    }
};

pub const AllocationUpdatedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    block_num: u64,
    tx_index: u32,
    tx_hash: ?[32]u8 = null,
    asset: [20]u8,
    new_amount: []const u8, // decimal string

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        _ = try decimal(self.new_amount);
        _ = try ctx.channel(self.channel_id);
    }
};

pub const ChallengeRegisteredEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    block_num: u64,
    tx_index: u32,
    tx_hash: ?[32]u8 = null,
    turn_num_record: u64,
    finalization_time: u64, // unix timestamp
    challenger: [20]u8,
    is_final: bool,
    candidate_state_hash: ?[32]u8 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const channel = try ctx.channel(self.channel_id);
        if (self.turn_num_record < channel.supported_turn) return error.InvalidTurnProgression;
    }
};

pub const ChallengeClearedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    block_num: u64,
    tx_index: u32,
    tx_hash: ?[32]u8 = null,
    new_turn_num_record: u64,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const channel = try ctx.channel(self.channel_id);
        const challenged = channel.challenged_turn orelse return error.NoActiveChallenge;
        if (self.new_turn_num_record <= challenged) return error.InvalidTurnProgression;
    }
};

pub const ChannelConcludedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    block_num: u64,
    tx_index: u32,
    tx_hash: ?[32]u8 = null,
    finalized_at_turn: ?u64 = null,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        _ = try ctx.channel(self.channel_id);
    }
};

pub const WithdrawCompletedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    channel_id: [32]u8,
    block_num: u64,
    tx_index: u32,
    tx_hash: ?[32]u8 = null,
    recipient: [20]u8,
    asset: [20]u8,
    amount: []const u8, // decimal string

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        _ = try decimal(self.amount);
        if (!(try ctx.channel(self.channel_id)).concluded) return error.ChannelNotConcluded;
    }
};

/// Messaging events
pub const MessageSentEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    message_id: [32]u8,
    peer_id: []const u8,
    objective_id: [32]u8,
    payload_type: ?[]const u8 = null,
    payload_size_bytes: u32,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        _ = try ctx.objective(self.objective_id);
    }
};

pub const MessageReceivedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    message_id: [32]u8,
    peer_id: []const u8,
    objective_id: [32]u8,
    payload_type: ?[]const u8 = null,
    payload_size_bytes: u32,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        _ = ctx;
    }
};

pub const MessageAckedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    message_id: [32]u8,
    peer_id: []const u8,
    roundtrip_ms: u32,

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        const sent = ctx.sent_messages orelse return error.ValidationUnavailable;
        for (sent) |msg| {
            if (std.mem.eql(u8, &msg.message_id, &self.message_id) and std.mem.eql(u8, msg.peer_id, self.peer_id)) return;
        }
        return error.MessageNotFound;
    }
};

pub const MessageDroppedEvent = struct {
    event_version: u8 = 1,
    timestamp_ms: u64,
    message_id: ?[32]u8 = null,
    peer_id: []const u8,
    reason: []const u8,
    error_code: ErrorCode,
    payload_size_bytes: u32,

    pub const ErrorCode = enum {
        decode_failed,
        signature_invalid,
        channel_unknown,
        payload_invalid,
        replay_attack,
    };

    pub fn validate(self: *const @This(), ctx: *const ValidationCtx) !void {
        try version(self.event_version);
        _ = ctx;
    }
};

/// Unified Event type
pub const Event = union(enum) {
    objective_created: ObjectiveCreatedEvent,
    objective_approved: ObjectiveApprovedEvent,
    objective_rejected: ObjectiveRejectedEvent,
    objective_cranked: ObjectiveCrankedEvent,
    objective_completed: ObjectiveCompletedEvent,
    channel_created: ChannelCreatedEvent,
    state_signed: StateSignedEvent,
    state_received: StateReceivedEvent,
    state_supported_updated: StateSupportedUpdatedEvent,
    channel_finalized: ChannelFinalizedEvent,
    deposit_detected: DepositDetectedEvent,
    allocation_updated: AllocationUpdatedEvent,
    challenge_registered: ChallengeRegisteredEvent,
    challenge_cleared: ChallengeClearedEvent,
    channel_concluded: ChannelConcludedEvent,
    withdraw_completed: WithdrawCompletedEvent,
    message_sent: MessageSentEvent,
    message_received: MessageReceivedEvent,
    message_acked: MessageAckedEvent,
    message_dropped: MessageDroppedEvent,

    pub fn validate(self: *const Event, ctx: *const ValidationCtx) !void {
        switch (self.*) {
            inline else => |*event| try event.validate(ctx),
        }
    }
};

/// Borrowed projection immediately before the event. A null collection means
/// unavailable. An empty collection means known to contain no matching entity.
pub const ValidationCtx = struct {
    allocator: ?std.mem.Allocator = null,
    objectives: ?[]const Objective = null,
    channels: ?[]const Channel = null,
    sent_messages: ?[]const MessageSentEvent = null,
    observed_deposit: ?*const fn (*const DepositDetectedEvent) bool = null,

    pub const Objective = struct {
        id: [32]u8,
        status: ObjectiveStatus,
        goal_achieved: ?bool = null,
    };

    /// Projection counts distinct verified participants on this exact state.
    pub const Support = struct {
        turn: u64,
        hash: [32]u8,
        count: u32,
        is_final: bool,
    };

    pub const Channel = struct {
        id: [32]u8,
        participants: []const state.Address,
        latest_signed_turn: ?u64 = null,
        direct_fund: bool = false,
        supported_turn: u64 = 0,
        threshold: ?u32 = null,
        support: ?Support = null,
        challenged_turn: ?u64 = null,
        concluded: bool = false,

        fn supportFor(self: Channel, turn: u64, hash: [32]u8) !Support {
            const support = self.support orelse return error.ValidationUnavailable;
            if (support.turn != turn or !std.mem.eql(u8, &support.hash, &hash)) return error.WrongState;
            if (support.count > self.participants.len) return error.SignatureCountMismatch;
            return support;
        }

        fn validateSigner(self: Channel, signer: state.Address, hash: [32]u8, signature: [65]u8) !void {
            for (self.participants) |participant| {
                if (std.mem.eql(u8, &participant, &signer)) {
                    if (!try verifySignature(hash, state.Signature.fromBytes(signature), signer)) return error.InvalidSignature;
                    return;
                }
            }
            return error.ParticipantNotFound;
        }
    };

    pub fn init() ValidationCtx {
        return .{};
    }

    pub fn objectiveExists(self: *const ValidationCtx, id: [32]u8) !bool {
        const items = self.objectives orelse return error.ValidationUnavailable;
        for (items) |item| {
            if (std.mem.eql(u8, &item.id, &id)) return true;
        }
        return false;
    }

    fn objective(self: *const ValidationCtx, id: [32]u8) !Objective {
        const items = self.objectives orelse return error.ValidationUnavailable;
        for (items) |item| {
            if (std.mem.eql(u8, &item.id, &id)) return item;
        }
        return error.ObjectiveNotFound;
    }

    pub fn channelExists(self: *const ValidationCtx, id: [32]u8) !bool {
        const items = self.channels orelse return error.ValidationUnavailable;
        for (items) |item| {
            if (std.mem.eql(u8, &item.id, &id)) return true;
        }
        return false;
    }

    fn channel(self: *const ValidationCtx, id: [32]u8) !Channel {
        const items = self.channels orelse return error.ValidationUnavailable;
        for (items) |item| {
            if (std.mem.eql(u8, &item.id, &id)) {
                try validateParticipants(item.participants);
                return item;
            }
        }
        return error.ChannelNotFound;
    }
};
