//! Objective-C type encodings, computed from Zig types at compile time.
//!
//! The runtime wants a string describing a method's signature when one is
//! added (`class_addMethod`), an instance variable's type when one is
//! declared, and a block's signature when a block is made. In C these come
//! from `@encode`; here they come from `encode`, which walks the type:
//!
//! | Zig                               | Encoding             |
//! | --------------------------------- | -------------------- |
//! | `void`                            | `v`                  |
//! | `bool` (as `BOOL`)                | `B` arm64, `c` Intel |
//! | `i8` `i16` `i32` `i64`            | `c` `s` `i` `q`      |
//! | `u8` `u16` `u32` `u64`            | `C` `S` `I` `Q`      |
//! | `f32` `f64`                       | `f` `d`              |
//! | `Object`, a wrapper, `Protocol`   | `@`                  |
//! | `Class` / `Sel`                   | `#` / `:`            |
//! | a block                           | `@?`                 |
//! | `[*:0]const u8`                   | `*`                  |
//! | `*T`                              | `^` then `T`         |
//! | `cg.Rect` and the other geometry  | `{CGRect=...}`       |
//! | an `extern struct`                | `{?=...}`            |
//!
//! A struct can name itself by declaring `pub const objc_encoding`, which
//! is used verbatim; `objc.Range` does, as `{_NSRange=QQ}`. Anything with
//! no encoding at all -- an auto-layout Zig struct kept in an instance
//! variable, say -- is `?`, which the runtime accepts as "unknown".
//!
//! The runtime reads these for introspection, forwarding and
//! `NSInvocation`; it does not use them to call a method. A struct spelled
//! `{?=dd}` instead of `{CGPoint=dd}` still works, it just describes itself
//! less well.
//!
//! R8 exception: this module MAY reflect on types, because an encoding is a description of a
//! type. It MUST run at compile time, and answer `?` for a type that has no encoding.

const std = @import("std");
const raw = @import("mac_raw");
const geometry = @import("../cg/geometry.zig");

const Object = @import("object.zig").Object;
const Class = @import("class.zig").Class;
const Sel = @import("sel.zig").Sel;
const Protocol = @import("protocol.zig").Protocol;
const abi = @import("abi.zig");

/// How deep a type is followed. A struct with a pointer to its own type has
/// no end; past this, a type is `?`, which the runtime accepts as "unknown".
const type_depth_max = 8;

/// The encoding of `T`.
pub fn encode(comptime T: type) [:0]const u8 {
    const encoded = comptime inner(T, 0);
    // The runtime reads it as a C string: a NUL inside would cut it short.
    comptime std.debug.assert(encoded.len > 0);
    comptime std.debug.assert(std.mem.indexOfScalar(u8, encoded, 0) == null);
    return encoded ++ "";
}

/// The encoding of a method implementation `F`, whose first two
/// parameters are the receiver and the selector.
pub fn method(comptime F: type) [:0]const u8 {
    return comptime blk: {
        const info = @typeInfo(F).@"fn";
        std.debug.assert(info.param_types.len >= 2); // The receiver and the selector.
        std.debug.assert(info.param_types[1] == Sel);
        // The receiver: an object, a wrapper of one, or a class for a class method.
        std.debug.assert(abi.isObject(info.param_types[0].?) or info.param_types[0].? == Class);
        var out: []const u8 = inner(info.return_type.?, 0) ++ "@:";
        for (info.param_types[2..]) |P| {
            const piece = inner(P.?, 0);
            std.debug.assert(piece.len > 0);
            out = out ++ piece;
        }
        break :blk out ++ "";
    };
}

/// The encoding of a method taking `Args` and returning `Return`, with
/// the receiver and selector supplied.
pub fn methodFrom(comptime Return: type, comptime Args: []const type) [:0]const u8 {
    return comptime blk: {
        const result = inner(Return, 0);
        std.debug.assert(result.len > 0);
        var out: []const u8 = result ++ "@:";
        for (Args) |A| {
            const piece = inner(A, 0);
            std.debug.assert(piece.len > 0);
            out = out ++ piece;
        }
        break :blk out ++ "";
    };
}

/// The signature of a block taking `Args` and returning `Return`. The
/// block itself is the hidden first argument, spelled `@?`.
pub fn block(comptime Return: type, comptime Args: []const type) [:0]const u8 {
    return comptime blk: {
        const result = inner(Return, 0);
        std.debug.assert(result.len > 0);
        var out: []const u8 = result ++ "@?";
        for (Args) |A| {
            const piece = inner(A, 0);
            std.debug.assert(piece.len > 0);
            out = out ++ piece;
        }
        break :blk out ++ "";
    };
}

/// Whether `T` is a block pointer's pointee: a `Block(...)` or a
/// `BlockRef(...)`.
inline fn isBlock(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(T, "is_objc_block"),
        else => false,
    };
}

// R1 exception: `inner` and `pointerEncoding` MAY call themselves, because a type is made of types
// and an encoding follows them. It is at compile time, and `type_depth_max` MUST bound how deep
// they go.
fn inner(comptime T: type, comptime depth: usize) []const u8 {
    std.debug.assert(depth <= type_depth_max);
    // Neither has a C form: a Zig error cannot reach the runtime, and a function is a pointer.
    std.debug.assert(@typeInfo(T) != .error_union);
    std.debug.assert(@typeInfo(T) != .@"fn");
    if (depth == type_depth_max) return "?";
    if (T == void) return "v";
    if (T == bool) return if (raw.BOOL == bool) "B" else "c";
    if (isBlock(T)) return "@?";
    if (abi.isObject(T) or T == Protocol) return "@";
    if (T == Class) return "#";
    if (T == Sel) return ":";
    if (abi.handleField(T) != null) return "^v";

    if (T == geometry.Point) return "{CGPoint=dd}";
    if (T == geometry.Size) return "{CGSize=dd}";
    if (T == geometry.Vector) return "{CGVector=dd}";
    if (T == geometry.Rect) return "{CGRect={CGPoint=dd}{CGSize=dd}}";
    if (T == geometry.AffineTransform) return "{CGAffineTransform=dddddd}";

    switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => if (@hasDecl(T, "objc_encoding")) return T.objc_encoding,
        else => {},
    }

    return switch (@typeInfo(T)) {
        .int => |int| intEncoding(int),
        .float => |float| switch (float.bits) {
            32 => "f",
            64 => "d",
            80, 128 => "D",
            else => "?",
        },
        .optional => |optional| inner(optional.child, depth + 1),
        .pointer => |pointer| pointerEncoding(pointer, depth),
        .@"enum" => |e| inner(e.tag_type, depth + 1),
        .@"struct" => |s| switch (s.layout) {
            .@"packed" => inner(s.backing_integer.?, depth + 1),
            .@"extern" => blk: {
                var out: []const u8 = "{?=";
                for (s.field_types) |F| out = out ++ inner(F, depth + 1);
                break :blk out ++ "}";
            },
            .auto => "?",
        },
        .@"union" => |u| if (u.layout == .@"extern") blk: {
            var out: []const u8 = "(?=";
            for (u.field_types) |F| out = out ++ inner(F, depth + 1);
            break :blk out ++ ")";
        } else "?",
        .array => |array| std.fmt.comptimePrint(
            "[{d}{s}]",
            .{ array.len, inner(array.child, depth + 1) },
        ),
        else => "?",
    };
}

fn intEncoding(comptime int: std.lang.Type.Int) []const u8 {
    std.debug.assert(int.bits > 0);
    const signed = int.signedness == .signed;
    return switch (int.bits) {
        8 => if (signed) "c" else "C",
        16 => if (signed) "s" else "S",
        32 => if (signed) "i" else "I",
        64 => if (signed) "q" else "Q",
        128 => if (signed) "t" else "T",
        else => "?",
    };
}

// R1 exception: this MAY call `inner`, which calls it, because a pointer's encoding includes its
// pointee's. `type_depth_max` MUST bound how deep they go.
fn pointerEncoding(comptime pointer: std.lang.Type.Pointer, comptime depth: usize) []const u8 {
    std.debug.assert(depth < type_depth_max); // `inner` stops at the limit itself.
    // A slice is two words, which no C type is: it has no encoding.
    std.debug.assert(pointer.size != .slice);
    const C = pointer.child;
    if (isBlock(C)) return "@?";
    if (C == u8 and pointer.size != .one and pointer.sentinel() == 0) return "*";
    if (pointer.size == .c and C == u8) return "*";
    return switch (@typeInfo(C)) {
        .@"fn" => "^?",
        .@"opaque" => "^v",
        else => "^" ++ inner(C, depth + 1),
    };
}

test "scalars" {
    try std.testing.expectEqualStrings("v", encode(void));
    try std.testing.expectEqualStrings("q", encode(i64));
    try std.testing.expectEqualStrings("Q", encode(c_ulong));
    try std.testing.expectEqualStrings("i", encode(c_int));
    try std.testing.expectEqualStrings("d", encode(f64));
    // R9 exception: the test MAY name a C string, because its encoding is what is checked.
    try std.testing.expectEqualStrings("*", encode([*:0]const u8));
    // R9 exception: the test MAY name `void *`, because its encoding is what is checked.
    try std.testing.expectEqualStrings("^v", encode(*anyopaque));
    try std.testing.expectEqualStrings("^i", encode(*i32));
}

test "the runtime's handle types" {
    try std.testing.expectEqualStrings("@", encode(Object));
    try std.testing.expectEqualStrings("@", encode(?Object));
    try std.testing.expectEqualStrings("#", encode(Class));
    try std.testing.expectEqualStrings(":", encode(Sel));
    try std.testing.expectEqualStrings("@", encode(struct { object: Object }));
}

test "structs" {
    try std.testing.expectEqualStrings("{CGRect={CGPoint=dd}{CGSize=dd}}", encode(geometry.Rect));
    try std.testing.expectEqualStrings("{?=iq}", encode(extern struct { a: i32, b: i64 }));
    try std.testing.expectEqualStrings("?", encode(struct { a: i32 }));
    try std.testing.expectEqualStrings("[4d]", encode([4]f64));
}

test "a type that contains itself ends in a question mark" {
    const Node = extern struct { next: ?*@This(), value: i32 };
    const encoded = encode(Node);
    try std.testing.expect(std.mem.startsWith(u8, encoded, "{?=^{?=^"));
    try std.testing.expect(std.mem.indexOf(u8, encoded, "?i}") != null);
    try std.testing.expect(std.mem.endsWith(u8, encoded, "i}i}"));

    const Link = extern struct { next: ?*@This(), previous: ?*@This() };
    try std.testing.expect(std.mem.startsWith(u8, encode(Link), "{?=^{?=^"));
}

test "a method signature puts self and _cmd first" {
    const imp = struct {
        fn f(_: Object, _: Sel, _: i64, _: geometry.Point) bool {
            return true;
        }
    }.f;
    const expected = if (raw.BOOL == bool) "B@:q{CGPoint=dd}" else "c@:q{CGPoint=dd}";
    try std.testing.expectEqualStrings(expected, method(@TypeOf(imp)));
}
