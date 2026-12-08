const std = @import("std");
const ledger = @import("../base/ledger.zig");
const sg = @import("../sem_graph.zig");
const sugiyama = @import("sugiyama.zig");
const fan_mod = @import("fan.zig");
const fan_rail = @import("fan_rail.zig");
const bundle_commit = @import("bundle_commit.zig");
const ports = @import("ports.zig");

pub const BundleDecision = struct {
    fans: []const fan_mod.Fan,
    bundles: ledger.RealizedBundles,
    attachments: []const ports.DerivedAttachment,
    port_active: bool,
    plan_realized: bool,
};

pub fn decide(a: std.mem.Allocator, graph: sg.SemGraph, lg: sugiyama.LayeredGraph, permits: ?*const ledger.BundlePermits, part_of_flat_plan: bool) error{OutOfMemory}!BundleDecision {
    const detected: []fan_mod.Fan = if (graph.direction == .TD) try fan_mod.detect(a, graph, lg) else &.{};
    const effective = try bundle_commit.effectivePlan(a, graph, permits, part_of_flat_plan);
    const plan: ?*const ledger.BundlePermits = if (effective) |*p| p else null;
    var long: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
    for (lg.nodes) |n| switch (n) {
        .virtual => |v| if (v.index == 0) try long.append(a, v.edge),
        .real => {},
    };
    const bundles = try bundle_commit.realize(a, graph, plan, lg.reversed_edges, long.items);
    var fans: std.ArrayListUnmanaged(fan_mod.Fan) = .empty;
    var private_peers = false;
    for (detected) |f| {
        var has_long = false;
        for (f.peers) |p| has_long = has_long or p.long;
        if (has_long and (bundles.memberships.len == 0 or !fan_rail.selected(f.peers, bundles))) continue;
        for (f.peers) |p| private_peers = private_peers or !p.shared;
        try fans.append(a, f);
    }
    var port_work = bundles.selected_bundles.len != 0;
    for (bundles.memberships) |m| for ([2]?ledger.MembershipDisposition{ m.source, m.target }) |d| {
        if (d) |v| port_work = port_work or v == .independent;
    };
    const port_active = !graph.sharing_by_place or port_work or private_peers;
    var attachments: []const ports.DerivedAttachment = &.{};
    if (plan != null and port_active) {
        const all = ports.derive(a, graph, plan.?.*, bundles, graph.direction, lg.reversed_edges, lg.upper_back_edges) catch &.{};
        attachments = ports.withoutDischarged(a, all, bundles) catch all;
    } else if (private_peers) {
        attachments = ports.deriveFanAttachments(a, graph, graph.direction, lg.reversed_edges, lg.upper_back_edges, fans.items) catch &.{};
    }
    return .{
        .fans = fans.items,
        .bundles = bundles,
        .attachments = attachments,
        .port_active = port_active,
        .plan_realized = if (plan) |p| p.scope == .flat or (p.scope == .piece and bundles.selected_bundles.len != 0) else false,
    };
}
