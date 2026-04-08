# zcurl

A Zig wrapper around libcurl with session reuse, connection pooling, and sane defaults.

Reuses TCP connections and TLS sessions across requests to the same host, avoiding repeated DNS + connect + TLS handshake costs.

## Requirements

- Zig >= 0.15.0
- libcurl (system library)

## Installation

Add to your `build.zig.zon`:

```zig
.dependencies = .{
    .zcurl = .{
        .url = "https://github.com/ancs21/zcurl/archive/refs/tags/v0.0.1.tar.gz",
        .hash = "...", // zig build will tell you the expected hash
    },
},
```

Then in your `build.zig`:

```zig
const zcurl_dep = b.dependency("zcurl", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("zcurl", zcurl_dep.module("zcurl"));
exe.linkSystemLibrary("curl");
exe.root_module.link_libc = true;
```

## Usage

### Basic requests

```zig
const zcurl = @import("zcurl");

var session = try zcurl.Session.init(allocator);
defer session.deinit();

// GET
const resp = try session.get("https://api.example.com/data");
defer resp.deinit();
// resp.status, resp.body

// POST JSON
const post_resp = try session.post("https://api.example.com/data", "{\"key\":\"value\"}");
defer post_resp.deinit();

// POST form
const form_resp = try session.postForm("https://api.example.com/form", "user=alice&pass=secret");
defer form_resp.deinit();

// PUT, DELETE
const put_resp = try session.put("https://api.example.com/data/1", "{\"updated\":true}");
defer put_resp.deinit();

const del_resp = try session.delete("https://api.example.com/data/1");
defer del_resp.deinit();
```

### Custom requests

```zig
const resp = try session.request("https://api.example.com/data", .{
    .method = .PATCH,
    .body = "{\"name\":\"updated\"}",
    .headers = &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "Authorization", .value = "Bearer my-token" },
    },
    .timeout_secs = 15,
    .follow_redirects = false,
    .max_response_bytes = 1024 * 1024, // 1 MB limit
});
defer resp.deinit();
```

### Connection pooling (multi-threaded)

```zig
var pool = zcurl.Pool.init(allocator, 8); // max 8 idle sessions
defer pool.deinit();

// From any thread:
const session = try pool.acquire();
defer pool.release(session);

const resp = try session.get("https://api.example.com/data");
defer resp.deinit();
```

## Defaults

| Setting | Value |
|---------|-------|
| Timeout | 30s |
| Connect timeout | 10s |
| Max response size | 10 MB |
| Follow redirects | yes (up to 10) |
| TLS verification | enforced |
| Compression | accepted |
| TCP keep-alive | enabled |
| DNS cache | 5 minutes |

## Building

```sh
zig build          # build examples
zig build test     # run tests
zig build run      # run example
zig build bench    # run benchmark (libcurl vs curl CLI)
```

## License

MIT
