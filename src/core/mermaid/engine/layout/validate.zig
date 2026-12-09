const sketch = @import("../sketch.zig");

pub fn portsOnRules(s: sketch.Sketch) u32 {
    var n: u32 = 0;
    for (s.edges) |edge| for ([2]sketch.Port{ edge.port_from, edge.port_to }) |port| {
        const p = sketch.placementById(s.nodes, port.node) orelse continue;
        if (p.isRule(port.side, port.offset)) n += 1;
    };
    return n;
}

pub fn interiorCrossings(s: sketch.Sketch) u32 {
    var n: u32 = 0;
    for (s.edges) |edge| {
        var legs = sketch.geom.runs(edge.polyline);
        var i: usize = 0;
        while (legs.next()) |leg| : (i += 1) for (s.nodes) |node| {
            if ((i == 0 and node.id == edge.from) or (i + 2 == edge.polyline.len and node.id == edge.to)) continue;
            n += @intFromBool(node.rect.runIntrudes(leg[0], leg[1]));
        };
    }
    for (s.rails) |rail| for (s.nodes) |node| {
        var legs = sketch.geom.runs(rail.stem);
        var i: usize = 0;
        while (legs.next()) |leg| : (i += 1) {
            if (i != 0 or node.id != rail.pivot) n += @intFromBool(node.rect.runIntrudes(leg[0], leg[1]));
        }
        n += @intFromBool(node.rect.runIntrudes(rail.crossbar[0], rail.crossbar[1]));
        for (rail.taps) |tap| {
            if (node.id != tap.node) n += @intFromBool(node.rect.runIntrudes(tap.at, tap.landing));
        }
    };
    return n;
}
