const std = @import("std");
const array_list = std.array_list;
const Allocator = std.mem.Allocator;
const Address = @import("../state/types.zig").Address;
const ChannelId = @import("../state/types.zig").ChannelId;
const SideEffect = @import("types.zig").SideEffect;

const directfund = @import("directfund.zig");
const State = @import("../state/types.zig").State;
const Signature = @import("../state/types.zig").Signature;
const hashState = @import("../state/hash.zig").hashState;

/// Explicit simulation only. Signatures encode the state hash and sender,
/// and the mock transaction carries the channel and depositor in its data.
pub const services = directfund.Services{
    .sign = sign,
    .verify = verify,
    .build_deposit = buildDeposit,
};

pub fn sign(_: ?*anyopaque, state: State, signer: Address, a: Allocator) !Signature {
    return .{ .r = try hashState(state, a), .s = signer ++ @as([12]u8, @splat(0)), .v = 0 };
}

fn verify(ctx: ?*anyopaque, state: State, signature: Signature, signer: Address, a: Allocator) !bool {
    const expected = try sign(ctx, state, signer, a);
    return std.mem.eql(u8, &expected.toBytes(), &signature.toBytes());
}

fn buildDeposit(_: ?*anyopaque, request: directfund.DepositRequest, a: Allocator) !SideEffect.Transaction {
    return .{
        .to = request.asset,
        .value = request.amount,
        .data = try a.dupe(u8, &(request.channel_id ++ request.participant)),
        .attempt = request.attempt,
    };
}

/// Mock chain service for testing deposit detection
pub const MockChainService = struct {
    deposits: array_list.AlignedManaged(DepositRecord, null),
    allocator: Allocator,

    pub const DepositRecord = struct {
        channel_id: ChannelId,
        asset: Address,
        amount: u256,
        depositor: Address,
    };

    pub fn init(a: Allocator) MockChainService {
        return .{
            .deposits = array_list.AlignedManaged(DepositRecord, null).init(a),
            .allocator = a,
        };
    }

    pub fn deinit(self: *MockChainService) void {
        self.deposits.deinit();
    }

    /// Simulate submitting a deposit transaction
    pub fn submitDeposit(
        self: *MockChainService,
        tx: SideEffect.Transaction,
        channel_id: ChannelId,
        depositor: Address,
    ) !void {
        if (!std.mem.eql(u8, tx.data, &(channel_id ++ depositor))) return error.WrongDepositTarget;
        try self.deposits.append(.{
            .channel_id = channel_id,
            .asset = tx.to,
            .amount = tx.value,
            .depositor = depositor,
        });
    }

    /// Get all deposits for a channel
    pub fn getDeposits(self: *MockChainService, channel_id: ChannelId) ![]DepositRecord {
        var results = array_list.AlignedManaged(DepositRecord, null).init(self.allocator);
        defer results.deinit();

        for (self.deposits.items) |dep| {
            if (std.mem.eql(u8, &dep.channel_id, &channel_id)) {
                try results.append(dep);
            }
        }

        return results.toOwnedSlice();
    }

    /// Check if participant has deposited
    pub fn hasDeposited(self: *MockChainService, channel_id: ChannelId, participant: Address) bool {
        for (self.deposits.items) |dep| {
            if (std.mem.eql(u8, &dep.channel_id, &channel_id) and
                std.mem.eql(u8, &dep.depositor, &participant))
            {
                return true;
            }
        }
        return false;
    }

    /// Reset all deposits (for test isolation)
    pub fn reset(self: *MockChainService) void {
        self.deposits.clearRetainingCapacity();
    }
};

/// Mock message service for testing P2P communication
pub const MockMessageService = struct {
    messages: array_list.AlignedManaged(MessageRecord, null),
    allocator: Allocator,

    pub const MessageRecord = struct {
        to: []const Address,
        payload: SideEffect.Message.MessagePayload,

        fn deinit(self: MessageRecord, a: Allocator) void {
            a.free(self.to);
            switch (self.payload) {
                .signed_state => |ss| ss.state.deinit(a),
                .objective_request => {},
            }
        }
    };

    pub fn init(a: Allocator) MockMessageService {
        return .{
            .messages = array_list.AlignedManaged(MessageRecord, null).init(a),
            .allocator = a,
        };
    }

    pub fn deinit(self: *MockMessageService) void {
        for (self.messages.items) |msg| {
            msg.deinit(self.allocator);
        }
        self.messages.deinit();
    }

    /// Simulate sending a message
    pub fn sendMessage(self: *MockMessageService, msg: SideEffect.Message) !void {
        try self.messages.ensureUnusedCapacity(1);
        const effect = SideEffect{ .send_message = msg };
        const copy = (try effect.clone(self.allocator)).send_message;
        self.messages.appendAssumeCapacity(.{ .to = copy.to, .payload = copy.payload });
    }

    /// Caller frees the outer slice with self.allocator. Records are borrowed
    /// until the next sendMessage, reset or deinit and must not be destroyed.
    pub fn getMessagesTo(self: *MockMessageService, participant: Address) ![]*const MessageRecord {
        var results = array_list.AlignedManaged(*const MessageRecord, null).init(self.allocator);
        defer results.deinit();

        for (self.messages.items) |*msg| {
            for (msg.to) |recipient| {
                if (std.mem.eql(u8, &recipient, &participant)) {
                    try results.append(msg);
                    break;
                }
            }
        }
        return results.toOwnedSlice();
    }

    /// Count messages of a specific type
    pub fn countSignedStateMessages(self: *MockMessageService) usize {
        var count: usize = 0;
        for (self.messages.items) |msg| {
            if (msg.payload == .signed_state) count += 1;
        }
        return count;
    }

    /// Reset all messages (for test isolation)
    pub fn reset(self: *MockMessageService) void {
        for (self.messages.items) |msg| {
            msg.deinit(self.allocator);
        }
        self.messages.clearRetainingCapacity();
    }
};
