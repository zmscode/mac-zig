//! The pointer casts every C callback and CoreFoundation handle needs, in
//! one place, so that the rest of the package does not write its own.
//!
//! - `Erased` and `Context`: C's `void *`, named, for the handlers that carry one.
//! - `erase` and `restore`: a typed context through C's `void *`, and back.
//! - `retain`: `CFRetain`, which forgets the type, with the type kept.
//! - `retainCount`: `CFGetRetainCount`, for tests.
//! - `cArray`: a slice of this package's structs as the C array they match.
//! - `bytes`: memory a framework describes as a base address and a length.
//! - `itemsAt`: the same, as a slice of anything.
//! - `hasHandler` and `requireHandler`: which handlers a caller's struct declares.
//!
//! R8 exception: these functions MAY take `anytype` and reflect on it, because a
//! context or a handle can be any pointer type. Each one MUST call `checkPointer` on what it is
//! given, so that anything but a pointer to one item fails to compile.

const std = @import("std");
const raw = @import("mac_raw");

/// Fails compilation unless `Pointer` points at a single item: what
/// survives a trip through `void *` and lives until a callback runs.
pub fn checkPointer(comptime Pointer: type) void {
    const ok = switch (@typeInfo(Pointer)) {
        .pointer => |p| p.size == .one,
        else => false,
    };
    if (!ok) @compileError("expected a pointer to one item, such as a callback's context, " ++
        "which has to live until the callback runs; found " ++ @typeName(Pointer));
}

// R9 exception: a callback's context MAY be untyped, because C carries it as `void *` and the
// caller's state can be any type. It MUST be made by `erase` and read only by `restore`.
/// A typed context with its type forgotten, as C carries it.
pub const Erased = *anyopaque;

/// The context a handler is given: `Erased`, or null before one is set.
pub const Context = ?Erased;

/// Whether `Handlers` declares the handler `name`: how a caller leaves an optional one out.
pub fn hasHandler(comptime Handlers: type, comptime name: []const u8) bool {
    comptime std.debug.assert(name.len > 0);
    comptime std.debug.assert(@typeInfo(Handlers) == .@"struct");
    return @hasDecl(Handlers, name);
}

/// Fails compilation unless `Handlers` declares `name`, a handler that cannot be left out.
/// `signature` is how the error message spells it, such as `draw(context, Frame)`.
pub fn requireHandler(
    comptime Handlers: type,
    comptime name: []const u8,
    comptime signature: []const u8,
) void {
    comptime std.debug.assert(std.mem.startsWith(u8, signature, name));
    comptime std.debug.assert(@typeInfo(Handlers) == .@"struct");
    if (!@hasDecl(Handlers, name)) {
        @compileError(@typeName(Handlers) ++ " needs a " ++ signature ++ " function");
    }
}

/// `context` as the `void *` a C API carries for its callback.
pub fn erase(context: anytype) Erased {
    comptime checkPointer(@TypeOf(context));
    // R9 exception: this MAY forget the type and the const, because C carries a context as
    // `void *`. The result MUST be read only by `restore`, with this same pointer type.
    const erased: Erased = @ptrCast(@constCast(context));
    std.debug.assert(restore(@TypeOf(context), erased) == context);
    return erased;
}

/// The typed context behind a `void *` made by `erase`.
pub fn restore(comptime Typed: type, pointer: Context) Typed {
    comptime checkPointer(Typed);
    std.debug.assert(pointer != null);
    const Child = @typeInfo(Typed).pointer.child;
    if (@typeInfo(Child) != .@"opaque") {
        // R9 exception: this MAY read the address, to check it is aligned for `Child`.
        std.debug.assert(std.mem.isAligned(@intFromPtr(pointer.?), @alignOf(Child)));
    }
    // R9 exception: this MAY cast a `void *`, because that is how C hands a context back.
    // `Typed` MUST be the pointer type that was given to `erase`.
    return @ptrCast(@alignCast(pointer.?));
}

/// `CFRetain`, answering the same handle as the type it went in as.
pub fn retain(handle: anytype) @TypeOf(handle) {
    comptime checkPointer(@TypeOf(handle));
    const retained = raw.CFRetain(handle);
    // R9 exception: this MAY compare as `const void *`, because that is what `CFRetain` answers.
    std.debug.assert(retained == @as(?*const anyopaque, handle));
    std.debug.assert(raw.CFGetRetainCount(handle) > 1);
    return handle;
}

/// How many references there are to a CoreFoundation handle, for a test that looks for leaks.
pub fn retainCount(handle: anytype) usize {
    comptime checkPointer(@TypeOf(handle));
    const count = raw.CFGetRetainCount(handle);
    std.debug.assert(count > 0); // The caller has one.
    return @intCast(count);
}

/// `items` as the C array of `C` they match, for a call that only reads it.
// R9 exception: this MAY answer a C pointer, because it is the argument of a C call that takes
// the count apart. The caller MUST pass `items.len` with it.
pub fn cArray(comptime C: type, comptime T: type, items: []const T) [*c]const C {
    comptime {
        std.debug.assert(@typeInfo(T).@"struct".layout == .@"extern");
        std.debug.assert(@sizeOf(T) == @sizeOf(C));
        std.debug.assert(@alignOf(T) == @alignOf(C));
    }
    // R9 exception: this MAY read a `T` as a `C`, because the package's structs stand in for the
    // C ones. `T` MUST declare the fields of `C`, in the same order.
    return @ptrCast(items.ptr);
}

/// The `len` bytes at `base`.
// R9 exception: `base` MAY be untyped, because a framework describes mapped memory as an address
// and a length.
pub fn bytes(base: *anyopaque, len: usize) []u8 {
    std.debug.assert(len > 0);
    // No mapping is larger than the address space's signed half.
    std.debug.assert(len <= std.math.maxInt(isize));
    // R9 exception: this MAY use a many-item pointer, because a framework gives an address and a
    // length apart. `len` MUST be what that framework says is mapped at `base`.
    const first: [*]u8 = @ptrCast(base);
    return first[0..len];
}

/// The `count` items at `base`, or null when `base` is not aligned for one.
// R9 exception: `base` MAY be untyped, because a framework describes mapped memory as an address
// and a length.
pub fn itemsAt(comptime T: type, base: *anyopaque, count: usize) ?[]T {
    comptime std.debug.assert(@sizeOf(T) > 0);
    // Zig may put the fields of any other struct in an order of its own.
    comptime std.debug.assert(@typeInfo(T) != .@"struct" or @typeInfo(T).@"struct".layout != .auto);
    // No mapping is larger than the address space's signed half.
    std.debug.assert(count <= std.math.maxInt(isize) / @sizeOf(T));
    // R9 exception: this MAY read the address, to check it is aligned for `T`.
    if (!std.mem.isAligned(@intFromPtr(base), @alignOf(T))) return null;
    // R9 exception: this MAY use a many-item pointer, because a framework gives an address and a
    // length apart. That many items MUST fit in what the framework says is mapped at `base`.
    const first: [*]T = @ptrCast(@alignCast(base));
    return first[0..count];
}

test "a context comes back as itself, const or not" {
    var value: u64 = 7;
    try std.testing.expectEqual(&value, restore(*u64, erase(&value)));
    const fixed: *const u64 = &value;
    try std.testing.expectEqual(fixed, restore(*const u64, erase(fixed)));
}

test "retain returns the same handle with one more reference" {
    const created = raw.CFDataCreateMutable(null, 0).?;
    defer raw.CFRelease(created);
    const again = retain(created);
    defer raw.CFRelease(again);
    try std.testing.expectEqual(created, again);
    try std.testing.expectEqual(2, retainCount(created));
}

test "a slice of matching structs reads back through its C type" {
    const Pair = extern struct { a: f64, b: f64 };
    const pairs = [_]Pair{ .{ .a = 1, .b = 2 }, .{ .a = 3, .b = 4 } };
    const points = cArray(raw.CGPoint, Pair, &pairs);
    try std.testing.expectEqual(@as(f64, 3), points[1].x);
    try std.testing.expectEqual(@as(f64, 4), points[1].y);
}

test "bytes covers exactly the length given" {
    var word: u32 = 0;
    const view = bytes(&word, @sizeOf(u32));
    try std.testing.expectEqual(@as(usize, 4), view.len);
    view[0] = 0xFF;
    try std.testing.expect(word != 0);
}

test "items are refused where one would not be aligned" {
    var words = [_]u32{ 1, 2, 3 };
    const view = itemsAt(u32, &words, 2).?; // An array of them is aligned.
    try std.testing.expectEqualSlices(u32, &.{ 1, 2 }, view);
    view[1] = 7;
    try std.testing.expectEqual(7, words[1]);
    const inside = &std.mem.asBytes(&words)[1];
    try std.testing.expectEqual(null, itemsAt(u32, inside, 1));
    try std.testing.expectEqual(3, itemsAt(u8, inside, 3).?.len); // A byte always is.
}
