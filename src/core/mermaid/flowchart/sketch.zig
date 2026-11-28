const std = @import("std");
const prim = @import("prim");
const sharing_mod = @import("base/sharing.zig");

pub const NodeId = prim.NodeId;

pub const EdgeId = prim.EdgeId;

pub const ClusterId = prim.ClusterId;

pub const Point = struct {
    x: i32,
    y: i32,
};

pub const Rect = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,

    pub fn right(self: Rect) i32 {
        return self.x + @as(i32, @intCast(self.w));
    }

    pub fn bottom(self: Rect) i32 {
        return self.y + @as(i32, @intCast(self.h));
    }

    pub fn contains(self: Rect, p: Point) bool {
        if (self.w == 0 or self.h == 0) return false;
        return p.x >= self.x and p.x < self.right() and
            p.y >= self.y and p.y < self.bottom();
    }

    pub fn overlaps(self: Rect, o: Rect) bool {
        if (self.w == 0 or self.h == 0) return false;
        if (o.w == 0 or o.h == 0) return false;
        return self.x < o.right() and o.x < self.right() and
            self.y < o.bottom() and o.y < self.bottom();
    }
};

pub const Dir4 = prim.Dir4;

pub const Direction = prim.Direction;

pub const Shape = prim.Shape;

pub const Port = struct {
    node: NodeId,
    side: Dir4,
    offset: u32,
};

pub const NodePlacement = struct {
    id: NodeId,
    rect: Rect,
    shape: Shape,
    lines: []const []const u8,
    cluster_id: ?ClusterId,
    outline: ?prim.Rgb = null,
    head_lines: u32 = 0,
    rules: []const u32 = &.{},

    pub fn isRule(self: NodePlacement, side: Dir4, offset: u32) bool {
        if (side == .north or side == .south) return false;
        return std.mem.indexOfScalar(u32, self.rules, offset) != null;
    }

    pub fn offRule(self: NodePlacement, side: Dir4, wanted: u32) u32 {
        if (!self.isRule(side, wanted)) return wanted;
        var d: u32 = 1;
        while (d < self.rect.h) : (d += 1) {
            const up = wanted + d;
            if (up + 1 < self.rect.h and !self.isRule(side, up)) return up;
            if (wanted > d and !self.isRule(side, wanted - d)) return wanted - d;
        }
        return wanted;
    }
};

pub const ClusterFrame = struct {
    id: ClusterId,
    rect: Rect,
    parent_id: ?ClusterId,
    label: []const u8,
    depth: u8,
    direction: ?Direction = null,
    synthetic: bool = false,
};

pub const ArrowKind = prim.ArrowKind;

pub const EdgeKind = prim.EdgeKind;

pub const EdgeRole = prim.EdgeRole;

pub const EdgePath = struct {
    id: EdgeId,
    from: NodeId,
    to: NodeId,
    polyline: []const Point,
    port_from: Port,
    port_to: Port,
    arrow_from: ArrowKind,
    arrow_to: ArrowKind,
    label: ?[]const u8,
    kind: EdgeKind,
    role: EdgeRole = .forward,
    label_left_of_run: bool = false,
    origin: EdgeId = std.math.maxInt(EdgeId),

    pub fn routed(self: EdgePath) bool {
        return self.polyline.len >= 2 or self.kind == .invisible;
    }
};

pub const Tap = struct {
    edge: EdgeId,
    node: NodeId,
    at: Point,
    landing: Point,
    label: ?[]const u8 = null,
    arrow: ArrowKind = .filled,
    continues: bool = false,
    origin: EdgeId = std.math.maxInt(EdgeId),
};

pub const Rail = struct {
    pivot: NodeId,
    stem: []const Point,
    crossbar: [2]Point,
    taps: []const Tap,
    kind: EdgeKind,
    role: EdgeRole = .fan_out_dropper,
    pivot_arrow: ArrowKind = .none,

    pub fn tapLabelSeg(self: Rail, tap: Tap) [2]Point {
        const junction = self.stem[self.stem.len - 1];
        if (tap.at.x != junction.x) {
            return .{ .{ .x = junction.x, .y = tap.at.y }, tap.at };
        }
        return .{ tap.at, tap.landing };
    }
};

pub const WidthBudget = struct {
    max_width: u32,
    rung: u8,
};

pub const Diagnostic = union(enum) {
    width_overflow,
    forced_label_wrap: struct {
        node: NodeId,
    },
};

pub const Sketch = struct {
    bbox: Rect,
    direction: Direction,
    nodes: []const NodePlacement,
    clusters: []const ClusterFrame,
    edges: []const EdgePath,
    rails: []const Rail = &.{},
    sharing: sharing_mod.Sharing = .{},
    /// Indexed by `EdgePath.origin` and `Tap.origin`.
    edge_colours: []const ?prim.Rgb = &.{},
    /// Indexed by `EdgePath.origin`.
    end_labels: []const prim.EndLabels = &.{},
    diagnostics: []const Diagnostic,
    budget: WidthBudget,
};

pub fn placementById(placements: []const NodePlacement, id: NodeId) ?NodePlacement {
    for (placements) |placement| if (placement.id == id) return placement;
    return null;
}

pub fn pathById(paths: []const EdgePath, id: EdgeId) ?EdgePath {
    for (paths) |path| if (path.id == id) return path;
    return null;
}

test "Rect overlaps and contains" {
    const a: Rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 };
    const b: Rect = .{ .x = 5, .y = 2, .w = 10, .h = 5 };
    const c: Rect = .{ .x = 10, .y = 0, .w = 4, .h = 5 };
    const d: Rect = .{ .x = 100, .y = 100, .w = 1, .h = 1 };
    const empty: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };

    try std.testing.expectEqual(@as(i32, 10), a.right());
    try std.testing.expectEqual(@as(i32, 5), a.bottom());

    try std.testing.expect(a.contains(.{ .x = 0, .y = 0 }));
    try std.testing.expect(a.contains(.{ .x = 9, .y = 4 }));
    try std.testing.expect(!a.contains(.{ .x = 10, .y = 0 }));
    try std.testing.expect(!a.contains(.{ .x = 0, .y = 5 }));
    try std.testing.expect(!a.contains(.{ .x = -1, .y = 0 }));
    try std.testing.expect(!empty.contains(.{ .x = 0, .y = 0 }));

    try std.testing.expect(a.overlaps(b));
    try std.testing.expect(b.overlaps(a));
    try std.testing.expect(!a.overlaps(c));
    try std.testing.expect(!c.overlaps(a));
    try std.testing.expect(!a.overlaps(d));
    try std.testing.expect(!empty.overlaps(a));
    try std.testing.expect(!a.overlaps(empty));
}

test "a placement's rule rows refuse east and west ports and offRule steps down first" {
    const np: NodePlacement = .{
        .id = 0,
        .rect = .{ .x = 0, .y = 0, .w = 9, .h = 8 },
        .shape = .rect,
        .lines = &.{},
        .cluster_id = null,
        .rules = &.{ 2, 5 },
    };
    try std.testing.expect(np.isRule(.east, 2));
    try std.testing.expect(np.isRule(.west, 5));
    try std.testing.expect(!np.isRule(.north, 2));
    try std.testing.expectEqual(@as(u32, 3), np.offRule(.east, 2));
    try std.testing.expectEqual(@as(u32, 6), np.offRule(.west, 5));
    try std.testing.expectEqual(@as(u32, 4), np.offRule(.west, 4));
    try std.testing.expectEqual(@as(u32, 2), np.offRule(.south, 2));

    var bottom = np;
    bottom.rules = &.{6};
    try std.testing.expectEqual(@as(u32, 5), bottom.offRule(.east, 6));

    const plain: NodePlacement = .{ .id = 0, .rect = np.rect, .shape = .rect, .lines = &.{}, .cluster_id = null };
    for (0..8) |o| try std.testing.expectEqual(@as(u32, @intCast(o)), plain.offRule(.east, @intCast(o)));
}
