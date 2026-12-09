//! Kovan: herdr için ajan, skill ve makine paneli (TUI).
const std = @import("std");
const sys = @import("sys.zig");
const herdr = @import("herdr.zig");
const skills = @import("skills.zig");
const machines = @import("machines.zig");
const c = std.c;

pub const version = "0.1.0";

// ------------------------------------------------------------------ renkler
const RESET = "\x1b[0m";
const BOLD = "\x1b[1m";
const AMBER = "\x1b[38;5;214m";
const DIM = "\x1b[38;5;244m";
const FAINT = "\x1b[38;5;238m";
const TEXT = "\x1b[38;5;252m";
const GREEN = "\x1b[38;5;78m";
const RED = "\x1b[38;5;203m";
const BLUE = "\x1b[38;5;110m";
const PURPLE = "\x1b[38;5;141m";
const YELLOW = "\x1b[38;5;179m";
const LOGO = "\x1b[48;5;214m\x1b[38;5;16m\x1b[1m";
const TAB_ON = "\x1b[48;5;238m\x1b[38;5;214m\x1b[1m";
const SEL_BG = "\x1b[48;5;236m";
const REV = "\x1b[7m";

fn statusColor(s: herdr.Status) []const u8 {
    return switch (s) {
        .working => GREEN,
        .blocked => RED,
        .idle => BLUE,
        .done => PURPLE,
        .unknown => DIM,
    };
}

fn statusGlyph(s: herdr.Status) []const u8 {
    return switch (s) {
        .working => "█",
        .blocked => "█",
        .done => "▆",
        .idle => "▂",
        .unknown => "·",
    };
}

// ---------------------------------------------------------------- ekran
fn displayWidth(s: []const u8) usize {
    var n: usize = 0;
    for (s) |b| {
        if (b & 0xC0 != 0x80) n += 1;
    }
    return n;
}

/// `s` dizisinin ilk `cols` sütununu döndürür (UTF-8 sınırlarına uyarak).
fn clip(s: []const u8, cols: usize) []const u8 {
    var n: usize = 0;
    for (s, 0..) |b, i| {
        if (b & 0xC0 != 0x80) {
            if (n == cols) return s[0..i];
            n += 1;
        }
    }
    return s;
}

const Ui = struct {
    gpa: std.mem.Allocator,
    out: std.ArrayList(u8) = .empty,
    w: usize = 80,
    h: usize = 24,
    y: usize = 0,
    x: usize = 0,
    bg: []const u8 = "",

    fn begin(self: *Ui) void {
        self.out.clearRetainingCapacity();
        self.raw("\x1b[?2026h\x1b[H");
        self.y = 0;
        self.x = 0;
        self.bg = "";
    }

    fn raw(self: *Ui, bytes: []const u8) void {
        self.out.appendSlice(self.gpa, bytes) catch {};
    }

    /// Ters renkli (seçili hücre) metin.
    fn rev(self: *Ui, style: []const u8, text: []const u8) void {
        const saved = self.bg;
        self.bg = REV;
        self.s(style, text);
        self.bg = saved;
    }

    fn s(self: *Ui, style: []const u8, text: []const u8) void {
        if (self.y >= self.h) return;
        const room = self.w -| self.x;
        if (room == 0) return;
        const t = clip(text, room);
        self.raw(RESET);
        self.raw(self.bg);
        self.raw(style);
        self.raw(t);
        self.x += displayWidth(t);
    }

    fn safe(self: *Ui, style: []const u8, value: []const u8) void {
        var buf: [1024]u8 = undefined;
        const bytes = value[0..@min(buf.len, value.len)];
        for (bytes, buf[0..bytes.len]) |byte, *out| {
            out.* = if (byte < 32 or byte == 127) ' ' else byte;
        }
        const clean = buf[0..bytes.len];
        if (std.unicode.utf8ValidateSlice(clean)) self.s(style, clean) else self.s(style, "[geçersiz metin]");
    }

    fn p(self: *Ui, style: []const u8, comptime fmt: []const u8, args: anytype) void {
        var buf: [1024]u8 = undefined;
        const t = std.fmt.bufPrint(&buf, fmt, args) catch return;
        self.s(style, t);
    }

    /// Metni tam `cols` sütuna sığdırır (kısaltır ya da boşlukla doldurur).
    fn cell(self: *Ui, style: []const u8, text: []const u8, cols: usize) void {
        const t = clip(text, cols);
        self.s(style, t);
        self.spaces(cols - displayWidth(t));
    }

    fn spaces(self: *Ui, n: usize) void {
        var k = @min(n, self.w -| self.x);
        self.raw(RESET);
        self.raw(self.bg);
        while (k > 0) : (k -= 1) {
            self.raw(" ");
            self.x += 1;
        }
    }

    fn col(self: *Ui, at: usize) void {
        if (at > self.x) self.spaces(at - self.x);
    }

    fn nl(self: *Ui) void {
        if (self.y >= self.h) return;
        if (self.bg.len > 0) self.spaces(self.w -| self.x);
        self.raw(RESET);
        self.raw("\x1b[K");
        self.y += 1;
        self.x = 0;
        if (self.y < self.h) self.raw("\r\n");
    }

    fn rule(self: *Ui) void {
        var k: usize = 0;
        self.raw(RESET);
        self.raw(FAINT);
        while (k < self.w) : (k += 1) self.raw("─");
        self.x = self.w;
        self.nl();
    }

    fn end(self: *Ui) void {
        self.raw(RESET);
        self.raw("\x1b[J\x1b[?2026l");
        sys.writeAll(1, self.out.items) catch {};
    }
};

fn fmtDur(buf: []u8, ms: i64) []const u8 {
    const t: u64 = @intCast(@max(@divTrunc(ms, 1000), 0));
    if (t < 60) return std.fmt.bufPrint(buf, "{d}sn", .{t}) catch "";
    if (t < 3600) return std.fmt.bufPrint(buf, "{d}dk {d:0>2}sn", .{ t / 60, t % 60 }) catch "";
    return std.fmt.bufPrint(buf, "{d}sa {d:0>2}dk", .{ t / 3600, (t % 3600) / 60 }) catch "";
}

fn fmtBytes(buf: []u8, b: u64) []const u8 {
    if (b < 1024) return std.fmt.bufPrint(buf, "{d} B", .{b}) catch "";
    if (b < 1024 * 1024) return std.fmt.bufPrint(buf, "{d:.1} KB", .{@as(f64, @floatFromInt(b)) / 1024.0}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} MB", .{@as(f64, @floatFromInt(b)) / (1024.0 * 1024.0)}) catch "";
}

fn fmtAgo(buf: []u8, then: i64) []const u8 {
    if (then <= 0) return "-";
    const d = sys.unixSec() - then;
    if (d < 60) return "az önce";
    if (d < 3600) return std.fmt.bufPrint(buf, "{d} dk önce", .{@divTrunc(d, 60)}) catch "";
    if (d < 86400) return std.fmt.bufPrint(buf, "{d} sa önce", .{@divTrunc(d, 3600)}) catch "";
    return std.fmt.bufPrint(buf, "{d} gün önce", .{@divTrunc(d, 86400)}) catch "";
}

// ------------------------------------------------------------------ uygulama
const Tab = enum { agents, skills, stats, machines };

const MachineForm = struct {
    fields: [3]std.ArrayList(u8) = .{ .empty, .empty, .empty },
    field: usize = 0,
    arena: std.heap.ArenaAllocator,
    hosts: [][]const u8 = &.{},

    fn init(gpa: std.mem.Allocator, home: []const u8) MachineForm {
        var form: MachineForm = .{ .arena = .init(gpa) };
        const a = form.arena.allocator();
        const path = std.fs.path.join(a, &.{ home, ".ssh", "config" }) catch return form;
        const config = sys.readFile(a, path, 512 * 1024) catch return form;
        form.hosts = machines.suggestHosts(a, config) catch &.{};
        return form;
    }

    fn suggest(self: *const MachineForm) ?[]const u8 {
        if (self.field == 0 or self.field >= self.fields.len) return null;
        const text = self.fields[self.field].items;
        const base = if (std.mem.lastIndexOfScalar(u8, text, ',')) |i| i + 1 else 0;
        const prefix = std.mem.trimStart(u8, text[base..], " ");
        for (self.hosts) |host| {
            if (std.mem.startsWith(u8, host, prefix) and host.len > prefix.len) return host[prefix.len..];
        }
        return null;
    }
};

const App = struct {
    gpa: std.mem.Allocator,
    ui: Ui,
    hub: herdr.Hub,
    inv: skills.Inventory,
    history: std.ArrayList(herdr.KindStats) = .empty,
    tab: Tab = .agents,
    sel_agent: usize = 0,
    sel_pane_buf: [128]u8 = undefined,
    sel_pane: []const u8 = "",
    sel_skill: usize = 0,
    sel_target: usize = 0,
    filter: std.ArrayList(u8) = .empty,
    filtering: bool = false,
    msg_buf: [512]u8 = undefined,
    msg: []const u8 = "",
    msg_ok: bool = true,
    msg_until: i64 = 0,
    started_us: i64,
    first_frame_us: i64 = 0,
    frames: u64 = 0,
    last_inv_check: i64 = 0,
    running: bool = true,
    order: std.ArrayList(usize) = .empty,
    visible: std.ArrayList(usize) = .empty,
    visible_revision: ?u32 = null,
    agent_order_dirty: bool = true,
    io: std.Io,
    machine_job: ?*machines.Job = null,
    machine_list: ?*machines.Job = null,
    machine_list_job: ?*machines.Job = null,
    machine_detail: ?*machines.Job = null,
    machine_stale: bool = false,
    machine_refresh: i64 = 0,
    machine_sel: usize = 0,
    machine_scroll: usize = 0,
    comparison_arena: std.heap.ArenaAllocator,
    comparison_revision: ?u32 = null,
    comparison_rows: []machines.Difference = &.{},
    machine_form: ?MachineForm = null,
    machine_remove: bool = false,
    subprocesses: usize = 0,

    fn say(self: *App, ok: bool, text: []const u8, now: i64) void {
        const n = @min(text.len, self.msg_buf.len);
        if (text.ptr != &self.msg_buf) std.mem.copyForwards(u8, self.msg_buf[0..n], text[0..n]);
        self.msg = self.msg_buf[0..n];
        self.msg_ok = ok;
        self.msg_until = now + 6000;
    }

    // ------------------------------------------------------------- girdi
    fn key(self: *App, input: []const u8, now: i64) void {
        var i: usize = 0;
        while (i < input.len) {
            const b = input[i];
            if (b == 0x1b and i + 2 < input.len and (input[i + 1] == '[' or input[i + 1] == 'O')) {
                switch (input[i + 2]) {
                    'A' => self.move(0, -1),
                    'B' => self.move(0, 1),
                    'C' => self.move(1, 0),
                    'D' => self.move(-1, 0),
                    else => {},
                }
                i += 3;
                continue;
            }
            i += 1;
            if (self.tab == .machines and self.machineKey(b, now)) continue;
            if (self.filtering) {
                switch (b) {
                    0x1b => {
                        self.filtering = false;
                        self.filter.clearRetainingCapacity();
                    },
                    '\r', '\n' => self.filtering = false,
                    127, 8 => {
                        if (self.filter.items.len > 0) {
                            var n = self.filter.items.len - 1;
                            while (n > 0 and self.filter.items[n] & 0xC0 == 0x80) n -= 1;
                            self.filter.items.len = n;
                        }
                    },
                    else => if (b >= 0x20) self.filter.append(self.gpa, b) catch {},
                }
                self.sel_skill = 0;
                self.visible_revision = null;
                continue;
            }
            switch (b) {
                'q', 3 => self.running = false,
                '1' => self.tab = .agents,
                '2' => self.tab = .skills,
                '3' => self.tab = .stats,
                '4' => self.tab = .machines,
                '\t' => self.tab = switch (self.tab) {
                    .agents => .skills,
                    .skills => .stats,
                    .stats => .machines,
                    .machines => .agents,
                },
                'k' => self.move(0, -1),
                'j' => self.move(0, 1),
                'h' => self.move(-1, 0),
                'l' => self.move(1, 0),
                '/' => if (self.tab == .skills) {
                    self.filtering = true;
                    self.clearFilter();
                },
                0x1b => self.clearFilter(),
                'r' => {
                    self.inv.scan(.full) catch return self.say(false, "Skill envanteri okunamadı", now);
                    var buf: [128]u8 = undefined;
                    const t = std.fmt.bufPrint(&buf, "yeniden tarandı: {d} skill, {d:.2} ms", .{ self.inv.totalUnique(), @as(f64, @floatFromInt(self.inv.scan_us)) / 1000.0 }) catch "";
                    self.say(true, t, now);
                },
                ' ' => self.skillAction(.toggle, now),
                'c' => self.skillAction(.copy, now),
                '\r', '\n' => self.focusAgent(now),
                else => {},
            }
        }
    }

    fn move(self: *App, dx: i32, dy: i32) void {
        switch (self.tab) {
            .agents => {
                self.refreshOrder();
                const n = self.order.items.len;
                if (n == 0) return;
                self.sel_agent = step(self.sel_agent, dy, n);
                self.rememberAgent();
            },
            .skills => {
                self.refreshVisible();
                const n = self.visible.items.len;
                if (n > 0) self.sel_skill = step(self.sel_skill, dy, n);
                if (self.inv.n > 0) self.sel_target = step(self.sel_target, dx, self.inv.n);
            },
            .stats => {},
            .machines => {
                if (self.machine_remove) return;
                if (self.machine_form) |*form| {
                    form.field = step(form.field, dy, 4);
                    return;
                }
                if (dx != 0) {
                    self.machine_scroll = if (dx < 0) self.machine_scroll -| 1 else self.machine_scroll + 1;
                    return;
                }
                if (dy != 0) {
                    self.machine_sel = step(self.machine_sel, dy, self.profiles().len + 1);
                    self.machine_scroll = 0;
                }
            },
        }
    }

    /// Seçimi satır numarasına değil ajana bağla: sıralama değişince seçim kaymasın.
    fn rememberAgent(self: *App) void {
        if (self.order.items.len == 0) return;
        const a = &self.hub.agents.items[self.order.items[@min(self.sel_agent, self.order.items.len - 1)]];
        const n = @min(a.pane_id.len, self.sel_pane_buf.len);
        @memcpy(self.sel_pane_buf[0..n], a.pane_id[0..n]);
        self.sel_pane = self.sel_pane_buf[0..n];
    }

    fn followAgent(self: *App) void {
        if (self.sel_pane.len == 0) return self.rememberAgent();
        for (self.order.items, 0..) |ai, k| {
            if (std.mem.eql(u8, self.hub.agents.items[ai].pane_id, self.sel_pane)) {
                self.sel_agent = k;
                return;
            }
        }
    }

    fn step(cur: usize, d: i32, n: usize) usize {
        if (d == 0) return @min(cur, n - 1);
        const v = @as(i64, @intCast(@min(cur, n - 1))) + d;
        return @intCast(std.math.clamp(v, 0, @as(i64, @intCast(n - 1))));
    }

    fn focusAgent(self: *App, now: i64) void {
        if (self.tab != .agents) return;
        self.refreshOrder();
        if (self.order.items.len == 0) return;
        const a = &self.hub.agents.items[self.order.items[@min(self.sel_agent, self.order.items.len - 1)]];
        if (!a.alive) return self.say(false, "bu ajan kapandı", now);
        if (self.hub.focus(a.pane_id)) {
            var buf: [128]u8 = undefined;
            self.say(true, std.fmt.bufPrint(&buf, "{s} ({s}) ajanına geçildi", .{ a.displayName(), a.pane_id }) catch "", now);
        } else self.say(false, "ajana geçilemedi (pencere açık mı?)", now);
    }

    const Action = enum { toggle, copy };

    fn skillAction(self: *App, action: Action, now: i64) void {
        if (self.tab != .skills) return;
        self.refreshVisible();
        if (self.visible.items.len == 0 or self.inv.n == 0) return;
        const si = self.visible.items[@min(self.sel_skill, self.visible.items.len - 1)];
        const name = self.gpa.dupe(u8, self.inv.skills.items[si].name) catch return;
        defer self.gpa.free(name);
        const t0 = sys.nowUs();
        var buf: [512]u8 = undefined;
        const r = switch (action) {
            .toggle => self.inv.toggle(si, self.sel_target, &buf),
            .copy => self.inv.copyTo(si, self.sel_target, &buf),
        };
        self.inv.scan(.full) catch {};
        const us = sys.nowUs() - t0;
        var buf2: [640]u8 = undefined;
        const text = if (r.ok)
            std.fmt.bufPrint(&buf2, "{s} · {d:.2} ms", .{ r.msg, @as(f64, @floatFromInt(us)) / 1000.0 }) catch r.msg
        else
            r.msg;
        self.say(r.ok, text, now);
        // Seçimi aynı skill üzerinde tut.
        self.refreshVisible();
        for (self.visible.items, 0..) |vi, k| {
            if (std.mem.eql(u8, self.inv.skills.items[vi].name, name)) self.sel_skill = k;
        }
    }

    // ------------------------------------------------------------ çizim
    fn profiles(self: *const App) []machines.Profile {
        return if (self.machine_list) |list| list.profiles else &.{};
    }

    fn selectedMachine(self: *const App) ?machines.Profile {
        if (self.machine_sel == 0 or self.machine_sel > self.profiles().len) return null;
        return self.profiles()[self.machine_sel - 1];
    }

    fn startMachine(self: *App, action: machines.Action, name: []const u8, target: []const u8, jumps: []const u8, via: bool, now: i64) void {
        if (self.hub.backend != .core) return self.say(false, "Makineler için Herdr Core gerekli", now);
        if (self.machine_job != null) return self.say(false, "Bir makine işlemi sürüyor", now);
        if (action == .compare) self.inv.scan(.full) catch return self.say(false, "Yerel skill envanteri okunamadı", now);
        self.machine_job = machines.Job.start(self.io, self.hub.sock_path, action, name, target, jumps, via) catch {
            self.say(false, "Makine işlemi başlatılamadı", now);
            return;
        };
        if (action == .probe or action == .compare) {
            self.clearMachineDetail();
            self.machine_scroll = 0;
        }
    }

    fn clearMachineDetail(self: *App) void {
        if (self.machine_detail) |detail| detail.free();
        self.machine_detail = null;
        self.comparison_revision = null;
        self.comparison_rows = &.{};
        _ = self.comparison_arena.reset(.free_all);
    }

    fn tickMachines(self: *App, now: i64) bool {
        var dirty = false;
        if (self.machine_list_job) |job| {
            if (job.done.load(.acquire)) {
                self.machine_list_job = null;
                self.hub.requests += job.requests;
                if (self.updateMachines(job) and self.tab == .machines) dirty = true;
            }
        }
        if (self.machine_job) |job| {
            if (job.done.load(.acquire)) {
                self.machine_job = null;
                self.hub.requests += job.requests;
                self.subprocesses += job.subprocesses;
                self.finishMachine(job, now);
                dirty = true;
            }
        }
        if ((self.tab == .machines or self.machine_list != null) and self.hub.backend == .core and
            self.machine_list_job == null and now >= self.machine_refresh)
        {
            self.machine_refresh = now + 3000;
            self.machine_list_job = machines.Job.start(self.io, self.hub.sock_path, .list, "", "", "", false) catch null;
        }
        return dirty;
    }

    fn updateMachines(self: *App, job: *machines.Job) bool {
        if (job.problem.len > 0) {
            const changed = !self.machine_stale;
            self.machine_stale = true;
            job.free();
            return changed;
        }
        if (!self.machine_stale and self.machine_list != null and sameProfiles(self.profiles(), job.profiles)) {
            job.free();
            return false;
        }
        const selected = self.selectedMachine();
        var index: ?usize = null;
        const epoch_ms = sys.unixSec() * 1000;
        for (job.profiles, 1..) |*p, i| {
            for (self.profiles()) |old| {
                if (!sameMachine(p.*, old)) continue;
                p.health = old.health;
                if (p.why.len == 0) p.last_failure = job.arena.allocator().dupe(u8, old.last_failure) catch "";
                break;
            }
            p.health.observe(p.*, epoch_ms);
            if (p.why.len > 0) p.last_failure = p.why;
            if (selected) |previous| {
                if (sameMachine(p.*, previous)) index = i;
            }
        }
        if (index == null) self.machine_remove = false;
        self.machine_sel = index orelse @min(self.machine_sel, job.profiles.len);
        if (self.machine_list) |old| old.free();
        self.machine_list = job;
        self.machine_stale = false;
        return true;
    }

    fn sameProfiles(previous: []const machines.Profile, current: []const machines.Profile) bool {
        if (previous.len != current.len) return false;
        for (previous, current) |a, b| {
            if (!sameMachine(a, b) or a.state != b.state or a.since_ms != b.since_ms or a.via != b.via or
                !std.mem.eql(u8, a.target, b.target) or !std.mem.eql(u8, a.why, b.why)) return false;
        }
        return true;
    }

    fn sameMachine(a: machines.Profile, b: machines.Profile) bool {
        return std.mem.eql(u8, a.name, b.name) and std.mem.eql(u8, a.id, b.id);
    }

    fn finishMachine(self: *App, job: *machines.Job, now: i64) void {
        if (job.problem.len > 0) {
            self.say(false, job.problem, now);
            job.free();
            return;
        }
        switch (job.action) {
            .probe, .compare => {
                self.machine_detail = job;
                return;
            },
            .add => {
                if (self.machine_form) |*form| form.arena.deinit();
                self.machine_form = null;
                self.say(true, "Makine eklendi", now);
            },
            .connect => self.say(true, "Bağlantı durumu yenileniyor", now),
            .remove => {
                self.clearMachineDetail();
                self.say(true, "Makine kaldırıldı", now);
            },
            .open => {
                var buf: [256]u8 = undefined;
                const formatted = if (job.attached)
                    std.fmt.bufPrint(&buf, "Uzak terminal açıldı · {s}", .{job.address})
                else
                    std.fmt.bufPrint(&buf, "Uzak terminal hazır · hc attach {s}", .{job.address});
                self.say(true, formatted catch "Uzak terminal hazır", now);
            },
            .list => unreachable,
        }
        self.machine_refresh = 0;
        job.free();
    }

    fn machineKey(self: *App, input: u8, now: i64) bool {
        if (self.machine_form) |*form| {
            switch (input) {
                3 => self.running = false,
                0x1b => {
                    if (self.machine_job) |job| {
                        if (job.action == .probe) job.cancel.store(true, .release);
                        if (job.action == .add) return true;
                    }
                    form.arena.deinit();
                    self.machine_form = null;
                },
                '\r', '\n' => {
                    if (form.field == 3) {
                        const name = form.fields[0].items;
                        const target = form.fields[1].items;
                        const jumps = form.fields[2].items;
                        if (!machines.validName(name)) {
                            self.say(false, "Geçerli bir makine adı girin", now);
                            form.field = 0;
                        } else {
                            self.startMachine(.add, name, target, jumps, false, now);
                        }
                    } else form.field += 1;
                },
                '\t' => if (form.suggest()) |suffix| {
                    form.fields[form.field].appendSlice(form.arena.allocator(), suffix) catch {};
                } else {
                    form.field = (form.field + 1) % 4;
                },
                127, 8 => if (form.field < 3) {
                    _ = form.fields[form.field].pop();
                },
                else => if (form.field == 3 and input == 't') {
                    self.startMachine(.probe, form.fields[0].items, form.fields[1].items, form.fields[2].items, false, now);
                } else if (form.field < 3 and input >= 32 and input < 127 and form.fields[form.field].items.len < 2048) {
                    form.fields[form.field].append(form.arena.allocator(), input) catch {};
                },
            }
            return true;
        }
        if (self.machine_remove) {
            self.machine_remove = false;
            if (input == 'y' or input == '\r' or input == '\n') {
                if (self.selectedMachine()) |m| self.startMachine(.remove, m.name, "", "", false, now);
            } else if (input == 3) self.running = false;
            return true;
        }
        switch (input) {
            'a' => if (self.hub.backend == .core) {
                self.clearMachineDetail();
                self.machine_form = .init(self.gpa, self.inv.home);
            } else self.say(false, "Makineler için Herdr Core gerekli", now),
            'r' => self.machine_refresh = 0,
            't', 'l', 's', '\r', '\n' => if (self.selectedMachine()) |m| {
                const action: machines.Action = switch (input) {
                    't' => .probe,
                    'l' => .connect,
                    's' => .compare,
                    else => .open,
                };
                if ((action == .compare or action == .open) and (self.machine_stale or m.state != .connected)) {
                    self.say(false, "Önce makine bağlantısını kurun", now);
                } else self.startMachine(action, m.name, m.target, "", m.via, now);
            },
            'x' => if (self.selectedMachine() != null and self.machine_job == null) {
                self.machine_remove = true;
            },
            0x1b => {
                if (self.machine_job) |job| {
                    if (job.action == .probe) job.cancel.store(true, .release);
                }
                self.clearMachineDetail();
            },
            else => return false,
        }
        return true;
    }

    fn refreshOrder(self: *App) void {
        if (!self.agent_order_dirty) return;
        self.agent_order_dirty = false;
        self.order.clearRetainingCapacity();
        for (self.hub.agents.items, 0..) |_, i| self.order.append(self.gpa, i) catch {};
        const agents = self.hub.agents.items;
        std.mem.sort(usize, self.order.items, agents, struct {
            fn rank(a: herdr.Agent) u8 {
                if (!a.alive) return 0;
                return @as(u8, @intFromEnum(a.status)) + 1;
            }
            fn lt(list: []herdr.Agent, x: usize, y: usize) bool {
                const a = list[x];
                const b = list[y];
                if (rank(a) != rank(b)) return rank(a) > rank(b);
                return std.mem.order(u8, a.pane_id, b.pane_id) == .lt;
            }
        }.lt);
        self.followAgent();
    }

    fn clearFilter(self: *App) void {
        self.filter.clearRetainingCapacity();
        self.visible_revision = null;
    }

    fn refreshVisible(self: *App) void {
        if (self.visible_revision == self.inv.scans) return;
        self.visible_revision = self.inv.scans;
        self.visible.clearRetainingCapacity();
        for (self.inv.skills.items, 0..) |sk, i| {
            if (self.filter.items.len > 0 and std.ascii.indexOfIgnoreCase(sk.name, self.filter.items) == null and
                std.ascii.indexOfIgnoreCase(sk.desc, self.filter.items) == null) continue;
            self.visible.append(self.gpa, i) catch {};
        }
    }

    fn draw(self: *App, now: i64) void {
        const size = sys.termSize();
        const u = &self.ui;
        u.w = size.w;
        u.h = size.h;
        u.begin();

        // Başlık
        u.s(LOGO, " ⬢ KOVAN ");
        const live = self.hub.liveCount();
        var rbuf: [160]u8 = undefined;
        const right = if (self.hub.connected)
            (if (u.w >= 90)
                std.fmt.bufPrint(&rbuf, "● {s} bağlı · {d} ajan · {d} olay ", .{ self.hub.backend.label(), live, self.hub.events }) catch ""
            else
                std.fmt.bufPrint(&rbuf, "● {s} · {d} ajan ", .{ self.hub.backend.label(), live }) catch "")
        else
            std.fmt.bufPrint(&rbuf, "○ {s} bağlı değil ", .{self.hub.backend.label()}) catch "";
        const subtitle = "  herdr için ajan, skill ve makine paneli";
        if (9 + displayWidth(subtitle) + displayWidth(right) + 2 <= u.w) u.s(DIM, subtitle);
        u.col(u.w -| displayWidth(right));
        u.s(if (self.hub.connected) GREEN else DIM, right);
        u.nl();

        // Sekmeler
        u.s("", " ");
        const tabs = [_]struct { t: Tab, name: []const u8 }{
            .{ .t = .agents, .name = " 1 Ajanlar " },
            .{ .t = .skills, .name = " 2 Skiller " },
            .{ .t = .stats, .name = " 3 İstatistik " },
            .{ .t = .machines, .name = " 4 Makineler " },
        };
        for (tabs) |t| {
            u.s(if (self.tab == t.t) TAB_ON else DIM, if (u.w < 49 and t.t == .stats) " 3 İstat. " else t.name);
            u.s("", " ");
        }
        u.nl();
        u.rule();

        const body_h = u.h -| 5;
        switch (self.tab) {
            .agents => self.drawAgents(now, body_h),
            .skills => self.drawSkills(body_h),
            .stats => self.drawStats(now, body_h),
            .machines => self.drawMachines(body_h),
        }
        while (u.y < u.h -| 2) u.nl();

        // Alt bilgi
        u.rule();
        if (self.msg.len > 0 and now < self.msg_until) {
            u.s(if (self.msg_ok) GREEN else RED, if (self.msg_ok) " ✓ " else " ✗ ");
            u.safe(TEXT, self.msg);
        } else if (self.filtering) {
            u.s(AMBER, " ara: ");
            u.s(TEXT, self.filter.items);
            u.s(AMBER, "▏");
            u.s(DIM, "   ⏎ bitir  esc temizle");
        } else {
            const keys: []const u8 = switch (self.tab) {
                .agents => " ↑↓ seç   ⏎ ajana git   tab/1-4 sekme   q çık",
                .skills => " ↑↓←→ seç   boşluk aç/kapat   c kopyala   / ara   r tara   q çık",
                .stats => " tab/1-4 sekme   q çık",
                .machines => if (self.machine_form != null)
                    " ↑↓ alan   Tab tamamla   ⏎ ilerle/kaydet   Esc iptal"
                else if (self.machine_remove)
                    " ⏎/y onayla   Esc iptal"
                else
                    " a ekle  t sına  l bağlan  ⏎ terminal  s skill  x kaldır  r yenile",
            };
            u.s(DIM, keys);
        }
        u.end();
        self.frames += 1;
        if (self.first_frame_us == 0) self.first_frame_us = sys.nowUs() - self.started_us;
    }

    fn drawMachines(self: *App, body_h: usize) void {
        const u = &self.ui;
        const bottom = u.y + body_h;
        if (self.hub.backend != .core) {
            u.s(YELLOW, "  Bu sekme Herdr Core bağlantısı gerektirir.");
            u.nl();
            return;
        }
        if (self.machine_job) |job| {
            u.s(AMBER, switch (job.action) {
                .probe => "  SSH halkaları sınanıyor · Esc iptal",
                .compare => "  Uzak skill envanteri okunuyor",
                else => "  Herdr Core yanıtı bekleniyor",
            });
            u.nl();
        }
        if (self.machine_form) |*form| {
            self.drawMachineForm(form, bottom);
            return;
        }
        if (self.machine_remove) {
            const p = self.selectedMachine() orelse return;
            u.s(YELLOW, "  Kaldırılsın mı? ");
            u.safe(BOLD ++ TEXT, p.name);
            u.nl();
            u.s(DIM, "  Uzak terminaller çalışmaya devam eder.");
            u.nl();
            return;
        }
        if (self.machine_stale) {
            u.s(YELLOW, "  Durum okunamadı · son alınan liste");
            u.nl();
        }

        const items = self.profiles();
        const width = u.w;
        const wide = width >= 67;
        const name_w = @min(21, @max(15, width / 4));
        const chain_w = if (wide) width - name_w - 22 else 0;
        u.s(DIM, "  ");
        u.cell(DIM, "MAKİNE", name_w);
        if (wide) u.cell(DIM, "ZİNCİR", chain_w);
        u.cell(DIM, "DURUM", 16);
        u.s(DIM, "AJAN");
        u.nl();

        const shown = @max(1, (bottom -| u.y) / 3);
        const first = self.machine_sel + 1 -| shown;
        for (first..@min(items.len + 1, first + shown)) |i| {
            const selected = i == self.machine_sel;
            const p = if (i == 0) null else items[i - 1];
            u.bg = if (selected) SEL_BG else "";
            u.s(AMBER, if (selected) "▌ " else "  ");
            u.safe(BOLD ++ TEXT, clip(if (p) |m| m.name else "bu bilgisayar", name_w - 1));
            u.col(2 + name_w);
            if (wide) {
                if (p) |m| self.drawChain(m, chain_w - 1);
                u.col(2 + name_w + chain_w);
            }
            const st: machines.State = if (p) |m| m.state else if (self.hub.connected) .connected else .unknown;
            u.cell(machineColor(st), st.label(), 16);
            if (st == .connected) {
                u.p(TEXT, "{d}", .{self.machineAgentCount(if (p) |m| m.name else null)});
            } else u.s(DIM, "–");
            u.nl();
            u.bg = "";
        }
        if (self.selectedMachine()) |p| {
            u.nl();
            if (u.y >= bottom) return;
            u.s(AMBER ++ BOLD, "  ");
            u.safe(AMBER ++ BOLD, p.name);
            u.s(DIM, "  ");
            self.drawChain(p, width -| u.x);
            u.nl();
            if (self.machine_detail) |detail| {
                if (std.mem.eql(u8, detail.name, p.name)) {
                    if (detail.action == .probe) {
                        self.drawHops(detail.hops, bottom);
                        return;
                    }
                    if (detail.action == .compare) {
                        self.drawComparison(detail.remote, bottom);
                        return;
                    }
                }
            }
            if (u.y >= bottom) return;
            var buf: [64]u8 = undefined;
            const now = sys.unixSec() * 1000;
            const point = p.health.points[p.health.len - 1];
            u.p(machineColor(p.state), "  {s} · {s}", .{ p.state.label(), fmtDur(&buf, now -| point.time_ms) });
            u.p(DIM, "   bu oturumda {d} kopma", .{p.health.disconnects});
            u.nl();
            if (u.y < bottom and p.last_failure.len > 0) {
                u.s(DIM, if (p.why.len > 0) "  Neden " else "  Son neden ");
                u.safe(YELLOW, p.last_failure);
                u.nl();
            }
            if (u.y < bottom) {
                u.s(DIM, "  Bağlantı geçmişi ");
                for (p.health.points[0..p.health.len]) |event| {
                    u.s(machineColor(event.state), switch (event.state) {
                        .connected => "● ",
                        .connecting => "◐ ",
                        else => "○ ",
                    });
                }
                u.nl();
            }
        } else if (items.len == 0 and u.y < bottom) {
            u.s(DIM, "  a ile uzak makine veya SSH zinciri ekleyin.");
            u.nl();
        }
    }

    fn machineColor(state: machines.State) []const u8 {
        return switch (state) {
            .connected => GREEN,
            .connecting, .needs_login => YELLOW,
            .offline => RED,
            .unknown => DIM,
        };
    }

    fn machineAgentCount(self: *const App, name: ?[]const u8) usize {
        var count: usize = 0;
        for (self.hub.agents.items) |a| {
            if (!a.alive) continue;
            const machine = machines.machineOf(a.pane_id);
            if (name) |n| {
                if (std.mem.eql(u8, machine orelse continue, n)) count += 1;
            } else if (machine == null) count += 1;
        }
        return count;
    }

    fn drawChain(self: *App, profile: machines.Profile, cols: usize) void {
        const u = &self.ui;
        if (profile.chain) |chain| {
            const end = u.x + cols;
            u.s(DIM, clip("sen", cols));
            for (chain.hops[0..chain.len]) |host| {
                u.s(DIM, clip(" → ", end -| u.x));
                u.s(TEXT, clip(host, end -| u.x));
            }
        } else u.safe(DIM, clip(profile.target, cols));
    }

    fn drawMachineForm(self: *App, form: *MachineForm, bottom: usize) void {
        const u = &self.ui;
        u.s(AMBER ++ BOLD, "  SSH ZİNCİRİ EKLE");
        u.nl();
        for ([_][]const u8{ "Makine adı", "Hedef", "Atlamalar (, ile)" }, form.fields, 0..) |label, field, i| {
            if (u.y >= bottom) return;
            const active = form.field == i;
            u.s(AMBER, if (active) "▌ " else "  ");
            u.cell(if (active) BOLD ++ TEXT else DIM, label, 19);
            u.safe(TEXT, field.items);
            if (active) {
                if (form.suggest()) |suffix| u.s(DIM, suffix);
                u.s(AMBER, "▏");
            }
            u.nl();
        }
        if (u.y >= bottom) return;
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (machines.Chain.parse(form.fields[2].items, form.fields[1].items)) |chain| {
            if (chain.command(a)) |command| {
                u.s(DIM, "  ");
                u.s(TEXT, command);
                u.nl();
            } else |_| {}
        } else |_| {}
        if (form.field == 3 and u.y < bottom) {
            u.s(AMBER, "▌ t halkaları sına   ⏎ kaydet");
            u.nl();
            if (self.machine_detail) |detail| {
                if (detail.action == .probe and std.mem.eql(u8, detail.target, form.fields[1].items) and
                    std.mem.eql(u8, detail.jumps, form.fields[2].items))
                    self.drawHops(detail.hops, bottom);
            }
        }
    }

    fn drawHops(self: *App, hops: []const machines.Hop, bottom: usize) void {
        const u = &self.ui;
        const rows = bottom -| u.y;
        // Dar pencerede son satırı, yani ilk başarısız halkayı görünür tut.
        const first = hops.len -| rows;
        for (hops[first..]) |hop| {
            const ok = hop.problem.len == 0;
            u.p(if (ok) GREEN else RED, "  {s} {s} → {s} · {d} ms", .{ if (ok) "✓" else "✗", hop.from, hop.to, hop.ms });
            if (!ok) {
                u.s(RED, " · ");
                u.safe(RED, hop.problem);
            }
            u.nl();
        }
    }

    fn drawComparison(self: *App, remote: []const machines.RemoteSkill, bottom: usize) void {
        const u = &self.ui;
        if (self.comparison_revision != self.inv.scans) {
            _ = self.comparison_arena.reset(.retain_capacity);
            self.comparison_rows = machines.compare(self.comparison_arena.allocator(), &self.inv, remote) catch {
                u.s(RED, "  Skill karşılaştırması tamamlanamadı");
                u.nl();
                return;
            };
            self.comparison_revision = self.inv.scans;
        }
        const diffs = self.comparison_rows;
        u.p(if (diffs.len == 0) GREEN else AMBER, "  Skill karşılaştırması · {d} fark", .{diffs.len});
        u.nl();
        if (diffs.len == 0 or u.y >= bottom) return;
        const rows = bottom -| (u.y + 1);
        if (rows == 0) return;
        self.machine_scroll = @min(self.machine_scroll, diffs.len -| rows);
        const first = self.machine_scroll;
        u.p(DIM, "  {d}–{d}/{d} · ←→ kaydır", .{ first + 1, @min(first + rows, diffs.len), diffs.len });
        u.nl();
        for (diffs[first..]) |d| {
            if (u.y >= bottom) break;
            const label, const color = switch (d.kind) {
                .local => .{ "yerelde", BLUE },
                .remote => .{ "uzakta", GREEN },
                .changed => .{ "içerik farklı", YELLOW },
            };
            u.p(color, "  {s} · {s}/", .{ label, d.agent });
            u.safe(TEXT, d.name);
            u.nl();
        }
    }

    fn drawAgents(self: *App, now: i64, body_h: usize) void {
        self.refreshOrder();
        const u = &self.ui;
        var counts = [_]usize{0} ** 5;
        for (self.hub.agents.items) |a| {
            if (a.alive) counts[@intFromEnum(a.status)] += 1;
        }
        u.s("", " ");
        u.p(BOLD ++ TEXT, "{d} ajan", .{self.hub.liveCount()});
        const shown = [_]herdr.Status{ .working, .blocked, .done, .idle };
        const wide = u.w >= 80;
        for (shown) |st| {
            u.s("", if (wide) "   " else "  ");
            u.s(statusColor(st), "●");
            if (wide) {
                u.p(TEXT, " {d} {s}", .{ counts[@intFromEnum(st)], st.label() });
            } else u.p(TEXT, " {d}", .{counts[@intFromEnum(st)]});
        }
        u.nl();
        u.nl();

        if (!self.hub.connected) {
            u.p(YELLOW, "  {s} bağlantısı kurulamadı. ", .{self.hub.backend.label()});
            u.p(DIM, "soket: {s}", .{self.hub.sock_path});
            u.nl();
            u.s(DIM, "  herdr açılınca Kovan kendiliğinden bağlanır. Skiller sekmesi herdr olmadan da çalışır.");
            u.nl();
            return;
        }
        if (self.order.items.len == 0) {
            u.s(DIM, "  Henüz ajan yok. herdr'de bir bölmede claude, codex, gemini... başlatın;");
            u.nl();
            u.s(DIM, "  Kovan herdr'nin olaylarını dinler, ajan görünür görünmez burada belirir.");
            u.nl();
            return;
        }

        // Sütunlar: dar bölmelerde önce az önemli olanlar düşer.
        const name_w = std.math.clamp(u.w / 5, 14, 22);
        const has_machine_col = self.hub.backend == .core and u.w >= 52;
        const machine_w: usize = if (has_machine_col) @min(18, u.w / 5) else 0;
        const c_machine = 2 + name_w;
        const c_status = c_machine + machine_w;
        const Col = enum { now, work, wait, cnt, avg, tl };
        const widths = [_]usize{ 10, 10, 10, 6, 10, 12 };
        var on = [_]bool{false} ** 6;
        var budget = u.w -| (c_status + 17 + 1);
        for ([_]Col{ .now, .work, .tl, .wait, .cnt, .avg }) |cl| {
            const w = widths[@intFromEnum(cl)];
            if (w <= budget) {
                on[@intFromEnum(cl)] = true;
                budget -= w;
            }
        }
        var pos = [_]usize{0} ** 6;
        var x = c_status + 17;
        for ([_]Col{ .now, .work, .wait, .cnt, .avg, .tl }) |cl| {
            if (!on[@intFromEnum(cl)]) continue;
            pos[@intFromEnum(cl)] = x;
            x += widths[@intFromEnum(cl)];
        }
        const has = struct {
            fn f(o: [6]bool, cl: Col) bool {
                return o[@intFromEnum(cl)];
            }
        }.f;
        const titles = [_][]const u8{ "ŞU AN", "ÇALIŞTI", "BEKLEDİ", "ONAY", "ORT.ONAY", "" };
        u.col(2);
        u.s(DIM, "AJAN");
        if (has_machine_col) {
            u.col(c_machine);
            u.s(DIM, "MAKİNE");
        }
        u.col(c_status);
        u.s(DIM, "DURUM");
        for ([_]Col{ .now, .work, .wait, .cnt, .avg }) |cl| {
            if (!has(on, cl)) continue;
            u.col(pos[@intFromEnum(cl)]);
            u.s(DIM, titles[@intFromEnum(cl)]);
        }
        const tl_w = u.w -| (pos[@intFromEnum(Col.tl)] + 1);
        if (has(on, .tl)) {
            u.col(pos[@intFromEnum(Col.tl)]);
            u.s(DIM, if (tl_w >= 26) "SON 10 DK  (kare = 10 sn)" else "SON DAKİKALAR");
        }
        u.nl();

        const rows = body_h -| 6;
        const sel = @min(self.sel_agent, self.order.items.len - 1);
        const first = if (sel >= rows) sel - rows + 1 else 0;
        var buf: [64]u8 = undefined;
        for (self.order.items[first..], first..) |ai, row| {
            if (row - first >= rows) break;
            const a = &self.hub.agents.items[ai];
            const selected = row == sel;
            u.bg = if (selected) SEL_BG else "";
            const fade = !a.alive;
            u.s(AMBER, if (selected) "▌ " else "  ");
            const machine = machines.machineOf(a.pane_id);
            const narrow_tag = if (!has_machine_col) machine orelse "" else "";
            const tag_w = @min(displayWidth(narrow_tag), name_w / 2);
            const nm = clip(a.displayName(), name_w -| 2 -| (if (tag_w > 0) tag_w + 1 else 0));
            u.safe(if (fade) DIM else BOLD ++ TEXT, nm);
            if (tag_w > 0) {
                u.s("", " ");
                u.safe(PURPLE, clip(narrow_tag, tag_w));
            } else if (displayWidth(nm) + 1 + displayWidth(a.pane_id) < name_w) {
                u.s("", " ");
                u.safe(DIM, a.pane_id);
            }
            if (has_machine_col) {
                u.col(c_machine);
                u.safe(if (machine != null) PURPLE else DIM, clip(machine orelse "yerel", machine_w - 1));
            }
            u.col(c_status);
            if (fade) {
                u.s(DIM, "○ kapandı");
            } else {
                u.s(statusColor(a.status), "● ");
                u.s(statusColor(a.status), a.status.label());
            }
            if (has(on, .now)) {
                u.col(pos[@intFromEnum(Col.now)]);
                u.s(if (fade) DIM else TEXT, if (fade) "-" else fmtDur(&buf, now - a.since_ms));
            }
            if (has(on, .work)) {
                u.col(pos[@intFromEnum(Col.work)]);
                u.s(GREEN, fmtDur(&buf, a.timeIn(.working, now)));
            }
            if (has(on, .wait)) {
                u.col(pos[@intFromEnum(Col.wait)]);
                u.s(if (a.timeIn(.blocked, now) > 0) RED else DIM, fmtDur(&buf, a.timeIn(.blocked, now)));
            }
            if (has(on, .cnt)) {
                u.col(pos[@intFromEnum(Col.cnt)]);
                u.p(if (a.blocked_count > 0) TEXT else DIM, "{d}", .{a.blocked_count});
            }
            if (has(on, .avg)) {
                u.col(pos[@intFromEnum(Col.avg)]);
                u.s(DIM, if (a.waits > 0) fmtDur(&buf, a.avgWait()) else "-");
            }
            if (has(on, .tl)) {
                u.col(pos[@intFromEnum(Col.tl)]);
                const n_b: i64 = @intCast(@min(tl_w, herdr.timeline_buckets));
                const cur = @divTrunc(now, herdr.bucket_ms);
                var b = cur - n_b + 1;
                while (b <= cur) : (b += 1) {
                    if (a.bucketAt(b)) |st| {
                        u.s(statusColor(st), statusGlyph(st));
                    } else u.s(FAINT, "·");
                }
            }
            u.nl();
        }
        u.bg = "";

        // Onay bekleyenler
        var blocked_any = false;
        for (self.hub.agents.items) |*a| {
            if (!a.alive or a.status != .blocked) continue;
            if (!blocked_any) {
                u.nl();
                blocked_any = true;
            }
            u.s(RED, "  ⚠ ");
            u.safe(TEXT, a.displayName());
            u.s(DIM, " (");
            u.safe(DIM, a.pane_id);
            u.s(DIM, ") ");
            u.p(RED, "{s} süredir onay bekliyor", .{fmtDur(&buf, now - a.since_ms)});
            if (u.w >= 90) u.s(DIM, "  · seçip ⏎ ile git");
            u.nl();
        }
        u.nl();
        u.s(DIM, "  ");
        for ([_]herdr.Status{ .working, .blocked, .done, .idle }) |st| {
            u.s(statusColor(st), statusGlyph(st));
            u.p(DIM, " {s}   ", .{st.label()});
        }
    }

    fn drawSkills(self: *App, body_h: usize) void {
        self.refreshVisible();
        const u = &self.ui;
        const inv = &self.inv;
        u.s("", " ");
        u.p(BOLD ++ TEXT, "{d} skill", .{inv.totalUnique()});
        u.p(DIM, "  ·  {d} ajan klasörü  ·  ", .{inv.n});
        u.p(if (inv.disabledCount() > 0) YELLOW else DIM, "{d} kapalı", .{inv.disabledCount()});
        u.s(DIM, "  ·  ");
        u.p(if (inv.differing() > 0) AMBER else DIM, "{d} farklı sürüm", .{inv.differing()});
        u.p(DIM, "  ·  tarama {d:.2} ms", .{@as(f64, @floatFromInt(inv.scan_us)) / 1000.0});
        if (self.filter.items.len > 0) {
            u.s(AMBER, "   filtre: ");
            u.s(TEXT, self.filter.items);
        }
        u.nl();
        u.nl();
        if (inv.n == 0) {
            u.s(DIM, "  Kurulu bir ajan bulunamadı (~/.claude, ~/.codex, ~/.agents, ~/.gemini ...).");
            u.nl();
            return;
        }

        const name_w = 26;
        var cw: [skills.max_targets]usize = undefined;
        u.col(2);
        u.s(DIM, "SKILL");
        u.col(2 + name_w);
        for (inv.targets[0..inv.n], 0..) |t, i| {
            cw[i] = @max(displayWidth(t.label) + 2, 8);
            const on = i == self.sel_target;
            u.cell(if (on) AMBER ++ BOLD else DIM, t.label, cw[i]);
        }
        u.s(DIM, " AÇIKLAMA");
        u.nl();

        const rows = body_h -| 8;
        const n = self.visible.items.len;
        if (n == 0) {
            u.s(DIM, if (self.filter.items.len > 0) "  Filtreye uyan skill yok." else "  Hiç skill bulunamadı.");
            u.nl();
            return;
        }
        const sel = @min(self.sel_skill, n - 1);
        const first = if (sel >= rows) sel - rows + 1 else 0;
        for (self.visible.items[first..], first..) |si, row| {
            if (row - first >= rows) break;
            const sk = &inv.skills.items[si];
            const selected = row == sel;
            u.bg = if (selected) SEL_BG else "";
            u.s(AMBER, if (selected) "▌ " else "  ");
            u.safe(if (selected) BOLD ++ TEXT else TEXT, clip(sk.name, name_w - 1));
            u.col(2 + name_w - 1);
            u.s("", " ");
            const differs = sk.differs(inv.n);
            for (inv.targets[0..inv.n], 0..) |_, ti| {
                const cs = sk.cells[ti];
                const g: []const u8, const st: []const u8 = switch (cs.state) {
                    .active => if (differs) .{ "◆", AMBER } else .{ "●", GREEN },
                    .disabled => .{ "○", YELLOW },
                    .none => .{ "·", FAINT },
                };
                const mark = selected and ti == self.sel_target;
                const pad = cw[ti] - 3;
                if (mark) {
                    u.rev(st, " ");
                    u.rev(st, g);
                    u.rev(st, " ");
                } else {
                    u.s("", " ");
                    u.s(st, g);
                    u.s("", " ");
                }
                u.spaces(pad);
            }
            u.s(DIM, " ");
            u.safe(DIM, sk.desc);
            u.nl();
        }
        u.bg = "";

        // Ayrıntı
        while (u.y < u.h -| 6) u.nl();
        const sk = &inv.skills.items[self.visible.items[sel]];
        const t = &inv.targets[self.sel_target];
        const cs = sk.cells[self.sel_target];
        var b1: [32]u8 = undefined;
        var b2: [32]u8 = undefined;
        u.s(AMBER ++ BOLD, "  ");
        u.safe(AMBER ++ BOLD, sk.name);
        u.s(DIM, " → ");
        u.s(TEXT, t.label);
        u.s(DIM, "  ");
        switch (cs.state) {
            .active => {
                u.s(GREEN, "etkin");
                u.p(DIM, " · {s} · {d} dosya · {s}{s}", .{ fmtBytes(&b1, cs.bytes), cs.files, fmtAgo(&b2, cs.mtime), if (cs.link) " · bağlantı" else "" });
                if (sk.differs(inv.n)) u.s(AMBER, " · diğer ajanlardaki kopyadan farklı");
            },
            .disabled => u.s(YELLOW, "kapalı (Kovan'da saklanıyor, boşluk ile geri aç)"),
            .none => u.s(DIM, "bu ajanda yok (c ile kopyala)"),
        }
        u.nl();
        u.s(DIM, "  ");
        const home = sys.getenv("HOME") orelse "";
        if (home.len > 1 and std.mem.startsWith(u8, t.dir, home) and (t.dir.len == home.len or t.dir[home.len] == '/')) {
            u.s(DIM, "~");
            u.s(DIM, t.dir[home.len..]);
        } else u.s(DIM, t.dir);
        u.nl();
        u.s(DIM, "  ");
        u.s(DIM, "● etkin   ◆ farklı sürüm   ○ kapalı   · yok");
    }

    fn drawStats(self: *App, now: i64, body_h: usize) void {
        _ = body_h;
        const u = &self.ui;
        var buf: [64]u8 = undefined;
        var buf2: [64]u8 = undefined;

        // Ajan türü başına toplamlar: geçmiş + canlı
        var kinds: std.ArrayList(herdr.KindStats) = .empty;
        defer kinds.deinit(self.gpa);
        for (self.history.items) |h| kinds.append(self.gpa, h) catch {};
        for (self.hub.agents.items) |*a| {
            var slot: ?*herdr.KindStats = null;
            for (kinds.items) |*k| {
                if (std.mem.eql(u8, k.kind, a.kind)) slot = k;
            }
            if (slot == null) {
                kinds.append(self.gpa, .{ .kind = a.kind }) catch continue;
                slot = &kinds.items[kinds.items.len - 1];
            }
            const k = slot.?;
            inline for (.{ herdr.Status.working, herdr.Status.blocked, herdr.Status.idle, herdr.Status.done }) |st| {
                k.totals[@intFromEnum(st)] += a.timeIn(st, now);
            }
            k.blocked += a.blocked_count;
            k.wait_ms += a.wait_total_ms;
            k.waits += a.waits;
        }

        u.s(AMBER ++ BOLD, "  AJANLAR");
        u.s(DIM, "  son 24 saat, Kovan açıkken kaydedilen");
        u.nl();
        u.nl();
        if (kinds.items.len == 0) {
            u.s(DIM, "    Henüz kayıt yok.");
            u.nl();
        }
        var max_total: i64 = 1;
        for (kinds.items) |k| {
            const t = k.totals[@intFromEnum(herdr.Status.working)] + k.totals[@intFromEnum(herdr.Status.blocked)] +
                k.totals[@intFromEnum(herdr.Status.idle)] + k.totals[@intFromEnum(herdr.Status.done)];
            max_total = @max(max_total, t);
        }
        const bar_w: usize = @min(40, u.w -| 70);
        for (kinds.items) |k| {
            u.s("", "    ");
            u.cell(BOLD ++ TEXT, k.kind, 10);
            const parts = [_]herdr.Status{ .working, .blocked, .done, .idle };
            var used: usize = 0;
            for (parts) |st| {
                const v = k.totals[@intFromEnum(st)];
                var cells: usize = @intCast(@divTrunc(v * @as(i64, @intCast(bar_w)), max_total));
                if (v > 0 and cells == 0) cells = 1;
                cells = @min(cells, bar_w - used);
                var j: usize = 0;
                while (j < cells) : (j += 1) u.s(statusColor(st), "█");
                used += cells;
            }
            while (used < bar_w) : (used += 1) u.s(FAINT, "░");
            u.s("", "  ");
            u.s(GREEN, fmtDur(&buf, k.totals[@intFromEnum(herdr.Status.working)]));
            u.s(DIM, " çalıştı · ");
            u.s(RED, fmtDur(&buf, k.totals[@intFromEnum(herdr.Status.blocked)]));
            u.p(DIM, " bekledi · {d} onay", .{k.blocked});
            if (k.waits > 0) u.p(DIM, " · ort. {s}", .{fmtDur(&buf2, @divTrunc(k.wait_ms, k.waits))});
            u.nl();
        }

        u.nl();
        u.s(AMBER ++ BOLD, "  SKILLER");
        u.s(DIM, "  ajan başına etkin skill sayısı");
        u.nl();
        u.nl();
        var max_c: u32 = 1;
        for (self.inv.targets[0..self.inv.n]) |t| max_c = @max(max_c, t.count);
        for (self.inv.targets[0..self.inv.n]) |t| {
            u.s("", "    ");
            u.cell(BOLD ++ TEXT, t.label, 10);
            const cells: usize = @intCast(@divTrunc(@as(u64, t.count) * bar_w, max_c));
            var j: usize = 0;
            while (j < cells) : (j += 1) u.s(AMBER, "█");
            while (j < bar_w) : (j += 1) u.s(FAINT, "░");
            u.p(TEXT, "  {d}", .{t.count});
            u.nl();
        }
        // En çok paylaşılan skill
        var best: ?*const skills.Skill = null;
        for (self.inv.skills.items) |*sk| {
            if (best == null or sk.activeCount(self.inv.n) > best.?.activeCount(self.inv.n)) best = sk;
        }
        if (best) |b| {
            u.s(DIM, "    en çok paylaşılan: ");
            u.s(TEXT, b.name);
            u.p(DIM, " ({d} ajanda) · {d} skill birden fazla ajanda farklı sürümde", .{ b.activeCount(self.inv.n), self.inv.differing() });
            u.nl();
        }

        u.nl();
        u.s(AMBER ++ BOLD, "  KOVAN'IN KENDİSİ");
        u.s(DIM, "  hız ölçümleri, canlı");
        u.nl();
        u.nl();
        const us = sys.usage();
        u.s("", "    ");
        u.s(DIM, "ilk ekran ");
        u.p(GREEN ++ BOLD, "{d:.1} ms", .{@as(f64, @floatFromInt(self.first_frame_us)) / 1000.0});
        u.s(DIM, "   bellek ");
        u.p(GREEN ++ BOLD, "{s}", .{fmtBytes(&buf, us.rss_bytes)});
        u.s(DIM, "   işlemci ");
        u.p(GREEN ++ BOLD, "{d:.0} ms", .{@as(f64, @floatFromInt(us.cpu_us)) / 1000.0});
        u.s(DIM, "   alt süreç ");
        u.p(GREEN ++ BOLD, "{d}", .{self.subprocesses});
        u.nl();
        u.s("", "    ");
        u.s(DIM, "skill taraması ");
        u.p(TEXT, "{d:.2} ms", .{@as(f64, @floatFromInt(self.inv.scan_us)) / 1000.0});
        u.p(DIM, " ({d} kez)   herdr isteği ", .{self.inv.scans});
        u.p(TEXT, "{d}", .{self.hub.requests});
        u.s(DIM, "   alınan olay ");
        u.p(TEXT, "{d}", .{self.hub.events});
        u.s(DIM, "   çizilen kare ");
        u.p(TEXT, "{d}", .{self.frames});
        u.nl();
        u.s(DIM, "    Ajanlar olaylardan, makine durumu Herdr Core soketinden güncellenir.");
    }
};

// ------------------------------------------------------------------- giriş
var winch_flag: bool = false;
fn onWinch(_: c.SIG) callconv(.c) void {
    winch_flag = true;
}

fn stateDir(gpa: std.mem.Allocator, home: []const u8) ![]u8 {
    if (sys.getenv("KOVAN_STATE_DIR")) |d| return gpa.dupe(u8, d);
    if (sys.getenv("HERDR_PLUGIN_STATE_DIR")) |d| return gpa.dupe(u8, d);
    return std.fs.path.join(gpa, &.{ home, ".local", "state", "kovan" });
}

const usage_text =
    \\kovan · herdr için ajan, skill ve makine paneli
    \\
    \\Kullanım:
    \\  kovan               terminal arayüzünü açar
    \\  kovan durum         ajanları ve skill'leri bir kez yazdırır
    \\  kovan durum --json  aynısı, JSON olarak
    \\  kovan --version
    \\
    \\Ortam değişkenleri:
    \\  HERDR_SOCKET_PATH, HERDR_SESSION   hangi herdr oturumu
    \\  HC_SOCKET, HC_SESSION             herdr-core (herdr-app) oturumu
    \\  KOVAN_KAYNAK=herdr|core           kaynağı elle seç
    \\  KOVAN_STATE_DIR                    kayıt ve kapatılan skill'lerin yeri
    \\
;

pub fn main(init: std.process.Init) !void {
    const started = sys.nowUs();
    const gpa = init.gpa;

    var args = init.minimal.args.iterate();
    _ = args.next();
    var mode: enum { tui, status, status_json } = .tui;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "durum") or std.mem.eql(u8, arg, "status")) {
            mode = .status;
        } else if (std.mem.eql(u8, arg, "--json")) {
            mode = .status_json;
        } else if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-V")) {
            try sys.writeAll(1, "kovan " ++ version ++ "\n");
            return;
        } else {
            try sys.writeAll(1, usage_text);
            return;
        }
    }

    const home = sys.getenv("HOME") orelse "/";
    const state = try stateDir(gpa, home);
    defer gpa.free(state);
    sys.makePath(state) catch {};
    const log_path = try std.fs.path.join(gpa, &.{ state, "gecisler.log" });
    defer gpa.free(log_path);

    var sock_buf: [1024]u8 = undefined;
    var core_buf: [1024]u8 = undefined;
    const tui_sock = herdr.socketPath(&sock_buf) orelse "";
    const core_sock = herdr.coreSocketPath(&core_buf) orelse "";
    const backend = herdr.pickBackend(tui_sock, core_sock);
    const sock = if (backend == .core) core_sock else tui_sock;

    var app = App{
        .gpa = gpa,
        .ui = .{ .gpa = gpa },
        .hub = .{ .gpa = gpa, .sock_path = sock, .backend = backend },
        .inv = try skills.Inventory.init(gpa, home, state),
        .started_us = started,
        .io = init.io,
        .comparison_arena = .init(gpa),
    };
    defer {
        if (app.machine_form) |*form| form.arena.deinit();
        if (app.machine_job) |job| job.free();
        if (app.machine_list_job) |job| job.free();
        if (app.machine_list) |job| job.free();
        if (app.machine_detail) |job| job.free();
        app.comparison_arena.deinit();
        app.hub.deinit();
        app.inv.deinit();
        app.ui.out.deinit(gpa);
        app.filter.deinit(gpa);
        app.order.deinit(gpa);
        app.visible.deinit(gpa);
        for (app.history.items) |h| gpa.free(h.kind);
        app.history.deinit(gpa);
    }

    if (mode != .tui) return printStatus(&app, mode == .status_json, started);

    herdr.loadHistory(gpa, log_path, sys.unixSec(), &app.history) catch {};
    app.hub.log_path = log_path;
    app.hub.logMarker("start");
    defer app.hub.logMarker("stop");

    try app.inv.scan(.full);
    app.hub.ensure(sys.nowMs());

    if (!sys.isTty(0) or !sys.isTty(1)) {
        try sys.writeAll(2, "kovan: terminal gerekli (betikler için `kovan durum` kullanın)\n");
        return;
    }
    var term = sys.Term{};
    try term.enter();
    defer term.leave();

    var act = std.mem.zeroes(c.Sigaction);
    act.handler = .{ .handler = onWinch };
    _ = c.sigaction(c.SIG.WINCH, &act, null);

    var last_size = sys.termSize();
    var dirty = true;
    var last_sec: i64 = -1;
    while (app.running) {
        const now = sys.nowMs();
        const was_connected = app.hub.connected;
        app.hub.ensure(now);
        if (app.hub.connected != was_connected) {
            dirty = true;
            app.agent_order_dirty = true;
        }
        if (app.hub.hasBufferedEvent() and app.hub.pump(now, false)) {
            dirty = true;
            app.agent_order_dirty = true;
        }
        if (app.tickMachines(now)) dirty = true;
        if (now - app.last_inv_check >= 1000) {
            app.last_inv_check = now;
            if (app.inv.changed()) {
                app.inv.scan(.full) catch {};
                if (app.tab != .agents) dirty = true;
            }
        }
        const sec = @divTrunc(now, 1000);
        const size = sys.termSize();
        if (winch_flag or size.w != last_size.w or size.h != last_size.h) {
            winch_flag = false;
            last_size = size;
            dirty = true;
        }
        // Süre gösteren ekranlar saniyede bir güncellenir.
        const duration_visible = switch (app.tab) {
            .agents => app.hub.liveCount() > 0,
            .stats => true,
            .skills => false,
            .machines => app.selectedMachine() != null and app.machine_detail == null and
                app.machine_form == null and !app.machine_remove,
        };
        if ((sec != last_sec and duration_visible) or (app.msg.len > 0 and now >= app.msg_until)) dirty = true;
        if (dirty) {
            app.hub.tick(now);
            app.draw(now);
            dirty = false;
            last_sec = sec;
            if (app.msg.len > 0 and now >= app.msg_until) app.msg = "";
        }

        var fds: [2]c.pollfd = .{
            .{ .fd = 0, .events = c.POLL.IN, .revents = 0 },
            .{ .fd = app.hub.fd() orelse -1, .events = c.POLL.IN, .revents = 0 },
        };
        const nfds: c.nfds_t = if (app.hub.fd() != null) 2 else 1;
        const wait: i32 = if (app.machine_job != null or app.machine_list_job != null) 100 else @intCast(1000 - @mod(sys.nowMs(), 1000) + 1);
        _ = c.poll(&fds, nfds, wait);
        const t = sys.nowMs();
        if (fds[0].revents & c.POLL.IN != 0) {
            var in: [256]u8 = undefined;
            const n = c.read(0, &in, in.len);
            if (n > 0) {
                app.key(in[0..@intCast(n)], t);
                dirty = true;
            }
        }
        if (!app.running or fds[0].revents & (c.POLL.HUP | c.POLL.ERR | c.POLL.NVAL) != 0) break;
        if (nfds == 2 and fds[1].revents & (c.POLL.IN | c.POLL.HUP | c.POLL.ERR) != 0) {
            if (app.hub.pump(t, true)) {
                dirty = true;
                app.agent_order_dirty = true;
            }
        }
    }
}

fn printStatus(app: *App, as_json: bool, started: i64) !void {
    const gpa = app.gpa;
    try app.inv.scan(.summary);
    const now = sys.nowMs();
    app.hub.resync(now) catch {};
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const elapsed = sys.nowUs() - started;
    if (as_json) {
        try out.print(gpa, "{{\"source\":\"{s}\",\"connected\":", .{app.hub.backend.label()});
        try out.appendSlice(gpa, if (app.hub.connected) "true" else "false");
        try out.appendSlice(gpa, ",\"agents\":[");
        var first = true;
        for (app.hub.agents.items) |a| {
            if (!a.alive) continue;
            if (!first) try out.append(gpa, ',');
            first = false;
            const agent_json = try std.json.Stringify.valueAlloc(gpa, .{
                .pane_id = a.pane_id,
                .agent = a.kind,
                .status = a.status,
            }, .{});
            defer gpa.free(agent_json);
            try out.appendSlice(gpa, agent_json);
        }
        try out.appendSlice(gpa, "],\"skills\":{");
        for (app.inv.targets[0..app.inv.n], 0..) |t, i| {
            if (i > 0) try out.append(gpa, ',');
            try out.print(gpa, "\"{s}\":{d}", .{ t.key, t.count });
        }
        try out.print(gpa, "}},\"unique_skills\":{d},\"differing\":{d},\"disabled\":{d},\"scan_ms\":{d:.3},\"total_ms\":{d:.3}}}\n", .{
            app.inv.totalUnique(),
            app.inv.differing(),
            app.inv.disabledCount(),
            @as(f64, @floatFromInt(app.inv.scan_us)) / 1000.0,
            @as(f64, @floatFromInt(elapsed)) / 1000.0,
        });
    } else {
        try out.print(gpa, "{s}: {s}\n", .{ app.hub.backend.label(), if (app.hub.connected) "bağlı" else "bağlı değil" });
        for (app.hub.agents.items) |a| {
            if (!a.alive) continue;
            try out.print(gpa, "  {s: <10} {s: <8} {s}\n", .{ a.kind, a.pane_id, a.status.label() });
        }
        try out.print(gpa, "skill: {d} farklı ad, {d} farklı sürüm, {d} kapalı\n", .{ app.inv.totalUnique(), app.inv.differing(), app.inv.disabledCount() });
        for (app.inv.targets[0..app.inv.n]) |t| try out.print(gpa, "  {s: <10} {d}\n", .{ t.label, t.count });
        try out.print(gpa, "süre: {d:.2} ms (tarama {d:.2} ms)\n", .{
            @as(f64, @floatFromInt(elapsed)) / 1000.0,
            @as(f64, @floatFromInt(app.inv.scan_us)) / 1000.0,
        });
    }
    try sys.writeAll(1, out.items);
}

test {
    _ = herdr;
    _ = skills;
    _ = machines;
}
