const std = @import("std");
const zcurl = @import("zcurl");

const BASE = "https://httpbin.org";

fn printSep(title: []const u8) void {
    std.debug.print("\n{'='[0..60]}\n  {s}\n{'='[0..60]}\n\n", .{ "", title, "" });
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();
    defer _ = zcurl.globalCleanup();

    var session = try zcurl.Session.init(allocator);
    defer session.deinit();

    // ── 1. GET — basic ──────────────────────────────────────
    std.debug.print("\n[1] GET /get\n", .{});
    {
        const r = try session.get(BASE ++ "/get");
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 2. GET — query params ───────────────────────────────
    std.debug.print("\n[2] GET /get?name=zcurl&lang=zig\n", .{});
    {
        const r = try session.get(BASE ++ "/get?name=zcurl&lang=zig");
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 3. GET — custom headers ─────────────────────────────
    std.debug.print("\n[3] GET /headers (with custom headers)\n", .{});
    {
        const r = try session.request(BASE ++ "/headers", .{
            .headers = &.{
                .{ .name = "X-App", .value = "zcurl" },
                .{ .name = "X-Version", .value = "0.1.0" },
                .{ .name = "Accept", .value = "application/json" },
            },
        });
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 4. GET — user agent ─────────────────────────────────
    std.debug.print("\n[4] GET /user-agent\n", .{});
    {
        const r = try session.request(BASE ++ "/user-agent", .{
            .headers = &.{
                .{ .name = "User-Agent", .value = "zcurl/0.1.0 (Zig + libcurl)" },
            },
        });
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 5. POST — JSON ──────────────────────────────────────
    std.debug.print("\n[5] POST /post (JSON body)\n", .{});
    {
        const body =
            \\{"model":"gemini-2.0-flash","messages":[{"role":"user","content":"hello"}]}
        ;
        const r = try session.post(BASE ++ "/post", body);
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 6. POST — form data ─────────────────────────────────
    std.debug.print("\n[6] POST /post (form-urlencoded)\n", .{});
    {
        const r = try session.postForm(BASE ++ "/post", "username=admin&password=secret123");
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 7. PUT ──────────────────────────────────────────────
    std.debug.print("\n[7] PUT /put\n", .{});
    {
        const r = try session.put(BASE ++ "/put",
            \\{"id":42,"name":"updated-item"}
        );
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 8. PATCH ────────────────────────────────────────────
    std.debug.print("\n[8] PATCH /patch\n", .{});
    {
        const r = try session.request(BASE ++ "/patch", .{
            .method = .PATCH,
            .body =
            \\{"name":"patched-value"}
            ,
            .headers = &.{
                .{ .name = "Content-Type", .value = "application/json" },
            },
        });
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 9. DELETE ───────────────────────────────────────────
    std.debug.print("\n[9] DELETE /delete\n", .{});
    {
        const r = try session.delete(BASE ++ "/delete");
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 10. Auth — Bearer token ─────────────────────────────
    std.debug.print("\n[10] GET /bearer (auth)\n", .{});
    {
        const r = try session.request(BASE ++ "/bearer", .{
            .headers = &.{
                .{ .name = "Authorization", .value = "Bearer my-secret-token-123" },
            },
        });
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 11. Status codes ────────────────────────────────────
    std.debug.print("\n[11] GET /status/201, /status/404, /status/500\n", .{});
    {
        const codes = [_][:0]const u8{ BASE ++ "/status/201", BASE ++ "/status/404", BASE ++ "/status/500" };
        for (codes) |url| {
            const r = try session.get(url);
            defer r.deinit();
            std.debug.print("    {s} -> {d}\n", .{ url, r.status });
        }
    }

    // ── 12. Response inspection ─────────────────────────────
    std.debug.print("\n[12] GET /ip\n", .{});
    {
        const r = try session.get(BASE ++ "/ip");
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 13. Delay — timeout test ────────────────────────────
    std.debug.print("\n[13] GET /delay/1 (1s delay, 5s timeout)\n", .{});
    {
        const r = try session.request(BASE ++ "/delay/1", .{
            .timeout_secs = 5,
        });
        defer r.deinit();
        std.debug.print("    status: {d}, body: {d} bytes\n", .{ r.status, r.body.len });
    }

    // ── 14. Redirect ────────────────────────────────────────
    std.debug.print("\n[14] GET /redirect/2 (follows 2 redirects)\n", .{});
    {
        const r = try session.get(BASE ++ "/redirect/2");
        defer r.deinit();
        std.debug.print("    final status: {d}, body: {d} bytes\n", .{ r.status, r.body.len });
    }

    // ── 15. Gzip response ───────────────────────────────────
    std.debug.print("\n[15] GET /gzip (compressed response)\n", .{});
    {
        const r = try session.get(BASE ++ "/gzip");
        defer r.deinit();
        std.debug.print("    status: {d}\n    body:\n{s}\n", .{ r.status, r.body });
    }

    // ── 16. Connection reuse benchmark ──────────────────────
    std.debug.print("\n[16] Connection reuse: 5 sequential GETs to same host\n", .{});
    {
        var timer = try std.time.Timer.start();
        for (0..5) |i| {
            const r = try session.get(BASE ++ "/get");
            defer r.deinit();
            const lap = timer.lap();
            std.debug.print("    request {d}: {d}ms, status {d}\n", .{
                i + 1,
                lap / std.time.ns_per_ms,
                r.status,
            });
        }
    }

    // ── 17. Pool — multi-session ────────────────────────────
    std.debug.print("\n[17] Pool: acquire, use, release\n", .{});
    {
        var pool = zcurl.Pool.init(allocator, 4);
        defer pool.deinit();

        // Acquire two sessions
        const s1 = try pool.acquire();
        const s2 = try pool.acquire();

        const r1 = try s1.get(BASE ++ "/ip");
        defer r1.deinit();
        std.debug.print("    session 1: {s}", .{r1.body});

        const r2 = try s2.get(BASE ++ "/user-agent");
        defer r2.deinit();
        std.debug.print("    session 2: {s}", .{r2.body});

        // Release back to pool
        pool.release(s1);
        pool.release(s2);

        // Re-acquire reuses pooled session
        const s3 = try pool.acquire();
        const r3 = try s3.get(BASE ++ "/ip");
        defer r3.deinit();
        std.debug.print("    session 3 (reused): {s}", .{r3.body});
        pool.release(s3);
    }

    std.debug.print("\nDone. All requests used session-reused connections.\n", .{});
}
