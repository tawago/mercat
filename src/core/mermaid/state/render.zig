const std = @import("std");
const Allocator = std.mem.Allocator;
const prim = @import("prim");
const Scanner = @import("../scan.zig").Scanner;
const canvas_mod = @import("../shared/canvas.zig");
const Fit = @import("../shared/ladder.zig").Fit;
const Canvas = canvas_mod.Canvas;

const pad = 2;
const gap = 8;
const Kind = enum { start, end, regular, choice, fork, join };
const State = struct { id: []const u8, label: ?[]const u8 = null, kind: Kind = .regular, parent: ?usize = null, layer: ?u32 = null, x: i32 = 0, y: i32 = 0, w: i32 = 0, h: i32 = 0 };
const Edge = struct { from: usize, to: ?usize, label: []const u8 };

fn cx(s: State) i32 {
    return s.x + @divTrunc(s.w, 2);
}

fn cells(s: []const u8) i32 {
    return @intCast(prim.displayWidth(s));
}

fn bottom(s: State) i32 {
    return s.y + s.h;
}

const Diagram = struct {
    arena: Allocator,
    states: std.StringArrayHashMapUnmanaged(State) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    pseudo: [2]u32 = .{ 0, 0 },

    fn add(d: *Diagram, s: State) !usize {
        const got = try d.states.getOrPut(d.arena, s.id);
        if (!got.found_existing) got.value_ptr.* = .{ .id = s.id, .parent = s.parent };
        if (got.value_ptr.label == null) got.value_ptr.label = s.label;
        if (got.value_ptr.kind == .regular) got.value_ptr.kind = s.kind;
        return got.index;
    }

    fn body(d: *Diagram, s: *Scanner, parent: ?usize) Allocator.Error!void {
        while (true) : (s.skipToNextLine()) {
            s.skipWhitespaceAndComments();
            if (s.isAtEnd() or s.peekKeyword("end") or s.current() == '}') return;
            if (s.peekKeyword("direction") or s.peekKeyword("note") or s.peekKeyword("Note")) continue;
            if (s.consumeKeyword("state")) try d.declare(s, parent) else try d.statement(s, parent);
        }
    }

    fn declare(d: *Diagram, s: *Scanner, parent: ?usize) Allocator.Error!void {
        s.skipWhitespace();
        const id = s.identifier();
        if (id.len == 0) return;
        s.skipWhitespace();
        const kind: Kind = inline for (.{ Kind.choice, Kind.fork, Kind.join }) |k| {
            if (s.matchString("<<" ++ @tagName(k) ++ ">>")) break k;
        } else .regular;
        s.skipWhitespace();
        const label = if (s.matchChar(':')) text(s, "\n{") else null;
        s.skipWhitespace();
        const index = try d.add(.{ .id = id, .label = label, .kind = kind, .parent = parent });
        if (!s.matchChar('{')) return;
        s.skipToNextLine();
        try d.body(s, index);
    }

    fn statement(d: *Diagram, s: *Scanner, parent: ?usize) !void {
        const from = try d.reference(s, parent, .start) orelse return;
        s.skipWhitespace();
        const arrow = s.matchString("-->");
        const to = if (arrow) try d.reference(s, parent, .end) else null;
        s.skipWhitespace();
        const label = if (s.matchChar(':')) text(s, "\n") else null;
        if (arrow) return d.edges.append(d.arena, .{ .from = from, .to = to, .label = label orelse "" });
        const state = &d.states.values()[from];
        if (state.label == null) state.label = label;
    }

    fn reference(d: *Diagram, s: *Scanner, parent: ?usize, comptime side: Kind) !?usize {
        s.skipWhitespace();
        if (!s.matchString("[*]")) {
            const id = s.identifier();
            return if (id.len > 0) try d.add(.{ .id = id, .parent = parent }) else null;
        }
        if (side == .end) for (d.states.values(), 0..) |state, i| {
            if (state.kind == .end and std.meta.eql(state.parent, parent)) return i;
        };
        const n = &d.pseudo[@backingInt(side)];
        defer n.* += 1;
        return try d.add(.{ .id = try std.fmt.allocPrint(d.arena, "[*]_{t}_{d}", .{ side, n.* }), .kind = side, .parent = parent });
    }
};

fn text(s: *Scanner, comptime stops: []const u8) ?[]const u8 {
    s.skipWhitespace();
    const label = s.textUntil(stops);
    return if (label.len == 0) null else label;
}

pub fn render(allocator: Allocator, source: []const u8, max_width: u32) !Fit {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var d: Diagram = .{ .arena = arena.allocator() };
    var scanner = Scanner.init(d.arena, source);
    scanner.skipWhitespaceAndComments();
    scanner.skipToNextLine();
    try d.body(&scanner, null);
    const states = d.states.values();
    const edges = d.edges.items;
    if (states.len == 0) return .{ .drawn = "" };

    const size = try layout(d.arena, states, edges);
    const left = pad + gutter(states, edges, .skip, 5);
    const width: u32 = @intCast(size[0] + pad + left + gutter(states, edges, .back, 4));
    if (width > max_width) return .{ .too_wide = width };
    for (states) |*s| {
        s.x += left;
        s.y += pad;
    }
    var canvas = try Canvas.init(d.arena, width, @intCast(size[1] + 2 * pad));
    for (0..edges.len) |i| try drawEdge(&canvas, states, edges, i);
    for (states) |s| try drawState(&canvas, s);
    return .{ .drawn = try canvas.toString(allocator) };
}

fn layout(arena: Allocator, states: []State, edges: []const Edge) ![2]i32 {
    var queue: std.ArrayList(usize) = .empty;
    for (states, 0..) |*s, i| if (s.kind == .start and s.parent == null) {
        s.layer = 0;
        try queue.append(arena, i);
    };
    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) for (edges) |e| {
        const to = e.to orelse continue;
        if (e.from != queue.items[head] or states[to].layer != null) continue;
        states[to].layer = states[e.from].layer.? + 1;
        try queue.append(arena, to);
    };
    for (states) |*s| s.layer = s.layer orelse 1;

    var depth: usize = 0;
    for (states, 0..) |*s, i| {
        const pseudo = s.kind == .start or s.kind == .end;
        if (s.kind == .end and s.parent == null) {
            s.layer = 1;
            for (edges) |e| if (e.to == i) {
                s.layer = @max(s.layer.?, states[e.from].layer.? + 1);
            };
        }
        const len = cells(s.label orelse s.id);
        s.w = if (pseudo) 3 else if (s.kind == .choice) @max(len + 4, 7) else len + 4;
        s.h = if (pseudo) 1 else 3;
        depth = @max(depth, s.layer.? + 1);
    }

    const spans = try arena.alloc(i32, depth);
    @memset(spans, 0);
    for (states) |s| spans[s.layer.?] += s.w + gap;
    var y: i32 = 0;
    for (spans, 0..) |span, layer| {
        var x = @divTrunc(std.mem.max(i32, spans) - span, 2);
        var tallest: i32 = 0;
        var most: i32 = 1;
        for (states) |*s| if (s.layer.? == layer) {
            s.x = x;
            s.y = y;
            x += s.w + gap;
            tallest = @max(tallest, s.h);
        };
        for (edges, 0..) |e, i| {
            const ends = pair(states, e) orelse continue;
            if (states[ends[0]].layer.? == layer and states[ends[1]].layer.? == layer + 1) most = @max(most, slot(states, edges, i).count);
        }
        y += tallest + 3 + (most - 1) * 2;
    }

    var size = [2]i32{ 1, 1 };
    for (states, 0..) |*s, i| {
        const near: ?usize = for (edges) |e| switch (s.kind) {
            .start => if (e.from == i) break e.to,
            .end => if (e.to == i) break e.from,
            else => break null,
        } else null;
        if (near) |n| s.x = cx(states[n]) - @divTrunc(s.w, 2);
    }
    for (states) |s| size = .{ @max(size[0], s.x + s.w), @max(size[1], bottom(s)) };
    return size;
}

fn pair(states: []const State, e: Edge) ?[2]usize {
    const to = e.to orelse return null;
    return if (states[to].layer.? < states[e.from].layer.?) .{ to, e.from } else .{ e.from, to };
}

const Slot = struct { count: i32 = 0, index: i32 = 0 };

fn slot(states: []const State, edges: []const Edge, index: usize) Slot {
    const mine = pair(states, edges[index]).?;
    var out: Slot = .{};
    for (edges, 0..) |e, i| {
        const theirs = pair(states, e) orelse continue;
        if (!std.mem.eql(usize, &theirs, &mine)) continue;
        if (i == index) out.index = out.count;
        out.count += 1;
    }
    return out;
}

const Route = enum { back, skip, straight, elbow };

fn route(states: []const State, e: Edge) ?Route {
    const from = states[e.from];
    const to = states[e.to orelse return null];
    if (to.layer.? < from.layer.?) return .back;
    if (cx(from) != cx(to)) return .elbow;
    return if (to.layer.? > from.layer.? + 1) .skip else .straight;
}

fn gutter(states: []const State, edges: []const Edge, kind: Route, base: i32) i32 {
    var width: i32 = 0;
    for (edges) |e| if (route(states, e) == kind) {
        width = @max(width, base + cells(e.label));
    };
    return width;
}

fn drawEdge(canvas: *Canvas, states: []const State, edges: []const Edge, index: usize) Allocator.Error!void {
    const e = edges[index];
    const kind = route(states, e) orelse return;
    const a = states[e.from];
    const b = states[e.to.?];
    const len = cells(e.label);
    const s = slot(states, edges, index);
    const nudge = s.index - @divTrunc(s.count, 2);
    const at: [2]i32 = switch (kind) {
        .back => at: {
            const x = @max(cx(a), cx(b)) + @divTrunc(@max(a.w, b.w), 4);
            canvas.line(false, x, bottom(b), a.y, .{ '△', '│', '│' }, .edge);
            break :at .{ x + 1, @divTrunc(bottom(b) + a.y, 2) + nudge };
        },
        .straight => at: {
            canvas.line(false, cx(a), bottom(a), b.y, .{ '│', '│', '▼' }, .edge);
            break :at .{ @max(cx(a) - len - 1, 0), @divTrunc(bottom(a) + b.y, 2) + nudge };
        },
        .skip => at: {
            var x = a.x;
            for (states) |other| x = @min(x, other.x);
            x -= 3;
            const exit = a.y + @divTrunc(a.h, 2);
            const enter = b.y + @divTrunc(b.h, 2);
            canvas.line(true, exit, x, a.x, .{ '┌', '─', '─' }, .edge);
            canvas.line(false, x, exit + 1, enter, @splat('│'), .edge);
            canvas.line(true, enter, x, b.x, .{ '└', '─', '▶' }, .edge);
            break :at .{ x + 1, @divTrunc(exit + enter, 2) };
        },
        .elbow => at: {
            const bend = bottom(a) + 1;
            const turns: [3]u21 = if (cx(b) > cx(a)) .{ '└', '─', '┐' } else .{ '┌', '─', '┘' };
            canvas.setChar(cx(a), bottom(a), '│', .edge);
            canvas.line(true, bend, @min(cx(a), cx(b)), @max(cx(a), cx(b)) + 1, turns, .edge);
            canvas.line(false, cx(b), bend + 1, b.y, .{ '│', '│', '▼' }, .edge);
            break :at .{ @divTrunc(cx(a) + cx(b), 2) - @divTrunc(len, 2), bend };
        },
    };
    try canvas.drawTextSpanning(at[0], at[1], e.label, .edge_label);
}

fn drawState(canvas: *Canvas, s: State) Allocator.Error!void {
    const rect: canvas_mod.Rect = .{ .x = s.x, .y = s.y, .width = @intCast(s.w), .height = @intCast(s.h) };
    const label = s.label orelse s.id;
    switch (s.kind) {
        .start => canvas.setChar(s.x + 1, s.y, '●', .node_text),
        .end => canvas.setChar(s.x + 1, s.y, '◎', .node_text),
        .fork, .join => canvas.line(true, s.y, s.x, s.x + s.w, @splat('━'), .node_border),
        .regular => {
            canvas.drawBox(rect, prim.box.rounded);
            try canvas.drawTextCentered(rect, label);
        },
        .choice => {
            canvas.setChar(s.x, s.y + 1, '<', .node_border);
            canvas.setChar(s.x + s.w - 1, s.y + 1, '>', .node_border);
            canvas.setChar(cx(s), s.y, '¯', .node_border);
            canvas.setChar(cx(s), s.y + 2, '_', .node_border);
            var buf: [256]u8 = undefined;
            const line = oneLine(label, &buf);
            if (line.len > 0) try canvas.drawTextSpanning(s.x + @divFloor(s.w - cells(line), 2), s.y + 1, line, .node_text);
        },
    }
}

fn oneLine(label: []const u8, buf: *[256]u8) []const u8 {
    var out: std.ArrayList(u8) = .initBuffer(buf);
    var i: usize = 0;
    var spaced = false;
    for (0..buf.len) |_| {
        if (i >= label.len) break;
        const br = prim.breakAt(label, i, true) orelse 0;
        const skip: usize = if (br == 5 or (br == 4 and i + 4 < label.len)) br else @intFromBool(label[i] == ' ');
        if (skip == 0 and spaced and out.items.len > 0) out.appendAssumeCapacity(' ');
        if (skip == 0) out.appendAssumeCapacity(label[i]);
        spaced = skip > 0;
        i += @max(skip, 1);
    }
    return out.items;
}

fn count(source: []const u8, needle: []const u8) !usize {
    return std.mem.count(u8, (try render(@import("../kit_test.zig").arena(), source, 200)).drawn, needle);
}

test "a target [*] is one end per scope, a source [*] a start, and a direction line is no state" {
    defer @import("../kit_test.zig").reset();
    const flat = "stateDiagram-v2\n direction LR\n [*] --> Still\n Still --> [*]\n Still --> Moving : go\n Moving --> Still\n Moving --> Crash\n Crash --> [*]\n";
    for ([_][]const u8{ "◎", "●", "go", "Crash" }) |once| try std.testing.expectEqual(1, try count(flat, once));
    try std.testing.expectEqual(3, try count(flat, "╭"));
    const nested = "stateDiagram-v2\n [*] --> First\n state First {\n [*] --> second\n second --> [*]\n }\n First --> [*]\n";
    try std.testing.expectEqual(2, try count(nested, "◎"));
    try std.testing.expectEqual(1, try count(nested, "╭────◎───╮"));
}

test "a description names its box, a choice is a diamond, and a transition carries its label" {
    defer @import("../kit_test.zig").reset();
    const source = "stateDiagram-v2\n state pick <<choice>>\n s1 : This is state 1\n s1 --> pick : go forward\n";
    for ([_][]const u8{ "< pick >", "│ This is state 1 │", "┌────go forward──────┘" }) |once| try std.testing.expectEqual(1, try count(source, once));
}

test "wide names and labels are drawn whole, and a box fits its name" {
    defer @import("../kit_test.zig").reset();
    const source = "stateDiagram-v2\n [*] --> 待機\n 待機 --> 完了 : 処理\n state 選択 <<choice>>\n";
    for ([_][]const u8{ "╭──────╮", "│ 待機 │", "│ 完了 │", "処理", "< 選択 >" }) |part| try std.testing.expect(try count(source, part) > 0);
}
