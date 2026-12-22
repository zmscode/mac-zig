//! [Foundation](https://developer.apple.com/documentation/foundation),
//! wrapped by hand -- reached as `mac.foundation`, under `-Dobjc`.
//!
//! The classes nearly every Objective-C API passes around, as Zig types:
//!
//! | Foundation                            | here                                  |
//! | ------------------------------------- | ------------------------------------- |
//! | `NSString`                            | `String`                              |
//! | `NSNumber`                            | `Number`                              |
//! | `NSData`                              | `Data`                                |
//! | `NSURL`                               | `Url`                                 |
//! | `NSArray` / `NSMutableArray`          | `Array(T)` / `MutableArray(T)`        |
//! | `NSDictionary` / `NSMutableDictionary`| `Dictionary(K, V)` / `MutableDictionary(K, V)` |
//! | `NSError`                             | `ErrorObject`                         |
//!
//! Each is an `extern struct` over one `objc.Object`, so it goes to and
//! from `msgSend` as itself, and the rest of Foundation stays reachable
//! through `.object`.
//!
//! ## What is Zig-shaped here
//!
//! - Slices in, slices out: `String.init("text")`, `Data.bytes()`,
//!   `Array(T).init(&items)`, `toOwnedSlice(allocator)`.
//! - Collections are typed by what they hold, and bounds-checked, so an
//!   index past the end is `null` or an assertion rather than an
//!   Objective-C exception.
//! - An `error:` out-parameter is `error.Failed`, with the `NSError`
//!   handed over through an optional `details` pointer when you want it.
//! - `{f}` prints a `String` or an `ErrorObject`.
//!
//! ## Ownership
//!
//! The rule is the one `cf` uses: **anything from an `init...` is yours
//! to `deinit`**. Everything else a method returns is borrowed or
//! autoreleased, and lives until the enclosing `objc.AutoreleasePool`
//! drains -- `retain` it to keep it longer. `String.literal("...")` is the
//! exception: made once, never freed, like `@"..."`.

pub const String = @import("string.zig").String;
pub const Number = @import("number.zig").Number;
pub const Data = @import("data.zig").Data;
pub const Url = @import("url.zig").Url;
pub const ErrorObject = @import("error_object.zig").ErrorObject;
pub const valueOrError = @import("error_object.zig").valueOrError;
/// Where a wrapped call puts an `NSError *` out-parameter; see
/// `ErrorObject`. For wrapping a generated `...Error` method by hand.
pub const ErrorSlot = @import("error_object.zig").Slot;

/// Text with attributes, such as fonts and colours, for ranges of it.
pub const AttributedString = all.AttributedString;

/// The text of an `NSString` or an `NSAttributedString`, or null of anything
/// else: for the methods that take either as an `id`, such as
/// `insertText:replacementRange:`. Borrowed from `object`.
pub fn textOf(object: objc.Object) ?String {
    if (object.isKindOf(String.class())) return .{ .object = object };
    if (object.isKindOf(AttributedString.class())) return AttributedString.from(object).string();
    return null;
}

/// Foundation's constants and C functions, generated from its headers:
/// `foundation.all.runLoopCommonModes()`, `foundation.all.homeDirectory()`,
/// `foundation.all.stringFromSelector(sel)`.
pub const all = @import("generated.zig");

const objc = @import("../objc/objc.zig");
const collections = @import("collections.zig");
pub const Array = collections.Array;
pub const MutableArray = collections.MutableArray;
pub const Dictionary = collections.Dictionary;
pub const MutableDictionary = collections.MutableDictionary;

/// True when the package was built with `-Dobjc` (the default).
pub const enabled = true;

test {
    _ = @import("string.zig");
    _ = @import("number.zig");
    _ = @import("data.zig");
    _ = @import("url.zig");
    _ = @import("error_object.zig");
    _ = collections;
    _ = @import("generated_tests.zig");
}

test "the text of a string, of an attributed string, and of neither" {
    const std = @import("std");
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const plain = String.literal("caf\u{e9}");
    try std.testing.expect(textOf(plain.object).?.eql(plain));
    const attributed = AttributedString.alloc().initWithString(plain);
    defer attributed.release();
    try std.testing.expect(textOf(attributed.object).?.eql(plain));
    const neither = Array(String).init(&.{plain});
    defer neither.deinit();
    try std.testing.expectEqual(null, textOf(neither.object));
}
