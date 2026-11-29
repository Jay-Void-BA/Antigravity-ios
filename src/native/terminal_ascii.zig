// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
pub const panic = std.debug.no_panic;

export fn agy_printable_ascii_prefix(ptr: ?[*]const u8, len: usize) usize {
    const bytes = (ptr orelse return 0)[0..len];
    const Vector = @Vector(16, u8);
    const space: Vector = @splat(0x20);
    const tilde: Vector = @splat(0x7e);
    var offset: usize = 0;
    while (len - offset >= 16) {
        const group: Vector = bytes[offset..][0..16].*;
        if (@reduce(.Or, group < space) or @reduce(.Or, group > tilde)) break;
        offset += 16;
    }
    while (offset < len and bytes[offset] >= 0x20 and bytes[offset] <= 0x7e) : (offset += 1) {}
    return offset;
}

// JSONDecoder can defer validation of strings inside a document.
export fn agy_valid_utf8(ptr: ?[*]const u8, len: usize) bool {
    if (len == 0) return true;
    return std.unicode.utf8ValidateSlice((ptr orelse return false)[0..len]);
}

test "prefix ends at the first control byte or UTF-8 byte across vector boundaries" {
    try std.testing.expectEqual(@as(usize, 0), agy_printable_ascii_prefix(null, 0));
    var bytes: [81]u8 = @splat('a');
    for ([_]u8{ 0, 0x1b, 0x7f, 0x80, 0xff }) |stop| {
        for (0..bytes.len) |i| {
            bytes[i] = stop;
            try std.testing.expectEqual(i, agy_printable_ascii_prefix(&bytes, bytes.len));
            bytes[i] = 'a';
        }
    }
    try std.testing.expectEqual(bytes.len, agy_printable_ascii_prefix(&bytes, bytes.len));
}
