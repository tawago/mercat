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

    fn ruleAt(self: NodePlacement, off: u32, flipped: bool) bool {
        if (!flipped) return std.mem.indexOfScalar(u32, self.rules, off) != null;
        return off < self.rect.h and std.mem.indexOfScalar(u32, self.rules, self.rect.h - 1 - off) != null;
    }

    pub fn isFeature(self: NodePlacement, k: usize) bool {
        return self.head_lines != 0 and k >= self.head_lines;
    }

    /// Where the box writes its line `k`: `off` rows below its top, from column `first`, the
    /// text fitted to the box. With `flipped` the rules are read as they stand once the drawing
    /// is turned upside down.
    pub fn textLine(self: NodePlacement, k: usize, flipped: bool) ?TextLine {
        if (self.rect.w < 3 or self.rect.h < 3) return null;
        const inner: u32 = self.rect.w - 2;
        var widest: u32 = 0;
        for (self.lines, 0..) |line, i| {
            if (self.isFeature(i)) widest = @max(widest, prim.displayWidth(line));
        }
        const feature_pad: u32 = @min(1, inner -| widest);
        var off: u32 = 0;
        for (0..k + 1) |_| {
            off += 1;
            while (self.ruleAt(off, flipped)) off += 1;
        }
        if (off >= self.rect.h - 1) return null;
        const fit = fitToWidth(self.lines[k], inner);
        const pad: u32 = if (self.isFeature(k)) feature_pad else (inner - fit.width) / 2;
        return .{ .off = off, .first = self.rect.x + 1 + @as(i32, @intCast(pad)), .fit = fit };
    }
};

pub const Fitted = struct { text: []const u8, width: u32, truncated: bool };

pub const TextLine = struct { off: u32, first: i32, fit: Fitted };

pub fn fitToWidth(text: []const u8, max: u32) Fitted {
    const full = prim.displayWidth(text);
    if (full <= max) return .{ .text = text, .width = full, .truncated = false };
    const cut = prim.truncateToWidth(text, max - 1);
    return .{ .text = cut, .width = prim.displayWidth(cut) + 1, .truncated = true };
}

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

    /// The edge's Graph name.
    pub fn declaredId(self: EdgePath) EdgeId {
        return if (self.origin == std.math.maxInt(EdgeId)) self.id else self.origin;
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

    /// The edge's Graph name.
    pub fn declaredId(self: Tap) EdgeId {
        return if (self.origin == std.math.maxInt(EdgeId)) self.edge else self.origin;
    }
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

    /// Ink a tap's edge takes on the rail: the stem, the crossbar from the junction to the tap,
    /// and the tap down to its landing.
    pub fn inkOf(self: Rail, tap: Tap) i32 {
        const junction = self.stem[self.stem.len - 1];
        return length(self.stem) + manhattan(junction, tap.at) + manhattan(tap.at, tap.landing);
    }
};

fn manhattan(p: Point, q: Point) i32 {
    return @intCast(@abs(p.x - q.x) + @abs(p.y - q.y));
}

/// Cells a polyline runs, end to end.
pub fn length(points: []const Point) i32 {
    if (points.len < 2) return 0;
    var total: i32 = 0;
    for (points[0 .. points.len - 1], points[1..]) |p, q| total += manhattan(p, q);
    return total;
}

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

/// Where an end label stands: beside its end run, or under a horizontal tip over its own box.
pub const SlotPlace = enum { ordinary, border };

/// The cells layout claims for one end label before routing: the end that owns it, its end run
/// from the port, and the row of display cells the text takes.
pub const Slot = struct {
    /// The edge, by its Graph name, and which of its end labels.
    edge: EdgeId,
    end: u1,
    node: NodeId,
    text: []const u8,
    port: Point,
    /// One cell along the end run, away from the port.
    step: Point,
    /// Cells from the port to the first and last host cell.
    first_host: u32,
    last_host: u32,
    row: i32,
    first: i32,
    last: i32,
    place: SlotPlace = .ordinary,
    /// The end carries a decoration, so its ordinary hosts begin past it, at its base.
    decorated: bool = false,
    /// False when no lawful place was found and the claim holds the place closest to the tip.
    lawful: bool = true,

    pub fn vertical(self: Slot) bool {
        return self.step.x == 0;
    }

    pub fn along(self: Slot, d: u32) Point {
        const k: i32 = @intCast(d);
        return .{ .x = self.port.x + self.step.x * k, .y = self.port.y + self.step.y * k };
    }

    /// The stretch: the port, the decoration, the host cells from its base on, and one cell more.
    pub fn onStretch(self: Slot, p: Point) bool {
        const d = self.distance(p) orelse return false;
        return d <= @as(i32, @intCast(self.last_host)) + 1;
    }

    /// How far a route's run at this end reaches along the step from the port, when the route
    /// ends at the port or the cell next to it; null when it ends elsewhere or turns off the step
    /// before the tip.
    pub fn reach(self: Slot, poly: []const Point) ?i32 {
        if (poly.len < 2) return null;
        const n = poly.len;
        for ([2][2]Point{ .{ poly[0], poly[1] }, .{ poly[n - 1], poly[n - 2] } }) |run| {
            const lead = self.distance(run[0]) orelse continue;
            if (lead > 1) continue;
            const far = self.distance(run[1]) orelse {
                if (lead == 1) return 1;
                continue;
            };
            if (far > lead) return far;
        }
        return null;
    }

    pub fn distance(self: Slot, p: Point) ?i32 {
        const dx = p.x - self.port.x;
        const dy = p.y - self.port.y;
        const d = dx * self.step.x + dy * self.step.y;
        if (d < 0 or dx != self.step.x * d or dy != self.step.y * d) return null;
        return d;
    }

    /// Whether a run reaching `d` holds the stretch; under a tip the tip alone.
    pub fn holds(self: Slot, d: i32) bool {
        if (self.place == .border) return d >= 1;
        return d > @as(i32, @intCast(self.last_host));
    }

    /// The edge's cell next to the port.
    pub fn tip(self: Slot) Point {
        return self.along(1);
    }

    /// The slot's cells and every cell that touches one.
    pub fn inClearing(self: Slot, p: Point) bool {
        return p.y >= self.row - 1 and p.y <= self.row + 1 and p.x >= self.first - 1 and p.x <= self.last + 1;
    }

    pub fn moved(self: Slot, dx: i32, dy: i32) Slot {
        var out = self;
        out.port = .{ .x = self.port.x + dx, .y = self.port.y + dy };
        out.row += dy;
        out.first += dx;
        out.last += dx;
        return out;
    }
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
    /// Indexed by `EdgePath.origin`: the edge's ends read on the end side.
    end_side: []const bool = &.{},
    /// One per end label layout claimed room for; an end label without one is placed by search.
    slots: []const Slot = &.{},
    /// Claims omitted once the routes were drawn: end labels layout claimed room for that have no slot.
    slots_omitted: u32 = 0,
    diagnostics: []const Diagnostic,
    budget: WidthBudget,
    /// The rectangle of each molecule nodes of the part laid out last, in their order; empty when
    /// the part is one molecule nodes.
    molecules: []const Rect = &.{},
};

/// Ink an edge takes, port to port, by its Graph name: its routes and its share of any rail.
pub fn inkLength(s: Sketch, origin: EdgeId) i32 {
    var total: i32 = 0;
    for (s.edges) |ep| if (ep.declaredId() == origin) {
        total += length(ep.polyline);
    };
    for (s.rails) |rail| for (rail.taps) |tap| if (tap.declaredId() == origin and rail.stem.len > 0) {
        total += rail.inkOf(tap);
    };
    return total;
}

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
