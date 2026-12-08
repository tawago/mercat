const std = @import("std");

pub fn scanImports(
    a: std.mem.Allocator,
    violations: *std.ArrayList([]const u8),
    rel_path: []const u8,
    contents: []const u8,
) !void {
    const needle = "@import(\"";
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, contents, i, needle)) |start| {
        const open = start + needle.len;
        const end = std.mem.indexOfScalarPos(u8, contents, open, '"') orelse break;
        const target = contents[open..end];
        i = end + 1;
        if (checkImport(rel_path, target)) |reason| {
            const msg = try std.fmt.allocPrint(a, "{s}: forbidden import \"{s}\": {s}", .{ rel_path, target, reason });
            try violations.append(a, msg);
        }
    }
}

pub const Rule = union(enum) {
    sem_graph,
    sketch,
    budget,
    recurse,
    layout_zone,
    cluster_zone,
    raster_zone,
    exact: []const u8,

    fn allows(rule: Rule, target: []const u8) bool {
        return switch (rule) {
            .sem_graph => std.mem.endsWith(u8, target, "sem_graph.zig"),
            .sketch => std.mem.endsWith(u8, target, "sketch.zig") or
                std.mem.endsWith(u8, target, "sketch_ports.zig") or
                std.mem.endsWith(u8, target, "sketch_clearance.zig"),
            .budget => std.mem.endsWith(u8, target, "budget.zig"),
            .recurse => std.mem.endsWith(u8, target, "recurse.zig"),
            .layout_zone => std.mem.endsWith(u8, target, "layout.zig") or
                std.mem.startsWith(u8, target, "layout/") or
                (std.mem.startsWith(u8, target, "../layout") and !std.mem.startsWith(u8, target, "../lattice")),
            .cluster_zone => std.mem.startsWith(u8, target, "cluster/") or
                std.mem.startsWith(u8, target, "../cluster/"),
            .raster_zone => std.mem.endsWith(u8, target, "raster.zig") or
                std.mem.startsWith(u8, target, "raster/") or
                std.mem.startsWith(u8, target, "../raster"),
            .exact => |name| std.mem.eql(u8, target, name),
        };
    }
};

pub const file_allowlists = [_]struct {
    name: []const u8,
    allowed: []const Rule,
    reason: []const u8,
}{
    .{
        .name = "ledger/permits.zig",
        .allowed = &.{.sem_graph},
        .reason = "permits may only import std, prim, base/ledger, or sem_graph",
    },
    .{
        .name = "budget.zig",
        .allowed = &.{ .sem_graph, .sketch, .layout_zone, .cluster_zone, .recurse, .{ .exact = "budget_test.zig" } },
        .reason = "budget may only import std, prim, sem_graph, sketch, layout, recurse, cluster, or budget_test",
    },
    .{
        .name = "recurse.zig",
        .allowed = &.{ .sem_graph, .sketch, .layout_zone, .cluster_zone, .{ .exact = "recurse_test.zig" } },
        .reason = "recurse may only import std, prim, sem_graph, sketch, layout, cluster, or recurse_test",
    },
    .{
        .name = "score.zig",
        .allowed = &.{ .sem_graph, .sketch, .{ .exact = "layout/validate.zig" }, .{ .exact = "score_geom.zig" }, .{ .exact = "score_test.zig" } },
        .reason = "score may only import std, prim, sem_graph, sketch, layout/validate.zig, score_geom, or score_test",
    },
    .{
        .name = "score_geom.zig",
        .allowed = &.{.sketch},
        .reason = "score_geom may only import std, prim, or sketch",
    },
    .{
        .name = "sketch_clearance.zig",
        .allowed = &.{ .sketch, .{ .exact = "sketch_clearance_test.zig" } },
        .reason = "sketch_clearance may only import std, prim, sketch, or sketch_clearance_test",
    },
    .{
        .name = "sketch_ports.zig",
        .allowed = &.{ .sketch, .{ .exact = "sketch_ports_test.zig" } },
        .reason = "sketch_ports may only import std, prim, base/ledger, sketch, or sketch_ports_test",
    },
    .{
        .name = "select.zig",
        .allowed = &.{ .sem_graph, .sketch, .budget, .raster_zone, .{ .exact = "score.zig" }, .{ .exact = "motif.zig" }, .{ .exact = "ledger/permits.zig" } },
        .reason = "select may only import std, prim, base/ledger, sem_graph, sketch, budget, score, motif, raster, or ledger/permits",
    },
    .{
        .name = "candidates.zig",
        .allowed = &.{
            .sem_graph,
            .budget,
            .raster_zone,
            .{ .exact = "select.zig" },
            .{ .exact = "paint.zig" },
        },
        .reason = "candidates may only import std, prim, base/*, sem_graph, budget, select, raster, or paint",
    },
};

pub fn isTestFile(basename: []const u8) bool {
    return std.mem.indexOf(u8, basename, "_test") != null;
}

const base_reason = "base/ files may import only std and base/ siblings; types.zig alone may import unicode";

pub fn checkImport(rel_path: []const u8, target: []const u8) ?[]const u8 {
    const sep = std.fs.path.sep;

    if (std.mem.eql(u8, target, "std")) return null;
    if (std.mem.eql(u8, target, "prim")) return null;
    if (std.mem.endsWith(u8, target, "/kit_test.zig")) return null;

    const in_base_dir = std.mem.startsWith(u8, rel_path, "base" ++ &[_]u8{sep});

    if (std.mem.eql(u8, target, "unicode")) {
        if (in_base_dir and !std.mem.eql(u8, rel_path, "base" ++ &[_]u8{sep} ++ "types.zig")) return base_reason;
        return null;
    }

    // Test files sit above the graph (cycles.zig does not count them), so they may import
    // anything in the tree; only the width-authority seal above applies to them.
    if (isTestFile(std.fs.path.basename(rel_path))) return null;

    if (std.mem.indexOf(u8, target, "base/") != null) return null;

    if ((std.mem.eql(u8, rel_path, "layout/fan.zig") or std.mem.eql(u8, rel_path, "layout/bundle_commit.zig")) and
        std.mem.eql(u8, target, "../ledger/permits.zig")) return null;

    // The entry of each root sits on top: engine/render.zig over the pipeline, flowchart/entry.zig over
    // its parser and the engine.
    if (std.mem.eql(u8, rel_path, "entry.zig") or std.mem.eql(u8, rel_path, "render.zig")) return null;

    for (file_allowlists) |fa| {
        if (!std.mem.eql(u8, rel_path, fa.name)) continue;
        for (fa.allowed) |rule| {
            if (rule.allows(target)) return null;
        }
        return fa.reason;
    }

    const in_parse_dir = std.mem.startsWith(u8, rel_path, "parse" ++ &[_]u8{sep});
    const in_layout_dir = std.mem.startsWith(u8, rel_path, "layout" ++ &[_]u8{sep});
    const in_cluster_dir = std.mem.startsWith(u8, rel_path, "cluster" ++ &[_]u8{sep});
    const in_raster_dir = std.mem.startsWith(u8, rel_path, "raster" ++ &[_]u8{sep});
    const in_paint_dir = std.mem.startsWith(u8, rel_path, "paint" ++ &[_]u8{sep});
    const in_motif_dir = std.mem.startsWith(u8, rel_path, "motif" ++ &[_]u8{sep});

    const is_parse_zone = std.mem.eql(u8, rel_path, "parse.zig") or in_parse_dir;
    const is_layout_zone = std.mem.eql(u8, rel_path, "layout.zig") or in_layout_dir;
    const is_cluster_zone = in_cluster_dir;
    const is_raster_zone = std.mem.eql(u8, rel_path, "raster.zig") or in_raster_dir;
    const is_paint_zone = std.mem.eql(u8, rel_path, "paint.zig") or in_paint_dir;
    const is_sem_graph = std.mem.eql(u8, rel_path, "sem_graph.zig");
    const is_sketch = std.mem.eql(u8, rel_path, "sketch.zig");
    const is_lattice = std.mem.eql(u8, rel_path, "lattice.zig");
    if (in_base_dir) {
        if (!std.mem.startsWith(u8, target, "..") and std.mem.endsWith(u8, target, ".zig")) return null;
        return base_reason;
    }

    const tgt_is_sem_graph = Rule.allows(.sem_graph, target);
    const tgt_is_sketch = Rule.allows(.sketch, target);
    const tgt_is_lattice = std.mem.endsWith(u8, target, "lattice.zig");

    if (is_sem_graph or is_sketch or is_lattice) {
        return "IR root file (sem_graph/sketch/lattice) may only import std and prim";
    }

    if (is_parse_zone) {
        if (tgt_is_sem_graph) return null;
        if (std.mem.startsWith(u8, target, "parse/")) return null;
        if (!std.mem.startsWith(u8, target, "..") and std.mem.endsWith(u8, target, ".zig")) return null;
        if (std.mem.eql(u8, target, "../parse.zig")) return null;
        return "parse zone may only import std, prim, sem_graph, or parse-internal files";
    }

    if (is_layout_zone) {
        if (tgt_is_sem_graph) return null;
        if (tgt_is_sketch) return null;
        if (std.mem.startsWith(u8, target, "layout/")) return null;
        if (!std.mem.startsWith(u8, target, "..") and std.mem.endsWith(u8, target, ".zig")) return null;
        if (std.mem.eql(u8, target, "../layout.zig")) return null;
        return "layout zone may only import std, prim, sem_graph, sketch, or layout-internal files";
    }

    if (is_cluster_zone) {
        if (tgt_is_sem_graph) return null;
        if (tgt_is_sketch) return null;
        if (!std.mem.startsWith(u8, target, "..") and std.mem.endsWith(u8, target, ".zig")) return null;
        return "cluster zone may only import std, prim, sem_graph, sketch, or cluster-internal files";
    }

    if (std.mem.eql(u8, rel_path, "motif.zig") or in_motif_dir) {
        if (tgt_is_sem_graph) return null;
        if (std.mem.startsWith(u8, target, "motif/")) return null;
        if (in_motif_dir and !std.mem.startsWith(u8, target, "..") and std.mem.endsWith(u8, target, ".zig")) return null;
        if (std.mem.eql(u8, target, "../motif.zig")) return null;
        return "motif zone may only import std, prim, sem_graph, or motif-internal files";
    }

    if (is_raster_zone) {
        if (tgt_is_sketch) return null;
        if (tgt_is_lattice) return null;
        if (std.mem.startsWith(u8, target, "raster/")) return null;
        if (!std.mem.startsWith(u8, target, "..") and std.mem.endsWith(u8, target, ".zig")) return null;
        return "raster zone may only import std, prim, sketch, lattice, or raster-internal files";
    }

    if (is_paint_zone) {
        if (tgt_is_lattice) return null;
        if (std.mem.startsWith(u8, target, "paint/")) return null;
        if (!std.mem.startsWith(u8, target, "..") and std.mem.endsWith(u8, target, ".zig")) return null;
        return "paint zone may only import std, prim, lattice, or paint-internal files";
    }

    return "file is in no known zone (add a zone allowlist in checkImport)";
}

test "the engine never imports the flowchart parser; the parser reaches the engine only for the Graph" {
    for ([_][]const u8{ "select.zig", "budget.zig", "layout/sizing.zig", "raster/labels.zig", "cluster/split.zig" }) |from| {
        try std.testing.expect(checkImport(from, "../flowchart/parse.zig") != null);
        try std.testing.expect(checkImport(from, "../../flowchart/parse.zig") != null);
    }
    try std.testing.expectEqual(@as(?[]const u8, null), checkImport("parse.zig", "../engine/sem_graph.zig"));
    try std.testing.expectEqual(@as(?[]const u8, null), checkImport("parse/token.zig", "../../engine/sem_graph.zig"));
    try std.testing.expect(checkImport("parse.zig", "../engine/select.zig") != null);
    try std.testing.expectEqual(@as(?[]const u8, null), checkImport("select_test.zig", "../flowchart/parse.zig"));
}

test "the width authority is open to every zone but sealed off base/ except types.zig" {
    try std.testing.expectEqual(@as(?[]const u8, null), checkImport("base/types.zig", "unicode"));
    try std.testing.expectEqual(@as(?[]const u8, null), checkImport("raster/labels_write.zig", "unicode"));
    try std.testing.expectEqual(@as(?[]const u8, null), checkImport("grapheme_width_test.zig", "unicode"));
    try std.testing.expectEqualStrings(base_reason, checkImport("base/lanes.zig", "unicode").?);
    try std.testing.expectEqualStrings(base_reason, checkImport("base/types_test.zig", "unicode").?);
    try std.testing.expectEqualStrings(base_reason, checkImport("base/types.zig", "../lattice.zig").?);
    try std.testing.expectEqual(@as(?[]const u8, null), checkImport("base/types.zig", "types_test.zig"));
}
