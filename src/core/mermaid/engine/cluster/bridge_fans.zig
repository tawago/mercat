const std = @import("std");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const ledger = @import("../base/ledger.zig");
const rail_star = @import("../base/rail_star.zig");
const types = @import("bridge_types.zig");

const Pt = sketch.Point;
const Endpoint = rail_star.Endpoint;
const Crossing = types.Crossing;

fn pivotOf(c: Crossing, end: Endpoint) sg.NodeId {
    return if (end == .source) c.from else c.to;
}

fn joinable(c: Crossing) bool {
    return c.from != c.to and c.kind != .invisible and c.share_key != null;
}

pub fn groups(arena: std.mem.Allocator, crossings: []const Crossing, end: Endpoint) error{OutOfMemory}![]const []const usize {
    const grouped = try arena.alloc(bool, crossings.len);
    @memset(grouped, false);
    var out: std.ArrayListUnmanaged([]const usize) = .empty;
    for (crossings, 0..) |first, i| {
        if (grouped[i] or !joinable(first)) continue;
        var members: std.ArrayListUnmanaged(usize) = .empty;
        for (crossings[i..], i..) |c, j| {
            if (!joinable(c) or pivotOf(c, end) != pivotOf(first, end) or c.share_key != first.share_key) continue;
            grouped[j] = true;
            try members.append(arena, j);
        }
        if (members.items.len >= 2) try out.append(arena, members.items);
    }
    return out.items;
}

pub fn licensed(arena: std.mem.Allocator, crossings: []const Crossing, members: []const usize, end: Endpoint) error{OutOfMemory}!bool {
    const rows = try arena.alloc(rail_star.RailLicenceMember, members.len);
    for (members, rows) |mi, *row| {
        const c = crossings[mi];
        row.* = .{ .edge = c.id, .endpoints = .{ c.from, c.to }, .arrows = .{ c.arrow_from, c.arrow_to }, .stands_for = .arrow_free, .kind = c.kind, .pivot_end = end };
    }
    return rail_star.checkLicence(.{ .id = 1, .polarity = if (end == .source) .out else .in, .pivot = pivotOf(crossings[members[0]], end), .members = rows }).isValid();
}

pub fn plan(arena: std.mem.Allocator, crossings: []const Crossing, routed: []const sketch.EdgePath) error{OutOfMemory}!ledger.RealizedBundles {
    const side_of = try arena.alloc([2]?ledger.MembershipDisposition, crossings.len);
    @memset(side_of, .{ null, null });
    var group_id: ledger.CandidateBundleId = 0;
    var selected: std.ArrayListUnmanaged(ledger.SelectedBundle) = .empty;
    for ([2]Endpoint{ .source, .target }) |end| for (try groups(arena, crossings, end)) |members| {
        defer group_id += 1;
        const paths = try arena.alloc([]const Pt, members.len);
        for (members, paths) |mi, *p| p.* = if (sketch.pathById(routed, crossings[mi].id)) |path| path.polyline else &.{};
        const allowed = try licensed(arena, crossings, members, end);
        const joined = allowed and try realizedRail(arena, paths, end);
        for (members) |mi| side_of[mi][end.index()] = if (joined) .{ .selected = @intCast(selected.items.len) } else .{ .independent = .{ .candidate_bundle = group_id, .reason = if (allowed) .not_selected else .licence_refused } };
        if (!joined) continue;
        const edges = try arena.alloc(ledger.EdgeId, members.len);
        for (members, edges) |mi, *e| e.* = crossings[mi].id;
        try selected.append(arena, .{ .id = @intCast(selected.items.len), .candidate_bundle = group_id, .members = edges });
    };
    var memberships: std.ArrayListUnmanaged(ledger.RealizedEdgeMembership) = .empty;
    for (crossings, side_of) |c, s| {
        if (sketch.pathById(routed, c.id) != null) try memberships.append(arena, .{ .edge = c.id, .source = s[0], .target = s[1] });
    }
    return .{ .selected_bundles = selected.items, .memberships = memberships.items };
}

pub fn realizedRail(arena: std.mem.Allocator, paths: []const []const Pt, end: Endpoint) error{OutOfMemory}!bool {
    if (paths.len < 2) return false;
    const cells = try arena.alloc([]const Pt, paths.len);
    for (paths, cells) |poly, *out| {
        if (poly.len == 0) return false;
        var walked: std.ArrayListUnmanaged(Pt) = .empty;
        try walked.append(arena, poly[0]);
        var legs = sketch.geom.runs(poly);
        while (legs.next()) |leg| {
            if (sketch.Dir4.of(leg[0], leg[1]) == null) continue;
            var walk = sketch.geom.cells(leg[0], leg[1]);
            _ = walk.next();
            while (walk.next()) |p| try walked.append(arena, p);
        }
        if (end == .target) std.mem.reverse(Pt, walked.items);
        out.* = walked.items;
    }
    for (cells, 0..) |a, i| for (cells[i + 1 ..]) |b| {
        if (!a[0].eql(cells[0][0]) or !b[0].eql(cells[0][0])) return false;
        var k: usize = 0;
        while (k < a.len and k < b.len and a[k].eql(b[k])) k += 1;
        for (a[k..]) |p| if (p.in(b[k..])) return false;
    };
    return true;
}
