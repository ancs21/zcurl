const std = @import("std");
const Allocator = std.mem.Allocator;

const c = @cImport({
    @cInclude("curl/curl.h");
});

// ── Global Init ────────────────────────────────────────────────

var global_init_state: enum(u8) { uninitialized, initialized } = .uninitialized;
var global_init_mutex: std.Thread.Mutex = .{};
var global_session_count: usize = 0;

fn ensureGlobalInit() void {
    global_init_mutex.lock();
    defer global_init_mutex.unlock();

    if (global_init_state == .uninitialized) {
        _ = c.curl_global_init(c.CURL_GLOBAL_DEFAULT);
        global_init_state = .initialized;
    }
    global_session_count += 1;
}

fn releaseGlobalRef() void {
    global_init_mutex.lock();
    defer global_init_mutex.unlock();

    if (global_session_count > 0) global_session_count -= 1;
}

/// Clean up global curl state. Returns false if sessions are still alive.
pub fn globalCleanup() bool {
    global_init_mutex.lock();
    defer global_init_mutex.unlock();

    if (global_session_count > 0) return false;

    if (global_init_state == .initialized) {
        c.curl_global_cleanup();
        global_init_state = .uninitialized;
    }
    return true;
}

// ── Types ──────────────────────────────────────────────────────

pub const Method = enum {
    GET,
    POST,
    PUT,
    DELETE,
    PATCH,
};

pub const Header = struct {
    name: []const u8,
    value: []const u8,
};

pub const Response = struct {
    status: u16,
    body: []u8,
    allocator: Allocator,

    pub fn deinit(self: Response) void {
        self.allocator.free(self.body);
    }
};

pub const RequestOptions = struct {
    method: Method = .GET,
    headers: []const Header = &.{},
    body: ?[]const u8 = null,
    timeout_secs: u32 = 30,
    connect_timeout_secs: u32 = 10,
    max_response_bytes: usize = 10 * 1024 * 1024, // 10 MB
    follow_redirects: bool = true,
    max_redirects: u32 = 10,
};

pub const SessionError = error{
    InitFailed,
    SetOptFailed,
    RequestFailed,
    OutOfMemory,
    InvalidUrl,
    InvalidHeader,
    ResponseTooLarge,
};

// ── Write Callback ─────────────────────────────────────────────

const WriteCtx = struct {
    buf: *std.ArrayListUnmanaged(u8),
    allocator: Allocator,
    oom: bool,
    too_large: bool,
    max_bytes: usize,
};

fn writeCallback(
    data: [*c]u8,
    size: c_uint,
    nmemb: c_uint,
    userdata: ?*anyopaque,
) callconv(.c) c_uint {
    const ctx: *WriteCtx = @ptrCast(@alignCast(userdata));
    const total: usize = @intCast(@as(c_ulong, size) * @as(c_ulong, nmemb));
    if (ctx.buf.items.len + total > ctx.max_bytes) {
        ctx.too_large = true;
        return 0;
    }
    ctx.buf.appendSlice(ctx.allocator, data[0..total]) catch {
        ctx.oom = true;
        return 0;
    };
    return @intCast(total);
}

// ── Session ────────────────────────────────────────────────────
//
// A Session holds a persistent curl easy handle. All requests made
// through the same Session reuse the underlying TCP connection and
// TLS session, avoiding the DNS + connect + TLS handshake cost on
// repeated calls to the same host.
//
// Thread safety: a Session is NOT thread-safe. Use one per thread
// or protect with a mutex. For multi-threaded workloads, create a
// Pool (see below).

pub const Session = struct {
    handle: *c.CURL,
    allocator: Allocator,

    fn setopt(handle: *c.CURL, option: anytype, value: anytype) SessionError!void {
        const opt: c.CURLoption = @bitCast(@as(c_int, option));
        if (c.curl_easy_setopt(handle, opt, value) != c.CURLE_OK)
            return SessionError.SetOptFailed;
    }

    fn applySessionDefaults(handle: *c.CURL) SessionError!void {
        // TCP keep-alive
        try setopt(handle, c.CURLOPT_TCP_KEEPALIVE, @as(c_long, 1));
        try setopt(handle, c.CURLOPT_TCP_KEEPIDLE, @as(c_long, 60));
        try setopt(handle, c.CURLOPT_TCP_KEEPINTVL, @as(c_long, 30));

        // Connection reuse
        try setopt(handle, c.CURLOPT_FORBID_REUSE, @as(c_long, 0));

        // TCP_NODELAY (disable Nagle's algorithm)
        try setopt(handle, c.CURLOPT_TCP_NODELAY, @as(c_long, 1));

        // Accept compressed responses
        try setopt(handle, c.CURLOPT_ACCEPT_ENCODING, "");

        // DNS cache timeout (5 minutes)
        try setopt(handle, c.CURLOPT_DNS_CACHE_TIMEOUT, @as(c_long, 300));

        // TLS verification — explicitly enforce
        try setopt(handle, c.CURLOPT_SSL_VERIFYPEER, @as(c_long, 1));
        try setopt(handle, c.CURLOPT_SSL_VERIFYHOST, @as(c_long, 2));

        // User-Agent (required by some services, e.g. Phoenix/Arize behind GCP LB)
        try setopt(handle, c.CURLOPT_USERAGENT, "zcurl/0.1");
    }

    pub fn init(allocator: Allocator) SessionError!Session {
        ensureGlobalInit();

        const handle = c.curl_easy_init() orelse return SessionError.InitFailed;
        errdefer c.curl_easy_cleanup(handle);

        try applySessionDefaults(handle);

        return .{ .handle = handle, .allocator = allocator };
    }

    pub fn deinit(self: *Session) void {
        c.curl_easy_cleanup(self.handle);
        self.handle = undefined;
        releaseGlobalRef();
    }

    /// Reset the handle for a new request while keeping the connection alive.
    fn resetForRequest(self: *Session, opts: RequestOptions) SessionError!void {
        c.curl_easy_reset(self.handle);

        try applySessionDefaults(self.handle);

        // Redirects — per-request config
        if (opts.follow_redirects) {
            try setopt(self.handle, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 1));
            try setopt(self.handle, c.CURLOPT_MAXREDIRS, @as(c_long, @intCast(opts.max_redirects)));
        } else {
            try setopt(self.handle, c.CURLOPT_FOLLOWLOCATION, @as(c_long, 0));
        }

        try setopt(self.handle, c.CURLOPT_TIMEOUT, @as(c_long, @intCast(opts.timeout_secs)));
        try setopt(self.handle, c.CURLOPT_CONNECTTIMEOUT, @as(c_long, @intCast(opts.connect_timeout_secs)));
    }

    /// Returns true if the slice contains \r or \n (CRLF injection).
    fn containsCrlf(s: []const u8) bool {
        for (s) |byte| {
            if (byte == '\r' or byte == '\n') return true;
        }
        return false;
    }

    /// Make an HTTP request. The Session reuses the TCP+TLS connection
    /// when calling the same host repeatedly.
    pub fn request(self: *Session, url: [:0]const u8, opts: RequestOptions) SessionError!Response {
        try self.resetForRequest(opts);

        try setopt(self.handle, c.CURLOPT_URL, url.ptr);

        // Method
        switch (opts.method) {
            .GET => {},
            .POST => try setopt(self.handle, c.CURLOPT_POST, @as(c_long, 1)),
            .PUT => try setopt(self.handle, c.CURLOPT_CUSTOMREQUEST, "PUT"),
            .DELETE => try setopt(self.handle, c.CURLOPT_CUSTOMREQUEST, "DELETE"),
            .PATCH => try setopt(self.handle, c.CURLOPT_CUSTOMREQUEST, "PATCH"),
        }

        // Body — set size BEFORE fields so libcurl doesn't use strlen() on binary data
        if (opts.body) |body| {
            try setopt(self.handle, c.CURLOPT_POSTFIELDSIZE, @as(c_long, @intCast(body.len)));
            try setopt(self.handle, c.CURLOPT_POSTFIELDS, body.ptr);
        }

        // Headers — validate against CRLF injection
        var header_list: ?*c.curl_slist = null;
        for (opts.headers) |hdr| {
            if (containsCrlf(hdr.name) or containsCrlf(hdr.value))
                return SessionError.InvalidHeader;

            const formatted = std.fmt.allocPrint(self.allocator, "{s}: {s}", .{ hdr.name, hdr.value }) catch
                return SessionError.OutOfMemory;
            defer self.allocator.free(formatted);
            const z = self.allocator.allocSentinel(u8, formatted.len, 0) catch
                return SessionError.OutOfMemory;
            defer self.allocator.free(z);
            @memcpy(z[0..formatted.len], formatted);
            header_list = c.curl_slist_append(header_list, z.ptr);
        }
        defer if (header_list) |list| c.curl_slist_free_all(list);
        if (header_list) |list| {
            try setopt(self.handle, c.CURLOPT_HTTPHEADER, list);
        }

        // Response buffer
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        errdefer buf.deinit(self.allocator);

        var ctx = WriteCtx{
            .buf = &buf,
            .allocator = self.allocator,
            .oom = false,
            .too_large = false,
            .max_bytes = opts.max_response_bytes,
        };
        try setopt(self.handle, c.CURLOPT_WRITEFUNCTION, &writeCallback);
        try setopt(self.handle, c.CURLOPT_WRITEDATA, @as(*anyopaque, @ptrCast(&ctx)));

        // Perform
        const res = c.curl_easy_perform(self.handle);
        if (ctx.too_large) return SessionError.ResponseTooLarge;
        if (ctx.oom) return SessionError.OutOfMemory;
        if (res != c.CURLE_OK) return SessionError.RequestFailed;

        // Status code
        var status_code: c_long = 0;
        _ = c.curl_easy_getinfo(self.handle, c.CURLINFO_RESPONSE_CODE, &status_code);

        return .{
            .status = @intCast(status_code),
            .body = buf.toOwnedSlice(self.allocator) catch return SessionError.OutOfMemory,
            .allocator = self.allocator,
        };
    }

    // ── Convenience Methods ────────────────────────────────────

    pub fn get(self: *Session, url: [:0]const u8) SessionError!Response {
        return self.request(url, .{});
    }

    pub fn post(self: *Session, url: [:0]const u8, body: []const u8) SessionError!Response {
        return self.request(url, .{
            .method = .POST,
            .body = body,
            .headers = &.{.{ .name = "Content-Type", .value = "application/json" }},
        });
    }

    pub fn postForm(self: *Session, url: [:0]const u8, body: []const u8) SessionError!Response {
        return self.request(url, .{
            .method = .POST,
            .body = body,
            .headers = &.{.{ .name = "Content-Type", .value = "application/x-www-form-urlencoded" }},
        });
    }

    pub fn put(self: *Session, url: [:0]const u8, body: []const u8) SessionError!Response {
        return self.request(url, .{
            .method = .PUT,
            .body = body,
            .headers = &.{.{ .name = "Content-Type", .value = "application/json" }},
        });
    }

    pub fn delete(self: *Session, url: [:0]const u8) SessionError!Response {
        return self.request(url, .{ .method = .DELETE });
    }
};

// ── Pool ───────────────────────────────────────────────────────
//
// Thread-safe pool of Sessions. Each acquire() returns a Session
// that reuses connections. Return it with release() when done.
// Use this for multi-threaded workloads (e.g. gateway handling
// concurrent webhook deliveries).

pub const Pool = struct {
    sessions: std.ArrayListUnmanaged(*Session),
    allocator: Allocator,
    mutex: std.Thread.Mutex,
    max_size: usize,

    pub fn init(allocator: Allocator, max_size: usize) Pool {
        return .{
            .sessions = .empty,
            .allocator = allocator,
            .mutex = .{},
            .max_size = max_size,
        };
    }

    pub fn deinit(self: *Pool) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        for (self.sessions.items) |session| {
            session.deinit();
            self.allocator.destroy(session);
        }
        self.sessions.deinit(self.allocator);
    }

    /// Get a session from the pool (or create a new one).
    pub fn acquire(self: *Pool) SessionError!*Session {
        self.mutex.lock();
        if (self.sessions.items.len > 0) {
            const session = self.sessions.pop().?;
            self.mutex.unlock();
            return session;
        }
        self.mutex.unlock();

        const session = self.allocator.create(Session) catch return SessionError.OutOfMemory;
        errdefer self.allocator.destroy(session);
        session.* = try Session.init(self.allocator);
        return session;
    }

    /// Return a session to the pool for reuse.
    pub fn release(self: *Pool, session: *Session) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.sessions.items.len < self.max_size) {
            self.sessions.append(self.allocator, session) catch {
                session.deinit();
                self.allocator.destroy(session);
                return;
            };
        } else {
            session.deinit();
            self.allocator.destroy(session);
        }
    }
};

// ── Tests ──────────────────────────────────────────────────────

test "session init and deinit" {
    var session = try Session.init(std.testing.allocator);
    defer session.deinit();
}

test "pool init and deinit" {
    var pool = Pool.init(std.testing.allocator, 4);
    defer pool.deinit();
}

test "pool acquire and release" {
    var pool = Pool.init(std.testing.allocator, 4);
    defer pool.deinit();

    const s1 = try pool.acquire();
    const s2 = try pool.acquire();

    pool.release(s1);
    pool.release(s2);

    // Re-acquire should return pooled sessions
    const s3 = try pool.acquire();
    pool.release(s3);
}

test "pool max size eviction" {
    var pool = Pool.init(std.testing.allocator, 1);
    defer pool.deinit();

    const s1 = try pool.acquire();
    const s2 = try pool.acquire();

    pool.release(s1); // fits in pool
    pool.release(s2); // exceeds max_size, destroyed
}

test "session get request" {
    var session = try Session.init(std.testing.allocator);
    defer session.deinit();

    const resp = try session.get("https://httpbin.org/get");
    defer resp.deinit();

    try std.testing.expect(resp.status == 200);
    try std.testing.expect(resp.body.len > 0);
}

test "session post request" {
    var session = try Session.init(std.testing.allocator);
    defer session.deinit();

    const resp = try session.post("https://httpbin.org/post", "{\"hello\":\"world\"}");
    defer resp.deinit();

    try std.testing.expect(resp.status == 200);
    try std.testing.expect(resp.body.len > 0);
}

test "session reuse connection — two GETs same host" {
    var session = try Session.init(std.testing.allocator);
    defer session.deinit();

    const r1 = try session.get("https://httpbin.org/get");
    defer r1.deinit();
    try std.testing.expect(r1.status == 200);

    // Second request reuses TCP+TLS from first
    const r2 = try session.get("https://httpbin.org/headers");
    defer r2.deinit();
    try std.testing.expect(r2.status == 200);
}

test "session custom headers" {
    var session = try Session.init(std.testing.allocator);
    defer session.deinit();

    const resp = try session.request("https://httpbin.org/headers", .{
        .headers = &.{
            .{ .name = "X-Custom", .value = "test-value" },
            .{ .name = "Authorization", .value = "Bearer fake-token" },
        },
    });
    defer resp.deinit();

    try std.testing.expect(resp.status == 200);
}

test "session delete request" {
    var session = try Session.init(std.testing.allocator);
    defer session.deinit();

    const resp = try session.delete("https://httpbin.org/delete");
    defer resp.deinit();

    try std.testing.expect(resp.status == 200);
}

test "session put request" {
    var session = try Session.init(std.testing.allocator);
    defer session.deinit();

    const resp = try session.put("https://httpbin.org/put", "{\"key\":\"value\"}");
    defer resp.deinit();

    try std.testing.expect(resp.status == 200);
}
