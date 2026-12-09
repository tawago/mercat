const std = @import("std");
const prim = @import("prim");
const sketch = @import("sketch.zig");
const lattice = @import("lattice.zig");
const boxes = @import("raster/boxes.zig");
const ink_paths = @import("raster/ink_paths.zig");
const labels_r = @import("raster/labels.zig");
const ink_faults = @import("raster/ink_faults.zig");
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
    crossings: ink_paths.CrossingCounts = .{},
    arrow_base: ink_faults.ArrowBaseCounts = .{},
};

pub const Inked = ink_paths.Report;

pub fn ink(allocator: std.mem.Allocator, lat: *lattice.Lattice, s: sketch.Sketch, subgraph_edges: prim.SubgraphEdges) error{OutOfMemory}!Inked {
    try boxes.clusters(allocator, lat, s);
    boxes.nodes(lat, s);
    const rail_cells_lost = ink_paths.rails(lat, s);
    var out = ink_paths.edges(lat, s, subgraph_edges);
    out.cells_lost += rail_cells_lost;
    return out;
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
    ink_paths.reconcile(&lat);
    const label_plan = try labels_r.rasterizeLabels(allocator, &lat, s);

    return .{
        .lattice = lat,
        .edge_cells_lost = inked.cells_lost,
        .heads_lost = inked.heads_lost,
        .labels_dropped = label_plan.dropped(),
        .labels_displaced = label_plan.displaced(),
        .label_plan = label_plan,
        .crossings = inked.crossings,
        .arrow_base = ink_faults.arrowBases(lat, s.sharing),
    };
}

test {
    _ = @import("raster_test.zig");
}
