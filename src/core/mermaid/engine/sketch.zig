const std = @import("std");
const prim = @import("prim");
const sharing_mod = @import("base/sharing.zig");
const bundle_mod = @import("base/bundle.zig");
const rail_star = @import("base/rail_star.zig");

pub const NodeId = prim.NodeId;

pub const EdgeId = prim.EdgeId;

pub const ClusterId = prim.ClusterId;

pub const geom = prim.geom;
pub const Point = prim.Point;
pub const Rect = prim.Rect;

pub const Dir4 = prim.Dir4;

pub const Direction = prim.Direction;

pub const Shape = prim.Shape;

pub const Port = geom.Port;
pub const Motion = geom.Motion;

pub const NodePlacement = struct {
    id: NodeId,
    rect: Rect,
    shape: Shape,
    lines: []const []const u8,
    cluster_id: ?ClusterId,
    outline: ?prim.Rgb = null,
    head_lines: u32 = 0,
    rules: []const u32 = &.{},

    pub fn portPoint(self: NodePlacement, port: Port) Point {
        return self.rect.port(port.side, port.offset);
    }

    pub fn isRule(self: NodePlacement, side: Dir4, offset: u32) bool {
        if (side.vertical()) return false;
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

    pub fn junction(self: Rail) Point {
        return self.stem[self.stem.len - 1];
    }

    pub fn tapLabelSeg(self: Rail, tap: Tap) [2]Point {
        if (tap.at.x != self.junction().x) {
            return .{ .{ .x = self.junction().x, .y = tap.at.y }, tap.at };
        }
        return .{ tap.at, tap.landing };
    }

    pub fn inkOf(self: Rail, tap: Tap) i32 {
        return length(self.stem) + self.junction().dist(tap.at) + tap.at.dist(tap.landing);
    }

    pub fn runs(self: Rail) RailRuns {
        return .{ .rail = self };
    }
};

pub const RailRuns = struct {
    rail: Rail,
    i: usize = 0,

    pub fn next(self: *RailRuns) ?[2]Point {
        const stem = self.rail.stem.len -| 1;
        const i = self.i;
        self.i += 1;
        if (i < stem) return .{ self.rail.stem[i], self.rail.stem[i + 1] };
        if (i == stem) return self.rail.crossbar;
        if (i - stem - 1 >= self.rail.taps.len) return null;
        const tap = self.rail.taps[i - stem - 1];
        return .{ tap.at, tap.landing };
    }
};

pub fn length(points: []const Point) i32 {
    var total: i32 = 0;
    var it = geom.runs(points);
    while (it.next()) |run| total += run[0].dist(run[1]);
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

pub const SlotPlace = enum { ordinary, border };

pub const Slot = struct {
    edge: EdgeId,
    end: u1,
    node: NodeId,
    text: []const u8,
    port: Point,
    step: Point,
    first_host: u32,
    last_host: u32,
    row: i32,
    first: i32,
    last: i32,
    place: SlotPlace = .ordinary,
    decorated: bool = false,
    lawful: bool = true,

    pub fn vertical(self: Slot) bool {
        return self.step.x == 0;
    }

    pub fn along(self: Slot, d: u32) Point {
        const k: i32 = @intCast(d);
        return .{ .x = self.port.x + self.step.x * k, .y = self.port.y + self.step.y * k };
    }

    pub fn onStretch(self: Slot, p: Point) bool {
        const d = self.distance(p) orelse return false;
        return d <= @as(i32, @intCast(self.last_host)) + 1;
    }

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

    pub fn holds(self: Slot, d: i32) bool {
        if (self.place == .border) return d >= 1;
        return d > @as(i32, @intCast(self.last_host));
    }

    pub fn tip(self: Slot) Point {
        return self.along(1);
    }

    pub fn inClearing(self: Slot, p: Point) bool {
        return p.y >= self.row - 1 and p.y <= self.row + 1 and p.x >= self.first - 1 and p.x <= self.last + 1;
    }

    pub fn moved(self: Slot, m: Motion) Slot {
        var out = self;
        out.port = m.point(self.port);
        if (m.flip_x != null) out.step.x = -self.step.x;
        if (m.flip_y != null) out.step.y = -self.step.y;
        const ends = [2]Point{ m.point(.{ .x = self.first, .y = self.row }), m.point(.{ .x = self.last, .y = self.row }) };
        const turned = @intFromBool(m.flip_x != null);
        out.row = ends[0].y;
        out.first = ends[turned].x;
        out.last = ends[1 - turned].x;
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
    edge_colours: []const ?prim.Rgb = &.{},
    end_labels: []const prim.EndLabels = &.{},
    end_side: []const bool = &.{},
    slots: []const Slot = &.{},
    slots_omitted: u32 = 0,
    diagnostics: []const Diagnostic,
    budget: WidthBudget,
    molecules: []const Rect = &.{},

    pub fn moved(s: Sketch, a: std.mem.Allocator, m: Motion) error{OutOfMemory}!Sketch {
        var out = s;
        out.bbox = m.rect(s.bbox);
        const nodes = try a.dupe(NodePlacement, s.nodes);
        for (nodes) |*n| {
            n.rect = m.rect(n.rect);
            if (m.flip_y == null or n.rules.len == 0) continue;
            const rules = try a.dupe(u32, n.rules);
            for (rules) |*r| r.* = n.rect.h - 1 - r.*;
            n.rules = rules;
        }
        const clusters = try a.dupe(ClusterFrame, s.clusters);
        for (clusters) |*c| c.rect = m.rect(c.rect);
        const edges = try a.dupe(EdgePath, s.edges);
        for (edges) |*e| {
            e.polyline = try m.points(a, e.polyline);
            e.port_from = movedPort(m, s.nodes, e.port_from);
            e.port_to = movedPort(m, s.nodes, e.port_to);
        }
        const rails = try a.dupe(Rail, s.rails);
        for (rails) |*r| {
            r.stem = try m.points(a, r.stem);
            const taps = try a.dupe(Tap, r.taps);
            for (taps) |*t| {
                t.at = m.point(t.at);
                t.landing = m.point(t.landing);
            }
            r.taps = taps;
            for (&r.crossbar) |*p| p.* = m.point(p.*);
        }
        const slots = try a.dupe(Slot, s.slots);
        for (slots) |*sl| sl.* = sl.moved(m);
        const bundles = try a.dupe(bundle_mod.Bundle, s.sharing.bundles);
        for (bundles) |*b| {
            if (b.cells) |cells| b.cells = try m.points(a, cells);
            const pairs = try a.dupe(bundle_mod.PairCells, b.pairwise orelse continue);
            for (pairs) |*p| p.cells = try m.points(a, p.cells);
            b.pairwise = pairs;
        }
        const molecules = try a.dupe(Rect, s.molecules);
        for (molecules) |*r| r.* = m.rect(r.*);
        out.nodes = nodes;
        out.clusters = clusters;
        out.edges = edges;
        out.rails = rails;
        out.slots = slots;
        out.sharing.bundles = bundles;
        out.molecules = molecules;
        if (m.flip_x == null and m.flip_y == null) return out;
        const claims = try a.dupe(rail_star.RailClaim, s.sharing.claims);
        for (claims) |*claim| {
            const members = try a.dupe(rail_star.RailClaimMember, claim.members);
            for (members) |*member| for (&member.sites) |*site| {
                if (site.*) |port| site.* = movedPort(m, s.nodes, port);
            };
            claim.members = members;
        }
        out.sharing.claims = claims;
        return out;
    }
};

pub fn movedPort(m: Motion, nodes: []const NodePlacement, port: Port) Port {
    const rect: Rect = if (placementById(nodes, port.node)) |np| np.rect else .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    return .{ .node = port.node, .side = m.side(port.side), .offset = m.offset(port.side, port.offset, rect) };
}

pub const Parts = struct {
    nodes: std.ArrayListUnmanaged(NodePlacement) = .empty,
    clusters: std.ArrayListUnmanaged(ClusterFrame) = .empty,
    edges: std.ArrayListUnmanaged(EdgePath) = .empty,
    rails: std.ArrayListUnmanaged(Rail) = .empty,
    slots: std.ArrayListUnmanaged(Slot) = .empty,
    bundles: std.ArrayListUnmanaged(bundle_mod.Bundle) = .empty,
    slots_omitted: u32 = 0,

    pub fn addInk(self: *Parts, a: std.mem.Allocator, s: Sketch) error{OutOfMemory}!void {
        try self.edges.appendSlice(a, s.edges);
        try self.rails.appendSlice(a, s.rails);
        try self.slots.appendSlice(a, s.slots);
        self.slots_omitted += s.slots_omitted;
    }

    pub fn into(self: Parts, base: Sketch) Sketch {
        var out = base;
        out.nodes = self.nodes.items;
        out.clusters = self.clusters.items;
        out.edges = self.edges.items;
        out.rails = self.rails.items;
        out.slots = self.slots.items;
        out.slots_omitted = self.slots_omitted;
        out.sharing.bundles = self.bundles.items;
        return out;
    }
};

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

pub fn siteAt(placements: []const NodePlacement, node: NodeId, point: Point) ?Port {
    const site = (placementById(placements, node) orelse return null).rect.siteOf(point) orelse return null;
    return .{ .node = node, .side = site.side, .offset = site.offset };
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
