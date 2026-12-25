//! Cuts a map's faces, flat and convex, into triangles.

const std = @import("std");

/// A triangle flatter than this, as its area over its longest side squared, is no triangle.
const flat = 1e-4;

/// How to cut a face into triangles that all meet in one point.
pub const Fan = union(enum) {
    /// From one of its corners.
    corner: usize,
    /// From its middle, for faces with corners along their straight edges on
    /// every side: from any corner some triangle would be flat, and leaving
    /// that out shows a crack.
    middle,
};

/// The fan whose thinnest triangle is thickest.
pub fn fan(corners: []const [3]f32) Fan {
    var best: usize = 0;
    var best_thickness: f32 = -1;
    for (0..corners.len) |start| {
        var thinnest = std.math.inf(f32);
        for (1..corners.len - 1) |i| {
            thinnest = @min(thinnest, thickness(corners[start], corners[(start + i) % corners.len], corners[(start + i + 1) % corners.len]));
        }
        if (thinnest > best_thickness) {
            best = start;
            best_thickness = thinnest;
        }
    }
    return if (best_thickness > flat) .{ .corner = best } else .middle;
}

fn thickness(a: [3]f32, b: [3]f32, c: [3]f32) f32 {
    const longest = @max(lengthSq(sub(b, a)), lengthSq(sub(c, b)), lengthSq(sub(a, c)));
    if (longest == 0) return 0;
    return @sqrt(lengthSq(cross(sub(b, a), sub(c, a)))) / longest;
}

/// The middle of `corners`.
pub fn middle(corners: []const [3]f32) [3]f32 {
    var sum: [3]f32 = @splat(0);
    for (corners) |corner| {
        for (&sum, corner) |*total, c| total.* += c;
    }
    for (&sum) |*total| total.* /= @floatFromInt(corners.len);
    return sum;
}

/// Whether `corners` go counter-clockwise seen from where `normal` points.
pub fn isCounterClockwise(corners: []const [3]f32, normal: [3]f32) bool {
    var sum: [3]f32 = @splat(0);
    for (1..corners.len - 1) |i| {
        const area = cross(sub(corners[i], corners[0]), sub(corners[i + 1], corners[0]));
        for (&sum, area) |*total, c| total.* += c;
    }
    return dot(sum, normal) > 0;
}

pub fn dot(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn sub(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn cross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn lengthSq(a: [3]f32) f32 {
    return dot(a, a);
}

const testing = std.testing;

test "corners along straight edges make no flat triangle" {
    // A triangle with two corners on its bottom edge: only its top reaches all of them.
    const split = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 2, 0, 0 }, .{ 3, 0, 0 }, .{ 0, 3, 0 } };
    try testing.expectEqual(Fan{ .corner = 4 }, fan(&split));
    // A square with two on every side has no such corner.
    var square: [12][3]f32 = undefined;
    for (0..3) |i| {
        const t: f32 = @floatFromInt(i);
        square[i] = .{ t, 0, 0 };
        square[3 + i] = .{ 3, t, 0 };
        square[6 + i] = .{ 3 - t, 3, 0 };
        square[9 + i] = .{ 0, 3 - t, 0 };
    }
    try testing.expectEqual(Fan.middle, fan(&square));
    try testing.expect(isCounterClockwise(&square, .{ 0, 0, 1 }));
    try testing.expect(!isCounterClockwise(&square, .{ 0, 0, -1 }));
}
