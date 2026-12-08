const std = @import("std");
const prim = @import("prim");
const unicode = @import("unicode");
const Allocator = std.mem.Allocator;

pub const End = enum { none, filled, open, circle, cross, diamond_filled, diamond_hollow };
pub const Stroke = enum { any, solid, dotted, thick, mixed };
pub const Verdict = enum { faithful, lying, undecodable };
pub const Endpoint = struct { label: []const u8, frame: bool = false };
pub const Relation = struct { a: Endpoint, end_a: End, b: Endpoint, end_b: End, stroke: Stroke };
pub const Declared = struct { labels: []const []const u8, edges: []const Relation };

pub const Finding = struct { kind: Kind, row: usize, col: usize };
const Kind = enum { dangling_arm, arm_into_marker, marker_off_box, ink_in_box, loose_ink, ink_cycle, unowned_ink, unknown_glyph };

pub const Judgement = struct {
    verdict: Verdict,
    clipped: bool,
    fabricated: []const Relation,
    lost: []const Relation,
    unknown_boxes: []const []const u8,
    missing_nodes: []const []const u8,
    findings: []const Finding,
};

const ellipsis = "…";
const hidden = "\x00cut";

pub fn judge(arena: Allocator, declared: Declared, text: []const u8) !Judgement {
    var reader = try Reader.read(arena, text);
    var unknown: std.ArrayList([]const u8) = .empty;
    var broken = false;
    const names = try arena.alloc([]const u8, reader.boxes.items.len);
    for (reader.boxes.items, names) |box, *name| {
        if (try resolve(arena, declared.labels, box)) |found| {
            broken = broken or !found.whole;
            name.* = found.key;
            continue;
        }
        name.* = try key(arena, box);
        if (std.mem.endsWith(u8, name.*, ellipsis)) {
            name.* = try std.fmt.allocPrint(arena, "{s}{d}", .{ hidden, @intFromPtr(box.ptr) });
        } else try unknown.append(arena, box);
    }
    var missing: std.ArrayList([]const u8) = .empty;
    const used = try arena.alloc(bool, names.len);
    @memset(used, false);
    next_label: for (declared.labels) |label| {
        const k = try key(arena, label);
        for (names, used) |n, *u| if (!u.* and std.mem.eql(u8, n, k)) {
            u.* = true;
            continue :next_label;
        };
        try missing.append(arena, label);
    }

    const ends = try arena.alloc(Endpoint, reader.terminals.items.len);
    for (reader.terminals.items, ends) |t, *e| e.* = switch (t.owner) {
        .frame => |i| .{ .label = try key(arena, reader.frames.items[i]), .frame = true },
        .node_border => |i| .{ .label = names[i] },
        else => unreachable,
    };
    const want = try arena.alloc(Relation, declared.edges.len);
    for (declared.edges, want) |d, *w| {
        w.* = d;
        w.a.label = try key(arena, d.a.label);
        w.b.label = try key(arena, d.b.label);
    }
    const traced = try trace(arena, &reader, ends, want);

    var fabricated: std.ArrayList(Relation) = .empty;
    var lost: std.ArrayList(Relation) = .empty;
    const matched = try arena.alloc(bool, want.len);
    @memset(matched, false);
    next_relation: for (traced) |r| {
        if (std.mem.startsWith(u8, r.a.label, hidden) or std.mem.startsWith(u8, r.b.label, hidden)) continue;
        for (want, matched) |w, *m| if (!m.* and (r.stroke == .any or r.stroke == w.stroke) and sameEnds(r, w)) {
            m.* = true;
            continue :next_relation;
        };
        try fabricated.append(arena, r);
    }
    for (want, matched) |w, m| if (!m) try lost.append(arena, w);

    var unreadable = false;
    for (reader.findings.items) |f| switch (f.kind) {
        .unknown_glyph => unreadable = unreadable or !reader.clipped,
        .dangling_arm, .loose_ink => broken = broken or !reader.clipped,
        else => broken = true,
    };
    if (reader.clipped) {
        lost.clearRetainingCapacity();
        missing.clearRetainingCapacity();
    }
    const lies = broken or fabricated.items.len + lost.items.len + missing.items.len > 0;
    return .{
        .verdict = if (unknown.items.len > 0 or unreadable) .undecodable else if (lies) .lying else .faithful,
        .clipped = reader.clipped,
        .fabricated = fabricated.items,
        .lost = lost.items,
        .unknown_boxes = unknown.items,
        .missing_nodes = missing.items,
        .findings = reader.findings.items,
    };
}

fn sameEnd(x: Endpoint, xe: End, y: Endpoint, ye: End) bool {
    return x.frame == y.frame and xe == ye and std.mem.eql(u8, x.label, y.label);
}

fn sameEnds(r: Relation, w: Relation) bool {
    return (sameEnd(r.a, r.end_a, w.a, w.end_a) and sameEnd(r.b, r.end_b, w.b, w.end_b)) or
        (sameEnd(r.a, r.end_a, w.b, w.end_b) and sameEnd(r.b, r.end_b, w.a, w.end_a));
}

const Named = struct { key: []const u8, whole: bool };

fn resolve(arena: Allocator, labels: []const []const u8, text: []const u8) !?Named {
    const k = try key(arena, text);
    const cut = std.mem.endsWith(u8, k, ellipsis);
    const stem = if (cut) k[0 .. k.len - ellipsis.len] else k;
    var found: ?[]const u8 = null;
    for (labels) |l| {
        const lk = try key(arena, l);
        if (!if (cut) std.mem.startsWith(u8, lk, stem) else std.mem.eql(u8, lk, stem)) continue;
        if (found) |f| if (!std.mem.eql(u8, f, lk)) break;
        found = lk;
    } else if (found) |f| return .{ .key = f, .whole = true };
    if (cut or stem.len == 0) return null;
    found = null;
    for (labels) |l| {
        const lk = try key(arena, l);
        if (!try inParts(arena, lk, text)) continue;
        if (found) |f| if (!std.mem.eql(u8, f, lk)) return .{ .key = k, .whole = false };
        found = lk;
    }
    return .{ .key = found orelse return null, .whole = false };
}

fn inParts(arena: Allocator, label: []const u8, text: []const u8) !bool {
    var at: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var part = try key(arena, line);
        if (std.mem.endsWith(u8, part, ellipsis)) part = part[0 .. part.len - ellipsis.len];
        if (part.len == 0) continue;
        at = (std.mem.indexOfPos(u8, label, at, part) orelse return false) + part.len;
    }
    return true;
}

pub fn key(arena: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const n = prim.breakAt(text, i, false) orelse 1;
        if (n == 1 and !std.ascii.isWhitespace(text[i])) try out.append(arena, text[i]);
        i += n;
    }
    return out.items;
}

const Ink = struct { arms: u4, stroke: Stroke };
const Marker = struct { end: End, dir: ?u2 };

const no: u21 = std.math.maxInt(u21);
const clip: u21 = '»';

const inks = [_]struct { Stroke, [16]u21 }{
    .{ .solid, .{ no, '╵', '╶', no, '╷', '│', no, no, '╴', no, '─', no, no, no, no, no } },
    .{ .any, .{ no, no, no, '└', no, no, '┌', '├', no, '┘', no, '┴', '┐', '┤', '┬', '┼' } },
    .{ .any, .{ no, no, no, '╰', no, no, '╭', '╞', no, '╯', no, '╨', '╮', '╡', '╥', no } },
    .{ .any, .{ no, no, no, no, no, no, no, no, no, no, no, '╧', no, no, '╤', no } },
    .{ .dotted, .{ no, no, no, no, no, '┊', no, no, no, no, '╌', no, no, no, no, no } },
    .{ .thick, .{ no, no, no, '╚', no, '║', '╔', '╠', no, '╝', '═', '╩', '╗', '╣', '╦', '╬' } },
};
const arrows = [_]struct { End, [4]u21 }{
    .{ .filled, .{ '▲', '▶', '▼', '◀' } },
    .{ .filled, .{ no, '►', no, '◄' } },
    .{ .open, .{ '△', '▷', '▽', '◁' } },
};
const blobs = [_]struct { End, u21 }{ .{ .circle, '○' }, .{ .cross, '✕' }, .{ .diamond_filled, '◆' }, .{ .diamond_hollow, '◇' } };

const top_left = [_]u21{ '┌', '╭', '╱', '<', '◇', '/' };
const top_right = [_]u21{ '┐', '╮', '╲', '>', '◇', '╱', '\\', clip };
const bottom_left = [_]u21{ '└', '╰', '╲', '<', '◇', '╱', '/' };
const bottom_right = [_]u21{ '┘', '╯', '╱', '>', '◇', '\\', clip };
const across = [_]u21{ '─', '═', '┬', '┴', '┼', '╤', '╧', '╥', '╨' };
const left_side = [_]u21{ '│', '(', '<', '├', '┤', '┼', '║', '╞', '╡' };
const right_side = [_]u21{ '│', ')', '>', '├', '┤', '┼', '║', '╞', '╡', clip };

fn ink(cp: u21) ?Ink {
    for (inks) |row| if (std.mem.indexOfScalar(u21, &row[1], cp)) |arms| return .{ .arms = @intCast(arms), .stroke = row[0] };
    return null;
}

fn marker(cp: u21) ?Marker {
    for (arrows) |row| if (std.mem.indexOfScalar(u21, &row[1], cp)) |dir| return .{ .end = row[0], .dir = @intCast(dir) };
    for (blobs) |blob| if (blob[1] == cp) return .{ .end = blob[0], .dir = null };
    return null;
}

fn isText(cp: u21) bool {
    return cp != ' ' and ink(cp) == null and marker(cp) == null;
}

fn in(set: []const u21, cp: u21) bool {
    return std.mem.indexOfScalar(u21, set, cp) != null;
}

fn armBit(dir: u2) u4 {
    return @as(u4, 1) << dir;
}

const Cell = struct { text: []const u8, cp: u21 };
const Owner = union(enum) { free, node_border: u32, node_inner: u32, frame: u32 };
const Rect = struct { top: usize, left: usize, bottom: usize, right: usize, title: ?[]const u8 };
const Terminal = struct { cell: usize, owner: Owner, end: End };

const Reader = struct {
    arena: Allocator,
    rows: []const []const Cell,
    width: usize,
    owner: []Owner,
    clipped: bool,
    boxes: std.ArrayList([]const u8) = .empty,
    frames: std.ArrayList([]const u8) = .empty,
    terminals: std.ArrayList(Terminal) = .empty,
    links: std.AutoArrayHashMapUnmanaged([2]usize, void) = .empty,
    findings: std.ArrayList(Finding) = .empty,

    const crossings = 6;

    fn read(arena: Allocator, text: []const u8) !Reader {
        var rows: std.ArrayList([]const Cell) = .empty;
        var width: usize = 1;
        var clipped = false;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            clipped = clipped or std.mem.endsWith(u8, line, "»");
            var cells: std.ArrayList(Cell) = .empty;
            var i: usize = 0;
            while (i < line.len) {
                const g = unicode.nextGlyph(line, i);
                if (g.bytes.len == 0) break;
                i += g.bytes.len;
                const single = (std.unicode.utf8ByteSequenceLength(g.bytes[0]) catch 1) == g.bytes.len;
                try cells.append(arena, .{ .text = g.bytes, .cp = if (single) std.unicode.utf8Decode(g.bytes) catch 0 else 0 });
                for (1..g.width) |_| try cells.append(arena, .{ .text = "", .cp = 0 });
            }
            width = @max(width, cells.items.len);
            try rows.append(arena, cells.items);
        }
        const owner = try arena.alloc(Owner, rows.items.len * width);
        @memset(owner, .free);
        var self: Reader = .{ .arena = arena, .rows = rows.items, .width = width, .owner = owner, .clipped = clipped };
        try self.findBoxes();
        try self.traceArms();
        try self.traceMarkers();
        return self;
    }

    fn cp(self: *const Reader, r: usize, c: usize) u21 {
        return if (r < self.rows.len and c < self.rows[r].len) self.rows[r][c].cp else ' ';
    }

    fn at(self: *const Reader, cell: usize) u21 {
        return self.cp(cell / self.width, cell % self.width);
    }

    fn step(self: *const Reader, cell: usize, dir: u2) ?usize {
        return switch (dir) {
            0 => if (cell >= self.width) cell - self.width else null,
            1 => if (cell % self.width + 1 < self.width) cell + 1 else null,
            2 => if (cell + self.width < self.owner.len) cell + self.width else null,
            3 => if (cell % self.width > 0) cell - 1 else null,
        };
    }

    fn note(self: *Reader, kind: Kind, cell: usize) !void {
        try self.findings.append(self.arena, .{ .kind = kind, .row = cell / self.width, .col = cell % self.width });
    }

    fn link(self: *Reader, a: usize, b: usize) !void {
        try self.links.put(self.arena, .{ @min(a, b), @max(a, b) }, {});
    }

    fn inkAt(self: *const Reader, cell: usize) ?Ink {
        return if (self.owner[cell] == .free) ink(self.at(cell)) else null;
    }

    fn markerAt(self: *const Reader, cell: usize) ?Marker {
        return if (self.owner[cell] == .free) marker(self.at(cell)) else null;
    }

    fn terminal(self: *Reader, cell: usize, owner: Owner, end: End) !void {
        const new: Terminal = .{ .cell = cell, .owner = owner, .end = end };
        for (self.terminals.items) |t| if (std.meta.eql(t, new)) return;
        try self.terminals.append(self.arena, new);
    }

    fn closeRect(self: *const Reader, top: usize, left: usize, right: usize) ?usize {
        var r = top + 1;
        while (r < self.rows.len) : (r += 1) {
            const l = self.cp(r, left);
            if (r > top + 1 and in(&bottom_left, l) and self.closesAt(top, left, right, r)) return r;
            if (!in(&left_side, l)) return null;
        }
        return null;
    }

    fn closesAt(self: *const Reader, top: usize, left: usize, right: usize, bottom: usize) bool {
        for (left + 1..right) |c| if (!in(&across, self.cp(bottom, c))) return false;
        if (!in(&bottom_right, self.cp(bottom, right))) return false;
        for (top + 1..bottom) |i| if (!in(&right_side, self.cp(i, right))) return false;
        return true;
    }

    fn findRect(self: *const Reader, top: usize, left: usize) !?Rect {
        var title: ?[]const u8 = null;
        var c = left + 1;
        while (c < self.width) : (c += 1) {
            const g = self.cp(top, c);
            if (in(&across, g)) continue;
            if (in(&top_right, g)) {
                const bottom = self.closeRect(top, left, c) orelse return null;
                const corners = [_]u21{ self.cp(top, left), g, self.cp(bottom, c), self.cp(bottom, left) };
                const diamonds = std.mem.count(u21, &corners, &.{'◇'});
                if (diamonds != 0 and diamonds != corners.len) return null;
                return .{ .top = top, .left = left, .bottom = bottom, .right = c, .title = title };
            }
            if (g != ' ' or title != null or c != left + 2) return null;
            var k = c + 1;
            while (k + 1 < self.width) : (k += 1) {
                const next = self.cp(top, k + 1);
                if (self.cp(top, k) == ' ' and (in(&across, next) or in(&top_right, next))) break;
            } else return null;
            var text: std.ArrayList(u8) = .empty;
            for (c + 1..k) |i| try text.appendSlice(self.arena, self.rows[top][i].text);
            title = text.items;
            c = k;
        }
        return null;
    }

    fn ruleRow(self: *const Reader, rect: Rect, r: usize) bool {
        if (self.cp(r, rect.left) != '├' or self.cp(r, rect.right) != '┤') return false;
        for (rect.left + 1..rect.right) |c| if (self.cp(r, c) != '─') return false;
        return true;
    }

    fn isSubroutine(self: *const Reader, rect: Rect) bool {
        if (rect.right < rect.left + 3) return false;
        for ([_]usize{ rect.left + 1, rect.right - 1 }) |c| {
            if (self.cp(rect.top, c) != '┬' or self.cp(rect.bottom, c) != '┴') return false;
            for (rect.top + 1..rect.bottom) |r| if (self.cp(r, c) != '│') return false;
        }
        return true;
    }

    fn label(self: *const Reader, rect: Rect, lo: usize, hi: usize) !?[]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var first = true;
        for (rect.top + 1..rect.bottom) |r| {
            if (self.ruleRow(rect, r)) continue;
            if (!first) try out.append(self.arena, '\n');
            first = false;
            for (lo..hi) |c| {
                const g = self.cp(r, c);
                if (ink(g) != null or marker(g) != null) return null;
                if (c < self.rows[r].len) try out.appendSlice(self.arena, self.rows[r][c].text);
            }
        }
        if (self.cp(rect.top, rect.right) == clip) try out.appendSlice(self.arena, ellipsis);
        return if (std.mem.trim(u8, out.items, " \n").len == 0) null else out.items;
    }

    fn mark(self: *Reader, rect: Rect, border: Owner, inner: ?Owner) void {
        for (rect.top..rect.bottom + 1) |r| for (rect.left..rect.right + 1) |c| {
            const edge = r == rect.top or r == rect.bottom or c == rect.left or c == rect.right;
            if (edge) self.owner[r * self.width + c] = border else if (inner) |o| self.owner[r * self.width + c] = o;
        };
    }

    fn findBoxes(self: *Reader) !void {
        var rects: std.ArrayList(Rect) = .empty;
        for (self.rows, 0..) |row, r| for (row, 0..) |cell, c| {
            if (in(&top_left, cell.cp)) if (try self.findRect(r, c)) |rect| try rects.append(self.arena, rect);
        };
        for (rects.items) |rect| {
            var holds_box = false;
            for (rects.items) |o| holds_box = holds_box or (o.top > rect.top and o.bottom < rect.bottom and o.left > rect.left and o.right < rect.right);
            if (rect.title != null or holds_box) {
                try self.frames.append(self.arena, rect.title orelse "");
                self.mark(rect, .{ .frame = @intCast(self.frames.items.len - 1) }, null);
                continue;
            }
            const sub: usize = @intFromBool(self.isSubroutine(rect));
            const text = try self.label(rect, rect.left + 1 + sub, rect.right - sub) orelse continue;
            try self.boxes.append(self.arena, text);
            const i: u32 = @intCast(self.boxes.items.len - 1);
            self.mark(rect, .{ .node_border = i }, .{ .node_inner = i });
            if (sub == 1) for (rect.top + 1..rect.bottom) |r| {
                self.owner[r * self.width + rect.left + 1] = .{ .node_border = i };
                self.owner[r * self.width + rect.right - 1] = .{ .node_border = i };
            };
        }
    }

    fn reach(self: *Reader, from: usize, cell: usize, dir: u2, jumps: u8) Allocator.Error!void {
        const back = armBit(dir +% 2);
        const owner = self.owner[cell];
        switch (owner) {
            .node_border => return self.terminal(from, owner, .none),
            .node_inner => return self.note(.ink_in_box, cell),
            .frame => {
                const arms = if (ink(self.at(cell))) |k| k.arms else 0;
                if (arms & back != 0 and arms & armBit(dir) == 0) return self.terminal(from, owner, .none);
            },
            .free => {
                if (self.inkAt(cell)) |k| {
                    if (k.arms & back != 0) return self.link(from, cell);
                } else if (self.markerAt(cell)) |m| {
                    return if (m.dir == null or m.dir.? == dir) self.link(from, cell) else self.note(.arm_into_marker, cell);
                } else {
                    if (jumps == crossings and self.inLabel(cell, dir)) return self.overLabel(from, cell, dir);
                    return self.note(.dangling_arm, from);
                }
            },
        }
        const beyond = if (jumps == 0) null else self.step(cell, dir);
        return self.reach(from, beyond orelse return self.note(.dangling_arm, from), dir, jumps - 1);
    }

    fn inLabel(self: *const Reader, cell: usize, dir: u2) bool {
        const g = self.at(cell);
        if (isText(g)) return true;
        if (g != ' ' or dir % 2 == 1) return false;
        const l = self.step(cell, 3) orelse return false;
        const r = self.step(cell, 1) orelse return false;
        return isText(self.at(l)) and isText(self.at(r));
    }

    fn overLabel(self: *Reader, from: usize, first: usize, dir: u2) Allocator.Error!void {
        var cell = first;
        for (0..if (dir % 2 == 0) 4 else 64) |_| {
            const next = self.step(cell, dir) orelse break;
            const gap = self.at(next) == ' ' and dir % 2 == 1 and if (self.step(next, dir)) |n| isText(self.at(n)) else false;
            if (self.owner[next] != .free or !(self.inLabel(next, dir) or gap)) return self.reach(from, next, dir, 0);
            cell = next;
        }
        return self.note(.dangling_arm, from);
    }

    fn traceArms(self: *Reader) !void {
        for (self.owner, 0..) |o, cell| {
            if (o != .free) continue;
            const g = self.at(cell);
            const drawing = (g >= 0x2500 and g <= 0x257F) or (g >= 0x25A0 and g <= 0x25FF) or g == '✕';
            if (drawing and isText(g)) try self.note(.unknown_glyph, cell);
            const k = ink(g) orelse continue;
            for (0..4) |i| {
                const dir: u2 = @intCast(i);
                if (k.arms & armBit(dir) == 0) continue;
                if (self.step(cell, dir)) |next| try self.reach(cell, next, dir, crossings) else try self.note(.dangling_arm, cell);
            }
        }
    }

    fn traceMarkers(self: *Reader) !void {
        for (self.owner, 0..) |o, cell| {
            if (o != .free) continue;
            const m = marker(self.at(cell)) orelse continue;
            if (m.dir) |dir| {
                try self.markerEnds(cell, m.end, dir);
                for ([_]u2{ dir +% 1, dir +% 3 }) |side| {
                    const n = self.step(cell, side) orelse continue;
                    if (self.inkAt(n)) |k| if (k.arms & armBit(side +% 2) != 0) try self.note(.arm_into_marker, n);
                }
                continue;
            }
            var boxed: [4]bool = @splat(false);
            for (&boxed, 0..) |*b, i| b.* = if (self.step(cell, @intCast(i))) |n| self.owner[n] == .node_border else false;
            for (boxed, 0..) |b, i| {
                if (!b or (std.mem.count(bool, &boxed, &.{true}) != 1 and !boxed[(i + 2) % 4])) continue;
                try self.markerEnds(cell, m.end, @intCast(i));
                break;
            }
        }
    }

    fn markerEnds(self: *Reader, cell: usize, end: End, dir: u2) !void {
        const tip: Owner = if (self.step(cell, dir)) |t| self.owner[t] else .free;
        if (tip == .node_border or tip == .frame) try self.terminal(cell, tip, end) else try self.note(.marker_off_box, cell);
        const base = self.step(cell, dir +% 2) orelse return;
        if (self.owner[base] == .node_border) return self.terminal(cell, self.owner[base], .none);
        const other = self.markerAt(base) orelse return;
        if (other.dir == null or other.dir.? == dir +% 2) try self.link(cell, base);
    }
};

const none = std.math.maxInt(usize);

const Member = struct {
    ends: [2]usize,
    at: std.AutoHashMapUnmanaged(usize, usize) = .empty,
    one_way: ?bool = null,
    rails: std.AutoHashMapUnmanaged(usize, void) = .empty,
};

const Node = struct { seen: bool = false, parent: usize = none, depth: usize = 0 };
const Part = struct { order: []const usize, terminals: []const usize, members: std.ArrayList(Member) = .empty };

fn held(p: *const Part, x: usize, y: usize) bool {
    for (p.members.items) |m| if ((m.ends[0] == x and m.ends[1] == y) or (m.ends[0] == y and m.ends[1] == x)) return true;
    return false;
}

fn directional(end: End) bool {
    return end != .none and end != .circle and end != .cross;
}

const Tracer = struct {
    arena: Allocator,
    reader: *Reader,
    cells: usize,
    ends: []const Endpoint,
    edges: []const Relation,
    attributed: []bool,
    adjacent: []std.ArrayList(usize),
    nodes: []Node,
    rail: [2][]usize,
    relations: std.ArrayList(Relation) = .empty,

    fn conduit(self: *const Tracer, u: usize, v: usize) bool {
        if (u >= self.cells or v >= self.cells) return false;
        for (self.rail) |r| if (r[u] != none and r[u] == r[v]) return true;
        return false;
    }

    fn owns(self: *const Tracer, m: *const Member, v: usize) bool {
        if (m.at.contains(v)) return true;
        if (v >= self.cells) return false;
        for (self.rail) |r| if (r[v] != none and m.rails.contains(r[v])) return true;
        return false;
    }

    fn owned(self: *const Tracer, members: []const Member, v: usize) bool {
        for (members) |*m| if (self.owns(m, v)) return true;
        return false;
    }

    fn note(self: *Tracer, kind: Kind, v: usize) !void {
        try self.reader.note(kind, if (v >= self.cells) self.reader.terminals.items[v - self.cells].cell else v);
    }

    fn walk(self: *Tracer, root: usize) ![]usize {
        var order: std.ArrayList(usize) = .empty;
        try order.append(self.arena, root);
        self.nodes[root] = .{ .seen = true };
        var i: usize = 0;
        while (i < order.items.len) : (i += 1) {
            const v = order.items[i];
            for (self.adjacent[v].items) |w| {
                if (self.nodes[w].seen) continue;
                self.nodes[w] = .{ .seen = true, .parent = v, .depth = self.nodes[v].depth + 1 };
                try order.append(self.arena, w);
            }
        }
        return order.items;
    }

    fn between(self: *const Tracer, p: usize, q: usize) ![]usize {
        var head: std.ArrayList(usize) = .empty;
        var tail: std.ArrayList(usize) = .empty;
        var a = p;
        var b = q;
        while (a != b) {
            const deeper = if (self.nodes[a].depth >= self.nodes[b].depth) &a else &b;
            try (if (deeper == &a) &head else &tail).append(self.arena, deeper.*);
            deeper.* = self.nodes[deeper.*].parent;
        }
        try head.append(self.arena, a);
        std.mem.reverse(usize, tail.items);
        try head.appendSlice(self.arena, tail.items);
        return head.items;
    }

    fn stroke(self: *const Tracer, route: []const usize) Stroke {
        var out: Stroke = .any;
        for (route) |v| {
            const style = if (v < self.cells) (self.reader.inkAt(v) orelse continue).stroke else continue;
            if (style != .any) out = if (out == .any or out == style) style else .mixed;
        }
        return out;
    }

    fn fits(self: *const Tracer, t: usize, e: Endpoint, end: End) bool {
        const here = self.ends[t - self.cells];
        return self.reader.terminals.items[t - self.cells].end == end and here.frame == e.frame and std.mem.eql(u8, here.label, e.label);
    }

    fn attribute(self: *Tracer, parts: []Part) !void {
        for ([_]bool{ true, false }) |alone| for (self.edges, self.attributed) |e, *done| {
            if (done.*) continue;
            for (parts) |*p| {
                try p.members.append(self.arena, try self.carrier(p, e, alone, null) orelse continue);
                done.* = true;
                break;
            }
        };
        for (parts) |*p| for (p.terminals) |t| {
            for (p.members.items) |m| {
                if (m.ends[0] == t or m.ends[1] == t) break;
            } else for (self.edges) |e| {
                try p.members.append(self.arena, try self.carrier(p, e, false, t) orelse continue);
                break;
            }
        };
    }

    fn carrier(self: *Tracer, p: *const Part, e: Relation, alone: bool, through: ?usize) !?Member {
        var best: ?[]usize = null;
        var best_fresh: usize = 0;
        for (p.terminals) |x| for (p.terminals) |y| {
            if (x == y or !self.fits(x, e.a, e.end_a) or !self.fits(y, e.b, e.end_b)) continue;
            if (alone and held(p, x, y)) continue;
            if (through) |t| if (x != t and y != t) continue;
            const route = try self.between(x, y);
            const drawn = self.stroke(route);
            if (drawn != .any and drawn != e.stroke) continue;
            var fresh: usize = 0;
            for (route) |v| fresh += @intFromBool(!self.owned(p.members.items, v));
            if (best == null or route.len < best.?.len or (route.len == best.?.len and fresh > best_fresh)) {
                best = route;
                best_fresh = fresh;
            }
        };
        const route = best orelse return null;
        var m: Member = .{ .ends = .{ route[0], route[route.len - 1] } };
        for (route, 0..) |v, pos| {
            try m.at.put(self.arena, v, pos);
            if (v < self.cells) for (self.rail) |r| if (r[v] != none) try m.rails.put(self.arena, r[v], {});
        }
        if (directional(e.end_a) != directional(e.end_b)) m.one_way = directional(e.end_b);
        return m;
    }

    fn carried(self: *const Tracer, members: []const Member, route: []const usize, sense: bool) !bool {
        var live = try self.arena.alloc(bool, members.len);
        var next = try self.arena.alloc(bool, members.len);
        for (members, live) |m, *l| l.* = m.at.contains(route[0]);
        for (route[0 .. route.len - 1], route[1..]) |u, v| {
            const junction = self.adjacent[u].items.len >= 3 or (u < self.cells and (self.rail[0][u] != none or self.rail[1][u] != none));
            const any_live = std.mem.indexOfScalar(bool, live, true) != null;
            for (members, live, next) |*m, l, *n| {
                n.* = false;
                if (!l and !(junction and any_live and self.owns(m, u))) continue;
                if (!self.owns(m, v)) continue;
                if (!self.conduit(u, v)) if (m.one_way) |head_ahead| {
                    const pu = m.at.get(u) orelse continue;
                    const pv = m.at.get(v) orelse continue;
                    if ((pv > pu) != (head_ahead == sense)) continue;
                };
                n.* = true;
            }
            std.mem.swap([]bool, &live, &next);
        }
        return std.mem.indexOfScalar(bool, live, true) != null;
    }

    fn piece(self: *Tracer, root: usize) !?Part {
        const order = try self.walk(root);
        var terminals: std.ArrayList(usize) = .empty;
        var links: usize = 0;
        for (order) |v| {
            links += self.adjacent[v].items.len;
            if (v >= self.cells) try terminals.append(self.arena, v);
        }
        if (links / 2 < order.len and terminals.items.len >= 2) return .{ .order = order, .terminals = terminals.items };
        try self.note(if (links / 2 >= order.len) .ink_cycle else .loose_ink, root);
        return null;
    }

    fn read(self: *Tracer, p: *const Part) !void {
        const members = p.members.items;
        const first = self.relations.items.len;
        for (p.order) |v| if (v < self.cells and !self.owned(members, v)) {
            try self.note(.unowned_ink, v);
            break;
        };
        for (p.terminals, 0..) |x, i| for (p.terminals[i + 1 ..]) |y| {
            const route = try self.between(x, y);
            if (members.len > 0 and !try self.carried(members, route, true) and !try self.carried(members, route, false)) continue;
            const r: Relation = .{
                .a = self.ends[x - self.cells],
                .end_a = self.reader.terminals.items[x - self.cells].end,
                .b = self.ends[y - self.cells],
                .end_b = self.reader.terminals.items[y - self.cells].end,
                .stroke = self.stroke(route),
            };
            for (self.relations.items[first..]) |seen| {
                if (seen.stroke == r.stroke and sameEnds(seen, r)) break;
            } else try self.relations.append(self.arena, r);
        };
    }
};

fn trace(arena: Allocator, reader: *Reader, ends: []const Endpoint, edges: []const Relation) ![]const Relation {
    const cells = reader.owner.len;
    const n = cells + reader.terminals.items.len;
    const adjacent = try arena.alloc(std.ArrayList(usize), n);
    @memset(adjacent, .empty);
    for (reader.links.keys()) |l| {
        try adjacent[l[0]].append(arena, l[1]);
        try adjacent[l[1]].append(arena, l[0]);
    }
    for (reader.terminals.items, cells..) |t, v| {
        try adjacent[t.cell].append(arena, v);
        try adjacent[v].append(arena, t.cell);
    }
    var t: Tracer = .{
        .arena = arena,
        .reader = reader,
        .cells = cells,
        .ends = ends,
        .edges = edges,
        .attributed = try arena.alloc(bool, edges.len),
        .adjacent = adjacent,
        .nodes = try arena.alloc(Node, n),
        .rail = .{ try rails(arena, reader, adjacent, false), try rails(arena, reader, adjacent, true) },
    };
    @memset(t.attributed, false);
    @memset(t.nodes, .{});
    var parts: std.ArrayList(Part) = .empty;
    for (cells..n) |v| {
        if (!t.nodes[v].seen) if (try t.piece(v)) |p| try parts.append(arena, p);
    }
    try t.attribute(parts.items);
    for (parts.items) |*p| try t.read(p);
    for (reader.links.keys()) |l| {
        if (t.nodes[l[0]].seen) continue;
        _ = try t.walk(l[0]);
        try t.note(.loose_ink, l[0]);
    }
    return t.relations.items;
}

fn rails(arena: Allocator, reader: *const Reader, adjacent: []const std.ArrayList(usize), vertical: bool) ![]usize {
    const root = try arena.alloc(usize, reader.owner.len);
    for (root, 0..) |*r, i| r.* = i;
    const find = struct {
        fn f(r: []usize, x: usize) usize {
            var y = x;
            while (r[y] != y) y = r[y];
            return y;
        }
    }.f;
    for (reader.links.keys()) |l| {
        const along = if (vertical) l[0] % reader.width == l[1] % reader.width else l[0] / reader.width == l[1] / reader.width;
        if (along) root[find(root, l[1])] = find(root, l[0]);
    }
    const junctions = try arena.alloc(usize, root.len);
    @memset(junctions, 0);
    for (0..root.len) |v| junctions[find(root, v)] += @intFromBool(adjacent[v].items.len >= 3);
    const out = try arena.alloc(usize, root.len);
    for (out, 0..) |*o, v| o.* = if (junctions[find(root, v)] >= 2) find(root, v) else none;
    return out;
}
