//! Projection of a single DirectFund objective from recorded v1 events.
//! Does not sign, build, or dispatch effects.
const std = @import("std");
const events = @import("events.zig");
const funding = @import("../objectives/directfund.zig");
const state = @import("../state/types.zig");
const hashState = @import("../state/hash.zig").hashState;
const Objective = funding.DirectFundObjective;
const Allocator = std.mem.Allocator;

/// Borrow a channel and objective creation record plus the ordered protocol
/// events for this objective. Supply only complete crank boundaries. The
/// returned objective owns its data and retains the supplied services.
pub fn restore(
    channel: events.ChannelCreatedEvent,
    creation: events.ObjectiveCreatedEvent,
    history: []const events.Event,
    services: funding.Services,
    a: Allocator,
) !Objective {
    if (creation.event_version != 1 or channel.event_version != 1) return error.UnsupportedEventVersion;
    if (creation.objective_type != .DirectFund) return error.WrongObjective;
    if (creation.participants.len != channel.participants.len) return error.WrongChannel;
    for (creation.participants, channel.participants) |left, right| {
        if (!std.mem.eql(u8, &left, &right)) return error.WrongChannel;
    }
    var obj = try Objective.init(creation.objective_id, creation.my_index orelse return error.IncompleteFundingTerms, .{
        .participants = channel.participants,
        .channel_nonce = channel.channel_nonce,
        .app_definition = channel.app_definition,
        .challenge_duration = channel.challenge_duration,
    }, creation.funding_outcome orelse return error.IncompleteFundingTerms, a);
    errdefer obj.deinit(a);
    obj.services = services;
    if (!std.mem.eql(u8, &obj.channel_id, &creation.channel_id) or
        !std.mem.eql(u8, &obj.channel_id, &channel.channel_id)) return error.WrongChannel;

    for (history) |event| {
        if (obj.status == .Rejected or obj.status == .Complete) return error.TerminalObjective;
        switch (event) {
            inline else => |payload| {
                if (payload.event_version != 1) return error.UnsupportedEventVersion;
                if (@hasField(@TypeOf(payload), "objective_id") and
                    !std.mem.eql(u8, &payload.objective_id, &obj.id)) return error.WrongObjective;
                if (@hasField(@TypeOf(payload), "channel_id") and
                    !std.mem.eql(u8, &payload.channel_id, &obj.channel_id)) return error.WrongChannel;
            },
        }
        switch (event) {
            .objective_approved => {
                if (obj.status != .Unapproved) return error.InvalidObjectiveStatus;
                obj.status = .Approved;
            },
            .objective_rejected => obj.status = .Rejected,
            .state_signed => |signed| try restoreSignature(&obj, signed, true, a),
            .state_received => |signed| try restoreSignature(&obj, signed, false, a),
            .deposit_detected => |dep| {
                if (!std.mem.eql(u8, &dep.asset, &obj.funding_outcome.asset)) return error.WrongAsset;
                const index = try obj.findParticipantIndex(dep.depositor orelse return error.IncompleteDeposit);
                const total = try events.decimal(dep.depositor_total orelse return error.IncompleteDeposit);
                if (total < try events.decimal(dep.amount_deposited) or total > try events.decimal(dep.now_held))
                    return error.InvalidAmount;
                const required = obj.funding_outcome.allocations[index].amount;
                if (total > required) return error.ExcessDeposit;
                obj.confirmed[index] = @max(obj.confirmed[index], total);
                if (index == obj.my_index and total == required) obj.deposit_pending = false;
            },
            .objective_cranked => |cranked| {
                if (obj.status != .Approved) return error.InvalidObjectiveStatus;
                if (cranked.deposit_attempt) |attempt| {
                    if (!obj.allPrefundSigned() or cranked.side_effects_count == 0 or
                        attempt == 0 or attempt - 1 != obj.deposit_attempt) return error.InvalidDepositAttempt;
                    if (!obj.deposit_pending and !obj.isMyTurnToDeposit()) return error.InvalidDepositAttempt;
                    obj.deposit_attempt = attempt;
                    obj.deposit_pending = true;
                }
            },
            .objective_completed => |completion| {
                if (!completion.success or obj.status != .Approved or obj.waitingFor() != .nothing)
                    return error.InvalidObjectiveStatus;
                obj.status = .Complete;
            },
            else => return error.UnexpectedEvent,
        }
    }
    if (obj.status == .Approved) {
        if (obj.prefund_signatures[obj.my_index] == null or obj.waitingFor() == .my_turn_to_fund or
            (obj.allPrefundSigned() and obj.allDepositsDetected() and obj.postfund_signatures[obj.my_index] == null))
            return error.IncompleteHistory;
        if (obj.waitingFor() == .nothing) obj.status = .Complete;
    }
    return obj;
}

fn restoreSignature(obj: *Objective, signed: anytype, local: bool, a: Allocator) !void {
    const index = try obj.findParticipantIndex(signed.signer);
    if (local != (index == obj.my_index)) return error.WrongSigner;
    const prefund = signed.turn_num == 0;
    if (signed.is_final or (!prefund and signed.turn_num != obj.postfundTurn())) return error.WrongState;
    if (local and (obj.status != .Approved or (!prefund and (!obj.allPrefundSigned() or !obj.allDepositsDetected()))))
        return error.InvalidObjectiveStatus;
    const expected = if (prefund) try obj.generatePrefundState(a) else try obj.generatePostfundState(a);
    defer expected.deinit(a);
    const digest = try hashState(expected, a);
    if (!std.mem.eql(u8, &digest, &signed.state_hash)) return error.WrongState;
    const signature = state.Signature.fromBytes(signed.signature);
    if (!try obj.services.verify(obj.services.context, expected, signature, signed.signer, a))
        return error.InvalidSignature;
    const slots = if (prefund) obj.prefund_signatures else obj.postfund_signatures;
    if (slots[index] == null) slots[index] = signature;
}
