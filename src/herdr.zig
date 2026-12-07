//! herdr soket API istemcisi ve ajan istatistikleri.
//!
//! Kovan herdr'yi yoklamaz (polling yok). Açılışta bir kez `pane.list` ve
//! `agent.list` okur, sonra `events.subscribe` ile durum değişikliklerini
//! dinler. Yeni bir bölme açılınca ya da kapanınca abonelik yenilenir.
const std = @import("std");
const sys = @import("sys.zig");
const c = std.c;
const json = std.json;

pub const Status = enum(u8) {
    unknown = 0,
    idle = 1,
    done = 2,
    working = 3,
    blocked = 4,

    pub fn parse(s: []const u8) Status {
        // herdr-core "error" da bildirebilir: kullanıcının bakması gerekir.
        if (std.mem.eql(u8, s, "error")) return .blocked;
        inline for (@typeInfo(Status).@"enum".fields) |f| {
            if (std.mem.eql(u8, s, f.name)) return @enumFromInt(f.value);
        }
        return .unknown;
    }

    pub fn label(self: Status) []const u8 {
        return switch (self) {
            .working => "çalışıyor",
            .blocked => "onay bekliyor",
            .idle => "boşta",
            .done => "bitti",
            .unknown => "bilinmiyor",
        };
    }
};

pub const timeline_buckets = 60; // 60 x 10 sn = son 10 dakika
pub const bucket_ms = 10_000;

pub const Agent = struct {
    pane_id: []u8,
    workspace_id: []u8,
    kind: []u8, // "claude", "codex" ...
    name: []u8, // kullanıcı adı (varsa)
    cwd: []u8,
    status: Status = .unknown,
    since_ms: i64,
    first_seen_ms: i64,
    totals: [5]i64 = .{ 0, 0, 0, 0, 0 },
    blocked_count: u32 = 0,
    wait_total_ms: i64 = 0,
    waits: u32 = 0,
    changes: u64 = 0,
    alive: bool = true,
    tl: [timeline_buckets]u8 = [_]u8{0} ** timeline_buckets,
    tl_bucket: [timeline_buckets]i64 = [_]i64{-1} ** timeline_buckets,
    last_bucket: i64 = -1,

    pub fn timeIn(self: *const Agent, s: Status, now: i64) i64 {
        var t = self.totals[@intFromEnum(s)];
        if (self.status == s and self.alive) t += now - self.since_ms;
        return t;
    }

    pub fn avgWait(self: *const Agent) i64 {
        if (self.waits == 0) return 0;
        return @divTrunc(self.wait_total_ms, self.waits);
    }

    fn mark(self: *Agent, b: i64, s: Status) void {
        const i: usize = @intCast(@mod(b, timeline_buckets));
        if (self.tl_bucket[i] != b) {
            self.tl_bucket[i] = b;
            self.tl[i] = @intFromEnum(s);
        } else if (@intFromEnum(s) > self.tl[i]) {
            self.tl[i] = @intFromEnum(s);
        }
    }

    /// Zaman çizelgesini `now` anına kadar mevcut durumla doldurur.
    pub fn advance(self: *Agent, now: i64) void {
        if (!self.alive) return;
        const b = @divTrunc(now, bucket_ms);
        if (self.last_bucket < 0) self.last_bucket = b;
        var bb = @max(self.last_bucket, b - timeline_buckets);
        while (bb <= b) : (bb += 1) self.mark(bb, self.status);
        self.last_bucket = b;
    }

    pub fn bucketAt(self: *const Agent, b: i64) ?Status {
        const i: usize = @intCast(@mod(b, timeline_buckets));
        if (self.tl_bucket[i] != b) return null;
        return @enumFromInt(self.tl[i]);
    }

    pub fn setStatus(self: *Agent, s: Status, now: i64) bool {
        self.advance(now);
        if (s == self.status) return false;
        const old = self.status;
        const dur = now - self.since_ms;
        self.totals[@intFromEnum(old)] += dur;
        if (old == .blocked) {
            self.waits += 1;
            self.wait_total_ms += dur;
        }
        if (s == .blocked) self.blocked_count += 1;
        self.status = s;
        self.since_ms = now;
        self.changes += 1;
        self.mark(@divTrunc(now, bucket_ms), s);
        return true;
    }

    pub fn displayName(self: *const Agent) []const u8 {
        if (self.name.len > 0) return self.name;
        if (self.kind.len > 0) return self.kind;
        return "?";
    }

    fn deinit(self: *Agent, gpa: std.mem.Allocator) void {
        gpa.free(self.pane_id);
        gpa.free(self.workspace_id);
        gpa.free(self.kind);
        gpa.free(self.name);
        gpa.free(self.cwd);
    }
};

/// Satır satır JSON okuyan soket bağlantısı.
pub const Conn = struct {
    fd: sys.Fd,
    buf: std.ArrayList(u8) = .empty,
    start: usize = 0,

    pub fn connect(path: []const u8) !Conn {
        const fd = c.socket(c.AF.UNIX, c.SOCK.STREAM, 0);
        if (fd < 0) return error.SocketFailed;
        errdefer sys.close(fd);
        var addr = std.mem.zeroes(c.sockaddr.un);
        addr.family = c.AF.UNIX;
        if (path.len >= addr.path.len) return error.NameTooLong;
        @memcpy(addr.path[0..path.len], path);
        if (c.connect(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.un)) != 0) return error.ConnectFailed;
        return .{ .fd = fd };
    }

    pub fn deinit(self: *Conn, gpa: std.mem.Allocator) void {
        sys.close(self.fd);
        self.buf.deinit(gpa);
    }

    /// Okunabilir veriyi tampona ekler. Bağlantı kapandıysa false döner.
    pub fn fill(self: *Conn, gpa: std.mem.Allocator) !bool {
        if (self.start > 0) {
            const rest = self.buf.items.len - self.start;
            std.mem.copyForwards(u8, self.buf.items[0..rest], self.buf.items[self.start..]);
            self.buf.items.len = rest;
            self.start = 0;
        }
        var chunk: [65536]u8 = undefined;
        const n = c.read(self.fd, &chunk, chunk.len);
        if (n < 0) {
            if (sys.errno(n) == .INTR or sys.errno(n) == .AGAIN) return true;
            return false;
        }
        if (n == 0) return false;
        try self.buf.appendSlice(gpa, chunk[0..@intCast(n)]);
        return true;
    }

    pub fn nextLine(self: *Conn) ?[]const u8 {
        const rest = self.buf.items[self.start..];
        const nl = std.mem.indexOfScalar(u8, rest, '\n') orelse return null;
        self.start += nl + 1;
        return rest[0..nl];
    }

    /// İstek gönderir ve yanıt satırını bekler (en fazla `timeout_ms`).
    pub fn request(self: *Conn, gpa: std.mem.Allocator, line: []const u8, timeout_ms: i32) ![]u8 {
        try sys.writeAll(self.fd, line);
        try sys.writeAll(self.fd, "\n");
        const deadline = sys.nowMs() + timeout_ms;
        while (true) {
            if (self.nextLine()) |l| return gpa.dupe(u8, l);
            const left = deadline - sys.nowMs();
            if (left <= 0) return error.Timeout;
            var pfd = [_]c.pollfd{.{ .fd = self.fd, .events = c.POLL.IN, .revents = 0 }};
            _ = c.poll(&pfd, 1, @intCast(left));
            if (!try self.fill(gpa)) return error.Closed;
        }
    }
};

pub fn socketPath(buf: []u8) ?[]const u8 {
    if (sys.getenv("HERDR_SOCKET_PATH")) |p| return p;
    const home = sys.getenv("HOME") orelse return null;
    const cfg = sys.getenv("XDG_CONFIG_HOME");
    var fba = std.heap.FixedBufferAllocator.init(buf);
    const a = fba.allocator();
    const base = if (cfg) |x| x else (std.fs.path.join(a, &.{ home, ".config" }) catch return null);
    if (sys.getenv("HERDR_SESSION")) |s|
        return std.fs.path.join(a, &.{ base, "herdr", "sessions", s, "herdr.sock" }) catch null;
    return std.fs.path.join(a, &.{ base, "herdr", "herdr.sock" }) catch null;
}

/// herdr-core (`hc`) soketi: herdr-app'teki ajanlar buradan gelir.
pub fn coreSocketPath(buf: []u8) ?[]const u8 {
    if (sys.getenv("HC_SOCKET")) |p| return p;
    // herdr-core her terminaline kendi soketini verir (herdr-app içinde açıldıysak).
    if (sys.getenv("HC_TERMINAL_SOCKET")) |p| return p;
    const session = sys.getenv("HC_SESSION") orelse "default";
    var fba = std.heap.FixedBufferAllocator.init(buf);
    const a = fba.allocator();
    if (sys.getenv("XDG_RUNTIME_DIR")) |rt| {
        const name = std.fmt.allocPrint(a, "{s}.sock", .{session}) catch return null;
        return std.fs.path.join(a, &.{ rt, "herdr-core", name }) catch null;
    }
    const run_dir = std.fmt.allocPrint(a, "/run/user/{d}", .{c.getuid()}) catch return null;
    if (sys.stat(run_dir).kind == .dir) {
        const name = std.fmt.allocPrint(a, "{s}.sock", .{session}) catch return null;
        return std.fs.path.join(a, &.{ run_dir, "herdr-core", name }) catch null;
    }
    const state = if (sys.getenv("XDG_STATE_HOME")) |x| x else blk: {
        const home = sys.getenv("HOME") orelse return null;
        break :blk std.fs.path.join(a, &.{ home, ".local", "state" }) catch return null;
    };
    const name = std.fmt.allocPrint(a, "{s}.sock", .{session}) catch return null;
    return std.fs.path.join(a, &.{ state, "herdr-core", session, name }) catch null;
}

/// Ajan bilgisinin geldiği yer.
pub const Backend = enum {
    /// herdr TUI soket API'si (herdr-plugin olarak açıldığında)
    tui,
    /// herdr-core JSON-RPC (herdr-app içinde açıldığında)
    core,

    pub fn label(self: Backend) []const u8 {
        return switch (self) {
            .tui => "herdr",
            .core => "herdr-core",
        };
    }
};

/// Ortama bakarak hangi kaynağın kullanılacağını seçer.
pub fn pickBackend(tui_path: []const u8, core_path: []const u8) Backend {
    if (sys.getenv("KOVAN_KAYNAK")) |k| {
        if (std.mem.eql(u8, k, "core") or std.mem.eql(u8, k, "herdr-core")) return .core;
        return .tui;
    }
    // herdr TUI kendi bölmelerine HERDR_ENV=1 verir.
    if (sys.getenv("HERDR_ENV") != null or sys.getenv("HERDR_SOCKET_PATH") != null) return .tui;
    if (sys.getenv("HC_TERMINAL_SOCKET") != null or sys.getenv("HC_SOCKET") != null or sys.getenv("HC_SESSION") != null) return .core;
    if (sys.exists(tui_path)) return .tui;
    if (sys.exists(core_path)) return .core;
    return .tui;
}

pub const Hub = struct {
    gpa: std.mem.Allocator,
    sock_path: []const u8,
    backend: Backend = .tui,
    agents: std.ArrayList(Agent) = .empty,
    panes: std.ArrayList([]u8) = .empty,
    sub: ?Conn = null,
    connected: bool = false,
    events: u64 = 0,
    requests: u64 = 0,
    last_try_ms: i64 = -100_000,
    last_error: []const u8 = "",
    log_path: ?[]const u8 = null,

    pub fn deinit(self: *Hub) void {
        for (self.agents.items) |*a| a.deinit(self.gpa);
        self.agents.deinit(self.gpa);
        self.freePanes();
        self.panes.deinit(self.gpa);
        if (self.sub) |*s| s.deinit(self.gpa);
    }

    fn freePanes(self: *Hub) void {
        for (self.panes.items) |p| self.gpa.free(p);
        self.panes.clearRetainingCapacity();
    }

    pub fn fd(self: *const Hub) ?sys.Fd {
        return if (self.sub) |s| s.fd else null;
    }

    fn call(self: *Hub, method: []const u8, params: []const u8) !json.Parsed(json.Value) {
        var conn = try Conn.connect(self.sock_path);
        defer conn.deinit(self.gpa);
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(self.gpa);
        try line.print(self.gpa, "{{\"id\":\"kovan\",\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        const resp = try conn.request(self.gpa, line.items, 3000);
        defer self.gpa.free(resp);
        self.requests += 1;
        return json.parseFromSlice(json.Value, self.gpa, resp, .{ .allocate = .alloc_always });
    }

    /// Bağlı değilse bağlanmayı dener (en fazla 3 saniyede bir).
    pub fn ensure(self: *Hub, now: i64) void {
        if (self.connected) return;
        if (now - self.last_try_ms < 3000) return;
        self.last_try_ms = now;
        self.resync(now) catch |e| {
            self.connected = false;
            self.last_error = @errorName(e);
            if (self.sub) |*s| s.deinit(self.gpa);
            self.sub = null;
        };
    }

    /// Bölme listesini ve ajanları okur, aboneliği yeniden kurar.
    pub fn resync(self: *Hub, now: i64) !void {
        if (self.backend == .core) return self.resyncCore(now);
        // 1) Bölmeler
        {
            const p = try self.call("pane.list", "{}");
            defer p.deinit();
            self.freePanes();
            const arr = field(p.value, &.{ "result", "panes" }) orelse return error.BadResponse;
            if (arr != .array) return error.BadResponse;
            for (arr.array.items) |pane| {
                const id = str(pane, "pane_id") orelse continue;
                try self.panes.append(self.gpa, try self.gpa.dupe(u8, id));
            }
        }
        // 2) Abonelik: yaşam döngüsü + her bölmenin ajan durumu
        {
            var req: std.ArrayList(u8) = .empty;
            defer req.deinit(self.gpa);
            try req.appendSlice(self.gpa, "{\"id\":\"kovan-sub\",\"method\":\"events.subscribe\",\"params\":{\"subscriptions\":[" ++
                "{\"type\":\"pane.created\"},{\"type\":\"pane.closed\"},{\"type\":\"pane.exited\"}," ++
                "{\"type\":\"pane.agent_detected\"},{\"type\":\"pane.updated\"}");
            for (self.panes.items) |id| {
                try req.print(self.gpa, ",{{\"type\":\"pane.agent_status_changed\",\"pane_id\":\"{s}\"}}", .{id});
            }
            try req.appendSlice(self.gpa, "]}}");
            if (self.sub) |*s| s.deinit(self.gpa);
            self.sub = null;
            var conn = try Conn.connect(self.sock_path);
            errdefer conn.deinit(self.gpa);
            const ack = try conn.request(self.gpa, req.items, 3000);
            defer self.gpa.free(ack);
            if (std.mem.indexOf(u8, ack, "subscription_started") == null) return error.SubscribeFailed;
            self.sub = conn;
            self.requests += 1;
        }
        // 3) Ajanların güncel durumu (abonelikten sonra, olay kaçmasın diye)
        {
            const p = try self.call("agent.list", "{}");
            defer p.deinit();
            const arr = field(p.value, &.{ "result", "agents" }) orelse return error.BadResponse;
            if (arr != .array) return error.BadResponse;
            for (self.agents.items) |*a| a.alive = false;
            for (arr.array.items) |info| try self.applyInfo(info, now);
            for (self.agents.items) |*a| {
                if (!a.alive and a.status != .unknown) {
                    _ = a.setStatus(.unknown, now);
                }
            }
        }
        self.connected = true;
        self.last_error = "";
    }

    /// herdr-core: tek bağlantı, `events.subscribe` hem anlık görüntüyü
    /// hem de sonraki olayları getirir.
    fn resyncCore(self: *Hub, now: i64) !void {
        if (self.sub) |*s| s.deinit(self.gpa);
        self.sub = null;
        var conn = try Conn.connect(self.sock_path);
        errdefer conn.deinit(self.gpa);
        const resp = try conn.request(self.gpa, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"events.subscribe\",\"params\":{}}", 3000);
        defer self.gpa.free(resp);
        self.requests += 1;
        const parsed = try json.parseFromSlice(json.Value, self.gpa, resp, .{});
        defer parsed.deinit();
        const terms = field(parsed.value, &.{ "result", "terminals" }) orelse return error.BadResponse;
        if (terms != .array) return error.BadResponse;
        for (self.agents.items) |*a| a.alive = false;
        for (terms.array.items) |t| {
            const addr = str(t, "address") orelse continue;
            if (!std.mem.eql(u8, str(t, "state") orelse "", "live")) continue;
            const st = t.object.get("status") orelse continue;
            if (st != .object) continue;
            const kind = coreKind(st, t);
            const fresh = self.find(addr) == null;
            const a = try self.upsert(addr, kind, now);
            a.alive = true;
            const status = Status.parse(str(st, "state") orelse "unknown");
            if (fresh and a.changes == 0) {
                a.status = status;
                a.since_ms = now;
            } else _ = self.setAgentStatus(a, status, now);
            if (str(t, "name")) |n| try replace(self.gpa, &a.name, n);
            if (str(t, "cwd")) |w| try replace(self.gpa, &a.cwd, w);
        }
        for (self.agents.items) |*a| {
            if (!a.alive and a.status != .unknown) _ = a.setStatus(.unknown, now);
        }
        self.sub = conn;
        self.connected = true;
        self.last_error = "";
    }

    fn coreKind(status: json.Value, term: json.Value) []const u8 {
        if (str(status, "app")) |app| {
            if (app.len > 0) return app;
        }
        if (term != .object) return "ajan";
        if (term.object.get("foreground")) |fg| {
            if (str(fg, "name")) |n| return n;
        }
        return "ajan";
    }

    /// herdr-core bildirimi. Yeniden eşitleme gerekiyorsa true.
    fn applyCore(self: *Hub, v: json.Value, now: i64) bool {
        const method = str(v, "method") orelse return false;
        if (std.mem.eql(u8, method, "missed")) return true;
        if (!std.mem.eql(u8, method, "event")) return false;
        const params = v.object.get("params") orelse return false;
        const addr = str(params, "terminal") orelse return false;
        const typ = str(params, "type") orelse return false;
        const data = params.object.get("data") orelse return false;
        if (std.mem.eql(u8, typ, "status")) {
            const st = if (data == .object) data.object.get("status") else null;
            if (st == null or st.? != .object) {
                // Durum silindi: program bitti ya da bildirmeyi bıraktı.
                if (self.find(addr)) |a| {
                    _ = self.setAgentStatus(a, .unknown, now);
                    a.alive = false;
                }
                return false;
            }
            const kind = coreKind(st.?, .null);
            const a = self.upsert(addr, kind, now) catch return false;
            a.alive = true;
            _ = self.setAgentStatus(a, Status.parse(str(st.?, "state") orelse "unknown"), now);
        } else if (std.mem.eql(u8, typ, "finished") or std.mem.eql(u8, typ, "removed") or std.mem.eql(u8, typ, "lost")) {
            if (self.find(addr)) |a| {
                _ = self.setAgentStatus(a, .unknown, now);
                a.alive = false;
            }
        } else if (std.mem.eql(u8, typ, "restarted")) {
            return true;
        }
        return false;
    }

    fn find(self: *Hub, pane_id: []const u8) ?*Agent {
        for (self.agents.items) |*a| {
            if (a.alive and std.mem.eql(u8, a.pane_id, pane_id)) return a;
        }
        return null;
    }

    fn findAny(self: *Hub, pane_id: []const u8) ?*Agent {
        if (self.find(pane_id)) |a| return a;
        for (self.agents.items) |*a| {
            if (std.mem.eql(u8, a.pane_id, pane_id)) return a;
        }
        return null;
    }

    fn applyInfo(self: *Hub, info: json.Value, now: i64) !void {
        const pane_id = str(info, "pane_id") orelse return;
        const kind = str(info, "agent") orelse return;
        const status = Status.parse(str(info, "agent_status") orelse "unknown");
        const fresh = self.find(pane_id) == null;
        const a = try self.upsert(pane_id, kind, now);
        a.alive = true;
        if (fresh and a.changes == 0) {
            // Kovan açılmadan önceki durum: sayaçlara yazma, yalnızca başlat.
            a.status = status;
            a.since_ms = now;
        }
        if (str(info, "name")) |n| try replace(self.gpa, &a.name, n);
        if (str(info, "cwd")) |w| try replace(self.gpa, &a.cwd, w);
        if (str(info, "workspace_id")) |w| try replace(self.gpa, &a.workspace_id, w);
        if (self.setAgentStatus(a, status, now)) {}
    }

    fn upsert(self: *Hub, pane_id: []const u8, kind: []const u8, now: i64) !*Agent {
        if (self.findAny(pane_id)) |a| {
            if (!std.mem.eql(u8, a.kind, kind)) {
                // Bölmede başka bir ajan başladı: yeni kayıt aç.
                a.alive = false;
            } else {
                if (!a.alive) {
                    a.alive = true;
                    a.since_ms = now;
                }
                return a;
            }
        }
        try self.agents.append(self.gpa, .{
            .pane_id = try self.gpa.dupe(u8, pane_id),
            .workspace_id = try self.gpa.dupe(u8, ""),
            .kind = try self.gpa.dupe(u8, kind),
            .name = try self.gpa.dupe(u8, ""),
            .cwd = try self.gpa.dupe(u8, ""),
            .since_ms = now,
            .first_seen_ms = now,
        });
        return &self.agents.items[self.agents.items.len - 1];
    }

    fn setAgentStatus(self: *Hub, a: *Agent, s: Status, now: i64) bool {
        const changed = a.setStatus(s, now);
        if (changed) self.logTransition(a, s);
        return changed;
    }

    fn logTransition(self: *Hub, a: *const Agent, s: Status) void {
        const path = self.log_path orelse return;
        var buf: [512]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "{d}\t{s}\t{s}\t{s}\n", .{ sys.unixSec(), a.kind, a.pane_id, @tagName(s) }) catch return;
        sys.appendFile(path, line) catch {};
    }

    pub fn logMarker(self: *Hub, what: []const u8) void {
        const path = self.log_path orelse return;
        var buf: [128]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "{d}\t-\t-\t{s}\n", .{ sys.unixSec(), what }) catch return;
        sys.appendFile(path, line) catch {};
    }

    /// Abonelik soketinden gelen olayları işler. Değişiklik olduysa true.
    pub fn pump(self: *Hub, now: i64) bool {
        const s = if (self.sub) |*x| x else return false;
        const open = s.fill(self.gpa) catch false;
        var changed = false;
        var need_resync = false;
        while (s.nextLine()) |line| {
            self.events += 1;
            changed = true;
            const parsed = json.parseFromSlice(json.Value, self.gpa, line, .{}) catch continue;
            defer parsed.deinit();
            const v = parsed.value;
            if (v != .object) continue;
            if (self.backend == .core) {
                if (self.applyCore(v, now)) need_resync = true;
                continue;
            }
            if (v.object.get("error") != null) {
                need_resync = true;
                continue;
            }
            const ev = str(v, "event") orelse continue;
            const data = v.object.get("data") orelse continue;
            if (std.mem.eql(u8, ev, "pane.agent_status_changed")) {
                const pane_id = str(data, "pane_id") orelse continue;
                const kind = str(data, "agent") orelse continue;
                const st = Status.parse(str(data, "agent_status") orelse "unknown");
                const a = self.upsert(pane_id, kind, now) catch continue;
                a.alive = true;
                _ = self.setAgentStatus(a, st, now);
            } else if (std.mem.eql(u8, ev, "pane_agent_detected")) {
                const pane_id = str(data, "pane_id") orelse continue;
                if (str(data, "agent")) |kind| {
                    const a = self.upsert(pane_id, kind, now) catch continue;
                    a.alive = true;
                } else if (self.find(pane_id)) |a| {
                    _ = self.setAgentStatus(a, .unknown, now);
                    a.alive = false;
                }
            } else if (std.mem.eql(u8, ev, "pane_created") or std.mem.eql(u8, ev, "pane_closed") or
                std.mem.eql(u8, ev, "pane_exited"))
            {
                if (str(data, "pane_id")) |pane_id| {
                    if (!std.mem.eql(u8, ev, "pane_created")) {
                        if (self.find(pane_id)) |a| {
                            _ = self.setAgentStatus(a, .unknown, now);
                            a.alive = false;
                        }
                    }
                }
                need_resync = true;
            } else if (std.mem.eql(u8, ev, "pane_updated")) {
                const pane = data.object.get("pane") orelse continue;
                const pane_id = str(pane, "pane_id") orelse continue;
                if (self.find(pane_id)) |a| {
                    if (str(pane, "agent_name")) |n| replace(self.gpa, &a.name, n) catch {};
                }
            }
        }
        if (!open) {
            self.connected = false;
            s.deinit(self.gpa);
            self.sub = null;
            self.last_try_ms = now - 2500;
            for (self.agents.items) |*a| {
                if (a.alive) _ = self.setAgentStatus(a, .unknown, now);
                a.alive = false;
            }
            return true;
        }
        if (need_resync) {
            self.resync(now) catch {
                self.connected = false;
            };
        }
        return changed;
    }

    pub fn focus(self: *Hub, pane_id: []const u8) bool {
        if (self.backend == .core) return self.focusApp(pane_id);
        var buf: [256]u8 = undefined;
        const params = std.fmt.bufPrint(&buf, "{{\"target\":\"{s}\"}}", .{pane_id}) catch return false;
        const p = self.call("agent.focus", params) catch return false;
        defer p.deinit();
        return p.value == .object and p.value.object.get("result") != null;
    }

    /// herdr-app penceresine `agent.focus` gönderir (kendi kontrol soketi üzerinden).
    fn focusApp(self: *Hub, terminal: []const u8) bool {
        var pbuf: [1024]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&pbuf);
        const a = fba.allocator();
        const dir = if (sys.getenv("HERDR_APP_HOME")) |h| h else blk: {
            const base = if (sys.getenv("XDG_CONFIG_HOME")) |x| x else (std.fs.path.join(a, &.{ sys.getenv("HOME") orelse return false, ".config" }) catch return false);
            break :blk std.fs.path.join(a, &.{ base, "herdr-app" }) catch return false;
        };
        const path = std.fs.path.join(a, &.{ dir, "herdr-app.sock" }) catch return false;
        var conn = Conn.connect(path) catch return false;
        defer conn.deinit(self.gpa);
        var buf: [256]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "{{\"do\":\"agent.focus\",\"args\":{{\"terminal\":\"{s}\"}}}}", .{terminal}) catch return false;
        const resp = conn.request(self.gpa, line, 3000) catch return false;
        defer self.gpa.free(resp);
        self.requests += 1;
        return std.mem.indexOf(u8, resp, "\"error\"") == null;
    }

    pub fn tick(self: *Hub, now: i64) void {
        for (self.agents.items) |*a| a.advance(now);
    }

    pub fn liveCount(self: *const Hub) usize {
        var n: usize = 0;
        for (self.agents.items) |a| {
            if (a.alive) n += 1;
        }
        return n;
    }
};

fn replace(gpa: std.mem.Allocator, slot: *[]u8, value: []const u8) !void {
    if (std.mem.eql(u8, slot.*, value)) return;
    const copy = try gpa.dupe(u8, value);
    gpa.free(slot.*);
    slot.* = copy;
}

pub fn field(v: json.Value, path: []const []const u8) ?json.Value {
    var cur = v;
    for (path) |k| {
        if (cur != .object) return null;
        cur = cur.object.get(k) orelse return null;
    }
    return cur;
}

pub fn str(v: json.Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return if (x == .string) x.string else null;
}

// ------------------------------------------------------------------ geçmiş

/// Son 24 saatlik durum geçişlerinden ajan türü başına toplam süreler.
pub const KindStats = struct {
    kind: []const u8,
    totals: [5]i64 = .{ 0, 0, 0, 0, 0 },
    blocked: u32 = 0,
    wait_ms: i64 = 0,
    waits: u32 = 0,
};

pub fn loadHistory(gpa: std.mem.Allocator, path: []const u8, now_unix: i64, out: *std.ArrayList(KindStats)) !void {
    const data = sys.readFile(gpa, path, 16 << 20) catch return;
    defer gpa.free(data);
    const Open = struct { pane: []const u8, kind: []const u8, status: Status, at: i64 };
    var open: std.ArrayList(Open) = .empty;
    defer open.deinit(gpa);
    const from = now_unix - 86_400;

    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var cols = std.mem.splitScalar(u8, line, '\t');
        const ts = std.fmt.parseInt(i64, cols.next() orelse continue, 10) catch continue;
        const kind = cols.next() orelse continue;
        const pane = cols.next() orelse continue;
        const what = cols.next() orelse continue;
        if (std.mem.eql(u8, kind, "-")) {
            // Kovan açıldı/kapandı: açık aralıkları burada kes.
            for (open.items) |o| try addSpan(gpa, out, o.kind, o.status, @max(o.at, from), ts, from);
            open.clearRetainingCapacity();
            continue;
        }
        const st = Status.parse(what);
        var found: ?usize = null;
        for (open.items, 0..) |o, i| {
            if (std.mem.eql(u8, o.pane, pane) and std.mem.eql(u8, o.kind, kind)) found = i;
        }
        if (found) |i| {
            const o = open.items[i];
            try addSpan(gpa, out, o.kind, o.status, @max(o.at, from), ts, from);
            if (o.status == .blocked and ts >= from) {
                const ks = try kindSlot(gpa, out, kind);
                ks.waits += 1;
                ks.wait_ms += (ts - o.at) * 1000;
            }
            open.items[i].status = st;
            open.items[i].at = ts;
        } else {
            try open.append(gpa, .{ .pane = pane, .kind = kind, .status = st, .at = ts });
        }
        if (st == .blocked and ts >= from) (try kindSlot(gpa, out, kind)).blocked += 1;
    }
    // Hâlâ açık olanlar canlı veriden gelir; burada eklemiyoruz.
    // Dilimler `data` içine işaret ettiği için tür adlarını kopyala.
    for (out.items) |*k| k.kind = try gpa.dupe(u8, k.kind);
}

fn kindSlot(gpa: std.mem.Allocator, out: *std.ArrayList(KindStats), kind: []const u8) !*KindStats {
    for (out.items) |*k| {
        if (std.mem.eql(u8, k.kind, kind)) return k;
    }
    try out.append(gpa, .{ .kind = kind });
    return &out.items[out.items.len - 1];
}

fn addSpan(gpa: std.mem.Allocator, out: *std.ArrayList(KindStats), kind: []const u8, s: Status, a: i64, b: i64, from: i64) !void {
    if (b <= from or b <= a) return;
    const ks = try kindSlot(gpa, out, kind);
    ks.totals[@intFromEnum(s)] += (b - a) * 1000;
}

test "agent status accounting" {
    var a = Agent{
        .pane_id = &.{},
        .workspace_id = &.{},
        .kind = &.{},
        .name = &.{},
        .cwd = &.{},
        .since_ms = 0,
        .first_seen_ms = 0,
    };
    _ = a.setStatus(.working, 0);
    _ = a.setStatus(.blocked, 5_000);
    _ = a.setStatus(.working, 8_000);
    _ = a.setStatus(.idle, 20_000);
    try std.testing.expectEqual(@as(i64, 17_000), a.timeIn(.working, 30_000));
    try std.testing.expectEqual(@as(i64, 3_000), a.timeIn(.blocked, 30_000));
    try std.testing.expectEqual(@as(i64, 10_000), a.timeIn(.idle, 30_000));
    try std.testing.expectEqual(@as(u32, 1), a.blocked_count);
    try std.testing.expectEqual(@as(i64, 3_000), a.avgWait());
    // 0-10 sn aralığında en kritik durum "onay bekliyor".
    try std.testing.expectEqual(Status.blocked, a.bucketAt(0).?);
    try std.testing.expectEqual(Status.working, a.bucketAt(1).?);
}
