const prim = @import("prim");
const ledger = @import("../base/ledger.zig");
const sizing = @import("sizing.zig");

pub const FixedSize = sizing.FixedSize;

pub const LayoutOptions = struct {
    bundle_permits: ?*const ledger.BundlePermits = null,
    /// This graph is a part cut from a graph whose plan is flat; it reads that plan by place.
    part_of_flat_plan: bool = false,
    max_width: u32 = 120,
    h_spacing: u32 = 4,
    v_spacing: u32 = 2,
    node_padding: u32 = 1,
    rung: u8 = 0,
    fixed_sizes: []const FixedSize = &.{},
    departures: []const ledger.NodeId = &.{},
    /// Ends of edges that leave this graph's frame: each takes a port of its node on that side.
    crossing_ends: []const CrossingEnd = &.{},
    max_label_width: ?u32 = null,
    is_direction_rotated: bool = false,
    justify: Justify = .center,
    spacing_scale: u8 = 0,
    bridge_build: prim.BridgeBuild = .plain,
    /// Mid labels get room in the gaps. End labels always do, except on a boundary-crossing edge.
    label_room: bool = true,
    /// Edges whose end labels get no room in the gaps: on a boundary-crossing edge, and in gaps
    /// counted in columns, where a short end run then holds its label under its tip.
    room_denied: []const ledger.EdgeId = &.{},
    crossing_room: bool = true,
    back_edge_tracks: BackEdgeTracks = .lower,
    column_gap: ?u32 = null,
};

pub const CrossingEnd = sizing.CrossingEnd;

pub const BackEdgeTracks = enum { lower, split, zigzag };

pub const Justify = enum { center, flush_left };
