//! A GoldSrc texture file (`.wad`, `WAD3`).

const std = @import("std");

const Wad = @This();

pub const Error = error{BadWad};

const Header = extern struct { magic: [4]u8, entry_count: u32, entries_offset: u32 };

const Entry = extern struct { offset: u32, stored_len: u32, len: u32, kind: u8, compression: u8, padding: [2]u8, name: [16]u8 };

/// The kind of entry that is a texture for maps.
const texture_kind = 0x43;

bytes: []const u8,
entries: []align(1) const Entry,

/// Reads the file in `bytes`, which it borrows.
pub fn parse(bytes: []const u8) Error!Wad {
    if (bytes.len < @sizeOf(Header)) return error.BadWad;
    const header: *align(1) const Header = @ptrCast(bytes.ptr);
    if (!std.mem.eql(u8, &header.magic, "WAD3")) return error.BadWad;
    const len = @as(u64, header.entry_count) * @sizeOf(Entry);
    if (header.entries_offset + len > bytes.len) return error.BadWad;
    return .{ .bytes = bytes, .entries = std.mem.bytesAsSlice(Entry, bytes[header.entries_offset..][0..@intCast(len)]) };
}

/// The texture of that name, in the layout of `miptex.zig`; case does not matter.
pub fn find(wad: Wad, name: []const u8) ?[]const u8 {
    for (wad.entries) |entry| {
        if (entry.kind != texture_kind or entry.compression != 0) continue;
        if (!std.ascii.eqlIgnoreCase(std.mem.sliceTo(&entry.name, 0), name)) continue;
        if (@as(u64, entry.offset) + entry.stored_len > wad.bytes.len) return null;
        return wad.bytes[entry.offset..][0..entry.stored_len];
    }
    return null;
}

const testing = std.testing;

test "a texture is found whatever the case of its name" {
    const header: Header = .{ .magic = "WAD3".*, .entry_count = 1, .entries_offset = @sizeOf(Header) + 4 };
    var entry: Entry = .{ .offset = @sizeOf(Header), .stored_len = 4, .len = 4, .kind = texture_kind, .compression = 0, .padding = @splat(0), .name = @splat(0) };
    @memcpy(entry.name[0..4], "Wall");
    const bytes = std.mem.asBytes(&header) ++ "data" ++ std.mem.asBytes(&entry);
    const wad = try parse(bytes);
    try testing.expectEqualStrings("data", wad.find("wALL").?);
    try testing.expectEqual(null, wad.find("wal"));
    try testing.expectError(error.BadWad, parse(bytes[0 .. bytes.len - 1]));
}
