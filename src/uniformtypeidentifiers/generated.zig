//! UniformTypeIdentifiers wrappers generated from the macOS SDK by `zig build generate`,
//! from the manifest in `tools/objc_gen/uniformtypeidentifiers.zig`. Do not edit: add to the
//! manifest and regenerate, or write a hand-made wrapper beside this file.
//!
//! R8 exception: this file MAY be generated, because the SDK declares more methods than
//! can be kept right by hand. It MUST be changed only by changing the generator or its
//! manifest.
//!
//! R9 exception: a parameter MAY be a many-item pointer or a C function pointer, and a C
//! function MAY be reached through the pointer `@extern` gives, because that is what the C
//! API takes. A caller MUST pass an array with at least as many items as the count beside
//! it.
//!
//! R5 exception: a function MAY have no assertion, because each one only converts its
//! arguments and hands them to the Objective-C runtime or a C function. What it could check
//! comes from foreign code, which errors, not assertions, deal with.
//!
//! R11 exception: a line MAY be longer than 100 columns, because some selectors and the
//! method names made from them are longer than that, and neither can be broken. The
//! generator MUST break every other line that is too long.

const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
// Snake case, which no generated method is: `-[MTLTexture iosurface]`
// would otherwise hide it.
const io_surface = @import("../iosurface/iosurface.zig");
const core_video = @import("../corevideo/corevideo.zig");
const core_media = @import("../coremedia/coremedia.zig");
// The generated file, not the namespace, which the build can leave out.
const uniform_types = @import("../uniformtypeidentifiers/generated.zig");
const app_kit = @import("../appkit/generated.zig");

/// Whether `Descendant` is `Ancestor`, or inherits from it.
fn inherits(comptime Descendant: type, comptime Ancestor: type) bool {
    if (Ancestor == objc.Object) return true;
    comptime var current: type = Descendant;
    // No class in the SDK has anywhere near this many ancestors.
    inline for (0..64) |_| {
        if (current == Ancestor) return true;
        if (current.Super == objc.Object) return false;
        current = current.Super;
    }
    @compileError(@typeName(Descendant) ++ " has too many ancestors");
}

fn lookUp(comptime name: [:0]const u8) objc.Class {
    return objc.getClass(name) orelse @panic(
        name ++ " is not in this version of macOS, or " ++ framework ++ " is not linked",
    );
}

const framework = "UniformTypeIdentifiers";

/// Every constant and C function is linked weakly: one that a newer SDK
/// declares and the running macOS lacks leaves the program able to start,
/// and panics only if it is used.
fn missing(comptime name: []const u8) noreturn {
    @panic(name ++ " is not in this version of macOS");
}

/// `UTType`, a subclass of `NSObject`.
pub const Type = extern struct {
    object: objc.Object,

    const Self = @This();
    pub const Super = objc.Object;
    pub const class_name = "UTType";

    pub fn class() objc.Class {
        return lookUp(class_name);
    }

    /// Whether the running macOS has this class. Without it, `class`
    /// panics, and so does everything that makes an instance.
    pub fn classExists() bool {
        return objc.getClass(class_name) != null;
    }

    /// An uninitialised instance, for an `init...` method. Yours.
    pub fn alloc() Self {
        return class().msgSend(Self, "alloc", .{});
    }

    /// `[[UTType alloc] init]`. Yours.
    pub fn new() Self {
        return class().msgSend(Self, "new", .{});
    }

    /// An object that came from elsewhere, taken to be a
    /// `UTType`.
    pub fn from(object: objc.Object) Self {
        return .{ .object = object };
    }

    /// This object as a superclass's wrapper, or `objc.Object`.
    pub fn into(self: Self, comptime T: type) T {
        if (!comptime inherits(Self, T)) {
            @compileError(class_name ++ " does not inherit from " ++ @typeName(T));
        }
        return objc.abi.wrap(T, self.object);
    }

    pub fn retain(self: Self) Self {
        return .{ .object = self.object.retain() };
    }

    pub fn release(self: Self) void {
        self.object.release();
    }

    pub fn autorelease(self: Self) Self {
        return .{ .object = self.object.autorelease() };
    }

    /// `+[UTType typeWithIdentifier:]`
    pub fn typeWithIdentifier(identifier_: foundation.String) ?Type {
        return class().msgSend(?Type, "typeWithIdentifier:", .{identifier_});
    }

    /// `+[UTType typeWithIdentifier:allowUndeclared:]`
    pub fn typeWithIdentifierAllowUndeclared(
        identifier_: foundation.String,
        allow_undeclared: bool,
    ) ?Type {
        return class().msgSend(
            ?Type,
            "typeWithIdentifier:allowUndeclared:",
            .{ identifier_, allow_undeclared },
        );
    }

    /// `+[UTType typeWithFilenameExtension:]`
    pub fn typeWithFilenameExtension(filename_extension: foundation.String) ?Type {
        return class().msgSend(?Type, "typeWithFilenameExtension:", .{filename_extension});
    }

    /// `+[UTType typeWithFilenameExtension:conformingToType:]`
    pub fn typeWithFilenameExtensionConformingToType(
        filename_extension: foundation.String,
        supertype: Type,
    ) ?Type {
        return class().msgSend(
            ?Type,
            "typeWithFilenameExtension:conformingToType:",
            .{ filename_extension, supertype },
        );
    }

    /// `+[UTType typeWithMIMEType:]`
    pub fn typeWithMIMEType(mime_type: foundation.String) ?Type {
        return class().msgSend(?Type, "typeWithMIMEType:", .{mime_type});
    }

    /// `+[UTType typeWithMIMEType:conformingToType:]`
    pub fn typeWithMIMETypeConformingToType(mime_type: foundation.String, supertype: Type) ?Type {
        return class().msgSend(
            ?Type,
            "typeWithMIMEType:conformingToType:",
            .{ mime_type, supertype },
        );
    }

    /// `-[UTType identifier]`
    pub fn identifier(self: Self) foundation.String {
        return self.object.msgSend(foundation.String, "identifier", .{});
    }

    /// `-[UTType preferredFilenameExtension]`
    pub fn preferredFilenameExtension(self: Self) ?foundation.String {
        return self.object.msgSend(?foundation.String, "preferredFilenameExtension", .{});
    }

    /// `-[UTType preferredMIMEType]`
    pub fn preferredMIMEType(self: Self) ?foundation.String {
        return self.object.msgSend(?foundation.String, "preferredMIMEType", .{});
    }

    /// `-[UTType localizedDescription]`
    pub fn localizedDescription(self: Self) ?foundation.String {
        return self.object.msgSend(?foundation.String, "localizedDescription", .{});
    }

    /// `-[UTType version]`
    pub fn version(self: Self) ?foundation.Number {
        return self.object.msgSend(?foundation.Number, "version", .{});
    }

    /// `-[UTType referenceURL]`
    pub fn referenceURL(self: Self) ?foundation.Url {
        return self.object.msgSend(?foundation.Url, "referenceURL", .{});
    }

    /// `-[UTType isDynamic]`
    pub fn isDynamic(self: Self) bool {
        return self.object.msgSend(bool, "isDynamic", .{});
    }

    /// `-[UTType isDeclared]`
    pub fn isDeclared(self: Self) bool {
        return self.object.msgSend(bool, "isDeclared", .{});
    }

    /// `-[UTType isPublicType]`
    pub fn isPublicType(self: Self) bool {
        return self.object.msgSend(bool, "isPublicType", .{});
    }

    /// `+[UTType typeWithTag:tagClass:conformingToType:]`
    pub fn typeWithTagTagClassConformingToType(
        tag: foundation.String,
        tag_class: foundation.String,
        supertype: ?Type,
    ) ?Type {
        return class().msgSend(
            ?Type,
            "typeWithTag:tagClass:conformingToType:",
            .{ tag, tag_class, supertype },
        );
    }

    /// `+[UTType typesWithTag:tagClass:conformingToType:]`
    pub fn typesWithTagTagClassConformingToType(
        tag: foundation.String,
        tag_class: foundation.String,
        supertype: ?Type,
    ) foundation.Array(Type) {
        return class().msgSend(
            foundation.Array(Type),
            "typesWithTag:tagClass:conformingToType:",
            .{ tag, tag_class, supertype },
        );
    }

    /// `-[UTType tags]`
    pub fn tags(self: Self) foundation.Dictionary(foundation.String, objc.Object) {
        return self.object.msgSend(
            foundation.Dictionary(foundation.String, objc.Object),
            "tags",
            .{},
        );
    }

    /// `-[UTType conformsToType:]`
    pub fn conformsToType(self: Self, @"type": Type) bool {
        return self.object.msgSend(bool, "conformsToType:", .{@"type"});
    }

    /// `-[UTType isSupertypeOfType:]`
    pub fn isSupertypeOfType(self: Self, @"type": Type) bool {
        return self.object.msgSend(bool, "isSupertypeOfType:", .{@"type"});
    }

    /// `-[UTType isSubtypeOfType:]`
    pub fn isSubtypeOfType(self: Self, @"type": Type) bool {
        return self.object.msgSend(bool, "isSubtypeOfType:", .{@"type"});
    }

    /// `-[UTType supertypes]`
    pub fn supertypes(self: Self) objc.Object {
        return self.object.msgSend(objc.Object, "supertypes", .{});
    }

    /// `+[UTType exportedTypeWithIdentifier:]`
    pub fn exportedTypeWithIdentifier(identifier_: foundation.String) Type {
        return class().msgSend(Type, "exportedTypeWithIdentifier:", .{identifier_});
    }

    /// `+[UTType exportedTypeWithIdentifier:conformingToType:]`
    pub fn exportedTypeWithIdentifierConformingToType(
        identifier_: foundation.String,
        parent_type: Type,
    ) Type {
        return class().msgSend(
            Type,
            "exportedTypeWithIdentifier:conformingToType:",
            .{ identifier_, parent_type },
        );
    }

    /// `+[UTType importedTypeWithIdentifier:]`
    pub fn importedTypeWithIdentifier(identifier_: foundation.String) Type {
        return class().msgSend(Type, "importedTypeWithIdentifier:", .{identifier_});
    }

    /// `+[UTType importedTypeWithIdentifier:conformingToType:]`
    pub fn importedTypeWithIdentifierConformingToType(
        identifier_: foundation.String,
        parent_type: Type,
    ) Type {
        return class().msgSend(
            Type,
            "importedTypeWithIdentifier:conformingToType:",
            .{ identifier_, parent_type },
        );
    }

    /// Each method's signature, for `objc.Subclass` to check overrides against.
    pub const signatures = struct {
        pub const @"+typeWithIdentifier:" = fn (foundation.String) ?Type;
        pub const @"+typeWithIdentifier:allowUndeclared:" = fn (foundation.String, bool) ?Type;
        pub const @"+typeWithFilenameExtension:" = fn (foundation.String) ?Type;
        pub const @"+typeWithFilenameExtension:conformingToType:" = fn (
            foundation.String,
            Type,
        ) ?Type;
        pub const @"+typeWithMIMEType:" = fn (foundation.String) ?Type;
        pub const @"+typeWithMIMEType:conformingToType:" = fn (foundation.String, Type) ?Type;
        pub const @"-identifier" = fn () foundation.String;
        pub const @"-preferredFilenameExtension" = fn () ?foundation.String;
        pub const @"-preferredMIMEType" = fn () ?foundation.String;
        pub const @"-localizedDescription" = fn () ?foundation.String;
        pub const @"-version" = fn () ?foundation.Number;
        pub const @"-referenceURL" = fn () ?foundation.Url;
        pub const @"-isDynamic" = fn () bool;
        pub const @"-isDeclared" = fn () bool;
        pub const @"-isPublicType" = fn () bool;
        pub const @"+typeWithTag:tagClass:conformingToType:" = fn (
            foundation.String,
            foundation.String,
            ?Type,
        ) ?Type;
        pub const @"+typesWithTag:tagClass:conformingToType:" = fn (
            foundation.String,
            foundation.String,
            ?Type,
        ) foundation.Array(Type);
        pub const @"-tags" = fn () foundation.Dictionary(foundation.String, objc.Object);
        pub const @"-conformsToType:" = fn (Type) bool;
        pub const @"-isSupertypeOfType:" = fn (Type) bool;
        pub const @"-isSubtypeOfType:" = fn (Type) bool;
        pub const @"-supertypes" = fn () objc.Object;
        pub const @"+exportedTypeWithIdentifier:" = fn (foundation.String) Type;
        pub const @"+exportedTypeWithIdentifier:conformingToType:" = fn (
            foundation.String,
            Type,
        ) Type;
        pub const @"+importedTypeWithIdentifier:" = fn (foundation.String) Type;
        pub const @"+importedTypeWithIdentifier:conformingToType:" = fn (
            foundation.String,
            Type,
        ) Type;
    };
};

// -- constants and functions -----------------------------------------------

/// `UTTagClassFilenameExtension`.
pub fn tagClassFilenameExtension() foundation.String {
    const symbol = @extern(
        ?*const objc.abi.Abi(foundation.String),
        .{ .name = "UTTagClassFilenameExtension", .linkage = .weak },
    ) orelse missing("UTTagClassFilenameExtension");
    return objc.abi.fromAbi(foundation.String, symbol.*);
}

/// `UTTagClassMIMEType`.
pub fn tagClassMIMEType() foundation.String {
    const symbol = @extern(
        ?*const objc.abi.Abi(foundation.String),
        .{ .name = "UTTagClassMIMEType", .linkage = .weak },
    ) orelse missing("UTTagClassMIMEType");
    return objc.abi.fromAbi(foundation.String, symbol.*);
}

/// `UTTypeItem`.
pub fn typeItem() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeItem", .linkage = .weak },
    ) orelse missing("UTTypeItem");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeContent`.
pub fn typeContent() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeContent", .linkage = .weak },
    ) orelse missing("UTTypeContent");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCompositeContent`.
pub fn typeCompositeContent() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCompositeContent", .linkage = .weak },
    ) orelse missing("UTTypeCompositeContent");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeDiskImage`.
pub fn typeDiskImage() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeDiskImage", .linkage = .weak },
    ) orelse missing("UTTypeDiskImage");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeData`.
pub fn typeData() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeData", .linkage = .weak },
    ) orelse missing("UTTypeData");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeDirectory`.
pub fn typeDirectory() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeDirectory", .linkage = .weak },
    ) orelse missing("UTTypeDirectory");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeResolvable`.
pub fn typeResolvable() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeResolvable", .linkage = .weak },
    ) orelse missing("UTTypeResolvable");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSymbolicLink`.
pub fn typeSymbolicLink() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSymbolicLink", .linkage = .weak },
    ) orelse missing("UTTypeSymbolicLink");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeExecutable`.
pub fn typeExecutable() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeExecutable", .linkage = .weak },
    ) orelse missing("UTTypeExecutable");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMountPoint`.
pub fn typeMountPoint() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMountPoint", .linkage = .weak },
    ) orelse missing("UTTypeMountPoint");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAliasFile`.
pub fn typeAliasFile() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAliasFile", .linkage = .weak },
    ) orelse missing("UTTypeAliasFile");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeURLBookmarkData`.
pub fn typeURLBookmarkData() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeURLBookmarkData", .linkage = .weak },
    ) orelse missing("UTTypeURLBookmarkData");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeURL`.
pub fn typeURL() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeURL", .linkage = .weak },
    ) orelse missing("UTTypeURL");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeFileURL`.
pub fn typeFileURL() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeFileURL", .linkage = .weak },
    ) orelse missing("UTTypeFileURL");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeText`.
pub fn typeText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeText", .linkage = .weak },
    ) orelse missing("UTTypeText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePlainText`.
pub fn typePlainText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePlainText", .linkage = .weak },
    ) orelse missing("UTTypePlainText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeUTF8PlainText`.
pub fn typeUTF8PlainText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeUTF8PlainText", .linkage = .weak },
    ) orelse missing("UTTypeUTF8PlainText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeUTF16ExternalPlainText`.
pub fn typeUTF16ExternalPlainText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeUTF16ExternalPlainText", .linkage = .weak },
    ) orelse missing("UTTypeUTF16ExternalPlainText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeUTF16PlainText`.
pub fn typeUTF16PlainText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeUTF16PlainText", .linkage = .weak },
    ) orelse missing("UTTypeUTF16PlainText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeDelimitedText`.
pub fn typeDelimitedText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeDelimitedText", .linkage = .weak },
    ) orelse missing("UTTypeDelimitedText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCommaSeparatedText`.
pub fn typeCommaSeparatedText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCommaSeparatedText", .linkage = .weak },
    ) orelse missing("UTTypeCommaSeparatedText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeTabSeparatedText`.
pub fn typeTabSeparatedText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeTabSeparatedText", .linkage = .weak },
    ) orelse missing("UTTypeTabSeparatedText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeUTF8TabSeparatedText`.
pub fn typeUTF8TabSeparatedText() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeUTF8TabSeparatedText", .linkage = .weak },
    ) orelse missing("UTTypeUTF8TabSeparatedText");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeRTF`.
pub fn typeRTF() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeRTF", .linkage = .weak },
    ) orelse missing("UTTypeRTF");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeHTML`.
pub fn typeHTML() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeHTML", .linkage = .weak },
    ) orelse missing("UTTypeHTML");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeXML`.
pub fn typeXML() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeXML", .linkage = .weak },
    ) orelse missing("UTTypeXML");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeYAML`.
pub fn typeYAML() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeYAML", .linkage = .weak },
    ) orelse missing("UTTypeYAML");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCSS`.
pub fn typeCSS() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCSS", .linkage = .weak },
    ) orelse missing("UTTypeCSS");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSourceCode`.
pub fn typeSourceCode() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSourceCode", .linkage = .weak },
    ) orelse missing("UTTypeSourceCode");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAssemblyLanguageSource`.
pub fn typeAssemblyLanguageSource() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAssemblyLanguageSource", .linkage = .weak },
    ) orelse missing("UTTypeAssemblyLanguageSource");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCSource`.
pub fn typeCSource() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCSource", .linkage = .weak },
    ) orelse missing("UTTypeCSource");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeObjectiveCSource`.
pub fn typeObjectiveCSource() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeObjectiveCSource", .linkage = .weak },
    ) orelse missing("UTTypeObjectiveCSource");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSwiftSource`.
pub fn typeSwiftSource() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSwiftSource", .linkage = .weak },
    ) orelse missing("UTTypeSwiftSource");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCPlusPlusSource`.
pub fn typeCPlusPlusSource() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCPlusPlusSource", .linkage = .weak },
    ) orelse missing("UTTypeCPlusPlusSource");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeObjectiveCPlusPlusSource`.
pub fn typeObjectiveCPlusPlusSource() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeObjectiveCPlusPlusSource", .linkage = .weak },
    ) orelse missing("UTTypeObjectiveCPlusPlusSource");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCHeader`.
pub fn typeCHeader() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCHeader", .linkage = .weak },
    ) orelse missing("UTTypeCHeader");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCPlusPlusHeader`.
pub fn typeCPlusPlusHeader() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCPlusPlusHeader", .linkage = .weak },
    ) orelse missing("UTTypeCPlusPlusHeader");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeScript`.
pub fn typeScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeScript", .linkage = .weak },
    ) orelse missing("UTTypeScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAppleScript`.
pub fn typeAppleScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAppleScript", .linkage = .weak },
    ) orelse missing("UTTypeAppleScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeOSAScript`.
pub fn typeOSAScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeOSAScript", .linkage = .weak },
    ) orelse missing("UTTypeOSAScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeOSAScriptBundle`.
pub fn typeOSAScriptBundle() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeOSAScriptBundle", .linkage = .weak },
    ) orelse missing("UTTypeOSAScriptBundle");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeJavaScript`.
pub fn typeJavaScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeJavaScript", .linkage = .weak },
    ) orelse missing("UTTypeJavaScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeShellScript`.
pub fn typeShellScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeShellScript", .linkage = .weak },
    ) orelse missing("UTTypeShellScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePerlScript`.
pub fn typePerlScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePerlScript", .linkage = .weak },
    ) orelse missing("UTTypePerlScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePythonScript`.
pub fn typePythonScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePythonScript", .linkage = .weak },
    ) orelse missing("UTTypePythonScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeRubyScript`.
pub fn typeRubyScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeRubyScript", .linkage = .weak },
    ) orelse missing("UTTypeRubyScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePHPScript`.
pub fn typePHPScript() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePHPScript", .linkage = .weak },
    ) orelse missing("UTTypePHPScript");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMakefile`.
pub fn typeMakefile() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMakefile", .linkage = .weak },
    ) orelse missing("UTTypeMakefile");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeJSON`.
pub fn typeJSON() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeJSON", .linkage = .weak },
    ) orelse missing("UTTypeJSON");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMarkdown`.
pub fn typeMarkdown() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMarkdown", .linkage = .weak },
    ) orelse missing("UTTypeMarkdown");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePropertyList`.
pub fn typePropertyList() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePropertyList", .linkage = .weak },
    ) orelse missing("UTTypePropertyList");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeXMLPropertyList`.
pub fn typeXMLPropertyList() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeXMLPropertyList", .linkage = .weak },
    ) orelse missing("UTTypeXMLPropertyList");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeBinaryPropertyList`.
pub fn typeBinaryPropertyList() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeBinaryPropertyList", .linkage = .weak },
    ) orelse missing("UTTypeBinaryPropertyList");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePDF`.
pub fn typePDF() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePDF", .linkage = .weak },
    ) orelse missing("UTTypePDF");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeRTFD`.
pub fn typeRTFD() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeRTFD", .linkage = .weak },
    ) orelse missing("UTTypeRTFD");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeFlatRTFD`.
pub fn typeFlatRTFD() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeFlatRTFD", .linkage = .weak },
    ) orelse missing("UTTypeFlatRTFD");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeWebArchive`.
pub fn typeWebArchive() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeWebArchive", .linkage = .weak },
    ) orelse missing("UTTypeWebArchive");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeImage`.
pub fn typeImage() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeImage", .linkage = .weak },
    ) orelse missing("UTTypeImage");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeJPEG`.
pub fn typeJPEG() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeJPEG", .linkage = .weak },
    ) orelse missing("UTTypeJPEG");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeTIFF`.
pub fn typeTIFF() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeTIFF", .linkage = .weak },
    ) orelse missing("UTTypeTIFF");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeGIF`.
pub fn typeGIF() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeGIF", .linkage = .weak },
    ) orelse missing("UTTypeGIF");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePNG`.
pub fn typePNG() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePNG", .linkage = .weak },
    ) orelse missing("UTTypePNG");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeICNS`.
pub fn typeICNS() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeICNS", .linkage = .weak },
    ) orelse missing("UTTypeICNS");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeBMP`.
pub fn typeBMP() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeBMP", .linkage = .weak },
    ) orelse missing("UTTypeBMP");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeICO`.
pub fn typeICO() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeICO", .linkage = .weak },
    ) orelse missing("UTTypeICO");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeRAWImage`.
pub fn typeRAWImage() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeRAWImage", .linkage = .weak },
    ) orelse missing("UTTypeRAWImage");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSVG`.
pub fn typeSVG() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSVG", .linkage = .weak },
    ) orelse missing("UTTypeSVG");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeLivePhoto`.
pub fn typeLivePhoto() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeLivePhoto", .linkage = .weak },
    ) orelse missing("UTTypeLivePhoto");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeHEIF`.
pub fn typeHEIF() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeHEIF", .linkage = .weak },
    ) orelse missing("UTTypeHEIF");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeHEIC`.
pub fn typeHEIC() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeHEIC", .linkage = .weak },
    ) orelse missing("UTTypeHEIC");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeHEICS`.
pub fn typeHEICS() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeHEICS", .linkage = .weak },
    ) orelse missing("UTTypeHEICS");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeWebP`.
pub fn typeWebP() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeWebP", .linkage = .weak },
    ) orelse missing("UTTypeWebP");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeEXR`.
pub fn typeEXR() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeEXR", .linkage = .weak },
    ) orelse missing("UTTypeEXR");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeDNG`.
pub fn typeDNG() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeDNG", .linkage = .weak },
    ) orelse missing("UTTypeDNG");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeJPEGXL`.
pub fn typeJPEGXL() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeJPEGXL", .linkage = .weak },
    ) orelse missing("UTTypeJPEGXL");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTType3DContent`.
pub fn type3DContent() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTType3DContent", .linkage = .weak },
    ) orelse missing("UTType3DContent");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeUSD`.
pub fn typeUSD() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeUSD", .linkage = .weak },
    ) orelse missing("UTTypeUSD");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeUSDZ`.
pub fn typeUSDZ() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeUSDZ", .linkage = .weak },
    ) orelse missing("UTTypeUSDZ");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeRealityFile`.
pub fn typeRealityFile() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeRealityFile", .linkage = .weak },
    ) orelse missing("UTTypeRealityFile");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSceneKitScene`.
pub fn typeSceneKitScene() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSceneKitScene", .linkage = .weak },
    ) orelse missing("UTTypeSceneKitScene");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeARReferenceObject`.
pub fn typeARReferenceObject() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeARReferenceObject", .linkage = .weak },
    ) orelse missing("UTTypeARReferenceObject");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAudiovisualContent`.
pub fn typeAudiovisualContent() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAudiovisualContent", .linkage = .weak },
    ) orelse missing("UTTypeAudiovisualContent");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMovie`.
pub fn typeMovie() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMovie", .linkage = .weak },
    ) orelse missing("UTTypeMovie");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeVideo`.
pub fn typeVideo() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeVideo", .linkage = .weak },
    ) orelse missing("UTTypeVideo");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAudio`.
pub fn typeAudio() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAudio", .linkage = .weak },
    ) orelse missing("UTTypeAudio");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeQuickTimeMovie`.
pub fn typeQuickTimeMovie() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeQuickTimeMovie", .linkage = .weak },
    ) orelse missing("UTTypeQuickTimeMovie");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMPEG`.
pub fn typeMPEG() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMPEG", .linkage = .weak },
    ) orelse missing("UTTypeMPEG");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMPEG2Video`.
pub fn typeMPEG2Video() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMPEG2Video", .linkage = .weak },
    ) orelse missing("UTTypeMPEG2Video");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMPEG2TransportStream`.
pub fn typeMPEG2TransportStream() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMPEG2TransportStream", .linkage = .weak },
    ) orelse missing("UTTypeMPEG2TransportStream");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMP3`.
pub fn typeMP3() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMP3", .linkage = .weak },
    ) orelse missing("UTTypeMP3");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMPEG4Movie`.
pub fn typeMPEG4Movie() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMPEG4Movie", .linkage = .weak },
    ) orelse missing("UTTypeMPEG4Movie");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMPEG4Audio`.
pub fn typeMPEG4Audio() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMPEG4Audio", .linkage = .weak },
    ) orelse missing("UTTypeMPEG4Audio");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAppleProtectedMPEG4Audio`.
pub fn typeAppleProtectedMPEG4Audio() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAppleProtectedMPEG4Audio", .linkage = .weak },
    ) orelse missing("UTTypeAppleProtectedMPEG4Audio");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAppleProtectedMPEG4Video`.
pub fn typeAppleProtectedMPEG4Video() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAppleProtectedMPEG4Video", .linkage = .weak },
    ) orelse missing("UTTypeAppleProtectedMPEG4Video");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAVI`.
pub fn typeAVI() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAVI", .linkage = .weak },
    ) orelse missing("UTTypeAVI");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAIFF`.
pub fn typeAIFF() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAIFF", .linkage = .weak },
    ) orelse missing("UTTypeAIFF");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeWAV`.
pub fn typeWAV() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeWAV", .linkage = .weak },
    ) orelse missing("UTTypeWAV");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMIDI`.
pub fn typeMIDI() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMIDI", .linkage = .weak },
    ) orelse missing("UTTypeMIDI");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePlaylist`.
pub fn typePlaylist() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePlaylist", .linkage = .weak },
    ) orelse missing("UTTypePlaylist");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeM3UPlaylist`.
pub fn typeM3UPlaylist() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeM3UPlaylist", .linkage = .weak },
    ) orelse missing("UTTypeM3UPlaylist");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeFolder`.
pub fn typeFolder() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeFolder", .linkage = .weak },
    ) orelse missing("UTTypeFolder");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeVolume`.
pub fn typeVolume() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeVolume", .linkage = .weak },
    ) orelse missing("UTTypeVolume");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePackage`.
pub fn typePackage() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePackage", .linkage = .weak },
    ) orelse missing("UTTypePackage");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeBundle`.
pub fn typeBundle() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeBundle", .linkage = .weak },
    ) orelse missing("UTTypeBundle");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePluginBundle`.
pub fn typePluginBundle() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePluginBundle", .linkage = .weak },
    ) orelse missing("UTTypePluginBundle");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSpotlightImporter`.
pub fn typeSpotlightImporter() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSpotlightImporter", .linkage = .weak },
    ) orelse missing("UTTypeSpotlightImporter");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeQuickLookGenerator`.
pub fn typeQuickLookGenerator() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeQuickLookGenerator", .linkage = .weak },
    ) orelse missing("UTTypeQuickLookGenerator");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeXPCService`.
pub fn typeXPCService() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeXPCService", .linkage = .weak },
    ) orelse missing("UTTypeXPCService");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeFramework`.
pub fn typeFramework() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeFramework", .linkage = .weak },
    ) orelse missing("UTTypeFramework");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeApplication`.
pub fn typeApplication() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeApplication", .linkage = .weak },
    ) orelse missing("UTTypeApplication");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeApplicationBundle`.
pub fn typeApplicationBundle() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeApplicationBundle", .linkage = .weak },
    ) orelse missing("UTTypeApplicationBundle");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeApplicationExtension`.
pub fn typeApplicationExtension() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeApplicationExtension", .linkage = .weak },
    ) orelse missing("UTTypeApplicationExtension");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeUnixExecutable`.
pub fn typeUnixExecutable() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeUnixExecutable", .linkage = .weak },
    ) orelse missing("UTTypeUnixExecutable");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeEXE`.
pub fn typeEXE() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeEXE", .linkage = .weak },
    ) orelse missing("UTTypeEXE");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSystemPreferencesPane`.
pub fn typeSystemPreferencesPane() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSystemPreferencesPane", .linkage = .weak },
    ) orelse missing("UTTypeSystemPreferencesPane");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeArchive`.
pub fn typeArchive() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeArchive", .linkage = .weak },
    ) orelse missing("UTTypeArchive");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeGZIP`.
pub fn typeGZIP() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeGZIP", .linkage = .weak },
    ) orelse missing("UTTypeGZIP");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeBZ2`.
pub fn typeBZ2() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeBZ2", .linkage = .weak },
    ) orelse missing("UTTypeBZ2");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeZIP`.
pub fn typeZIP() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeZIP", .linkage = .weak },
    ) orelse missing("UTTypeZIP");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAppleArchive`.
pub fn typeAppleArchive() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAppleArchive", .linkage = .weak },
    ) orelse missing("UTTypeAppleArchive");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeTarArchive`.
pub fn typeTarArchive() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeTarArchive", .linkage = .weak },
    ) orelse missing("UTTypeTarArchive");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeSpreadsheet`.
pub fn typeSpreadsheet() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeSpreadsheet", .linkage = .weak },
    ) orelse missing("UTTypeSpreadsheet");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePresentation`.
pub fn typePresentation() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePresentation", .linkage = .weak },
    ) orelse missing("UTTypePresentation");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeDatabase`.
pub fn typeDatabase() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeDatabase", .linkage = .weak },
    ) orelse missing("UTTypeDatabase");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeMessage`.
pub fn typeMessage() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeMessage", .linkage = .weak },
    ) orelse missing("UTTypeMessage");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeContact`.
pub fn typeContact() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeContact", .linkage = .weak },
    ) orelse missing("UTTypeContact");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeVCard`.
pub fn typeVCard() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeVCard", .linkage = .weak },
    ) orelse missing("UTTypeVCard");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeToDoItem`.
pub fn typeToDoItem() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeToDoItem", .linkage = .weak },
    ) orelse missing("UTTypeToDoItem");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeCalendarEvent`.
pub fn typeCalendarEvent() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeCalendarEvent", .linkage = .weak },
    ) orelse missing("UTTypeCalendarEvent");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeEmailMessage`.
pub fn typeEmailMessage() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeEmailMessage", .linkage = .weak },
    ) orelse missing("UTTypeEmailMessage");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeInternetLocation`.
pub fn typeInternetLocation() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeInternetLocation", .linkage = .weak },
    ) orelse missing("UTTypeInternetLocation");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeInternetShortcut`.
pub fn typeInternetShortcut() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeInternetShortcut", .linkage = .weak },
    ) orelse missing("UTTypeInternetShortcut");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeFont`.
pub fn typeFont() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeFont", .linkage = .weak },
    ) orelse missing("UTTypeFont");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeBookmark`.
pub fn typeBookmark() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeBookmark", .linkage = .weak },
    ) orelse missing("UTTypeBookmark");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypePKCS12`.
pub fn typePKCS12() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypePKCS12", .linkage = .weak },
    ) orelse missing("UTTypePKCS12");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeX509Certificate`.
pub fn typeX509Certificate() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeX509Certificate", .linkage = .weak },
    ) orelse missing("UTTypeX509Certificate");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeEPUB`.
pub fn typeEPUB() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeEPUB", .linkage = .weak },
    ) orelse missing("UTTypeEPUB");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeLog`.
pub fn typeLog() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeLog", .linkage = .weak },
    ) orelse missing("UTTypeLog");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeAHAP`.
pub fn typeAHAP() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeAHAP", .linkage = .weak },
    ) orelse missing("UTTypeAHAP");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeGeoJSON`.
pub fn typeGeoJSON() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeGeoJSON", .linkage = .weak },
    ) orelse missing("UTTypeGeoJSON");
    return objc.abi.fromAbi(Type, symbol.*);
}

/// `UTTypeLinkPresentationMetadata`.
pub fn typeLinkPresentationMetadata() Type {
    const symbol = @extern(
        ?*const objc.abi.Abi(Type),
        .{ .name = "UTTypeLinkPresentationMetadata", .linkage = .weak },
    ) orelse missing("UTTypeLinkPresentationMetadata");
    return objc.abi.fromAbi(Type, symbol.*);
}
