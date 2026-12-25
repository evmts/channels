//! Keeps a participant from signing two different states for one turn, also after a crash,
//! from an old backup or on a new device. Opt in with `DirectFundObjective.signer`.
//!
//! Each signature is synced to a local file before it is returned. After a restart that file
//! may be out of date, so nothing is signed until `restore` gets another participant's
//! history. A signature that only a lost file had seen cannot be recovered.
const std = @import("std");
const types = @import("../state/types.zig");
const channelId = @import("../state/channel_id.zig").channelId;
const hashState = @import("../state/hash.zig").hashState;
const signature = @import("../crypto/signature.zig");
const eql = std.mem.eql;

const header_len = 32; // channel id
const record_len = 125; // signer 20, turn 8, state hash 32, signature 65

pub const SigningGuard = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    file: std.Io.File,
    me: types.Address,
    key: types.Bytes32,
    /// Same bytes as the file. Send them to a participant who has to restore.
    history: std.ArrayList(u8) = .empty,
    ready: bool = false,

    /// Fails with `error.WouldBlock` while another process has the file open, and with
    /// `error.DamagedHistory` if more than the last write is damaged.
    pub fn open(io: std.Io, dir: std.Io.Dir, path: []const u8, fixed: types.FixedPart, me: types.Address, key: types.Bytes32, gpa: std.mem.Allocator) !SigningGuard {
        const file = try dir.createFile(io, path, .{ .read = true, .truncate = false, .lock = .exclusive, .lock_nonblocking = true });
        var self: SigningGuard = .{ .gpa = gpa, .io = io, .file = file, .me = me, .key = key };
        errdefer self.deinit();
        const id = try channelId(fixed, gpa);
        try self.history.resize(gpa, @intCast(@max(header_len, try file.length(io))));
        const items = self.history.items;
        const read = try file.readPositionalAll(io, items, 0);
        if (read >= header_len and !eql(u8, items[0..header_len], &id)) return error.WrongChannel;
        items[0..header_len].* = id;
        var len: usize = header_len;
        while (len + record_len <= items.len and valid(items[len..][0..record_len])) len += record_len;
        if (items.len - len > record_len) return error.DamagedHistory;
        // Drop an interrupted last write. Its signature was never returned.
        self.history.items.len = len;
        try file.writePositionalAll(io, &id, 0);
        try file.setLength(io, len);
        try file.sync(io);
        return self;
    }

    pub fn deinit(self: *SigningGuard) void {
        self.history.deinit(self.gpa);
        self.file.close(self.io);
    }

    /// Adds what other participants' histories have and this one lacks, then allows signing.
    pub fn restore(self: *SigningGuard, histories: []const []const u8) !void {
        self.ready = false;
        if (histories.len == 0) return error.NoAnswer;
        for (histories) |other| {
            if (other.len < header_len or (other.len - header_len) % record_len != 0 or !eql(u8, other[0..header_len], self.history.items[0..header_len])) return error.InvalidHistory;
            var at: usize = header_len;
            while (at < other.len) : (at += record_len) try self.add(other[at..][0..record_len]);
        }
        self.ready = true;
    }

    /// Signing the same state again returns the same signature.
    pub fn signState(self: *SigningGuard, state: types.State) !types.Signature {
        if (!self.ready) return error.RestoreRequired;
        const sig = try signature.signHash(try hashState(state, self.gpa), self.key);
        try self.accept(state, sig, self.me);
        return sig;
    }

    /// Stores a received signature, so that its signer can restore from this history.
    pub fn accept(self: *SigningGuard, state: types.State, sig: types.Signature, signer: types.Address) !void {
        const id = try channelId(state.fixedPart(), self.gpa);
        if (!eql(u8, &id, self.history.items[0..header_len])) return error.WrongChannel;
        var record: [record_len]u8 = undefined;
        record[0..20].* = signer;
        std.mem.writeInt(u64, record[20..28], state.turn_num, .big);
        record[28..60].* = try hashState(state, self.gpa);
        record[60..].* = sig.toBytes();
        try self.add(&record);
    }

    fn add(self: *SigningGuard, record: *const [record_len]u8) !void {
        var at: usize = header_len;
        while (at < self.history.items.len) : (at += record_len) {
            const known = self.history.items[at..][0..record_len];
            if (!eql(u8, known[0..28], record[0..28])) continue;
            return if (eql(u8, known[28..60], record[28..60])) {} else error.AlreadySigned;
        }
        if (!valid(record)) return error.InvalidSignature;
        // Remembered only once it is on disk, so a failed write does not count as stored.
        try self.history.ensureUnusedCapacity(self.gpa, record_len);
        try self.file.writePositionalAll(self.io, record, self.history.items.len);
        try self.file.sync(self.io);
        self.history.appendSliceAssumeCapacity(record);
    }

    fn valid(record: *const [record_len]u8) bool {
        return signature.verifySignature(record[28..60].*, .fromBytes(record[60..].*), record[0..20].*) catch false;
    }
};
