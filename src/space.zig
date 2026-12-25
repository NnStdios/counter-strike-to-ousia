//! From GoldSrc's units and axes (Z up, X east, Y north) to glTF's (metres, Y up).

const std = @import("std");

/// One unit. Close to the inch it is said to be, and makes the 32 by 72 unit
/// player 0.8 by 1.8 m, and a gravity of 800 20 m/s^2.
pub const metres_per_unit = 0.025;

/// A position.
pub fn point(units: [3]f32) [3]f32 {
    const turned = direction(units);
    return .{ turned[0] * metres_per_unit, turned[1] * metres_per_unit, turned[2] * metres_per_unit };
}

pub fn direction(v: [3]f32) [3]f32 {
    return .{ v[0], v[2], -v[1] };
}

/// The rotation of an entity turned `yaw` degrees. One not turned at all
/// faces glTF's +Z, as Ousia has them (Blender's -Y); GoldSrc's faces +X.
pub fn facing(yaw_degrees: f32) [4]f32 {
    const half = std.math.degreesToRadians(yaw_degrees + 90) / 2;
    return .{ 0, @sin(half), 0, @cos(half) };
}

/// The rotation that points a light, which shines down -Z, along `to`, a
/// direction of length 1 in glTF's axes.
pub fn shining(to: [3]f32) [4]f32 {
    const w = 1 - to[2];
    if (w < 1e-6) return .{ 0, 1, 0, 0 };
    // cross((0, 0, -1), to), then the half way turn.
    const length = @sqrt(to[1] * to[1] + to[0] * to[0] + w * w);
    return .{ to[1] / length, -to[0] / length, 0, w / length };
}

const testing = std.testing;

fn rotate(q: [4]f32, v: [3]f32) [3]f32 {
    const x, const y, const z, const w = q;
    const t = [3]f32{ 2 * (y * v[2] - z * v[1]), 2 * (z * v[0] - x * v[2]), 2 * (x * v[1] - y * v[0]) };
    return .{
        v[0] + w * t[0] + y * t[2] - z * t[1],
        v[1] + w * t[1] + z * t[0] - x * t[2],
        v[2] + w * t[2] + x * t[1] - y * t[0],
    };
}

test "rotations point where GoldSrc's angles do" {
    for ([_]struct { yaw: f32, to: [3]f32 }{
        .{ .yaw = 0, .to = .{ 1, 0, 0 } },
        .{ .yaw = 90, .to = .{ 0, 1, 0 } },
        .{ .yaw = 180, .to = .{ -1, 0, 0 } },
    }) |case| {
        for (rotate(facing(case.yaw), .{ 0, 0, 1 }), direction(case.to)) |a, b| try testing.expectApproxEqAbs(b, a, 1e-6);
    }
    for ([_][3]f32{ .{ 0, 0, 1 }, .{ 0, 0, -1 }, .{ 0, -1, 0 }, .{ 0.6, 0, 0.8 }, .{ -0.48, -0.6, 0.64 } }) |to| {
        for (rotate(shining(to), .{ 0, 0, -1 }), to) |a, b| try testing.expectApproxEqAbs(b, a, 1e-5);
    }
}
