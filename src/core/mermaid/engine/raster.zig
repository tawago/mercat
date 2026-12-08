const std = @import("std");
const prim = @import("prim");
const sketch = @import("sketch.zig");
const lattice = @import("lattice.zig");
const nodes_r = @import("raster/nodes.zig");
const edges_r = @import("raster/edges.zig");
const rails_r = @import("raster/rails.zig");
const clusters_r = @import("raster/clusters.zig");
const labels_r = @import("raster/labels.zig");
const reconcile = @import("raster/reconcile.zig");
const crossings_r = @import("raster/crossings.zig");
const arrow_base_r = @import("raster/arrow_base.zig");
const colour_r = @import("raster/colour.zig");

pub const RasterizeError = error{
    OutOfMemory,
    LatticeAllocFailed,
};

pub const LabelPlan = labels_r.LabelPlan;
pub const LabelOmission = labels_r.Omission;
pub const EndDefect = labels_r.EndDefect;

pub const RasterReport = struct {
    lattice: lattice.Lattice,
    edge_cells_lost: u32 = 0,
    heads_lost: u32 = 0,
    labels_dropped: u32 = 0,
    labels_displaced: u32 = 0,
    label_plan: labels_r.LabelPlan = .{},
    crossings: crossings_r.CrossingCounts = .{},
    arrow_base: arrow_base_r.ArrowBaseCounts = .{},
};

pub const Inked = struct {
    cells_lost: u32,
    heads_lost: u32,
    crossings: crossings_r.CrossingCounts,
};

pub fn ink(allocator: std.mem.Allocator, lat: *lattice.Lattice, s: sketch.Sketch, subgraph_edges: prim.SubgraphEdges) error{OutOfMemory}!Inked {
    _ = try clusters_r.rasterizeClusters(allocator, lat, s);
    _ = nodes_r.rasterizeNodes(lat, s);
    const rail_cells_lost = rails_r.rasterizeRails(lat, s);
    const edge_report = edges_r.rasterizeEdges(lat, s, subgraph_edges);
    return .{ .cells_lost = edge_report.cells_lost + rail_cells_lost, .heads_lost = edge_report.heads_lost, .crossings = edge_report.crossings };
}

pub fn rasterize(
    allocator: std.mem.Allocator,
    s: sketch.Sketch,
    subgraph_edges: prim.SubgraphEdges,
) RasterizeError!RasterReport {
    const w = s.bbox.w;
    const h = s.bbox.h;

    if (w == 0 or h == 0) {
        return .{ .lattice = .{ .width = 0, .height = 0, .cells = &[_]lattice.Cell{} } };
    }

    const cells = allocator.alloc(lattice.Cell, @as(usize, w) * @as(usize, h)) catch {
        return error.LatticeAllocFailed;
    };
    for (cells) |*c| c.* = lattice.Cell.empty;

    const pal = try colour_r.palette(allocator, s);
    var lat: lattice.Lattice = .{
        .width = w,
        .height = h,
        .cells = cells,
        .palette = pal,
        .edge_colours = try colour_r.edgeColours(allocator, pal, s),
    };

    const inked = try ink(allocator, &lat, s, subgraph_edges);
    reconcile.reconcileNeighbours(&lat);
    const label_plan = try labels_r.rasterizeLabels(allocator, &lat, s);

    return .{
        .lattice = lat,
        .edge_cells_lost = inked.cells_lost,
        .heads_lost = inked.heads_lost,
        .labels_dropped = label_plan.dropped(),
        .labels_displaced = label_plan.displaced(),
        .label_plan = label_plan,
        .crossings = inked.crossings,
        .arrow_base = arrow_base_r.validateShared(&lat, s.sharing),
    };
}

test {
    _ = @import("raster_test.zig");
}
