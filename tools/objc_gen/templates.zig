//! The fixed text of a generated file, as format strings for `main.zig`.

/// What every file starts with. The framework's name, the manifest's, the
/// numbers of the four rules the file is an exception to (8, 9, 5 and 11,
/// left out here so that this file is not taken for one), and the framework's
/// again.
pub const file =
    \\//! {s} wrappers generated from the macOS SDK by `zig build generate`,
    \\//! from the manifest in `tools/objc_gen/{s}.zig`. Do not edit: add to the
    \\//! manifest and regenerate, or write a hand-made wrapper beside this file.
    \\
    \\//!
    \\//! R{d} exception: this file MAY be generated, because the SDK declares more methods than
    \\//! can be kept right by hand. It MUST be changed only by changing the generator or its
    \\//! manifest.
    \\//!
    \\//! R{d} exception: a parameter MAY be a many-item pointer or a C function pointer, and a C
    \\//! function MAY be reached through the pointer `@extern` gives, because that is what the C
    \\//! API takes. A caller MUST pass an array with at least as many items as the count beside
    \\//! it.
    \\//!
    \\//! R{d} exception: a function MAY have no assertion, because each one only converts its
    \\//! arguments and hands them to the Objective-C runtime or a C function. What it could check
    \\//! comes from foreign code, which errors, not assertions, deal with.
    \\//!
    \\//! R{d} exception: a line MAY be longer than 100 columns, because some selectors and the
    \\//! method names made from them are longer than that, and neither can be broken. The
    \\//! generator MUST break every other line that is too long.
    \\
    \\const objc = @import("../objc/objc.zig");
    \\const foundation = @import("../foundation/foundation.zig");
    \\const cg = @import("../cg/cg.zig");
    \\// Snake case, which no generated method is: `-[MTLTexture iosurface]`
    \\// would otherwise hide it.
    \\const io_surface = @import("../iosurface/iosurface.zig");
    \\const core_video = @import("../corevideo/corevideo.zig");
    \\const core_media = @import("../coremedia/coremedia.zig");
    \\// The generated file, not the namespace, which the build can leave out.
    \\const uniform_types = @import("../uniformtypeidentifiers/generated.zig");
    \\const app_kit = @import("../appkit/generated.zig");
    \\
    \\/// Whether `Descendant` is `Ancestor`, or inherits from it.
    \\fn inherits(comptime Descendant: type, comptime Ancestor: type) bool {{
    \\    if (Ancestor == objc.Object) return true;
    \\    comptime var current: type = Descendant;
    \\    // No class in the SDK has anywhere near this many ancestors.
    \\    inline for (0..64) |_| {{
    \\        if (current == Ancestor) return true;
    \\        if (current.Super == objc.Object) return false;
    \\        current = current.Super;
    \\    }}
    \\    @compileError(@typeName(Descendant) ++ " has too many ancestors");
    \\}}
    \\
    \\fn lookUp(comptime name: [:0]const u8) objc.Class {{
    \\    return objc.getClass(name) orelse @panic(
    \\        name ++ " is not in this version of macOS, or " ++ framework ++ " is not linked",
    \\    );
    \\}}
    \\
    \\const framework = "{s}";
    \\
    \\/// Every constant and C function is linked weakly: one that a newer SDK
    \\/// declares and the running macOS lacks leaves the program able to start,
    \\/// and panics only if it is used.
    \\fn missing(comptime name: []const u8) noreturn {{
    \\    @panic(name ++ " is not in this version of macOS");
    \\}}
    \\
;

/// The start of a protocol's wrapper.
pub const protocol =
    \\
    \\/// An object conforming to `{s}`{s}{s}{s}.
    \\/// As an `objc.Subclass` protocol, each method the class implements is
    \\/// checked against it.
    \\pub const {s} = extern struct {{
    \\    object: objc.Object,
    \\
    \\    const Self = @This();
    \\    pub const Super = {s};
    \\    pub const protocol_name = "{s}";
    \\
    \\    /// An object that came from elsewhere, taken to conform to `{s}`.
    \\    pub fn from(object: objc.Object) Self {{
    \\        return .{{ .object = object }};
    \\    }}
    \\
    \\    /// This object as a parent protocol's wrapper, or `objc.Object`.
    \\    pub fn into(self: Self, comptime T: type) T {{
    \\        if (!comptime inherits(Self, T)) {{
    \\            @compileError(protocol_name ++ " does not inherit from " ++ @typeName(T));
    \\        }}
    \\        return objc.abi.wrap(T, self.object);
    \\    }}
    \\
    \\    pub fn retain(self: Self) Self {{
    \\        return .{{ .object = self.object.retain() }};
    \\    }}
    \\
    \\    pub fn release(self: Self) void {{
    \\        self.object.release();
    \\    }}
    \\
    \\    pub fn autorelease(self: Self) Self {{
    \\        return .{{ .object = self.object.autorelease() }};
    \\    }}
    \\
;

/// The start of a class's wrapper.
pub const class =
    \\
    \\/// `{s}`{s}{s}{s}.
    \\pub const {s} = extern struct {{
    \\    object: objc.Object,
    \\
    \\    const Self = @This();
    \\    pub const Super = {s};
    \\    pub const class_name = "{s}";
    \\
    \\    pub fn class() objc.Class {{
    \\        return lookUp(class_name);
    \\    }}
    \\
    \\    /// Whether the running macOS has this class. Without it, `class`
    \\    /// panics, and so does everything that makes an instance.
    \\    pub fn classExists() bool {{
    \\        return objc.getClass(class_name) != null;
    \\    }}
    \\
    \\    /// An uninitialised instance, for an `init...` method. Yours.
    \\    pub fn alloc() Self {{
    \\        return class().msgSend(Self, "alloc", .{{}});
    \\    }}
    \\
    \\    /// `[[{s} alloc] init]`. Yours.
    \\    pub fn new() Self {{
    \\        return class().msgSend(Self, "new", .{{}});
    \\    }}
    \\
    \\    /// An object that came from elsewhere, taken to be a
    \\    /// `{s}`.
    \\    pub fn from(object: objc.Object) Self {{
    \\        return .{{ .object = object }};
    \\    }}
    \\
    \\    /// This object as a superclass's wrapper, or `objc.Object`.
    \\    pub fn into(self: Self, comptime T: type) T {{
    \\        if (!comptime inherits(Self, T)) {{
    \\            @compileError(class_name ++ " does not inherit from " ++ @typeName(T));
    \\        }}
    \\        return objc.abi.wrap(T, self.object);
    \\    }}
    \\
    \\    pub fn retain(self: Self) Self {{
    \\        return .{{ .object = self.object.retain() }};
    \\    }}
    \\
    \\    pub fn release(self: Self) void {{
    \\        self.object.release();
    \\    }}
    \\
    \\    pub fn autorelease(self: Self) Self {{
    \\        return .{{ .object = self.object.autorelease() }};
    \\    }}
    \\
;

/// A type for one kind of string, up to its constants.
pub const named_string =
    \\
    \\/// `{s}`: a string that is one of the SDK's constants, or one of your own from `from`.
    \\pub const {s} = extern struct {{
    \\    object: objc.Object,
    \\
    \\    const Self = @This();
    \\
    \\    /// A string that has no constant here.
    \\    pub fn from(text: foundation.String) Self {{
    \\        return .{{ .object = text.object }};
    \\    }}
    \\
    \\    pub fn string(self: Self) foundation.String {{
    \\        return .{{ .object = self.object }};
    \\    }}
    \\
    \\    /// Whether both have the same text.
    \\    pub fn eql(self: Self, other: Self) bool {{
    \\        return self.string().eql(other.string());
    \\    }}
    \\
;

/// One of its constants: the C name, the short one, and the name of the function at file scope.
pub const named_constant =
    \\
    \\    /// `{s}`.
    \\    pub fn {f}() Self {{
    \\        return {f}();
    \\    }}
    \\
;
