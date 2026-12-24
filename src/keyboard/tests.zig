//! `keyboard.Layout`, on layouts that are part of macOS, found by their identifiers. The layout
//! that the user has selected is only read.

const std = @import("std");
const cast = @import("../cast.zig");
const keyboard = @import("keyboard.zig");

const Key = keyboard.Key;
const Layout = keyboard.Layout;
const Modifiers = keyboard.Modifiers;

const us = "com.apple.keylayout.US";
const french = "com.apple.keylayout.French";

// Codes of keys, by what is on them on a US keyboard. HIToolbox/Events.h calls them kVK_ANSI_A
// and so on.
const key_a = 0;
const key_e = 14;
const key_left_bracket = 33;
const key_return = 36;
const key_backslash = 42;

const Case = struct {
    code: u16,
    modifiers: Modifiers = .{},
    /// null for a key that types nothing.
    character: ?u21,
    is_dead: bool = false,
};

fn testExpectKeys(identifier: []const u8, cases: []const Case) !void {
    const layout = try Layout.init(identifier) orelse return error.TestLayoutMissing;
    defer layout.deinit();
    for (cases) |case| {
        errdefer std.debug.print("{s}, {any}\n", .{ identifier, case });
        const key = try layout.translate(case.code, case.modifiers);
        if (case.character) |character| {
            try std.testing.expectEqual(character, key.?.character());
            try std.testing.expectEqual(case.is_dead, key.?.is_dead);
        } else {
            try std.testing.expectEqual(null, key);
        }
    }
}

test "a key's character is found from its code and modifiers" {
    try testExpectKeys(us, &.{
        .{ .code = key_a, .character = 'a' },
        .{ .code = key_a, .modifiers = .{ .shift = true }, .character = 'A' },
        .{ .code = key_a, .modifiers = .{ .caps_lock = true }, .character = 'A' },
        .{ .code = key_a, .modifiers = .{ .option = true }, .character = 0xe5 },
        .{ .code = key_a, .modifiers = .{ .command = true }, .character = 'a' },
        .{ .code = key_a, .modifiers = .{ .control = true }, .character = 1 },
        .{ .code = key_return, .character = '\r' },
        .{ .code = key_left_bracket, .character = '[' },
        .{ .code = 127, .character = null },
        .{ .code = 200, .character = null },
        .{ .code = std.math.maxInt(u16), .character = null },
    });
    try testExpectKeys(french, &.{
        .{ .code = key_a, .character = 'q' },
        .{ .code = key_backslash, .modifiers = .{ .shift = true }, .character = 0xa3 },
    });
}

test "a dead key says so, and gives its own character" {
    try testExpectKeys(french, &.{
        .{ .code = key_left_bracket, .character = '^', .is_dead = true },
        .{
            .code = key_left_bracket,
            .modifiers = .{ .shift = true },
            .character = 0xa8,
            .is_dead = true,
        },
        // What a shortcut is pressed with.
        .{
            .code = key_left_bracket,
            .modifiers = .{ .command = true },
            .character = '^',
            .is_dead = true,
        },
        .{ .code = key_backslash, .character = '`', .is_dead = true },
    });
    try testExpectKeys(us, &.{
        .{ .code = key_e, .modifiers = .{ .option = true }, .character = 0xb4, .is_dead = true },
        // The same accent typed at once.
        .{ .code = key_e, .modifiers = .{ .option = true, .shift = true }, .character = 0xb4 },
    });
}

test "a dead key leaves nothing behind for the next" {
    const layout = (try Layout.init(french)).?; // Part of macOS.
    defer layout.deinit();
    for (0..3) |_| {
        const dead = (try layout.translate(key_left_bracket, .{})).?; // It is a dead key.
        try std.testing.expect(dead.is_dead);
        const next = (try layout.translate(key_e, .{})).?; // It is a letter.
        try std.testing.expectEqual('e', next.character()); // And not an ê.
        try std.testing.expect(!next.is_dead);
    }
}

test "a key can type several characters, one outside the BMP, or none of its own" {
    // Shin, with the point that tells it from sin.
    const hebrew = (try Layout.init("com.apple.keylayout.Hebrew")).?; // Part of macOS.
    defer hebrew.deinit();
    const pointed = (try hebrew.translate(key_a, .{ .shift = true })).?; // It is a letter.
    try std.testing.expectEqualSlices(u16, &.{ 0x5e9, 0x5c1 }, pointed.units());
    try std.testing.expectEqual(null, pointed.character());

    try testExpectKeys("com.apple.keylayout.Adlam-QWERTY", &.{
        .{ .code = key_a, .character = 0x1e922 },
    });

    const hexadecimal = (try Layout.init("com.apple.keylayout.UnicodeHexInput")).?; // Likewise.
    defer hexadecimal.deinit();
    const digit = (try hexadecimal.translate(key_a, .{ .option = true })).?; // It waits for more.
    try std.testing.expect(digit.is_dead);
    try std.testing.expectEqual(0, digit.units().len);
    try std.testing.expectEqual(null, digit.character());
}

test "a layout that is missing, or has no Unicode data, is null" {
    try std.testing.expectEqual(null, try Layout.init("com.apple.keylayout.NoSuchLayout"));
    try std.testing.expectEqual(null, try Layout.init(""));
    // An input mode, which is no layout, and so has no data.
    const japanese = "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese";
    try std.testing.expectEqual(null, try Layout.init(japanese));
}

test "the current layout is known from the others" {
    const current = try Layout.initCurrent() orelse return error.TestLayoutMissing;
    defer current.deinit();
    try std.testing.expect(current.isCurrent());
    var others: u32 = 0;
    for ([_][]const u8{ us, french }) |identifier| {
        const layout = (try Layout.init(identifier)).?; // Part of macOS.
        defer layout.deinit();
        if (!layout.isCurrent()) others += 1;
    }
    try std.testing.expect(others >= 1); // The user has one of them at most.
    try std.testing.expect(current.isCurrent()); // Looking at another selects nothing.
}

test "every key of a layout can be asked for, and a layout leaves no reference" {
    const held = (try Layout.init(french)).?; // Part of macOS.
    defer held.deinit();
    const before = cast.retainCount(held.source);
    for (0..5) |_| {
        const layout = (try Layout.init(french)).?; // Likewise.
        defer layout.deinit();
        const same = (try Layout.initCurrent()).?; // The test above has it too.
        same.deinit();
        for (0..128) |code| for (0..32) |bits| {
            const modifiers: Modifiers = @bitCast(@as(u8, @intCast(bits)));
            const key = try layout.translate(@intCast(code), modifiers) orelse continue;
            try std.testing.expect(key.is_dead or key.units().len > 0);
        };
    }
    try std.testing.expectEqual(before, cast.retainCount(held.source));
}
