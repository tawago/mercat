const prim = @import("prim");
pub const NodeId = prim.NodeId;
pub const EdgeId = prim.EdgeId;
pub const Dir4 = prim.Dir4;
pub const ArrowKind = prim.ArrowKind;
pub const EdgeKind = prim.EdgeKind;
pub const AttachmentSite = prim.geom.Port;
pub const RailClaimId = u32;
pub const no_rail_claim: RailClaimId = 0;

pub const RailPolarity = enum(u1) {
    out = 0,
    in = 1,

    pub fn pivotEnd(self: RailPolarity) Endpoint {
        return @fromBackingInt(@intCast(@backingInt(self)));
    }
};

pub const Endpoint = enum(u1) {
    source = 0,
    target = 1,

    pub fn index(self: Endpoint) usize {
        return @backingInt(self);
    }

    pub fn opposite(self: Endpoint) Endpoint {
        return @fromBackingInt(@intCast(1 - self.index()));
    }
};

pub const RailClaimMember = struct {
    edge: EdgeId,
    endpoints: [2]?NodeId,
    sites: [2]?AttachmentSite = .{ null, null },
    arrows: [2]ArrowKind,
    stands_for: prim.StandsFor = .arrow_free,
    kind: EdgeKind,
    pivot_end: Endpoint,

    pub fn node(self: RailClaimMember, end: Endpoint) ?NodeId {
        return self.endpoints[end.index()];
    }

    pub fn site(self: RailClaimMember, end: Endpoint) ?AttachmentSite {
        return self.sites[end.index()];
    }

    pub fn arrow(self: RailClaimMember, end: Endpoint) ArrowKind {
        return self.arrows[end.index()];
    }

    fn resolved(self: RailClaimMember, end: Endpoint) bool {
        return self.node(end) != null and self.site(end) != null and self.site(end).?.node == self.node(end).?;
    }
};

pub const RailLicenceMember = RailClaimMember;
pub const RailLicence = struct { id: RailClaimId, polarity: RailPolarity, pivot: NodeId, members: []const RailLicenceMember };
pub const RailClaim = struct { id: RailClaimId, polarity: RailPolarity, members: []const RailClaimMember };

pub const CheckResult = struct {
    valid: bool,
    star_law: struct { wrong_polarity_end: bool, non_blocking_member: bool },
    derived_pivot: ?NodeId,
    derived_pi: ?AttachmentSite = null,
    derived_unresolved_members: u32 = 0,
    record: struct { unresolved: bool } = .{ .unresolved = false },

    pub fn isValid(self: CheckResult) bool {
        return self.valid;
    }
};

pub fn checkLicence(licence: RailLicence) CheckResult {
    return star(licence.id, licence.polarity, licence.pivot, licence.members);
}

// test: "each star-law, decoration, style or record defect invalidates a claim"
pub fn check(claim: RailClaim) CheckResult {
    var out = star(claim.id, claim.polarity, null, claim.members);
    var one_site = claim.members.len != 0;
    for (claim.members) |m| {
        out.derived_unresolved_members += @intFromBool(!m.resolved(.source) or !m.resolved(.target));
        if (m.resolved(m.pivot_end) and out.derived_pi == null) out.derived_pi = m.site(m.pivot_end);
        one_site = one_site and m.resolved(m.pivot_end) and out.derived_pi.?.eql(m.site(m.pivot_end).?);
    }
    if (!one_site) out.derived_pi = null;
    out.record.unresolved = out.derived_unresolved_members != 0;
    out.valid = out.valid and one_site and !out.record.unresolved;
    return out;
}

fn star(id: RailClaimId, polarity: RailPolarity, claimed: ?NodeId, members: []const RailClaimMember) CheckResult {
    var ok = id != no_rail_claim and members.len >= 2;
    var wrong_end = false;
    var any_directional = false;
    var any_non_blocking = false;
    var pivot: ?NodeId = if (members.len == 0) null else members[0].node(members[0].pivot_end);
    for (members, 0..) |m, i| {
        const p = m.node(m.pivot_end);
        const leaf = m.node(m.pivot_end.opposite());
        wrong_end = wrong_end or m.pivot_end != polarity.pivotEnd();
        if (p == null or pivot == null or p.? != pivot.?) pivot = null;
        if (claimed != null and (p == null or p.? != claimed.?)) ok = false;
        any_directional = any_directional or !prim.memberArrowFree(m.arrow(.source), m.arrow(.target), m.stands_for);
        any_non_blocking = any_non_blocking or !prim.memberBlocks(m.arrow(.source), m.arrow(.target), m.stands_for);
        if (m.arrow(m.pivot_end) != members[0].arrow(members[0].pivot_end) or m.kind != members[0].kind or same(p, leaf)) ok = false;
        for (members[0..i]) |prior| {
            const ends = [4]?NodeId{ prior.node(.source), prior.node(.target), m.node(.source), m.node(.target) };
            const twin = (same(ends[0], ends[2]) and same(ends[1], ends[3])) or (same(ends[0], ends[3]) and same(ends[1], ends[2]));
            if (prior.edge == m.edge or same(prior.node(prior.pivot_end.opposite()), leaf) or twin) ok = false;
        }
    }
    const non_blocking = any_directional and any_non_blocking;
    return .{ .valid = ok and !wrong_end and pivot != null and !non_blocking, .star_law = .{ .wrong_polarity_end = wrong_end, .non_blocking_member = non_blocking }, .derived_pivot = pivot };
}

fn same(a: ?NodeId, b: ?NodeId) bool {
    return a != null and b != null and a.? == b.?;
}
