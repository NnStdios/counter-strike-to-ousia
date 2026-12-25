//! GoldSrc's textures, as `.wad` files and maps hold them: up to 256 colours
//! and an 8 bit index a texel, with three smaller copies.

const std = @import("std");
const brightness = @import("brightness.zig");

pub const Error = error{BadTexture};

const Header = extern struct { name: [16]u8, width: u32, height: u32, copies: [4]u32 };

const color_count = 256;
/// The palette entry left out of textures whose name starts with `{`.
const see_through_index = 255;
const size_max = 4096;

pub const Info = struct {
    /// Borrowed from the texture's bytes.
    name: []const u8,
    width: u32,
    height: u32,
    /// Whether its texels are here; if not, they are in a `.wad` file.
    has_texels: bool,
};

pub const Image = struct {
    width: u32,
    height: u32,
    /// sRGB and alpha, as the game shows it at its default settings.
    texels: [][4]u8,
};

pub fn info(bytes: []const u8) Error!Info {
    if (bytes.len < @sizeOf(Header)) return error.BadTexture;
    const header: *align(1) const Header = @ptrCast(bytes.ptr);
    if (header.width == 0 or header.height == 0 or header.width > size_max or header.height > size_max) return error.BadTexture;
    return .{
        .name = std.mem.sliceTo(bytes[0..16], 0),
        .width = header.width,
        .height = header.height,
        .has_texels = header.copies[0] != 0,
    };
}

/// Whether textures of this name have holes.
pub fn hasHoles(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "{");
}

/// The largest copy of the texture in `bytes`. Its texels are owned by the caller.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) (Error || error{OutOfMemory})!Image {
    const about = try info(bytes);
    if (!about.has_texels) return error.BadTexture;
    const header: *align(1) const Header = @ptrCast(bytes.ptr);
    const count = @as(usize, about.width) * about.height;
    const indices = try part(bytes, header.copies[0], count);
    // The palette follows the smallest copy, after its size in 2 bytes.
    const smallest = @as(u64, about.width / 8) * (about.height / 8);
    const palette = std.mem.bytesAsSlice([3]u8, try part(bytes, header.copies[3] + smallest + 2, color_count * 3));

    const holes = hasHoles(about.name);
    const texels = try allocator.alloc([4]u8, count);
    // Holes take the average colour, so none bleeds in where the texture is filtered.
    const hole = averageColor(palette, indices);
    for (texels, indices) |*texel, index| {
        const is_hole = holes and index == see_through_index;
        const color = if (is_hole) hole else palette[index];
        for (texel[0..3], color) |*out, c| out.* = brightness.texture[c];
        texel[3] = if (is_hole) 0 else 255;
    }
    return .{ .width = about.width, .height = about.height, .texels = texels };
}

/// Of the texels that are no holes.
fn averageColor(palette: []const [3]u8, indices: []const u8) [3]u8 {
    var sum: [3]u64 = @splat(0);
    var count: u64 = 0;
    for (indices) |index| {
        if (index == see_through_index) continue;
        for (&sum, palette[index]) |*total, c| total.* += c;
        count += 1;
    }
    var average: [3]u8 = @splat(0);
    if (count > 0) for (&average, sum) |*out, total| {
        out.* = @intCast(total / count);
    };
    return average;
}

fn part(bytes: []const u8, offset: u64, len: u64) Error![]const u8 {
    if (offset + len > bytes.len) return error.BadTexture;
    return bytes[@intCast(offset)..][0..@intCast(len)];
}

const testing = std.testing;
const test_map = @import("test_map.zig");

test "a texture's holes are see-through and take the colour around them" {
    const bytes = try test_map.texture(testing.allocator, "{fence", 16, 8);
    defer testing.allocator.free(bytes);
    const image = try decode(testing.allocator, bytes);
    defer testing.allocator.free(image.texels);
    try testing.expectEqual(16 * 8, image.texels.len);
    const solid = image.texels[0];
    try testing.expectEqual(255, solid[3]);
    try testing.expectEqual([4]u8{ solid[0], solid[1], solid[2], 0 }, image.texels[test_map.hole_texel]);
}

test "a texture cut short is refused" {
    const bytes = try test_map.texture(testing.allocator, "wall", 16, 8);
    defer testing.allocator.free(bytes);
    for (0..bytes.len) |len| try testing.expectError(error.BadTexture, decode(testing.allocator, bytes[0..len]));
}
