//! The sky of a GoldSrc map: six pictures on the sides of a cube, made into
//! the one image all round that Ousia draws.

const std = @import("std");
const brightness = @import("brightness.zig");
const Entity = @import("entities.zig").Entity;
const Picture = @import("tga.zig").Picture;

/// The sky of maps that name none.
const default_name = "desert";

/// The sides of the cube, in the order of `side_suffixes`: right, back, left, front, up, down.
pub const Sides = [6]Picture;
/// Ends the name of each side's picture.
pub const side_suffixes = [6][]const u8{ "rt", "bk", "lf", "ft", "up", "dn" };

/// The widest image made.
const width_max = 4096;

/// The name of the sky that the map whose first entity is `world` has, in
/// lower case, as the game does not tell cases apart. Owned by the caller.
pub fn nameOf(allocator: std.mem.Allocator, world: Entity) error{OutOfMemory}![]u8 {
    const name = std.mem.trim(u8, world.get("skyname") orelse "", " ");
    return std.ascii.allocLowerString(allocator, if (name.len > 0) name else default_name);
}

/// The image all round, as a Radiance file. Owned by the caller.
pub fn panorama(allocator: std.mem.Allocator, sides: Sides) error{OutOfMemory}![]u8 {
    var side_width: u32 = 0;
    for (sides) |side| side_width = @max(side_width, side.width);
    // Twice as fine as a side is in its middle, as it is that much finer in its corners.
    const width = @min(8 * side_width, width_max);
    const height = width / 2;
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const row = try allocator.alloc([4]u8, width);
    defer allocator.free(row);
    write(&out.writer, sides, width, height, row) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn write(out: *std.Io.Writer, sides: Sides, width: u32, height: u32, row: [][4]u8) std.Io.Writer.Error!void {
    try out.print("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y {d} +X {d}\n", .{ height, width });
    for (0..height) |y| {
        const down = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(height)) * std.math.pi;
        for (row, 0..) |*texel, x| {
            const around = ((@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(width)) - 0.5) * 2 * std.math.pi;
            // Ousia's middle column is GoldSrc's -Y, and its right side -X.
            texel.* = rgbe(look(sides, .{ -@sin(down) * @sin(around), -@sin(down) * @cos(around), @cos(down) }));
        }
        try writeRow(out, row);
    }
}

/// The light from the way `to`, in GoldSrc's axes.
fn look(sides: Sides, to: [3]f32) [3]f32 {
    const x, const y, const z = to;
    const far = @max(@abs(x), @abs(y), @abs(z));
    const side: usize, const right: f32, const up: f32 = if (@abs(z) == far)
        if (z > 0) .{ 4, -y, -x } else .{ 5, -y, x }
    else if (@abs(x) == far)
        if (x > 0) .{ 0, -y, z } else .{ 2, y, z }
    else if (y > 0) .{ 1, x, z } else .{ 3, -x, z };
    return sample(sides[side], (right / far + 1) / 2, (1 - up / far) / 2);
}

/// `picture`'s light at the share `u` of its width and `v` of its height, blended between texels.
fn sample(picture: Picture, u: f32, v: f32) [3]f32 {
    const x = std.math.clamp(u * @as(f32, @floatFromInt(picture.width)) - 0.5, 0, @as(f32, @floatFromInt(picture.width - 1)));
    const y = std.math.clamp(v * @as(f32, @floatFromInt(picture.height)) - 0.5, 0, @as(f32, @floatFromInt(picture.height - 1)));
    const left: u32 = @intFromFloat(x);
    const top: u32 = @intFromFloat(y);
    const across = x - @floor(x);
    const down = y - @floor(y);
    var sum: [3]f32 = @splat(0);
    for ([_]u32{ left, @min(left + 1, picture.width - 1) }, [_]f32{ 1 - across, across }) |column, column_share| {
        for ([_]u32{ top, @min(top + 1, picture.height - 1) }, [_]f32{ 1 - down, down }) |row, row_share| {
            for (&sum, picture.texels[@as(usize, row) * picture.width + column]) |*out, value| out.* += linear[value] * column_share * row_share;
        }
    }
    return sum;
}

/// A picture's value to the light the game shows it as, linear.
const linear: [256]f32 = table: {
    @setEvalBranchQuota(100_000);
    var values: [256]f32 = undefined;
    for (&values, brightness.texture) |*value, shown| {
        const share = @as(f64, shown) / 255;
        value.* = @floatCast(if (share <= 0.04045) share / 12.92 else std.math.pow(f64, (share + 0.055) / 1.055, 2.4));
    }
    break :table values;
};

/// Three channels that share the exponent of the brightest.
fn rgbe(color: [3]f32) [4]u8 {
    const brightest = std.math.frexp(@max(color[0], color[1], color[2]));
    if (brightest.significand == 0) return @splat(0);
    const scale = std.math.ldexp(@as(f32, 256), -brightest.exponent);
    var out: [4]u8 = undefined;
    for (out[0..3], color) |*channel, value| channel.* = @intFromFloat(@min(value * scale, 255));
    out[3] = @intCast(brightest.exponent + 128);
    return out;
}

/// Writes `row` the way every reader takes: channel by channel, in runs, none of them of a repeated byte.
fn writeRow(out: *std.Io.Writer, row: []const [4]u8) std.Io.Writer.Error!void {
    const run_max = 128;
    try out.writeAll(&.{ 2, 2 });
    try out.writeInt(u16, @intCast(row.len), .big);
    for (0..4) |channel| {
        var i: usize = 0;
        while (i < row.len) {
            const len = @min(row.len - i, run_max);
            try out.writeByte(@intCast(len));
            for (row[i..][0..len]) |texel| try out.writeByte(texel[channel]);
            i += len;
        }
    }
}

const testing = std.testing;

/// A side 2 by 2, its texels `first`, and the next three numbers, in reading order.
fn testSide(comptime first: u8) Picture {
    const texels = comptime [4][3]u8{ @splat(first), @splat(first + 1), @splat(first + 2), @splat(first + 3) };
    return .{ .width = 2, .height = 2, .texels = &texels };
}

test "every side is where the game shows it, the right way up" {
    const sides: Sides = .{ testSide(10), testSide(20), testSide(30), testSide(40), testSide(50), testSide(60) };
    // A little up and to the right of each side's middle, as seen from inside, is its second texel.
    for ([_]struct { to: [3]f32, texel: u8 }{
        .{ .to = .{ 1, -0.5, 0.5 }, .texel = 11 }, // east: right is south
        .{ .to = .{ 0.5, 1, 0.5 }, .texel = 21 }, // north: right is east
        .{ .to = .{ -1, 0.5, 0.5 }, .texel = 31 },
        .{ .to = .{ -0.5, -1, 0.5 }, .texel = 41 },
        // Up and down join the right side's top and bottom.
        .{ .to = .{ -0.5, -0.5, 1 }, .texel = 51 },
        .{ .to = .{ 0.5, -0.5, -1 }, .texel = 61 },
    }) |case| try testing.expectApproxEqAbs(linear[case.texel], look(sides, case.to)[0], 1e-7);
}

test "light survives being written, but for rounding" {
    try testing.expectEqual([4]u8{ 0, 0, 0, 0 }, rgbe(@splat(0)));
    for ([_][3]f32{ .{ 1, 0.5, 0 }, .{ 0.003, 0.002, 0.001 }, .{ 0.999, 0.999, 0.25 } }) |color| {
        const written = rgbe(color);
        const scale = std.math.ldexp(@as(f32, 1), @as(i32, written[3]) - 128 - 8);
        for (color, written[0..3]) |want, got| try testing.expectApproxEqAbs(want, @as(f32, @floatFromInt(got)) * scale, 1.01 * scale);
    }
}

test "the image has a head and as many bytes a row as it says" {
    const side: Picture = .{ .width = 16, .height = 16, .texels = &@as([256][3]u8, @splat(.{ 9, 8, 7 })) };
    const bytes = try panorama(testing.allocator, @splat(side));
    defer testing.allocator.free(bytes);
    const head = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 64 +X 128\n";
    try testing.expectStringStartsWith(bytes, head);
    try testing.expectEqual(head.len + 64 * (4 + 4 * (1 + 128)), bytes.len);
}
