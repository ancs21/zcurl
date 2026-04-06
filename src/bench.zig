const std = @import("std");
const zcurl = @import("zcurl");

const URL = "https://httpbin.org/get";
const ROUNDS = 10;

fn benchLibcurl(allocator: std.mem.Allocator) !void {
    var session = try zcurl.Session.init(allocator);
    defer session.deinit();

    var total_ns: u64 = 0;
    var times: [ROUNDS]u64 = undefined;

    for (0..ROUNDS) |i| {
        var timer = try std.time.Timer.start();
        const r = try session.get(URL);
        const elapsed = timer.read();
        r.deinit();

        times[i] = elapsed;
        total_ns += elapsed;

        const ms = elapsed / std.time.ns_per_ms;
        const tag: []const u8 = if (i == 0) " (cold)" else " (warm)";
        std.debug.print("    [{d:>2}] {d:>6}ms{s}\n", .{ i + 1, ms, tag });
    }

    const avg = total_ns / ROUNDS / std.time.ns_per_ms;
    const cold = times[0] / std.time.ns_per_ms;
    var warm_total: u64 = 0;
    for (times[1..]) |t| warm_total += t;
    const warm_avg = warm_total / (ROUNDS - 1) / std.time.ns_per_ms;

    std.debug.print("\n    cold:     {d}ms\n", .{cold});
    std.debug.print("    warm avg: {d}ms  (connection reused)\n", .{warm_avg});
    std.debug.print("    total:    {d}ms  ({d} requests)\n", .{ total_ns / std.time.ns_per_ms, ROUNDS });
    std.debug.print("    overall avg: {d}ms\n", .{avg});
}

fn benchCurlCli(allocator: std.mem.Allocator) !void {
    var total_ns: u64 = 0;
    var times: [ROUNDS]u64 = undefined;

    for (0..ROUNDS) |i| {
        var timer = try std.time.Timer.start();

        // Exactly how NullClaw does it: fork+exec curl
        var child = std.process.Child.init(
            &.{ "curl", "-s", "-X", "GET", URL },
            allocator,
        );
        child.stdin_behavior = .Pipe;
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Ignore;

        try child.spawn();
        if (child.stdin) |f| {
            f.close();
            child.stdin = null;
        }

        const stdout = try child.stdout.?.readToEndAlloc(allocator, 4 * 1024 * 1024);
        defer allocator.free(stdout);

        const term = try child.wait();
        const elapsed = timer.read();

        switch (term) {
            .Exited => |code| if (code != 0) return error.CurlFailed,
            else => return error.CurlFailed,
        }

        times[i] = elapsed;
        total_ns += elapsed;

        const ms = elapsed / std.time.ns_per_ms;
        std.debug.print("    [{d:>2}] {d:>6}ms\n", .{ i + 1, ms });
    }

    const avg = total_ns / ROUNDS / std.time.ns_per_ms;

    std.debug.print("\n    every request: fork + exec + DNS + TLS\n", .{});
    std.debug.print("    total:    {d}ms  ({d} requests)\n", .{ total_ns / std.time.ns_per_ms, ROUNDS });
    std.debug.print("    avg:      {d}ms\n", .{avg});
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();
    defer _ = zcurl.globalCleanup();

    std.debug.print(
        \\
        \\  zcurl benchmark: libcurl session vs curl CLI subprocess
        \\  URL: {s}
        \\  Rounds: {d}
        \\
        \\
    , .{ URL, ROUNDS });

    std.debug.print("── libcurl (session reuse) ──\n\n", .{});
    try benchLibcurl(allocator);

    std.debug.print("\n── curl CLI (fork+exec, no reuse) ──\n\n", .{});
    try benchCurlCli(allocator);

    std.debug.print(
        \\
        \\── Summary ──
        \\
        \\  libcurl: 1st request pays DNS+TLS, rest reuse connection
        \\  curl CLI: every request pays fork+exec+DNS+TLS
        \\
        \\
    , .{});
}
