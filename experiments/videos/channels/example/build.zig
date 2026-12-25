const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const channels = b.dependency("channels", .{ .target = target, .optimize = optimize });

    const exe = b.addExecutable(.{
        .name = "fund_channel",
        .root_module = b.createModule(.{
            .root_source_file = b.path("fund_channel.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "channels", .module = channels.module("channels") }},
        }),
    });
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Fund a two-party channel (append `-- bench` for timings)").dependOn(&run.step);
}
