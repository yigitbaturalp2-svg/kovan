const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    // Varsayılan olarak hızlı derleme: `zig build` doğrudan kullanılabilir ikili üretir.
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "Derleme modu (varsayılan ReleaseFast)") orelse .ReleaseFast;

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const exe = b.addExecutable(.{ .name = "kovan", .root_module = mod });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    b.step("run", "Kovan'ı çalıştır").dependOn(&run_cmd.step);

    const tests = b.addTest(.{ .root_module = mod });
    b.step("test", "Testleri çalıştır").dependOn(&b.addRunArtifact(tests).step);
}
