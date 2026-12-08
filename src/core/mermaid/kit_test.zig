const std = @import("std");
const sg = @import("engine/sem_graph.zig");
const sketch = @import("engine/sketch.zig");
const lattice = @import("engine/lattice.zig");
const flow_parse = @import("flowchart/parse.zig");
const class_parse = @import("class/parse.zig");
const class_graph = @import("class/graph.zig");

var state = std.heap.ArenaAllocator.init(std.heap.page_allocator);

pub fn arena() std.mem.Allocator {
    return state.allocator();
}

pub fn graph(source: []const u8) !sg.SemGraph {
    return flow_parse.parse(arena(), source);
}

pub fn classGraph(source: []const u8) !sg.SemGraph {
    std.testing.log_level = .err;
    return class_graph.build(arena(), &try class_parse.parse(arena(), source));
}

pub fn mkNodeIn(id: sg.NodeId, raw: []const u8, cluster: ?sg.ClusterId) sg.Node {
    return .{ .id = id, .raw_id = raw, .label = raw, .shape = .rect, .classes = &.{}, .cluster = cluster };
}

pub fn mkNode(id: sg.NodeId, raw: []const u8) sg.Node {
    return mkNodeIn(id, raw, null);
}

pub fn mkEdge(id: sg.EdgeId, from: sg.NodeId, to: sg.NodeId) sg.Edge {
    return .{ .id = id, .from = from, .to = to, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
}

pub fn mkGraph(direction: sg.Direction, nodes: []const sg.Node, edges: []const sg.Edge) sg.SemGraph {
    return .{ .direction = direction, .nodes = nodes, .edges = edges, .clusters = &.{}, .classes = &.{}, .arena = null };
}

pub fn mkPlacementIn(id: sketch.NodeId, rect: sketch.Rect, cluster: ?sketch.ClusterId) sketch.NodePlacement {
    return .{ .id = id, .rect = rect, .shape = .rect, .lines = &.{}, .cluster_id = cluster };
}

pub fn mkPlacement(id: sketch.NodeId, rect: sketch.Rect) sketch.NodePlacement {
    return mkPlacementIn(id, rect, null);
}

pub const Path = struct {
    from: sketch.NodeId = 0,
    to: sketch.NodeId = 1,
    label: ?[]const u8 = null,
    arrow_from: sketch.ArrowKind = .none,
    arrow_to: sketch.ArrowKind = .filled,
    sides: [2]sketch.Dir4 = .{ .east, .west },
    offsets: [2]u32 = .{ 0, 0 },
    kind: sketch.EdgeKind = .solid,
    role: sketch.EdgeRole = .forward,
    origin: sketch.EdgeId = std.math.maxInt(sketch.EdgeId),
};

pub fn makeEdge(id: sketch.EdgeId, poly: []const sketch.Point, o: Path) sketch.EdgePath {
    return .{
        .id = id,
        .from = o.from,
        .to = o.to,
        .polyline = poly,
        .port_from = .{ .node = o.from, .side = o.sides[0], .offset = o.offsets[0] },
        .port_to = .{ .node = o.to, .side = o.sides[1], .offset = o.offsets[1] },
        .arrow_from = o.arrow_from,
        .arrow_to = o.arrow_to,
        .label = o.label,
        .kind = o.kind,
        .role = o.role,
        .origin = o.origin,
    };
}

pub fn emptySketch(w: u32, h: u32, dir: sketch.Direction) sketch.Sketch {
    return .{
        .bbox = .{ .x = 0, .y = 0, .w = w, .h = h },
        .direction = dir,
        .nodes = &.{},
        .clusters = &.{},
        .edges = &.{},
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    };
}

pub fn makeSketch(edges: []const sketch.EdgePath) sketch.Sketch {
    var s = emptySketch(16, 16, .TD);
    s.edges = edges;
    return s;
}

pub fn makeLattice(a: std.mem.Allocator, w: u32, h: u32) !lattice.Lattice {
    const cells = try a.alloc(lattice.Cell, @as(usize, w) * @as(usize, h));
    @memset(cells, lattice.Cell.empty);
    return .{ .width = w, .height = h, .cells = cells };
}

pub fn judge(comptime check: type, g: sg.SemGraph, output: []const u8) !check.Judgement {
    const a = arena();
    const labels = try a.alloc([]const u8, g.nodes.len);
    for (g.nodes, labels) |n, *l| l.* = n.label;
    const edges = try a.alloc(check.Relation, g.edges.len);
    for (g.edges, edges) |e, *r| r.* = .{
        .a = .{ .label = labels[e.from] },
        .end_a = std.meta.stringToEnum(check.End, @tagName(e.arrow_from)).?,
        .b = .{ .label = labels[e.to] },
        .end_b = std.meta.stringToEnum(check.End, @tagName(e.arrow_to)).?,
        .stroke = if (e.kind == .dotted) .dotted else .solid,
    };
    return check.judge(a, .{ .labels = labels, .edges = edges }, output);
}

pub const Grid = struct {
    rows: []const []const u21,

    pub fn of(out: []const u8) !Grid {
        const a = arena();
        var rows: std.ArrayList([]const u21) = .empty;
        var it = std.mem.splitScalar(u8, out, '\n');
        while (it.next()) |line| {
            var cells: std.ArrayList(u21) = .empty;
            var cps = (try std.unicode.Utf8View.init(line)).iterator();
            while (cps.nextCodepoint()) |cp| try cells.append(a, cp);
            try rows.append(a, cells.items);
        }
        return .{ .rows = rows.items };
    }

    pub fn at(g: Grid, x: usize, y: usize) u21 {
        if (y >= g.rows.len or x >= g.rows[y].len) return ' ';
        return g.rows[y][x];
    }

    pub fn find(g: Grid, word: []const u8) ?struct { x: usize, y: usize } {
        for (g.rows, 0..) |row, y| {
            var x: usize = 0;
            while (x + word.len <= row.len) : (x += 1) {
                for (word, 0..) |ch, i| {
                    if (row[x + i] != ch) break;
                } else return .{ .x = x, .y = y };
            }
        }
        return null;
    }

    pub fn mark(g: Grid, cp: u21) ?struct { x: usize, y: usize } {
        for (g.rows, 0..) |row, y| for (row, 0..) |c, x| if (c == cp) return .{ .x = x, .y = y };
        return null;
    }
};

pub fn placed(s: sketch.Sketch, first_line: []const u8) sketch.NodePlacement {
    for (s.nodes) |p| if (p.lines.len != 0 and std.mem.eql(u8, p.lines[0], first_line)) return p;
    unreachable;
}

pub fn frame(s: sketch.Sketch, label: []const u8) sketch.ClusterFrame {
    for (s.clusters) |c| if (std.mem.eql(u8, c.label, label)) return c;
    unreachable;
}
