//! The window list: what windows exist on this machine, who owns them and
//! where they are.
//!
//! In C this is `CGWindowListCopyWindowInfo`, which returns a `CFArray` of
//! `CFDictionary`, each holding `CFNumber`s and `CFString`s under string
//! keys -- so reading a window's width means a dictionary lookup, a type
//! check, an unbox into a `CGRect` via
//! `CGRectMakeWithDictionaryRepresentation`, and a float. Here it is
//! `window.bounds.size.width`.
//!
//! ## Permission
//!
//! Window *titles* need Screen Recording permission on macOS 10.15 and
//! later. Everything else -- the owning application's name, the process ID,
//! the geometry, the layer -- is available without it. A `null` `title` on
//! a window that plainly has one means the permission is missing, not that
//! the window is untitled, and no error is reported for it.
//!
//! `hasScreenCaptureAccess` answers the question directly, and
//! `requestScreenCaptureAccess` prompts -- once, and once only, for the
//! life of a process that has been refused.
//!
//! R5 exception: a function MAY have no assertion, because most of them only convert their
//! arguments and call Apple's API. What comes back is outside data, so it MUST be handled as
//! an error or a null, not asserted. A function with a contract of its own MUST assert it.

const std = @import("std");
const raw = @import("mac_raw");
const errors = @import("../errors.zig");
const cf = @import("../cf.zig");
const geometry = @import("geometry.zig");
const image_mod = @import("image.zig");

const Error = errors.Error;
const CopyError = errors.CopyError;
const Float = geometry.Float;
const Rect = geometry.Rect;
const Image = image_mod.Image;

/// Which windows to list. All false is `kCGWindowListOptionAll`: every
/// window, on screen or not.
pub const ListOptions = packed struct(u32) {
    /// Only windows currently on screen, in front-to-back order.
    on_screen_only: bool = false,
    /// Only the on-screen windows in front of `relative_to`.
    on_screen_above: bool = false,
    /// Only the on-screen windows behind `relative_to`.
    on_screen_below: bool = false,
    /// Include `relative_to` itself in an above or below listing.
    include_relative: bool = false,
    /// Leave out the desktop picture, the icons and the other pieces of
    /// the Finder's desktop. Usually wanted.
    exclude_desktop_elements: bool = false,
    _reserved: u27 = 0,

    /// The windows a person can actually see.
    pub const visible: ListOptions = .{
        .on_screen_only = true,
        .exclude_desktop_elements = true,
    };
};

/// One window, with its CoreFoundation dictionary already unpacked.
pub const Window = struct {
    /// The window's ID, for `relative_to` and for `createImage`.
    id: u32,
    /// The process that owns it.
    owner_pid: i32,
    /// The window's stacking layer. 0 is the ordinary application layer;
    /// higher is closer to the front, and the menu bar and dock are far
    /// above it.
    layer: i32,
    /// Where it is, in the global display space -- origin at the main
    /// display's top left, y downwards.
    bounds: Rect,
    /// 0 for a fully transparent window, 1 for an opaque one.
    alpha: Float,
    is_on_screen: bool,
    /// The owning application's name. Available without any permission.
    owner_name: ?[]const u8,
    /// The window's title. **Null without Screen Recording permission**,
    /// whether or not the window has one.
    title: ?[]const u8,

    /// A picture of this window, as an image the caller owns, at the
    /// window's real pixel size.
    ///
    /// Needs Screen Recording permission -- check `hasScreenCaptureAccess`
    /// first. **Apple marks this obsoleted as of macOS 15**
    /// (`obsoleted=15.0`, "Please use ScreenCaptureKit instead"), which in
    /// C is a hard compile error. Zig's C translator ignores availability
    /// attributes, so this compiles where clang would refuse, and it was
    /// still working on macOS 26.6. There will be no warning on the day it
    /// stops, only a null return.
    pub fn createImage(self: Window) Error!Image {
        const created = raw.CGWindowListCreateImage(
            Rect.nullRect().toRaw(),
            @backingInt(ListOptions{ .include_relative = true }),
            self.id,
            raw.kCGWindowImageDefault,
        );
        return .{ .handle = try errors.checkPtr(created) };
    }
};

/// A snapshot of the window list. The strings inside the windows belong to
/// this list, so `deinit` frees them too.
pub const List = struct {
    windows: []const Window,

    pub fn deinit(self: List, allocator: std.mem.Allocator) void {
        for (self.windows) |window| freeStrings(allocator, window);
        allocator.free(self.windows);
    }
};

/// Whether this process has Screen Recording permission.
///
/// This is what window titles, `Window.createImage` and
/// `Display.createImage` all need, and none of them report its absence as
/// an error -- a missing title is indistinguishable from an untitled
/// window, and a capture comes back null or blank depending on the
/// version. Check here instead of inferring it from a failure.
///
/// The input-monitoring equivalents are `cg.event.hasListenAccess` and
/// `requestListenAccess`.
pub fn hasScreenCaptureAccess() bool {
    return raw.CGPreflightScreenCaptureAccess();
}

/// Asks for Screen Recording permission, showing the system prompt.
///
/// **A process that has been denied once is never prompted again.** Apple's
/// own header says so: after a refusal the only way back is System
/// Settings -> Privacy & Security -> Screen Recording. So a `false` from
/// this is final for the life of the process, and the right response is to
/// tell the user where to go rather than to ask again.
///
/// Returns whether access is granted. Use `hasScreenCaptureAccess` to
/// check without prompting.
pub fn requestScreenCaptureAccess() bool {
    return raw.CGRequestScreenCaptureAccess();
}

/// Every window matching `options`, in front-to-back order.
///
/// `relative_to` is the window the above/below options are measured
/// against, and is ignored otherwise -- pass 0.
// R3 exception: this MAY allocate outside setup, because only the window server knows how many
// windows there are. It MUST use only the allocator it is given, and free on every failure.
pub fn list(
    allocator: std.mem.Allocator,
    options: ListOptions,
    relative_to: u32,
) CopyError!List {
    const info = raw.CGWindowListCopyWindowInfo(@backingInt(options), relative_to);
    const array: cf.Array = .{ .handle = try errors.checkPtr(info) };
    defer array.deinit();

    var windows: std.ArrayList(Window) = .empty;
    // Frees whatever was parsed before the failure, strings included.
    errdefer deinitWindows(allocator, &windows);
    // Room for every entry, so that a parsed window always has a place to go.
    try windows.ensureTotalCapacityPrecise(allocator, array.count());

    var it = array.iterator();
    while (it.next()) |entry| {
        const dictionary = entry.as(cf.Dictionary) orelse continue;
        windows.appendAssumeCapacity(try parse(allocator, dictionary));
    }

    return .{ .windows = try windows.toOwnedSlice(allocator) };
}

// R3 exception: this MAY take an allocator outside setup, because it frees what `list` allocated,
// with the allocator `list` was given. It MUST free nothing else.
fn freeStrings(allocator: std.mem.Allocator, window: Window) void {
    if (window.owner_name) |name| allocator.free(name);
    if (window.title) |name| allocator.free(name);
}

/// Frees a list that is still being built, with the strings in it.
fn deinitWindows(allocator: std.mem.Allocator, windows: *std.ArrayList(Window)) void {
    for (windows.items) |window| freeStrings(allocator, window);
    windows.deinit(allocator);
}

/// An integer entry as a `T`, or 0 when it is missing or does not fit: the
/// dictionary comes from another process, so nothing about it is certain.
fn intOrZero(comptime T: type, dictionary: cf.Dictionary, key: raw.CFStringRef) T {
    const value = dictionary.getInt(key) orelse return 0;
    return std.math.cast(T, value) orelse 0;
}

// R3 exception: this MAY take an allocator outside setup, because it is part of `list`, which
// copies out a result whose length only the system knows. It MUST free on every failure.
fn parse(allocator: std.mem.Allocator, dictionary: cf.Dictionary) CopyError!Window {
    var window: Window = .{
        .id = intOrZero(u32, dictionary, raw.kCGWindowNumber),
        .owner_pid = intOrZero(i32, dictionary, raw.kCGWindowOwnerPID),
        .layer = intOrZero(i32, dictionary, raw.kCGWindowLayer),
        .bounds = .zero,
        .alpha = dictionary.getFloat(raw.kCGWindowAlpha) orelse 1,
        .is_on_screen = dictionary.getBool(raw.kCGWindowIsOnscreen) orelse false,
        .owner_name = null,
        .title = null,
    };

    // The bounds arrive as a nested dictionary of X, Y, Height and Width,
    // and CoreGraphics has a call to turn one back into a rectangle.
    if (dictionary.getAs(cf.Dictionary, raw.kCGWindowBounds)) |bounds_dictionary| {
        var area: raw.CGRect = undefined;
        if (raw.CGRectMakeWithDictionaryRepresentation(bounds_dictionary.toRaw(), &area)) {
            window.bounds = .fromRaw(area);
        }
    }

    window.owner_name = try dictionary.getString(allocator, raw.kCGWindowOwnerName);
    // `title` is still null here, so this frees the owner's name alone.
    errdefer freeStrings(allocator, window);

    window.title = try dictionary.getString(allocator, raw.kCGWindowName);

    return window;
}

test "the window list parses into readable structs" {
    const found = try list(std.testing.allocator, .{}, 0);
    defer found.deinit(std.testing.allocator);

    // A machine with a window server always has something in the list,
    // but a headless one legitimately has nothing.
    if (found.windows.len == 0) return;

    for (found.windows) |window| {
        try std.testing.expect(window.alpha >= 0 and window.alpha <= 1);
        try std.testing.expect(window.bounds.width() >= 0);
        if (window.owner_name) |name| try std.testing.expect(name.len > 0);
    }
}

test "the visible preset is a subset of everything" {
    const everything = try list(std.testing.allocator, .{}, 0);
    defer everything.deinit(std.testing.allocator);

    const visible = try list(std.testing.allocator, .visible, 0);
    defer visible.deinit(std.testing.allocator);

    try std.testing.expect(visible.windows.len <= everything.windows.len);
    for (visible.windows) |window| {
        try std.testing.expect(window.is_on_screen);
    }
}

test "screen capture access can be checked without prompting" {
    // Only the preflight is called here. `requestScreenCaptureAccess`
    // would put a system dialog in front of whoever is running the tests.
    const granted = hasScreenCaptureAccess();

    const found = try list(std.testing.allocator, .visible, 0);
    defer found.deinit(std.testing.allocator);

    if (!granted) {
        // Without the permission no window reports a title, which is the
        // symptom this call exists to explain.
        for (found.windows) |window| try std.testing.expect(window.title == null);
    }
}

test "the list options pack into the word CoreGraphics expects" {
    const all: ListOptions = .{};
    try std.testing.expectEqual(@as(u32, raw.kCGWindowListOptionAll), @backingInt(all));

    const on_screen: ListOptions = .{ .on_screen_only = true };
    try std.testing.expectEqual(
        @as(u32, raw.kCGWindowListOptionOnScreenOnly),
        @backingInt(on_screen),
    );

    try std.testing.expectEqual(
        @as(u32, raw.kCGWindowListOptionOnScreenOnly) |
            @as(u32, raw.kCGWindowListExcludeDesktopElements),
        @backingInt(ListOptions.visible),
    );
}

/// A window's dictionary, as the window server would send it.
fn testWindow(id: i64) !cf.Dictionary {
    const name = try cf.String.init("owner");
    defer name.deinit();
    const title = try cf.String.init("title");
    defer title.deinit();
    const number = try cf.Number.initInt(id);
    defer number.deinit();
    return cf.Dictionary.initFixed(.{
        .{ .key = cf.Type{ .handle = raw.kCGWindowOwnerName.? }, .value = name.asType() },
        .{ .key = cf.Type{ .handle = raw.kCGWindowName.? }, .value = title.asType() },
        .{ .key = cf.Type{ .handle = raw.kCGWindowNumber.? }, .value = number.asType() },
    });
}

fn testParseAndFree(allocator: std.mem.Allocator, dictionary: cf.Dictionary) !void {
    freeStrings(allocator, try parse(allocator, dictionary));
}

test "parsing a window leaks nothing when any allocation fails" {
    const dictionary = try testWindow(7);
    defer dictionary.deinit();
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        testParseAndFree,
        .{dictionary},
    );
}

test "a number that does not fit its field reads as 0 rather than crashing" {
    const dictionary = try testWindow(std.math.maxInt(i64));
    defer dictionary.deinit();
    const window = try parse(std.testing.allocator, dictionary);
    defer freeStrings(std.testing.allocator, window);
    try std.testing.expectEqual(@as(u32, 0), window.id);
    try std.testing.expectEqualStrings("title", window.title.?);
}
