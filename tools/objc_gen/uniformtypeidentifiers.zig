//! What `zig build generate` wraps from UniformTypeIdentifiers. The result
//! is `src/uniformtypeidentifiers/generated.zig`.
//!
//! `UTType` says what kind of thing a file or some data is, and which other
//! kinds that is one of. AppKit's open and save panels take them.

pub const framework = "UniformTypeIdentifiers";
pub const imports = [_][]const u8{"UniformTypeIdentifiers/UniformTypeIdentifiers.h"};
pub const prefixes = [_][]const u8{"UT"};
/// The frameworks whose `extern` constants and C functions are generated.
pub const frameworks = [_][]const u8{"UniformTypeIdentifiers"};

pub const classes = [_][]const u8{
    "UTType",
};

pub const protocols = [_][]const u8{};

/// Protocols whose methods go to every listed class that adopts them. Listed, not taken whole,
/// because some are of no use here (`NSCoding`) and some are huge (`NSAccessibility`). List only
/// ones whose methods are required: an optional one may not be there to call.
pub const adopted = [_][]const u8{};

pub const enums = [_][]const u8{};

pub const structs = [_][]const u8{};

/// Typedefs of integers whose values are `static` constants, not an enum, such as
/// `NSModalResponse`. Each is generated as an enum of those constants.
pub const integers = [_][]const u8{};

/// Typedefs of `NSString *` whose values are constants, such as `NSAccessibilityRole`: the typedef,
/// and what each constant's name has before and after its own part. Each is generated as a type of
/// its own, with a function for each constant.
pub const strings = [_][3][]const u8{};

/// Classes that another manifest generates, and how to spell their wrappers in this one's file.
pub const external = [_][2][]const u8{};

/// Categories of listed classes whose own names no prefix covers, which clang has to be asked for.
pub const categories = [_][]const u8{ "Conformance", "LocalConstants" };
