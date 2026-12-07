//! Skill envanteri ve yönetimi.
//!
//! Her ajanın skill klasörü (ör. ~/.claude/skills) bir kez taranır. Sonra
//! yalnızca klasörlerin değişiklik zamanına bakılır; bir şey değiştiyse
//! yeniden taranır. Kapatılan skill'ler silinmez, Kovan'ın durum klasörüne
//! taşınır ve tek tuşla geri açılır.
const std = @import("std");
const sys = @import("sys.zig");

pub const Target = struct {
    key: []const u8,
    label: []const u8,
    rel: []const u8, // $HOME'a göre skill klasörü
    marker: []const u8, // ajan kurulu mu? ($HOME'a göre)
    dir: []u8 = &.{},
    present: bool = false,
    count: u32 = 0,
    dir_mtime: i64 = 0,
};

pub const default_targets = [_]Target{
    .{ .key = "claude", .label = "Claude", .rel = ".claude/skills", .marker = ".claude" },
    .{ .key = "codex", .label = "Codex", .rel = ".codex/skills", .marker = ".codex" },
    .{ .key = "agents", .label = "Ortak", .rel = ".agents/skills", .marker = ".agents" },
    .{ .key = "gemini", .label = "Gemini", .rel = ".gemini/skills", .marker = ".gemini" },
    .{ .key = "opencode", .label = "OpenCode", .rel = ".config/opencode/skills", .marker = ".config/opencode" },
    .{ .key = "cursor", .label = "Cursor", .rel = ".cursor/skills", .marker = ".cursor" },
    .{ .key = "copilot", .label = "Copilot", .rel = ".copilot/skills", .marker = ".copilot" },
    .{ .key = "pi", .label = "Pi", .rel = ".pi/agent/skills", .marker = ".pi" },
};

pub const max_targets = default_targets.len;

pub const CellState = enum(u8) { none, active, disabled };

pub const Cell = struct {
    state: CellState = .none,
    hash: u64 = 0,
    bytes: u64 = 0,
    files: u32 = 0,
    mtime: i64 = 0,
    link: bool = false,
};

pub const Skill = struct {
    name: []u8,
    desc: []u8,
    cells: [max_targets]Cell = [_]Cell{.{}} ** max_targets,

    /// Etkin kopyaların içeriği birbirinden farklı mı?
    pub fn differs(self: *const Skill, n: usize) bool {
        var first: ?u64 = null;
        for (self.cells[0..n]) |cell| {
            if (cell.state != .active) continue;
            if (first) |h| {
                if (h != cell.hash) return true;
            } else first = cell.hash;
        }
        return false;
    }

    pub fn activeCount(self: *const Skill, n: usize) u32 {
        var k: u32 = 0;
        for (self.cells[0..n]) |cell| {
            if (cell.state == .active) k += 1;
        }
        return k;
    }
};

pub const Inventory = struct {
    gpa: std.mem.Allocator,
    home: []const u8,
    state_dir: []const u8,
    targets: [max_targets]Target = default_targets,
    n: usize = 0, // görünen hedef sayısı
    skills: std.ArrayList(Skill) = .empty,
    scan_us: i64 = 0,
    scans: u32 = 0,

    pub fn init(gpa: std.mem.Allocator, home: []const u8, state_dir: []const u8) !Inventory {
        var inv = Inventory{ .gpa = gpa, .home = home, .state_dir = state_dir };
        for (&inv.targets) |*t| t.dir = try std.fs.path.join(gpa, &.{ home, t.rel });
        return inv;
    }

    pub fn deinit(self: *Inventory) void {
        self.clear();
        self.skills.deinit(self.gpa);
        for (&self.targets) |*t| self.gpa.free(t.dir);
    }

    fn clear(self: *Inventory) void {
        for (self.skills.items) |s| {
            self.gpa.free(s.name);
            self.gpa.free(s.desc);
        }
        self.skills.clearRetainingCapacity();
    }

    pub fn disabledDir(self: *const Inventory, buf: []u8, t: *const Target) ![]const u8 {
        var fba = std.heap.FixedBufferAllocator.init(buf);
        return std.fs.path.join(fba.allocator(), &.{ self.state_dir, "kapali", t.key });
    }

    /// Klasörlerden biri değiştiyse true (yalnızca birkaç stat çağrısı).
    pub fn changed(self: *Inventory) bool {
        for (&self.targets) |*t| {
            if (sys.stat(t.dir).mtime != t.dir_mtime) return true;
        }
        return false;
    }

    pub fn scan(self: *Inventory) !void {
        const t0 = sys.nowUs();
        self.clear();
        // Görünen hedefleri öne al: ajan kurulu olanlar.
        var order: [max_targets]Target = undefined;
        var k: usize = 0;
        for (self.targets) |t| {
            const m = std.fs.path.join(self.gpa, &.{ self.home, t.marker }) catch continue;
            defer self.gpa.free(m);
            if (sys.exists(m)) {
                order[k] = t;
                k += 1;
            }
        }
        self.n = k;
        for (self.targets) |t| {
            const m = std.fs.path.join(self.gpa, &.{ self.home, t.marker }) catch continue;
            defer self.gpa.free(m);
            if (!sys.exists(m)) {
                order[k] = t;
                k += 1;
            }
        }
        self.targets = order;

        for (self.targets[0..self.n], 0..) |*t, ti| {
            const info = sys.stat(t.dir);
            t.present = info.kind == .dir;
            t.dir_mtime = info.mtime;
            t.count = 0;
            try self.scanDir(t.dir, ti, .active);
            var buf: [4096]u8 = undefined;
            const off = try self.disabledDir(&buf, t);
            try self.scanDir(off, ti, .disabled);
            for (self.skills.items) |s| {
                if (s.cells[ti].state == .active) t.count += 1;
            }
        }
        for (self.targets[self.n..]) |*t| t.dir_mtime = sys.stat(t.dir).mtime;

        std.mem.sort(Skill, self.skills.items, {}, struct {
            fn lt(_: void, a: Skill, b: Skill) bool {
                return std.ascii.lessThanIgnoreCase(a.name, b.name);
            }
        }.lt);
        self.scan_us = sys.nowUs() - t0;
        self.scans += 1;
    }

    fn scanDir(self: *Inventory, dir: []const u8, ti: usize, state: CellState) !void {
        var it = sys.DirIter.open(dir) orelse return;
        defer it.close();
        while (it.next()) |e| {
            if (e.name.len == 0 or e.name[0] == '.') continue;
            if (e.kind == .file) continue;
            const path = try std.fs.path.join(self.gpa, &.{ dir, e.name });
            defer self.gpa.free(path);
            const md = try std.fs.path.join(self.gpa, &.{ path, "SKILL.md" });
            defer self.gpa.free(md);
            const body = sys.readFile(self.gpa, md, 256 * 1024) catch continue;
            defer self.gpa.free(body);
            const size = sys.treeSize(self.gpa, path, 0);
            const skill = try self.slot(e.name, body);
            skill.cells[ti] = .{
                .state = state,
                .hash = std.hash.Wyhash.hash(0, body),
                .bytes = size.bytes,
                .files = size.files,
                .mtime = sys.stat(md).mtime,
                .link = sys.isSymlink(path),
            };
        }
    }

    fn slot(self: *Inventory, name: []const u8, body: []const u8) !*Skill {
        for (self.skills.items) |*s| {
            if (std.mem.eql(u8, s.name, name)) {
                if (s.desc.len == 0) {
                    self.gpa.free(s.desc);
                    s.desc = try self.gpa.dupe(u8, description(body));
                }
                return s;
            }
        }
        try self.skills.append(self.gpa, .{
            .name = try self.gpa.dupe(u8, name),
            .desc = try self.gpa.dupe(u8, description(body)),
        });
        return &self.skills.items[self.skills.items.len - 1];
    }

    pub const Result = struct { ok: bool, msg: []const u8 };

    /// Etkin skill'i kapatır ya da kapalı olanı açar.
    pub fn toggle(self: *Inventory, si: usize, ti: usize, msg_buf: []u8) Result {
        const s = &self.skills.items[si];
        const t = &self.targets[ti];
        var off_buf: [4096]u8 = undefined;
        const off = self.disabledDir(&off_buf, t) catch return fail(msg_buf, "yol çok uzun", .{});
        const on_path = std.fs.path.join(self.gpa, &.{ t.dir, s.name }) catch return fail(msg_buf, "bellek", .{});
        defer self.gpa.free(on_path);
        const off_path = std.fs.path.join(self.gpa, &.{ off, s.name }) catch return fail(msg_buf, "bellek", .{});
        defer self.gpa.free(off_path);
        switch (s.cells[ti].state) {
            .active => {
                sys.makePath(off) catch return fail(msg_buf, "klasör açılamadı: {s}", .{off});
                if (sys.exists(off_path)) return fail(msg_buf, "kapalı kopya zaten var: {s}", .{off_path});
                sys.rename(on_path, off_path) catch |e| return fail(msg_buf, "taşınamadı ({s})", .{@errorName(e)});
                return okMsg(msg_buf, "{s} → {s} için kapatıldı (geri almak için tekrar boşluk)", .{ s.name, t.label });
            },
            .disabled => {
                sys.makePath(t.dir) catch return fail(msg_buf, "klasör açılamadı: {s}", .{t.dir});
                if (sys.exists(on_path)) return fail(msg_buf, "etkin kopya zaten var: {s}", .{on_path});
                sys.rename(off_path, on_path) catch |e| return fail(msg_buf, "taşınamadı ({s})", .{@errorName(e)});
                return okMsg(msg_buf, "{s} → {s} için açıldı", .{ s.name, t.label });
            },
            .none => return fail(msg_buf, "{s} bu ajanda yok; kopyalamak için c", .{s.name}),
        }
    }

    /// Skill'i en yeni etkin kopyadan seçili ajana kopyalar.
    pub fn copyTo(self: *Inventory, si: usize, ti: usize, msg_buf: []u8) Result {
        const s = &self.skills.items[si];
        const t = &self.targets[ti];
        if (s.cells[ti].state != .none) return fail(msg_buf, "{s} zaten {s} içinde var", .{ s.name, t.label });
        var best: ?usize = null;
        for (self.targets[0..self.n], 0..) |_, i| {
            const cell = s.cells[i];
            if (cell.state != .active) continue;
            if (best == null or cell.mtime > s.cells[best.?].mtime) best = i;
        }
        const from_i = best orelse return fail(msg_buf, "kopyalanacak etkin bir kopya yok", .{});
        const from = std.fs.path.join(self.gpa, &.{ self.targets[from_i].dir, s.name }) catch return fail(msg_buf, "bellek", .{});
        defer self.gpa.free(from);
        const to = std.fs.path.join(self.gpa, &.{ t.dir, s.name }) catch return fail(msg_buf, "bellek", .{});
        defer self.gpa.free(to);
        sys.copyTree(self.gpa, from, to) catch |e| return fail(msg_buf, "kopyalanamadı ({s})", .{@errorName(e)});
        return okMsg(msg_buf, "{s}: {s} → {s} kopyalandı", .{ s.name, self.targets[from_i].label, t.label });
    }

    pub fn totalUnique(self: *const Inventory) usize {
        return self.skills.items.len;
    }

    pub fn differing(self: *const Inventory) usize {
        var k: usize = 0;
        for (self.skills.items) |*s| {
            if (s.differs(self.n)) k += 1;
        }
        return k;
    }

    pub fn disabledCount(self: *const Inventory) usize {
        var k: usize = 0;
        for (self.skills.items) |s| {
            for (s.cells[0..self.n]) |cell| {
                if (cell.state == .disabled) k += 1;
            }
        }
        return k;
    }
};

fn fail(buf: []u8, comptime fmt: []const u8, args: anytype) Inventory.Result {
    return .{ .ok = false, .msg = std.fmt.bufPrint(buf, fmt, args) catch "hata" };
}

fn okMsg(buf: []u8, comptime fmt: []const u8, args: anytype) Inventory.Result {
    return .{ .ok = true, .msg = std.fmt.bufPrint(buf, fmt, args) catch "tamam" };
}

/// SKILL.md ön bilgisinden (frontmatter) `description:` satırını çıkarır.
pub fn description(body: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, body, '\n');
    const first = lines.next() orelse return "";
    if (!std.mem.startsWith(u8, std.mem.trim(u8, first, " \r"), "---")) return "";
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, " \r");
        if (std.mem.startsWith(u8, line, "---")) break;
        if (std.mem.startsWith(u8, line, "description:")) {
            var v = std.mem.trim(u8, line["description:".len..], " \t");
            if (v.len >= 2 and (v[0] == '"' or v[0] == '\'') and v[v.len - 1] == v[0]) v = v[1 .. v.len - 1];
            if (std.mem.eql(u8, v, ">") or std.mem.eql(u8, v, "|") or std.mem.eql(u8, v, ">-") or std.mem.eql(u8, v, "|-")) {
                const next = lines.next() orelse return "";
                return std.mem.trim(u8, next, " \t\r");
            }
            return v;
        }
    }
    return "";
}

test "frontmatter description" {
    try std.testing.expectEqualStrings("PDF okur", description("---\nname: pdf\ndescription: PDF okur\n---\n# x"));
    try std.testing.expectEqualStrings("tırnaklı", description("---\ndescription: \"tırnaklı\"\n---"));
    try std.testing.expectEqualStrings("çok satır", description("---\ndescription: >\n  çok satır\n---"));
    try std.testing.expectEqualStrings("", description("# başlık yok"));
}
