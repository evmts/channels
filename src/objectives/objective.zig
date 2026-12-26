const std = @import("std");
const Allocator = std.mem.Allocator;
const types = @import("types.zig");
const DirectFundObjective = @import("directfund.zig").DirectFundObjective;

pub const ObjectiveId = types.ObjectiveId;
pub const ObjectiveType = types.ObjectiveType;
pub const ObjectiveStatus = types.ObjectiveStatus;
pub const WaitingFor = types.WaitingFor;
pub const SideEffect = types.SideEffect;
pub const CrankResult = types.CrankResult;
pub const ObjectiveEvent = types.ObjectiveEvent;

/// Only implemented protocols can be constructed. ObjectiveType remains the wire catalog.
pub const Objective = union(enum) {
    DirectFund: DirectFundObjective,

    pub fn id(self: Objective) ObjectiveId {
        return switch (self) {
            .DirectFund => |obj| obj.id,
        };
    }

    pub fn status(self: Objective) ObjectiveStatus {
        return switch (self) {
            .DirectFund => |obj| obj.status,
        };
    }

    pub fn waitingFor(self: Objective) WaitingFor {
        return switch (self) {
            .DirectFund => |obj| obj.waitingFor(),
        };
    }

    /// Mutates the objective on success. The caller owns the returned effects.
    /// On error the event may be retried without losing a transition.
    pub fn crank(self: *Objective, event: ObjectiveEvent, a: Allocator) !CrankResult {
        return switch (self.*) {
            .DirectFund => |*obj| try obj.crank(event, a),
        };
    }

    pub fn deinit(self: Objective, a: Allocator) void {
        switch (self) {
            .DirectFund => |obj| obj.deinit(a),
        }
    }
};
