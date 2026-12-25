//! Writes PNG images.

const std = @import("std");
const flate = std.compress.flate;

const signature = "\x89PNG\r\n\x1a\n";

/// `texels`, `width` to a row from the top, as a PNG file with `channels`
/// bytes a texel: 3 for RGB, 4 for RGBA. Owned by the caller.
pub fn encode(allocator: std.mem.Allocator, comptime channels: u8, texels: []const [channels]u8, width: u32) error{OutOfMemory}![]u8 {
    const height: u32 = @intCast(texels.len / width);
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    encodeTo(allocator, &out.writer, channels, texels, width, height) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn encodeTo(allocator: std.mem.Allocator, out: *std.Io.Writer, comptime channels: u8, texels: []const [channels]u8, width: u32, height: u32) !void {
    const color_type = switch (channels) {
        3 => 2,
        4 => 6,
        else => @compileError("a PNG here is RGB or RGBA"),
    };
    try out.writeAll(signature);
    var header: [13]u8 = @splat(0);
    std.mem.writeInt(u32, header[0..4], width, .big);
    std.mem.writeInt(u32, header[4..8], height, .big);
    header[8] = 8; // bits a channel
    header[9] = color_type;
    try writeChunk(out, "IHDR", &header);

    var data: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    defer data.deinit();
    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);
    var compress: flate.Compress = try .init(&data.writer, window, .zlib, .default);
    for (0..height) |y| {
        try compress.writer.writeByte(0); // the row is stored unfiltered
        try compress.writer.writeAll(std.mem.sliceAsBytes(texels[y * width ..][0..width]));
    }
    try compress.finish();
    try writeChunk(out, "IDAT", data.written());
    try writeChunk(out, "IEND", "");
}

fn writeChunk(out: *std.Io.Writer, kind: *const [4]u8, data: []const u8) !void {
    try out.writeInt(u32, @intCast(data.len), .big);
    try out.writeAll(kind);
    try out.writeAll(data);
    var crc: std.hash.Crc32 = .init();
    crc.update(kind);
    crc.update(data);
    try out.writeInt(u32, crc.final(), .big);
}

const testing = std.testing;

test "an image's rows come back from its compressed data" {
    const texels = [_][3]u8{ .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 7, 8, 9 }, .{ 10, 11, 12 } };
    const bytes = try encode(testing.allocator, 3, &texels, 2);
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings(signature, bytes[0..8]);
    const start = std.mem.find(u8, bytes, "IDAT").? + 4;
    var in: std.Io.Reader = .fixed(bytes[start..]);
    var window: [flate.max_window_len]u8 = undefined;
    var decompress: flate.Decompress = .init(&in, .zlib, &window);
    var rows: [14]u8 = undefined;
    try decompress.reader.readSliceAll(&rows);
    try testing.expectEqualSlices(u8, &.{ 0, 1, 2, 3, 4, 5, 6, 0, 7, 8, 9, 10, 11, 12 }, &rows);
}
