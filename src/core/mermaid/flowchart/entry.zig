const std = @import("std");
const engine = @import("../engine/render.zig");

pub const parse = @import("parse.zig").parse;
pub const sem_graph = engine.sem_graph;
pub const RenderResult = engine.RenderResult;
pub const RenderOptions = engine.RenderOptions;
pub const renderGraph = engine.renderGraph;

pub fn render(allocator: std.mem.Allocator, source: []const u8, options: RenderOptions) !RenderResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const graph = parse(arena.allocator(), source) catch |err| {
        std.log.warn("mermaid parse failed: {s}", .{@errorName(err)});
        return .{ .output = source, .width = 0, .height = 0, .is_fallback = true, .fallback_reason = "v2 pipeline error: parse" };
    };
    if (graph.skipped_lines > 0) {
        std.log.warn("mermaid parse: skipped {d} unparseable non-edge line(s); rendering the rest", .{graph.skipped_lines});
    }

    var result = try renderGraph(allocator, graph, options);
    if (result.is_fallback) result.output = source;
    return result;
}

test {
    _ = @import("parse.zig");
    _ = engine;
}
