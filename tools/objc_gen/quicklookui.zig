//! What `zig build generate` wraps from QuickLookUI. The result is
//! `src/quicklookui/generated.zig`.
//!
//! The panel that shows a file without opening it, and what feeds it. Its superclass, and what its
//! delegate is told of, are AppKit's, from AppKit's own generated file.

pub const framework = "QuickLookUI";
pub const imports = [_][]const u8{"QuickLookUI/QuickLookUI.h"};
pub const prefixes = [_][]const u8{"QL"};
/// The frameworks whose `extern` constants and C functions are generated.
pub const frameworks = [_][]const u8{"QuickLookUI"};

pub const classes = [_][]const u8{
    "QLPreviewPanel",
};

/// Protocols whose methods go to every listed class that adopts them. Listed, not taken whole,
/// because some are of no use here (`NSCoding`) and some are huge (`NSAccessibility`). List only
/// ones whose methods are required: an optional one may not be there to call.
pub const adopted = [_][]const u8{};

pub const enums = [_][]const u8{};

pub const structs = [_][]const u8{};

/// Protocols, emitted with their method signatures so that an `objc.Subclass` adopting one has
/// its methods checked against them.
pub const protocols = [_][]const u8{
    "QLPreviewPanelDataSource",
    "QLPreviewPanelDelegate",
    "QLPreviewItem",
};

/// Typedefs of integers whose values are `static` constants, not an enum, such as
/// `NSModalResponse`. Each is generated as an enum of those constants.
pub const integers = [_][]const u8{};

/// Typedefs of `NSString *` whose values are constants, such as `NSAccessibilityRole`: the typedef,
/// and what each constant's name has before and after its own part. Each is generated as a type of
/// its own, with a function for each constant.
pub const strings = [_][3][]const u8{};

/// Classes that another manifest generates, and how to spell their wrappers in this one's file.
pub const external = [_][2][]const u8{
    .{ "NSPanel", "app_kit.Panel" },
    .{ "NSEvent", "app_kit.Event" },
    .{ "NSScreen", "app_kit.Screen" },
    .{ "NSWindowDelegate", "app_kit.WindowDelegate" },
};

/// Categories of listed classes whose own names no prefix covers, which clang has to be asked for.
pub const categories = [_][]const u8{};
