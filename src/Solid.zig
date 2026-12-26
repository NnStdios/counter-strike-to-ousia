//! A convex solid as the planes round it, in units, and what cutting and
//! growing it gives.

const std = @import("std");

const Solid = @This();

pub const Vec = @Vector(3, f64);

/// The solid is where `dot(normal, p) <= distance`; `normal` is of length 1.
pub const Plane = struct {
    normal: Vec,
    distance: f64,

    pub fn flipped(plane: Plane) Plane {
        return .{ .normal = -plane.normal, .distance = -plane.distance };
    }

    /// Of a normal that is only nearly of length 1, as single precision has them.
    pub fn from(normal: Vec, distance: f64) Plane {
        const length = @sqrt(dot(normal, normal));
        return .{ .normal = normal / splat(length), .distance = distance / length };
    }

    fn above(plane: Plane, p: Vec) f64 {
        return dot(plane.normal, p) - plane.distance;
    }
};

pub const Face = struct {
    plane: Plane,
    /// Counter-clockwise seen from outside.
    corners: []const Vec,
};

const Allocator = std.mem.Allocator;

/// Far beyond any map.
const far = 32768.0;
/// Closer than this to a plane is on it.
const on_plane = 1e-4;

faces: []const Face,
low: Vec,
high: Vec,

/// What is inside all of `planes`, or null when that is thinner than `thickness_min`.
pub fn init(arena: Allocator, all_planes: []const Plane, thickness_min: f64) Allocator.Error!?Solid {
    const planes = try distinct(arena, all_planes);
    var faces: std.ArrayList(Face) = .empty;
    var solid: Solid = .{ .faces = &.{}, .low = @splat(far), .high = @splat(-far) };
    for (planes, 0..) |plane, i| {
        const corners = try sideOf(arena, planes, i);
        if (corners.len < 3) continue;
        for (corners) |corner| {
            solid.low = @min(solid.low, corner);
            solid.high = @max(solid.high, corner);
        }
        try faces.append(arena, .{ .plane = plane, .corners = corners });
    }
    solid.faces = faces.items;
    return if (faces.items.len >= 4 and solid.thickness() >= thickness_min) solid else null;
}

/// The box from `low` to `high`.
pub fn box(arena: Allocator, low: Vec, high: Vec) Allocator.Error!Solid {
    return (try init(arena, &boxPlanes(low, high), 0)).?;
}

fn boxPlanes(low: Vec, high: Vec) [6]Plane {
    var planes: [6]Plane = undefined;
    inline for (0..3) |axis| {
        var normal: [3]f64 = @splat(0);
        normal[axis] = 1;
        planes[2 * axis] = .{ .normal = normal, .distance = high[axis] };
        planes[2 * axis + 1] = .{ .normal = -@as(Vec, normal), .distance = -low[axis] };
    }
    return planes;
}

/// `planes` with those that are one but for rounding merged, or each would leave its face to another.
fn distinct(arena: Allocator, planes: []const Plane) Allocator.Error![]const Plane {
    var kept: std.ArrayList(Plane) = try .initCapacity(arena, planes.len);
    for (planes) |plane| {
        const same = for (kept.items) |*other| {
            if (dot(other.normal, plane.normal) > 1 - 1e-9 and @abs(other.distance - plane.distance) < on_plane) break other;
        } else {
            kept.appendAssumeCapacity(plane);
            continue;
        };
        same.distance = @min(same.distance, plane.distance);
    }
    return kept.items;
}

/// The part of plane `index` that lies inside all the others.
fn sideOf(arena: Allocator, planes: []const Plane, index: usize) Allocator.Error![]const Vec {
    const plane = planes[index];
    const upright: Vec = if (@abs(plane.normal[2]) > 0.7) .{ 1, 0, 0 } else .{ 0, 0, 1 };
    const u = normalized(cross(upright, plane.normal));
    const w = cross(plane.normal, u);
    const middle = plane.normal * splat(plane.distance);
    var corners: []const Vec = try arena.dupe(Vec, &.{
        middle - u * splat(far) - w * splat(far),
        middle + u * splat(far) - w * splat(far),
        middle + u * splat(far) + w * splat(far),
        middle - u * splat(far) + w * splat(far),
    });
    for (planes, 0..) |other, i| {
        if (i == index) continue;
        corners = try cut(arena, corners, other);
        if (corners.len < 3) return &.{};
    }
    return corners;
}

/// The part of the polygon `corners` inside `plane`.
fn cut(arena: Allocator, corners: []const Vec, plane: Plane) Allocator.Error![]const Vec {
    const any_out = for (corners) |corner| {
        if (plane.above(corner) > on_plane) break true;
    } else false;
    if (!any_out) return corners;
    var kept: std.ArrayList(Vec) = try .initCapacity(arena, corners.len + 1);
    for (corners, 0..) |corner, i| {
        const next = corners[(i + 1) % corners.len];
        const here = plane.above(corner);
        const there = plane.above(next);
        if (here <= on_plane) try kept.append(arena, corner);
        if ((here > on_plane and there < -on_plane) or (here < -on_plane and there > on_plane)) {
            try kept.append(arena, corner + (next - corner) * splat(here / (here - there)));
        }
    }
    return kept.items;
}

/// How far it reaches in from the face it is flattest under.
fn thickness(solid: Solid) f64 {
    var least: f64 = far;
    for (solid.faces) |face| {
        var deepest: f64 = 0;
        for (solid.faces) |other| for (other.corners) |corner| {
            deepest = @max(deepest, -face.plane.above(corner));
        };
        least = @min(least, deepest);
    }
    return least;
}

/// What of `solid` is inside `planes` too, or null when that is thinner than `thickness_min`.
pub fn inside(solid: Solid, arena: Allocator, planes: []const Plane, thickness_min: f64) Allocator.Error!?Solid {
    const all = try arena.alloc(Plane, solid.faces.len + planes.len);
    for (all[0..solid.faces.len], solid.faces) |*plane, face| plane.* = face.plane;
    @memcpy(all[solid.faces.len..], planes);
    return init(arena, all, thickness_min);
}

/// Adds to `out` what of `solid` is outside `cutter`, in pieces no thinner than `thickness_min`.
pub fn subtract(solid: Solid, arena: Allocator, cutter: []const Plane, thickness_min: f64, out: *std.ArrayList(Solid)) Allocator.Error!void {
    for (cutter) |plane| {
        if (solid.side(plane) == .outside) return out.append(arena, solid);
    }
    if (try solid.inside(arena, cutter, thickness_min) == null) return out.append(arena, solid);
    var rest = solid;
    for (cutter) |plane| {
        if (rest.side(plane) == .inside) continue;
        if (try rest.inside(arena, &.{plane.flipped()}, thickness_min)) |piece| try out.append(arena, piece);
        rest = try rest.inside(arena, &.{plane}, thickness_min) orelse return;
    }
}

/// Where all of `solid` is to `plane`.
fn side(solid: Solid, plane: Plane) enum { inside, outside, both } {
    var any_inside = false;
    var any_outside = false;
    for (solid.faces) |face| for (face.corners) |corner| {
        const above = plane.above(corner);
        any_inside = any_inside or above < -on_plane;
        any_outside = any_outside or above > on_plane;
    };
    return if (!any_inside) .outside else if (!any_outside) .inside else .both;
}

/// A copy owned by `arena`, for one made in another.
pub fn clone(solid: Solid, arena: Allocator) Allocator.Error!Solid {
    const faces = try arena.dupe(Face, solid.faces);
    for (faces) |*face| face.corners = try arena.dupe(Vec, face.corners);
    return .{ .faces = faces, .low = solid.low, .high = solid.high };
}

/// The planes round `solid` swept by a box of `half_extents`.
pub fn grown(solid: Solid, arena: Allocator, half_extents: Vec) Allocator.Error![]const Plane {
    const planes = try arena.alloc(Plane, solid.faces.len + 6);
    for (planes[0..solid.faces.len], solid.faces) |*plane, face| {
        plane.* = .{ .normal = face.plane.normal, .distance = face.plane.distance + dot(@abs(face.plane.normal), half_extents) };
    }
    planes[solid.faces.len..][0..6].* = boxPlanes(solid.low - half_extents, solid.high + half_extents);
    return planes;
}

/// Whether the boxes round `a` and `b`, the second grown by `margin`, meet.
pub fn isNear(a: Solid, b: Solid, margin: Vec) bool {
    return @reduce(.And, a.low < b.high + margin) and @reduce(.And, a.high > b.low - margin);
}

pub fn dot(a: Vec, b: Vec) f64 {
    return @reduce(.Add, a * b);
}

fn cross(a: Vec, b: Vec) Vec {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn normalized(v: Vec) Vec {
    return v / splat(@sqrt(dot(v, v)));
}

fn splat(value: f64) Vec {
    return @splat(value);
}

const testing = std.testing;

test "a box with a hole cut through its middle is four pieces of its size less the hole's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const wall = try box(arena.allocator(), .{ 0, 0, 0 }, .{ 100, 10, 100 });
    const hole = try box(arena.allocator(), .{ 40, -5, 40 }, .{ 60, 15, 60 });
    var pieces: std.ArrayList(Solid) = .empty;
    var planes: [6]Plane = undefined;
    for (&planes, hole.faces) |*plane, face| plane.* = face.plane;
    try wall.subtract(arena.allocator(), &planes, 0.1, &pieces);
    try testing.expectEqual(4, pieces.items.len);
    var volume: f64 = 0;
    for (pieces.items) |piece| volume += @reduce(.Mul, piece.high - piece.low);
    try testing.expectApproxEqAbs(100 * 100 * 10 - 20 * 20 * 10, volume, 1e-3);

    // What only touches is left whole.
    pieces.clearRetainingCapacity();
    const beside = try box(arena.allocator(), .{ 100, 0, 0 }, .{ 120, 10, 100 });
    for (&planes, beside.faces) |*plane, face| plane.* = face.plane;
    try wall.subtract(arena.allocator(), &planes, 0.1, &pieces);
    try testing.expectEqual(1, pieces.items.len);
}

test "a wedge grows by a box's reach along each of its sides" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const slope = 1.0 / @sqrt(2.0);
    const planes = boxPlanes(.{ 0, 0, 0 }, .{ 50, 50, 50 }) ++ [_]Plane{.{ .normal = .{ slope, 0, slope }, .distance = 50 * slope }};
    const wedge = (try init(arena.allocator(), &planes, 0)).?;
    try testing.expectEqual(5, wedge.faces.len);
    const bigger = (try init(arena.allocator(), try wedge.grown(arena.allocator(), .{ 16, 16, 18 }), 0)).?;
    try testing.expectEqual(Vec{ -16, -16, -18 }, bigger.low);
    try testing.expectEqual(Vec{ 66, 66, 68 }, bigger.high);
    try testing.expect(try bigger.inside(arena.allocator(), &.{.{ .normal = .{ -slope, 0, -slope }, .distance = -(50 + 33.9) * slope }}, 0.01) != null);
    try testing.expectEqual(null, try bigger.inside(arena.allocator(), &.{.{ .normal = .{ -slope, 0, -slope }, .distance = -(50 + 34.1) * slope }}, 0.01));
}
