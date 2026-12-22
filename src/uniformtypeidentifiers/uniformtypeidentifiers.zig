//! [UniformTypeIdentifiers](https://developer.apple.com/documentation/uniformtypeidentifiers):
//! what kind of thing a file or some data is, and which wider kinds that is
//! one of -- reached as `mac.uniformtypeidentifiers`, under
//! `-Duniformtypeidentifiers`.
//!
//! ```zig
//! const types = mac.uniformtypeidentifiers;
//! const png = types.Type.typeWithFilenameExtension(.literal("png")).?;
//! png.conformsToType(types.all.typeImage());   // true
//!
//! panel.setAllowedContentTypes(.init(&.{ types.all.typeImage(), types.all.typePlainText() }));
//! ```
//!
//! The system's own types are constants in `all`, each a function that
//! answers it: `UTTypePlainText` is `all.typePlainText()`. An extension or
//! an identifier that nothing on this Mac declares gives a made-up type,
//! which `isDynamic`, or null.
//!
//! AppKit's panels take and answer `Type` whether or not this namespace is
//! built, because AppKit brings the framework with it.

const generated = @import("generated.zig");

/// True when the package was built with `-Duniformtypeidentifiers` (the default).
pub const enabled = true;

/// The class, and every constant the SDK declares.
pub const all = generated;

/// A kind of file or data: `UTType`.
pub const Type = generated.Type;

test "types are known by extension, identifier and MIME type, and conform to wider ones" {
    const std = @import("std");
    const objc = @import("../objc/objc.zig");
    const String = @import("../foundation/foundation.zig").String;
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    const png = Type.typeWithFilenameExtension(.literal("png")).?; // The system declares it.
    try std.testing.expect(png.identifier().eql(all.typePNG().identifier()));
    try std.testing.expect(png.identifier().eql(.literal("public.png")));
    const by_mime = Type.typeWithMIMEType(.literal("image/png")).?; // The same declaration.
    try std.testing.expect(by_mime.identifier().eql(png.identifier()));
    try std.testing.expect(png.conformsToType(all.typeImage()));
    try std.testing.expect(!all.typeImage().conformsToType(png));
    try std.testing.expect(!png.conformsToType(all.typePlainText()));
    try std.testing.expect(png.isDeclared());

    try std.testing.expect(all.typeImage().isSupertypeOfType(png));

    const unknown = Type.typeWithFilenameExtension(.literal("maczigtest")).?; // Made up for it.
    try std.testing.expect(unknown.isDynamic());
    const none = String.literal("com.example.mac-zig.none");
    try std.testing.expectEqual(null, Type.typeWithIdentifier(none));

    const by_tag = Type.typesWithTagTagClassConformingToType(
        .literal("txt"),
        all.tagClassFilenameExtension(),
        all.typeText(),
    );
    try std.testing.expect(by_tag.contains(all.typePlainText()));
}
