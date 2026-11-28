//! Class diagrams: parse to a schema, build a graph of class boxes, draw it with the flowchart
//! pipeline. Notation not drawn is reported.

const std = @import("std");
const flowchart = @import("../flowchart/entry.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const model = @import("model.zig");

pub fn render(allocator: std.mem.Allocator, source: []const u8, options: flowchart.RenderOptions) !flowchart.RenderResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const aa = arena.allocator();

    const d = try parse.parse(aa, source);
    if (d.unclosed_descr) std.log.warn("mermaid: class diagram accDescr block is not closed; every line after its '{{' is read as its text", .{});
    if (d.classes.items.len == 0) {
        std.log.warn("mermaid: class diagram declares no classes", .{});
        return .{ .output = source, .width = 0, .height = 0, .is_fallback = true };
    }
    try warnUndrawn(aa, &d);

    var result = try flowchart.renderGraph(allocator, try graph.build(aa, &d), options);
    if (result.is_fallback) result.output = source;
    return result;
}

fn warnUndrawn(aa: std.mem.Allocator, d: *const model.Diagram) !void {
    for (d.relations.items) |r| {
        if (r.glued_o) std.log.warn("mermaid: class relation {s} - {s}: the 'o' glued to the line is read as part of the name; write '--o {s}' for aggregation", .{ r.left, r.right, r.right[1..] });
    }
    for (d.notes.items) |n| {
        const target = n.target orelse continue;
        if (graph.anchorOf(d, n) == null) std.log.warn("mermaid: class note for {s}: no class {s}; drawn unattached", .{ target, target });
    }
    const drawn = try graph.drawnNamespaces(aa, d);
    for (drawn, d.namespaces.items) |id, ns| if (id == null) std.log.warn("mermaid: class namespace {s} holds no class and no note; not drawn", .{ns.name});
    if (d.styling_ignored > 0) std.log.warn("mermaid: class diagram styling is not drawn ({d} statement(s))", .{d.styling_ignored});
    if (d.unclosed) |id| std.log.warn("mermaid: class {s} body is not closed; every line after its '{{' is drawn as its features", .{id});
    if (d.skipped > 0) std.log.warn("mermaid: class diagram: skipped {d} unparseable line(s)", .{d.skipped});
}

test {
    _ = @import("relation_test.zig");
    _ = @import("parse_test.zig");
    _ = @import("graph_test.zig");
    _ = @import("render_test.zig");
    _ = @import("ink_test.zig");
    _ = @import("share_test.zig");
    _ = @import("namespace_test.zig");
    _ = @import("end_label_test.zig");
    _ = @import("trace_test.zig");
}
