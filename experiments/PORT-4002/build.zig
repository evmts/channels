const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Unit tests of the candidate need nothing but std.
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test", "Run candidate tests").dependOn(&b.addRunArtifact(tests).step);

    const wasm = b.addExecutable(.{ .name = "verify", .root_module = b.createModule(.{
        .root_source_file = b.path("src/wasm.zig"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
        .optimize = .ReleaseSmall,
        .strip = true,
    }) });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    b.step("wasm", "Build the receipt verifier").dependOn(&b.addInstallArtifact(wasm, .{}).step);

    // The comparison links the real upstream package.
    const channels = b.dependency("channels", .{ .target = target, .optimize = optimize }).module("channels");
    const bench = b.addExecutable(.{ .name = "bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/bench.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "channels", .module = channels }},
    }) });
    b.step("bench", "Build the side-by-side benchmark").dependOn(&b.addInstallArtifact(bench, .{}).step);
}
