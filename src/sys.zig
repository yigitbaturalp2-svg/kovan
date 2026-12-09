//! Terminal, dosya ve zaman için libc yardımcıları.
const std = @import("std");
const c = std.c;

pub const Fd = c.fd_t;

pub fn errno(rc: anytype) c.E {
    return std.posix.errno(rc);
}

/// Monoton saat, milisaniye.
pub fn nowMs() i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(c.CLOCK.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

/// Monoton saat, mikrosaniye.
pub fn nowUs() i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(c.CLOCK.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000 + @divTrunc(@as(i64, ts.nsec), 1000);
}

/// Duvar saati, saniye (unix).
pub fn unixSec() i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(c.CLOCK.REALTIME, &ts);
    return @as(i64, ts.sec);
}

pub fn getenv(name: [*:0]const u8) ?[]const u8 {
    const p = c.getenv(name) orelse return null;
    const s = std.mem.span(p);
    return if (s.len == 0) null else s;
}

/// `s` dizisini sonuna 0 ekleyerek `buf` içine kopyalar.
pub fn cstr(buf: []u8, s: []const u8) ![:0]const u8 {
    if (s.len + 1 > buf.len) return error.NameTooLong;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

pub fn writeAll(fd: Fd, bytes: []const u8) !void {
    var off: usize = 0;
    while (off < bytes.len) {
        const rc = c.write(fd, bytes.ptr + off, bytes.len - off);
        if (rc < 0) {
            if (errno(rc) == .INTR or errno(rc) == .AGAIN) continue;
            return error.WriteFailed;
        }
        off += @intCast(rc);
    }
}

pub fn close(fd: Fd) void {
    _ = c.close(fd);
}

pub const Sha256 = std.crypto.hash.sha2.Sha256;

/// Dosyanın ilk max baytını okur.
pub fn readFile(gpa: std.mem.Allocator, path: []const u8, max: usize) ![]u8 {
    return readFileImpl(gpa, path, max, null);
}

/// Ön eki bellekte tutarken dosyanın tamamını özetler.
pub fn readFileDigest(gpa: std.mem.Allocator, path: []const u8, max: usize, digest: *[Sha256.digest_length]u8) ![]u8 {
    var hash = Sha256.init(.{});
    const prefix = try readFileImpl(gpa, path, max, &hash);
    hash.final(digest);
    return prefix;
}

fn readFileImpl(gpa: std.mem.Allocator, path: []const u8, max: usize, hash: ?*Sha256) ![]u8 {
    var pbuf: [4096]u8 = undefined;
    const p = try cstr(&pbuf, path);
    const fd = c.open(p, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NONBLOCK = hash != null });
    if (fd < 0) return error.OpenFailed;
    defer close(fd);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    var chunk: [16384]u8 = undefined;
    while (hash != null or list.items.len < max) {
        const left = max - list.items.len;
        const want = if (hash != null) chunk.len else @min(chunk.len, left);
        const n = c.read(fd, &chunk, want);
        if (n < 0) {
            if (errno(n) == .INTR) continue;
            return error.ReadFailed;
        }
        if (n == 0) break;
        const data = chunk[0..@intCast(n)];
        if (hash) |h| h.update(data);
        try list.appendSlice(gpa, data[0..@min(left, data.len)]);
    }
    return list.toOwnedSlice(gpa);
}

pub fn appendFile(path: []const u8, bytes: []const u8) !void {
    var pbuf: [4096]u8 = undefined;
    const p = try cstr(&pbuf, path);
    const fd = c.open(p, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, @as(c.mode_t, 0o644));
    if (fd < 0) return error.OpenFailed;
    defer _ = c.close(fd);
    try writeAll(fd, bytes);
}

pub const Kind = enum { none, file, dir, other };

pub const Info = struct {
    kind: Kind = .none,
    size: u64 = 0,
    mtime: i64 = 0,
    mtime_ns: u32 = 0,
};

const RawStat = struct { mode: u32, size: u64, mtime: i64, mtime_ns: u32 };

/// macOS'ta fstatat, Linux'ta statx (Zig'in libc bağlamasında Linux için fstatat yok).
fn rawStat(path: [*:0]const u8, follow: bool) ?RawStat {
    const builtin = @import("builtin");
    if (builtin.os.tag == .linux) {
        const linux = std.os.linux;
        var sx: linux.Statx = undefined;
        const flags: u32 = if (follow) 0 else linux.AT.SYMLINK_NOFOLLOW;
        if (c.statx(c.AT.FDCWD, path, flags, .{ .TYPE = true, .MODE = true, .SIZE = true, .MTIME = true }, &sx) != 0) return null;
        return .{ .mode = sx.mode, .size = sx.size, .mtime = sx.mtime.sec, .mtime_ns = sx.mtime.nsec };
    } else {
        var st: c.Stat = undefined;
        if (c.fstatat(c.AT.FDCWD, path, &st, if (follow) 0 else c.AT.SYMLINK_NOFOLLOW) != 0) return null;
        return .{ .mode = @intCast(st.mode), .size = @intCast(@max(st.size, 0)), .mtime = st.mtime().sec, .mtime_ns = @intCast(st.mtime().nsec) };
    }
}

/// Bağlantıları izleyerek dosya bilgisini döndürür.
pub fn stat(path: []const u8) Info {
    var pbuf: [4096]u8 = undefined;
    const p = cstr(&pbuf, path) catch return .{};
    const st = rawStat(p, true) orelse return .{};
    const fmt = st.mode & c.S.IFMT;
    const kind: Kind = if (fmt == c.S.IFDIR) .dir else if (fmt == c.S.IFREG) .file else .other;
    return .{ .kind = kind, .size = st.size, .mtime = st.mtime, .mtime_ns = st.mtime_ns };
}

pub fn exists(path: []const u8) bool {
    return stat(path).kind != .none;
}

pub fn isSymlink(path: []const u8) bool {
    var pbuf: [4096]u8 = undefined;
    const p = cstr(&pbuf, path) catch return false;
    const st = rawStat(p, false) orelse return false;
    return (st.mode & c.S.IFMT) == c.S.IFLNK;
}

/// `mkdir -p`
pub fn makePath(path: []const u8) !void {
    var pbuf: [4096]u8 = undefined;
    if (path.len + 1 > pbuf.len) return error.NameTooLong;
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or path[i] == '/') {
            @memcpy(pbuf[0..i], path[0..i]);
            pbuf[i] = 0;
            const rc = c.mkdir(pbuf[0..i :0], 0o755);
            if (rc != 0 and errno(rc) != .EXIST) return error.MkdirFailed;
        }
    }
}

pub fn rename(from: []const u8, to: []const u8) !void {
    var a: [4096]u8 = undefined;
    var b: [4096]u8 = undefined;
    const rc = c.rename(try cstr(&a, from), try cstr(&b, to));
    if (rc != 0) return if (errno(rc) == .XDEV) error.CrossDevice else error.RenameFailed;
}

/// Bir dizindeki girdiler üzerinde dolaşır ("." ve ".." atlanır).
pub const DirIter = struct {
    dir: *c.DIR,

    pub fn open(path: []const u8) ?DirIter {
        var pbuf: [4096]u8 = undefined;
        const p = cstr(&pbuf, path) catch return null;
        const d = c.opendir(p) orelse return null;
        return .{ .dir = d };
    }

    pub const Entry = struct { name: []const u8, kind: Kind, link: bool };

    pub fn next(self: *DirIter) ?Entry {
        while (true) {
            const ent = c.readdir(self.dir) orelse return null;
            const name = direntName(ent);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
            const kind: Kind = switch (ent.type) {
                c.DT.DIR => .dir,
                c.DT.REG => .file,
                c.DT.LNK => .other,
                else => .other,
            };
            return .{ .name = name, .kind = kind, .link = ent.type == c.DT.LNK };
        }
    }

    pub fn close(self: *DirIter) void {
        _ = c.closedir(self.dir);
    }
};

fn direntName(ent: *const c.dirent) []const u8 {
    if (@hasField(c.dirent, "namlen")) return ent.name[0..ent.namlen];
    return std.mem.sliceTo(&ent.name, 0);
}

/// Bir klasörü (içeriğiyle) başka bir yere kopyalar. Bağlantılar izlenir.
pub fn copyTree(gpa: std.mem.Allocator, from: []const u8, to: []const u8) !void {
    try makePath(to);
    var it = DirIter.open(from) orelse return error.OpenFailed;
    defer it.close();
    while (it.next()) |e| {
        const src = try std.fs.path.join(gpa, &.{ from, e.name });
        defer gpa.free(src);
        const dst = try std.fs.path.join(gpa, &.{ to, e.name });
        defer gpa.free(dst);
        const info = stat(src);
        switch (info.kind) {
            .dir => try copyTree(gpa, src, dst),
            .file => try copyFile(src, dst),
            else => {},
        }
    }
}

pub fn copyFile(from: []const u8, to: []const u8) !void {
    var a: [4096]u8 = undefined;
    var b: [4096]u8 = undefined;
    const in = c.open(try cstr(&a, from), .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (in < 0) return error.OpenFailed;
    defer _ = c.close(in);
    const out = c.open(try cstr(&b, to), .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, @as(c.mode_t, 0o644));
    if (out < 0) return error.CreateFailed;
    defer _ = c.close(out);
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = c.read(in, &buf, buf.len);
        if (n < 0) {
            if (errno(n) == .INTR) continue;
            return error.ReadFailed;
        }
        if (n == 0) break;
        try writeAll(out, buf[0..@intCast(n)]);
    }
}

/// Bir klasördeki dosyaların toplam boyutu ve sayısı.
pub fn treeSize(gpa: std.mem.Allocator, path: []const u8, depth: u8) struct { bytes: u64, files: u32 } {
    var total: u64 = 0;
    var files: u32 = 0;
    var it = DirIter.open(path) orelse return .{ .bytes = 0, .files = 0 };
    defer it.close();
    while (it.next()) |e| {
        const sub = std.fs.path.join(gpa, &.{ path, e.name }) catch continue;
        defer gpa.free(sub);
        const info = stat(sub);
        switch (info.kind) {
            .file => {
                total += info.size;
                files += 1;
            },
            .dir => if (depth < 6) {
                const r = treeSize(gpa, sub, depth + 1);
                total += r.bytes;
                files += r.files;
            },
            else => {},
        }
    }
    return .{ .bytes = total, .files = files };
}

// ---------------------------------------------------------------- terminal

pub const Term = struct {
    saved: c.termios = undefined,
    active: bool = false,

    pub fn enter(self: *Term) !void {
        self.saved = try std.posix.tcgetattr(0);
        var raw = self.saved;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.ISIG = false;
        raw.lflag.IEXTEN = false;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        raw.iflag.BRKINT = false;
        raw.iflag.INPCK = false;
        raw.iflag.ISTRIP = false;
        raw.oflag.OPOST = false;
        raw.cc[@intFromEnum(c.V.MIN)] = 0;
        raw.cc[@intFromEnum(c.V.TIME)] = 0;
        try std.posix.tcsetattr(0, .FLUSH, raw);
        self.active = true;
        // Alternatif ekran, imleç gizli, fare kapalı.
        try writeAll(1, "\x1b[?1049h\x1b[?25l\x1b[H\x1b[2J");
    }

    pub fn leave(self: *Term) void {
        if (!self.active) return;
        writeAll(1, "\x1b[0m\x1b[?25h\x1b[?1049l") catch {};
        std.posix.tcsetattr(0, .FLUSH, self.saved) catch {};
        self.active = false;
    }
};

pub fn termSize() struct { w: usize, h: usize } {
    var ws: std.posix.winsize = undefined;
    if (c.ioctl(1, c.T.IOCGWINSZ, &ws) == 0 and ws.col > 0 and ws.row > 0)
        return .{ .w = ws.col, .h = ws.row };
    return .{ .w = 100, .h = 30 };
}

pub fn isTty(fd: Fd) bool {
    return c.isatty(fd) == 1;
}

pub const Usage = struct { rss_bytes: u64, cpu_us: i64 };

pub fn usage() Usage {
    var ru: c.rusage = undefined;
    if (c.getrusage(c.rusage.SELF, &ru) != 0) return .{ .rss_bytes = 0, .cpu_us = 0 };
    const rss: u64 = @intCast(@max(ru.maxrss, 0));
    const builtin = @import("builtin");
    const rss_bytes = if (builtin.os.tag == .macos) rss else rss * 1024;
    const cpu = @as(i64, ru.utime.sec) * 1_000_000 + ru.utime.usec + @as(i64, ru.stime.sec) * 1_000_000 + ru.stime.usec;
    return .{ .rss_bytes = rss_bytes, .cpu_us = cpu };
}
