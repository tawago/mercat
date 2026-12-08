//! The layout candidates of one flowchart, in selection order, each one drawable and scorable
//! alone. It calls the selection stages as they are and holds no state of its own.

const std = @import("std");
const prim = @import("prim");
const ledger = @import("base/ledger.zig");
const sem_graph = @import("sem_graph.zig");
const ladder = @import("budget.zig");
const select = @import("select.zig");
const raster = @import("raster.zig");
const paint = @import("paint.zig");

pub const Candidate = ladder.Candidate;

pub const Evaluation = select.Evaluation;

/// One candidate rasterized and painted.
pub const Drawn = struct {
    text: []const u8,
    true_width: u32,
    height: u32,
    budget_width: u32,
};

/// Every layout the selection weighs for this graph and width, in the order it weighs them.
pub fn list(aa: std.mem.Allocator, graph_in: sem_graph.SemGraph, max_width: u32) ![]const Candidate {
    const graph = if (graph_in.degradation.unshare_strays) (try select.settle(aa, graph_in, max_width, .bridge)).graph else graph_in;
    const plan = try aa.create(ledger.BundlePermits);
    plan.* = (try select.resolvePermits(aa, graph)).plan;
    return select.enumerateAll(aa, graph, plan, max_width);
}

/// Whether every visible edge of the candidate is routed.
pub fn routes(c: Candidate) bool {
    for (c.sketch.edges) |e| if (!e.routed()) return false;
    return true;
}

/// The index the selection picks: the lowest-scored candidate.
pub fn choose(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    candidates: []const Candidate,
    subgraph_edges: prim.SubgraphEdges,
) !usize {
    return select.chooseIndex(aa, graph, candidates, subgraph_edges);
}

/// The audit counts and the score of `candidates[index]`; its tie-break index is its place in the full list.
pub fn evaluate(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    candidates: []const Candidate,
    index: usize,
    subgraph_edges: prim.SubgraphEdges,
) !Evaluation {
    return select.evaluate(aa, candidates[index].sketch, graph.direction, @intCast(index), subgraph_edges);
}

/// The candidate rasterized and painted as the render does it.
pub fn draw(aa: std.mem.Allocator, c: Candidate, subgraph_edges: prim.SubgraphEdges) !Drawn {
    const report = try raster.rasterize(aa, c.sketch, subgraph_edges);
    const budget_width = c.sketch.budget.max_width;
    return .{
        .text = try paint.paint(aa, report.lattice, budget_width),
        .true_width = report.lattice.width,
        .height = report.lattice.height,
        .budget_width = budget_width,
    };
}
