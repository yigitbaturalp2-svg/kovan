//! Herdr Core makine profilleri ve kullanıcı isteğiyle çalışan SSH teşhisi.
const std = @import("std");
const sys = @import("sys.zig");
const herdr = @import("herdr.zig");
const c = std.c;
const eql = std.mem.eql;
const Allocator = std.mem.Allocator;
const Json = std.json.Value;

pub const max_hops = 8;

pub fn machineOf(address: []const u8) ?[]const u8 {
    const slash = std.mem.indexOfScalar(u8, address, '/') orelse return null;
    return address[0..slash];
}

pub const Chain = struct {
    hops: [max_hops][]const u8 = undefined,
    len: usize = 0,
    config: ?[]const u8 = null,

    pub fn parse(jumps: []const u8, target: []const u8) !Chain {
        var chain: Chain = .{};
        if (jumps.len > 0) {
            var it = std.mem.splitScalar(u8, jumps, ',');
            while (it.next()) |part| try chain.append(std.mem.trim(u8, part, " "));
        }
        try chain.append(target);
        return chain;
    }

    fn append(self: *Chain, host: []const u8) !void {
        if (self.len == max_hops) return error.TooManyHops;
        if (host.len == 0 or host.len > 253 or host[0] == '-') return error.InvalidHost;
        for (host) |ch| {
            if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, "._-@:", ch) == null)
                return error.InvalidHost;
        }
        _ = try Peer.parse(host);
        for (self.hops[0..self.len]) |prior| {
            if (eql(u8, prior, host)) return error.DuplicateHop;
        }
        self.hops[self.len] = host;
        self.len += 1;
    }

    pub fn command(self: Chain, gpa: Allocator) ![]const u8 {
        const jumps = try std.mem.join(gpa, ",", self.hops[0 .. self.len - 1]);
        defer gpa.free(jumps);
        const target = try Peer.parse(self.hops[self.len - 1]);
        const port = if (target.port) |value| try std.fmt.allocPrint(gpa, "-p {s} ", .{value}) else "";
        defer if (target.port != null) gpa.free(port);
        if (self.len == 1) return std.fmt.allocPrint(gpa, "ssh {s}{s}", .{ port, target.host });
        return std.fmt.allocPrint(gpa, "ssh -J {s} {s}{s}", .{ jumps, port, target.host });
    }
};

const Peer = struct {
    host: []const u8,
    port: ?[]const u8 = null,

    fn parse(text: []const u8) !Peer {
        const at = std.mem.indexOfScalar(u8, text, '@');
        const host_start = if (at) |i| i + 1 else 0;
        const colon = std.mem.indexOfScalarPos(u8, text, host_start, ':');
        const host_end = colon orelse text.len;
        if (host_start == host_end or text[host_start] == '-') return error.InvalidHost;
        if (at != null and (at.? == 0 or std.mem.indexOfScalarPos(u8, text, host_start, '@') != null))
            return error.InvalidHost;
        if (colon) |i| {
            const port = text[i + 1 ..];
            for (port) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidHost;
            if ((std.fmt.parseInt(u16, port, 10) catch return error.InvalidHost) == 0) return error.InvalidHost;
            return .{ .host = text[0..i], .port = port };
        }
        return .{ .host = text };
    }
};

pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64 or !std.ascii.isAlphanumeric(name[0])) return false;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_') return false;
    return true;
}

fn profileChain(gpa: Allocator, target: []const u8, via: bool) !?Chain {
    if (!via) return Chain.parse("", target) catch null;
    // Özel aktarım komutlarını çalıştırmadan yalnızca basit SSH zincirlerini yorumla.
    var it = std.mem.tokenizeScalar(u8, target, ' ');
    if (!eql(u8, it.next() orelse return null, "ssh")) return null;
    var arg = it.next() orelse return null;
    var config: ?[]const u8 = null;
    var jumps: []const u8 = "";
    if (eql(u8, arg, "-F")) {
        config = it.next() orelse return null;
        if (!std.fs.path.isAbsolute(config.?)) return null;
        for (config.?) |ch| {
            if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, "/._-", ch) == null) return null;
        }
        arg = it.next() orelse return null;
    }
    if (eql(u8, arg, "-J")) {
        jumps = it.next() orelse return null;
        arg = it.next() orelse return null;
    } else if (eql(u8, arg, "-o")) {
        const opt = it.next() orelse return null;
        if (!std.ascii.startsWithIgnoreCase(opt, "ProxyJump=")) return null;
        jumps = opt["ProxyJump=".len..];
        arg = it.next() orelse return null;
    }
    if (eql(u8, arg, "-p")) {
        const port = it.next() orelse return null;
        const host = it.next() orelse return null;
        arg = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ host, port });
    }
    if (it.next() != null) return null;
    var chain = Chain.parse(jumps, arg) catch return null;
    chain.config = config;
    return chain;
}

pub fn suggestHosts(gpa: Allocator, config: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    var lines = std.mem.splitScalar(u8, config, '\n');
    while (lines.next()) |line| {
        var tokens = std.mem.tokenizeAny(u8, line, " \t=\r");
        if (!std.ascii.eqlIgnoreCase(tokens.next() orelse continue, "Host")) continue;
        while (tokens.next()) |host| {
            if (host[0] == '#') break;
            _ = Chain.parse("", host) catch continue;
            for (out.items) |prior| {
                if (eql(u8, prior, host)) break;
            } else try out.append(gpa, host);
        }
    }
    return out.toOwnedSlice(gpa);
}

pub const State = enum {
    connected,
    connecting,
    needs_login,
    offline,
    unknown,

    pub fn label(self: State) []const u8 {
        return switch (self) {
            .connected => "bağlı",
            .connecting => "bağlanıyor",
            .needs_login => "giriş gerekli",
            .offline => "ulaşılamıyor",
            .unknown => "bilinmiyor",
        };
    }
};

pub const Profile = struct {
    id: []const u8,
    name: []const u8,
    target: []const u8,
    via: bool,
    chain: ?Chain,
    state: State,
    since_ms: i64,
    why: []const u8,
    health: Health = .{},
    last_failure: []const u8 = "",
};

fn boolean(v: Json, key: []const u8) bool {
    const value = herdr.field(v, &.{key}) orelse return false;
    return value == .bool and value.bool;
}

fn integer(v: Json, key: []const u8) ?i64 {
    const value = herdr.field(v, &.{key}) orelse return null;
    return if (value == .integer) value.integer else null;
}

fn parseProfile(gpa: Allocator, v: Json) !Profile {
    const name = herdr.str(v, "name") orelse return error.BadResponse;
    const target = herdr.str(v, "target") orelse return error.BadResponse;
    const via = boolean(v, "via");
    return .{
        .id = herdr.str(v, "id") orelse "",
        .name = name,
        .target = target,
        .via = via,
        .chain = try profileChain(gpa, target, via),
        .state = if (eql(u8, herdr.str(v, "state") orelse "", "unreachable")) .offline else std.meta.stringToEnum(State, herdr.str(v, "state") orelse "") orelse .unknown,
        .since_ms = integer(v, "since_ms") orelse 0,
        .why = herdr.str(v, "why") orelse "",
    };
}

pub const Health = struct {
    pub const capacity = 12;
    pub const Point = struct { state: State, time_ms: i64 };
    points: [capacity]Point = undefined,
    len: usize = 0,
    disconnects: usize = 0,
    was_connected: bool = false,

    pub fn observe(self: *Health, p: Profile, now: i64) void {
        if (self.len > 0 and self.points[self.len - 1].state == p.state) return;
        if (p.state == .connected) {
            self.was_connected = true;
        } else if (self.was_connected and p.state != .unknown) {
            self.disconnects += 1;
            self.was_connected = false;
        }
        if (self.len == capacity) {
            std.mem.copyForwards(Point, self.points[0 .. capacity - 1], self.points[1..]);
            self.len -= 1;
        }
        self.points[self.len] = .{
            .state = p.state,
            .time_ms = if (p.state != .connected and p.since_ms > 0 and p.since_ms <= now) p.since_ms else now,
        };
        self.len += 1;
    }
};

pub const Hop = struct { from: []const u8, to: []const u8, ms: i64, problem: []const u8 = "" };

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;

fn probe(job: *Job, chain: Chain) ![]Hop {
    const gpa = job.arena.allocator();
    const hops = try gpa.alloc(Hop, chain.len);
    var tmp = "/tmp/kovan-ssh-XXXXXX".*;
    const dir = std.mem.span(mkdtemp(&tmp) orelse return error.TempDir);
    defer _ = c.rmdir(dir);

    var children: [max_hops]std.process.Child = undefined;
    var sockets: [max_hops][:0]const u8 = undefined;
    var logs: [max_hops][:0]const u8 = undefined;
    var count: usize = 0;
    var paths: usize = 0;
    defer {
        while (count > 0) {
            count -= 1;
            // Aynı grubun ProxyCommand sürecini de kapat.
            if (children[count].id) |pid| _ = c.kill(-pid, .KILL);
            children[count].kill(job.io);
        }
        for (sockets[0..paths], logs[0..paths]) |socket, log| {
            _ = c.unlink(socket);
            _ = c.unlink(log);
        }
    }

    for (chain.hops[0..chain.len], 0..) |target, i| {
        if (job.cancel.load(.acquire)) return error.Canceled;
        const peer = try Peer.parse(target);
        sockets[i] = try std.fmt.allocPrintSentinel(gpa, "{s}/s{d}", .{ dir, i }, 0);
        logs[i] = try std.fmt.allocPrintSentinel(gpa, "{s}/l{d}", .{ dir, i }, 0);
        paths += 1;
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(gpa, &.{ "/usr/bin/ssh", "-M", "-N", "-n", "-T", "-S", sockets[i], "-E", logs[i], "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectionAttempts=1", "-o", "ConnectTimeout=5", "-o", "ControlPersist=no", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no", "-o", "ForkAfterAuthentication=no" });
        if (chain.config) |config| try argv.appendSlice(gpa, &.{ "-F", config });
        if (i > 0) {
            const prior = try Peer.parse(chain.hops[i - 1]);
            // -W kanalı var olan oturumdan geçer. Soket kapanmışsa false
            // çalışır ve SSH ilk halkaya yeniden bağlanmayı denemez.
            const proxy = try std.fmt.allocPrint(gpa, "ProxyCommand=/usr/bin/ssh -S {s} -o ControlMaster=no -o ProxyCommand=/usr/bin/false -W '[%h]:%p' -- {s}", .{ sockets[i - 1], prior.host });
            try argv.appendSlice(gpa, &.{ "-o", proxy });
        }
        if (peer.port) |port| try argv.appendSlice(gpa, &.{ "-p", port });
        try argv.appendSlice(gpa, &.{ "--", peer.host });

        const start = sys.nowUs();
        var hop: Hop = .{ .from = if (i == 0) "sen" else chain.hops[i - 1], .to = target, .ms = 0 };
        if (std.process.spawn(job.io, .{
            .argv = argv.items,
            .pgid = 0,
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
        })) |child| {
            children[count] = child;
            job.subprocesses += 1;

            count += 1;
            while (!sys.exists(sockets[i])) {
                if (job.cancel.load(.acquire)) return error.Canceled;
                const pid = children[i].id.?;
                if (c.waitpid(pid, null, c.W.NOHANG) == pid) {
                    _ = c.kill(-pid, .KILL);
                    children[i].id = null;
                    hop.problem = std.mem.trim(u8, sys.readFile(gpa, logs[i], 2048) catch "", " \r\n\t");
                    if (hop.problem.len == 0) hop.problem = "SSH bağlantısı kurulamadı";
                    break;
                }
                if (sys.nowUs() - start >= 5_000_000) {
                    hop.problem = "zaman aşımı";
                    break;
                }
                job.io.sleep(.fromMilliseconds(20), .awake) catch return error.Canceled;
            }
        } else |_| hop.problem = "OpenSSH başlatılamadı";
        hop.ms = @divTrunc(sys.nowUs() - start, 1000);
        hops[i] = hop;
        if (hop.problem.len > 0) return hops[0 .. i + 1];
    }
    return hops;
}

const skills = @import("skills.zig");

pub const RemoteSkill = struct {
    agent: []const u8,
    name: []const u8,
    hash: skills.Digest,
};

const skill_scan =
    \\set -eu
    \\if command -v sha256sum >/dev/null 2>&1; then
    \\  digest() { sha256sum; }
    \\elif command -v shasum >/dev/null 2>&1; then
    \\  digest() { shasum -a 256; }
    \\else
    \\  exit 42
    \\fi
    \\for entry do
    \\  agent=${entry%%:*}
    \\  rel=${entry#*:}
    \\  for file in "$HOME/$rel"/*/SKILL.md; do
    \\    [ -f "$file" ] || continue
    \\    dir=${file%/SKILL.md}
    \\    [ -r "$file" ] || exit 43
    \\    hash=$(digest < "$file")
    \\    printf '%s\000%s\000%s\000' "$agent" "${dir##*/}" "${hash%% *}"
    \\  done
    \\done
;

fn parseRemote(gpa: Allocator, raw: []const u8) ![]RemoteSkill {
    if (raw.len == 0) return &.{};
    if (raw[raw.len - 1] != 0) return error.BadResponse;
    var it = std.mem.splitScalar(u8, raw[0 .. raw.len - 1], 0);
    var out: std.ArrayList(RemoteSkill) = .empty;
    while (it.next()) |agent| {
        const name = it.next() orelse return error.BadResponse;
        const hex = it.next() orelse return error.BadResponse;
        var hash: skills.Digest = undefined;
        if (hex.len != hash.len * 2 or name.len == 0) return error.BadResponse;
        for (skills.default_targets) |t| {
            if (eql(u8, t.key, agent)) break;
        } else return error.BadResponse;
        _ = std.fmt.hexToBytes(&hash, hex) catch return error.BadResponse;
        try out.append(gpa, .{ .agent = agent, .name = name, .hash = hash });
    }
    return out.toOwnedSlice(gpa);
}

pub const Difference = struct {
    agent: []const u8,
    name: []const u8,
    kind: enum { local, remote, changed },
};

pub fn compare(gpa: Allocator, inv: *const skills.Inventory, remote: []const RemoteSkill) ![]Difference {
    var out: std.ArrayList(Difference) = .empty;
    var index: std.HashMap(Key, skills.Digest, Key.Context, 80) = .init(gpa);
    defer index.deinit();
    for (remote) |r| try index.put(.{ .agent = r.agent, .name = r.name }, r.hash);
    for (inv.skills.items) |s| {
        for (inv.targets[0..inv.n], s.cells[0..inv.n]) |t, cell| {
            if (cell.state != .active) continue;
            if (index.fetchRemove(.{ .agent = t.key, .name = s.name })) |match| {
                if (eql(u8, &cell.hash, &match.value)) continue;
                try out.append(gpa, .{ .agent = t.key, .name = s.name, .kind = .changed });
            } else try out.append(gpa, .{ .agent = t.key, .name = s.name, .kind = .local });
        }
    }
    for (remote) |r| {
        if (index.remove(.{ .agent = r.agent, .name = r.name }))
            try out.append(gpa, .{ .agent = r.agent, .name = r.name, .kind = .remote });
    }
    return out.toOwnedSlice(gpa);
}

const Key = struct {
    agent: []const u8,
    name: []const u8,

    const Context = struct {
        pub fn hash(_: Context, key: Key) u64 {
            return std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, key.agent), key.name);
        }

        pub fn eql(_: Context, a: Key, b: Key) bool {
            return std.mem.eql(u8, a.agent, b.agent) and std.mem.eql(u8, a.name, b.name);
        }
    };
};

pub const Action = enum { list, add, connect, remove, probe, compare, open };
pub const Job = struct {
    io: std.Io,
    sock: []const u8,
    arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator),
    action: Action,
    name: []const u8,
    target: []const u8,
    jumps: []const u8,
    via: bool,
    thread: std.Thread = undefined,
    done: std.atomic.Value(bool) = .init(false),
    cancel: std.atomic.Value(bool) = .init(false),
    problem: []const u8 = "",
    profiles: []Profile = &.{},
    hops: []Hop = &.{},
    remote: []RemoteSkill = &.{},
    subprocesses: usize = 0,
    requests: usize = 0,
    address: []const u8 = "",
    attached: bool = false,

    pub fn start(io: std.Io, sock: []const u8, action: Action, name: []const u8, target: []const u8, jumps: []const u8, via: bool) !*Job {
        const job = try std.heap.c_allocator.create(Job);
        errdefer std.heap.c_allocator.destroy(job);
        job.* = .{ .io = io, .sock = sock, .action = action, .name = "", .target = "", .jumps = "", .via = via };
        errdefer job.arena.deinit();
        const gpa = job.arena.allocator();
        job.name = try gpa.dupe(u8, name);
        job.target = try gpa.dupe(u8, target);
        job.jumps = try gpa.dupe(u8, jumps);
        job.thread = try std.Thread.spawn(.{}, work, .{job});
        return job;
    }

    pub fn free(job: *Job) void {
        job.cancel.store(true, .release);
        job.thread.join();
        job.arena.deinit();
        std.heap.c_allocator.destroy(job);
    }

    fn work(job: *Job) void {
        defer job.done.store(true, .release);
        job.run() catch |err| {
            if (job.problem.len == 0) job.problem = switch (err) {
                error.Canceled => "İşlem iptal edildi",
                error.Timeout => "Herdr Core yanıtı zaman aşımına uğradı",
                error.ConnectFailed => "Herdr Core soketine bağlanılamadı",
                error.InvalidHost => "Geçersiz SSH hedefi",
                error.InvalidMachineName => "Makine adı harf, sayı, tire veya alt çizgi içermeli",
                error.TooManyHops => "En fazla 8 halka kullanılabilir",
                error.DuplicateHop => "Bir halka zincirde yalnızca bir kez kullanılabilir",
                error.UnsupportedChain => "Bu özel bağlantı komutu için halka sınaması kullanılamıyor",
                error.HashToolMissing => "Uzak makinede sha256sum veya shasum gerekiyor",
                error.RemoteTimeout => "Uzak skill taraması zaman aşımına uğradı",
                error.AppTerminalRejected => "Herdr App uzak terminal açma isteğini reddetti",
                error.AppTerminalTimeout => "Herdr App uzak terminali henüz göstermedi. Makine sekmesini kontrol edin",
                error.RemoteScanFailed => "Uzak skill envanteri okunamadı",
                else => @errorName(err),
            };
        };
    }

    fn run(job: *Job) !void {
        const gpa = job.arena.allocator();
        switch (job.action) {
            .list => {
                const result = try job.rpc("machine.list", .{}, 3_000);
                const arr = herdr.field(result, &.{"machines"}) orelse return error.BadResponse;
                if (arr != .array) return error.BadResponse;
                const profiles = try gpa.alloc(Profile, arr.array.items.len);
                for (arr.array.items, profiles) |v, *p| p.* = try parseProfile(gpa, v);
                job.profiles = profiles;
            },
            .add => {
                const chain = try Chain.parse(job.jumps, job.target);
                if (!validName(job.name)) return error.InvalidMachineName;
                if (chain.len == 1) {
                    _ = try job.rpc("machine.add", .{ .name = job.name, .target = job.target }, 30_000);
                } else {
                    _ = try job.rpc("machine.add", .{ .name = job.name, .via = try chain.command(gpa) }, 30_000);
                }
            },
            .connect => _ = try job.rpc("machine.connect", .{ .machine = job.name }, 30_000),
            .remove => _ = try job.rpc("machine.rm", .{ .machine = job.name }, 3_000),
            .probe => {
                const chain = if (job.via) try profileChain(gpa, job.target, true) orelse return error.UnsupportedChain else try Chain.parse(job.jumps, job.target);
                job.hops = try probe(job, chain);
            },
            .open => {
                if (try herdr.openAppTerminal(gpa, job.io, job.name, &job.cancel)) |address| {
                    job.address = address;
                    job.attached = true;
                } else {
                    const result = try job.rpc("terminal.run", .{ .on = job.name }, 10_000);
                    job.address = herdr.str(result, "address") orelse return error.BadResponse;
                }
            },
            .compare => {
                var argv: [4 + skills.max_targets][]const u8 = undefined;
                argv[0..4].* = .{ "sh", "-c", skill_scan, "kovan-skill-scan" };
                for (skills.default_targets, argv[4..]) |t, *arg| arg.* = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ t.key, t.rel });
                const result = try job.rpc("machine.exec", .{ .on = job.name, .argv = &argv, .timeout = 15 }, 18_000);
                if (boolean(result, "timed_out")) return error.RemoteTimeout;
                const code = integer(result, "code") orelse return error.RemoteScanFailed;
                if (code == 42) return error.HashToolMissing;
                if (code != 0 or boolean(result, "truncated")) return error.RemoteScanFailed;
                const encoded = herdr.str(result, "stdout") orelse return error.BadResponse;
                const decoder = std.base64.standard.Decoder;
                const raw = try gpa.alloc(u8, try decoder.calcSizeForSlice(encoded));
                try decoder.decode(raw, encoded);
                job.remote = try parseRemote(gpa, raw);
            },
        }
    }

    fn rpc(job: *Job, method: []const u8, params: anytype, timeout_ms: i32) !Json {
        const gpa = job.arena.allocator();
        var conn = try herdr.Conn.connect(job.sock);
        defer conn.deinit(gpa);
        const request = try std.json.Stringify.valueAlloc(gpa, .{
            .jsonrpc = "2.0",
            .id = 1,
            .method = method,
            .params = params,
        }, .{});
        job.requests += 1;
        const reply = try conn.requestCancelable(gpa, request, timeout_ms, &job.cancel);
        const parsed = try std.json.parseFromSliceLeaky(Json, gpa, reply, .{});
        if (herdr.field(parsed, &.{"error"})) |err| {
            job.problem = herdr.str(err, "message") orelse "Herdr Core işlemi reddetti";
            return error.CoreRejected;
        }
        return herdr.field(parsed, &.{"result"}) orelse error.BadResponse;
    }
};

test "SSH chain validates input and round trips the target port" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chain = try Chain.parse("bastion, user@jump:2201", "user@son:2202");
    const command = try chain.command(a);
    try std.testing.expectEqualStrings("ssh -J bastion,user@jump:2201 -p 2202 user@son", command);
    const restored = (try profileChain(a, command, true)).?;
    try std.testing.expectEqual(@as(usize, 3), restored.len);
    try std.testing.expectEqualStrings("user@son:2202", restored.hops[2]);
    try std.testing.expectError(error.InvalidHost, Chain.parse("", "host; false"));
    try std.testing.expectError(error.InvalidHost, Chain.parse("", "user@-host"));
    try std.testing.expectError(error.InvalidHost, Chain.parse("jump:65536", "host"));
    try std.testing.expectError(error.DuplicateHop, Chain.parse("jump", "jump"));
    try std.testing.expect((try profileChain(a, "provider connect host", true)) == null);
}

test "SSH config suggestions ignore wildcards and duplicates" {
    const config = "# comment\nHost first second !blocked *.net\nHOST=first third # tail\n HostName ignored\n";
    const hosts = try suggestHosts(std.testing.allocator, config);
    defer std.testing.allocator.free(hosts);
    try std.testing.expectEqual(@as(usize, 3), hosts.len);
    try std.testing.expectEqualStrings("first", hosts[0]);
    try std.testing.expectEqualStrings("second", hosts[1]);
    try std.testing.expectEqualStrings("third", hosts[2]);
}

test "machine health counts a dropout once across reconnect states" {
    var health: Health = .{};
    var profile: Profile = .{
        .id = "id",
        .name = "box",
        .target = "box",
        .via = false,
        .chain = null,
        .state = .connecting,
        .since_ms = 100,
        .why = "",
    };
    health.observe(profile, 200);
    profile.state = .connected;
    health.observe(profile, 300);
    profile.state = .offline;
    profile.since_ms = 400;
    health.observe(profile, 420);
    health.observe(profile, 425);
    profile.state = .connecting;
    health.observe(profile, 440);
    try std.testing.expectEqual(@as(usize, 1), health.disconnects);
    try std.testing.expectEqual(@as(usize, 4), health.len);
    try std.testing.expectEqual(@as(i64, 400), health.points[2].time_ms);
}

test "remote skill inventory pairs agent and name with the local digest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const zeros = "00" ** 32;
    const encoded = "claude\x00same\x00" ++ zeros ++ "\x00claude\x00different\x00" ++ zeros ++
        "\x00codex\x00same\x00" ++ zeros ++ "\x00";
    const remote = try parseRemote(a, encoded);
    var inv = try skills.Inventory.init(a, "/fixture", "/fixture");
    inv.n = 1;
    for ([_][]const u8{ "same", "different", "local" }) |name| {
        var sk = skills.Skill{ .name = try a.dupe(u8, name), .desc = &.{} };
        sk.cells[0].state = .active;
        if (eql(u8, name, "different")) sk.cells[0].hash = @splat(1);
        try inv.skills.append(a, sk);
    }
    const differences = try compare(a, &inv, remote);
    try std.testing.expectEqual(@as(usize, 3), differences.len);
    try std.testing.expect(differences[0].kind == .changed);
    try std.testing.expect(differences[1].kind == .local);
    try std.testing.expect(differences[2].kind == .remote);
    try std.testing.expectEqualStrings("codex", differences[2].agent);
    try std.testing.expectError(error.BadResponse, parseRemote(a, "claude\x00a\x00bad\x00"));
    try std.testing.expectEqualStrings("box", machineOf("box/t7").?);
    try std.testing.expectEqual(null, machineOf("t7"));
}
