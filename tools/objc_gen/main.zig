//! Generates Zig wrappers for Objective-C classes from the macOS SDK.
//!
//!     zig build generate
//!
//! For each class and enum in the manifest (`appkit.zig`), clang -- by way
//! of `zig cc` -- dumps its declarations as JSON; this reads the dumps and
//! writes one Zig file of wrapper structs and enums. The file is checked
//! in, so a package user never runs this and never needs the SDK's
//! Objective-C headers to parse.
//!
//! Every wrapper method is one `msgSend` with the selector spelled out, so
//! the selector's colon count is checked against the arguments when the
//! generated file compiles -- a mistake here is a compile error there.
//!
//! Anything whose C type has no safe Zig spelling -- a C function pointer,
//! a variadic method, an enum the manifest does not list -- is left out
//! and named in a comment, rather than guessed at.
//!
//! R3 exception: this tool MAY allocate as it runs, because it exits as soon as its one file
//! is written. Everything it allocates MUST come from the arena `main` is given.
//!
//! R8 exception: this tool MAY generate code, because the SDK declares thousands of methods
//! and a wrapper written by hand for each would drift. Its output MUST be checked in, so that what
//! a dependent compiles can be read.

const std = @import("std");
const manifest = @import("manifest");
const templates = @import("templates.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// A dump runs to a couple of hundred megabytes; what clang says about
/// one, to a few lines.
const dump_bytes_max = 1 << 30;
const clang_errors_bytes_max = 16 << 20;
/// What clang calls a declaration without a name, when it filters by name.
const nameless_filter = "(anonymous)";
/// How deep a type may nest: a block that takes a block that takes a block.
const type_depth_max = 16;
/// How deep an enum constant's value may be in its declaration.
const constant_depth_max = 64;
/// How many ancestors a class may have.
const ancestors_max = 64;
/// How many underscores a name may be given to tell it from others.
const rename_max = 16;

/// The longest line a generated file may have, which is guardian's R11 limit.
const line_columns_max = 100;

/// clang's JSON is not what this tool was written to read.
const DumpError = error{UnexpectedDump};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) {
        std.debug.print("usage: objc_gen <zig> <sdk> <scratch dir> <output dir>\n", .{});
        std.process.exit(2);
    }
    const zig_exe = args[1];
    const sdk = args[2];
    const scratch = args[3];
    const output = try std.fs.path.join(arena, &.{ args[4], "generated.zig" });

    // One dump per prefix: `NS` catches every AppKit and Foundation
    // declaration, categories included, in a single parse. A listed name no
    // prefix covers gets a dump of its own, and so do the categories without
    // a name, `@interface NSScreen ()`, which no prefix matches.
    var filters: std.ArrayList([]const u8) = .empty;
    try filters.appendSlice(arena, &manifest.prefixes);
    try filters.appendSlice(arena, &manifest.categories);
    const lists = [_][]const []const u8{
        &manifest.classes, &manifest.protocols, &manifest.adopted, &manifest.enums,
        &manifest.structs,
    };
    for (lists) |list| {
        for (list) |name| {
            const covered = for (manifest.prefixes) |prefix| {
                if (std.mem.indexOf(u8, name, prefix) != null) break true;
            } else false;
            if (!covered) try filters.append(arena, name);
        }
    }
    try filters.append(arena, nameless_filter);

    const dumps = try dumpAll(arena, io, zig_exe, sdk, scratch, filters.items);

    var model: Model = .{ .arena = arena };
    for (dumps) |dump| try model.load(dump);
    try model.adopt();

    var out: std.Io.Writer.Allocating = .init(arena);
    try model.emit(&out.writer);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = out.written() });
    std.debug.print(
        "wrote {s}: {d} classes, {d} enums\n",
        .{ output, model.classes.count(), model.enums.count() },
    );
}

// -- running clang --------------------------------------------------------

/// One running clang, and the files it writes.
const Job = struct { child: std.process.Child, out_path: []const u8, err_path: []const u8 };

/// What every dump is made with.
const Clang = struct {
    arena: Allocator,
    io: std.Io,
    zig_exe: []const u8,
    sdk: []const u8,
    scratch: []const u8,
    frameworks: []const u8,
};

/// Dumps the declarations matching each filter, in parallel -- a parse of
/// the umbrella header apiece, about a second -- and returns the JSON text
/// of each.
fn dumpAll(
    arena: Allocator,
    io: std.Io,
    zig_exe: []const u8,
    sdk: []const u8,
    scratch: []const u8,
    names: []const []const u8,
) ![][]const u8 {
    assert(names.len > 0);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, scratch);

    const source = try std.fs.path.join(arena, &.{ scratch, "umbrella.m" });
    try cwd.writeFile(io, .{
        .sub_path = source,
        .data = blk: {
            var text: []const u8 = "";
            for (manifest.imports) |header| text = try std.fmt.allocPrint(
                arena,
                "{s}#import <{s}>\n",
                .{ text, header },
            );
            break :blk text;
        },
    });
    const clang: Clang = .{
        .arena = arena,
        .io = io,
        .zig_exe = zig_exe,
        .sdk = sdk,
        .scratch = scratch,
        .frameworks = try std.fs.path.join(arena, &.{ sdk, "System/Library/Frameworks" }),
    };

    const jobs = try arena.alloc(Job, names.len);
    for (names, jobs) |name, *job| job.* = try startDump(clang, name);

    const texts = try arena.alloc([]const u8, names.len);
    for (jobs, texts, names) |*job, *text, name| text.* = try finishDump(clang, job, name);
    return texts;
}

/// Starts clang on the declarations whose names contain `name`.
fn startDump(clang: Clang, name: []const u8) !Job {
    const cwd = std.Io.Dir.cwd();
    const arena = clang.arena;
    const out_path = try std.fmt.allocPrint(arena, "{s}/{s}.json", .{ clang.scratch, name });
    const err_path = try std.fmt.allocPrint(arena, "{s}/{s}.err", .{ clang.scratch, name });
    const out_file = try cwd.createFile(clang.io, out_path, .{});
    defer out_file.close(clang.io);
    const err_file = try cwd.createFile(clang.io, err_path, .{});
    defer err_file.close(clang.io);

    const child = try std.process.spawn(clang.io, .{
        .argv = &.{
            clang.zig_exe,                                                  "cc",
            "-x",                                                           "objective-c",
            "-fsyntax-only",                                                "-isysroot",
            clang.sdk,                                                      "-iframework",
            clang.frameworks,                                               "-Xclang",
            "-ast-dump=json",                                               "-Xclang",
            try std.fmt.allocPrint(arena, "-ast-dump-filter={s}", .{name}), "umbrella.m",
        },
        // Run from the scratch directory: `zig cc` leaves an empty
        // a.out behind, and it should not land in the source tree.
        .cwd = .{ .path = clang.scratch },
        .stdin = .ignore,
        .stdout = .{ .file = out_file },
        .stderr = .{ .file = err_file },
    });
    return .{ .child = child, .out_path = out_path, .err_path = err_path };
}

/// Waits for `job`, and returns the JSON it wrote.
fn finishDump(clang: Clang, job: *Job, name: []const u8) ![]const u8 {
    const cwd = std.Io.Dir.cwd();
    // `zig cc` always exits 1 here: after the dump, it looks for an
    // output file that -fsyntax-only never writes. So success is judged
    // by what clang said, not by the exit code. Zig 0.17.0 words that
    // as `error: FileNotFound`; 0.17.1 as `error: failed to rename
    // '...umbrella.o' ...: FileNotFound`. Both are benign.
    _ = try job.child.wait(clang.io);
    const errors = try cwd.readFileAlloc(
        clang.io,
        job.err_path,
        clang.arena,
        .limited(clang_errors_bytes_max),
    );
    const missing_output = std.mem.indexOf(u8, errors, "error: FileNotFound") != null or
        std.mem.indexOf(u8, errors, "umbrella.o") != null and std.mem.indexOf(
            u8,
            errors,
            "FileNotFound",
        ) != null;
    if (std.mem.indexOf(u8, errors, "fatal error") != null or
        std.mem.indexOf(u8, errors, " error: ") != null and !missing_output)
    {
        std.debug.print("clang failed on {s}:\n{s}\n", .{ name, errors });
        return error.ClangFailed;
    }
    return cwd.readFileAlloc(clang.io, job.out_path, clang.arena, .limited(dump_bytes_max));
}

// -- reading the dump -----------------------------------------------------

/// The member `name` of `value`, or null when there is none.
fn member(value: Value, name: []const u8) DumpError!?Value {
    return switch (value) {
        .object => |object| object.get(name),
        else => error.UnexpectedDump,
    };
}

fn optionalString(value: Value, name: []const u8) DumpError!?[]const u8 {
    const found = try member(value, name) orelse return null;
    return switch (found) {
        .string => |string| string,
        else => error.UnexpectedDump,
    };
}

fn requiredString(value: Value, name: []const u8) DumpError![]const u8 {
    return try optionalString(value, name) orelse error.UnexpectedDump;
}

/// A flag, which clang leaves out when it is false.
fn flag(value: Value, name: []const u8) DumpError!bool {
    const found = try member(value, name) orelse return false;
    return switch (found) {
        .bool => |set| set,
        else => error.UnexpectedDump,
    };
}

/// The list `name` of `value`, or null when there is none.
fn optionalList(value: Value, name: []const u8) DumpError!?[]const Value {
    const found = try member(value, name) orelse return null;
    return switch (found) {
        .array => |array| array.items,
        else => error.UnexpectedDump,
    };
}

fn isKind(value: Value, kind: []const u8) DumpError!bool {
    return std.mem.eql(u8, try requiredString(value, "kind"), kind);
}

const TypeRef = struct {
    qual: []const u8,
    desugared: ?[]const u8 = null,

    /// The type in `value`'s member `name`.
    fn from(value: Value, name: []const u8) DumpError!TypeRef {
        const found = try member(value, name) orelse return error.UnexpectedDump;
        return .{
            .qual = try requiredString(found, "qualType"),
            .desugared = try optionalString(found, "desugaredQualType"),
        };
    }
};

const Param = struct { name: []const u8, type: TypeRef };

const Method = struct {
    selector: []const u8,
    instance: bool,
    returns: TypeRef,
    params: []const Param,
    variadic: bool,
};

/// A class, or a protocol -- both are a name and a list of methods.
const Class = struct {
    name: []const u8,
    superclass: ?[]const u8 = null,
    is_protocol: bool = false,
    /// The protocols it adopts that the manifest lists as `adopted`.
    adopts: std.ArrayList([]const u8) = .empty,
    methods: std.ArrayList(Method) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn key(arena: Allocator, m: Method) ![]const u8 {
        return std.fmt.allocPrint(
            arena,
            "{c}{s}",
            .{ @as(u8, if (m.instance) '-' else '+'), m.selector },
        );
    }
};

/// An `extern` constant, or a C function, from one of the manifest's
/// frameworks.
const Global = struct {
    name: []const u8,
    /// A constant's type, or a function's result.
    type: TypeRef,
    /// null for a constant.
    params: ?[]const Param,
};

/// A C struct, from a manifest `structs` entry.
const Record = struct {
    name: []const u8,
    fields: []const Param,
};

const Constant = struct { name: []const u8, value: i128 };

/// A typedef of `NSString *` from a manifest `strings` entry.
const NamedString = struct {
    typedef: []const u8,
    /// What a constant's name has before and after its own part.
    prefix: []const u8,
    suffix: []const u8,

    /// `Button`, of `NSAccessibilityButtonRole`. A constant that is named another way keeps the end
    /// that it has.
    fn ownPart(self: NamedString, constant: []const u8) []const u8 {
        assert(constant.len > 0);
        var name = constant;
        if (std.mem.startsWith(u8, name, self.prefix)) name = name[self.prefix.len..];
        if (std.mem.endsWith(u8, name, self.suffix)) name = name[0 .. name.len - self.suffix.len];
        return if (name.len == 0) constant else name;
    }
};

const Enum = struct {
    name: []const u8,
    underlying: ?TypeRef,
    flags: bool,
    constants: []const Constant,
    /// What to take off the constants' names, or null for all that they have in common.
    prefix: ?[]const u8 = null,
};

const Model = struct {
    arena: Allocator,
    classes: std.StringArrayHashMapUnmanaged(Class) = .empty,
    protocols: std.StringArrayHashMapUnmanaged(Class) = .empty,
    /// The manifest's `adopted` protocols, for `adopt` to share out.
    adopted: std.StringArrayHashMapUnmanaged(Class) = .empty,
    enums: std.StringArrayHashMapUnmanaged(Enum) = .empty,
    structs: std.StringArrayHashMapUnmanaged(Record) = .empty,
    /// The fields of the last nameless struct seen: `typedef struct {...}
    /// MTLClearColor` dumps as a nameless record, then the typedef naming it.
    anonymous_fields: ?[]const Param = null,
    /// Typedefs of plain scalars -- `NSModalResponse` for `NSInteger` --
    /// for the places clang does not desugar them, like a block's own
    /// parameters.
    typedefs: std.StringHashMapUnmanaged([]const u8) = .empty,
    globals: std.StringArrayHashMapUnmanaged(Global) = .empty,
    /// The type parameters of generic classes -- `ObjectType`, `KeyType` --
    /// which are `id` wherever they appear.
    type_params: std.StringHashMapUnmanaged(void) = .empty,
    /// Each global's Zig name, by its C name -- worked out before anything is
    /// written, since a parameter anywhere in the file may not shadow one.
    global_names: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    file_scope: std.StringHashMapUnmanaged(void) = .empty,
    /// How many calls of `spell` are under way.
    type_depth: usize = 0,

    fn wantsClass(name: []const u8) bool {
        for (manifest.classes) |c| if (std.mem.eql(u8, c, name)) return true;
        return false;
    }

    fn wantsEnum(name: []const u8) bool {
        for (manifest.enums) |e| if (std.mem.eql(u8, e, name)) return true;
        return false;
    }

    fn wantsInteger(name: []const u8) bool {
        for (manifest.integers) |i| if (std.mem.eql(u8, i, name)) return true;
        return false;
    }

    /// What the manifest says of a typedef of `NSString *` whose values are constants.
    fn namedString(name: []const u8) ?NamedString {
        for (manifest.strings) |entry| {
            if (!std.mem.eql(u8, entry[0], name)) continue;
            return .{ .typedef = entry[0], .prefix = entry[1], .suffix = entry[2] };
        }
        return null;
    }

    /// The wrapper of a class that another manifest generates.
    fn externalClass(name: []const u8) ?[]const u8 {
        for (manifest.external) |entry| if (std.mem.eql(u8, entry[0], name)) return entry[1];
        return null;
    }

    fn wantsProtocol(name: []const u8) bool {
        for (manifest.protocols) |p| if (std.mem.eql(u8, p, name)) return true;
        return false;
    }

    fn wantsAdopted(name: []const u8) bool {
        for (manifest.adopted) |p| if (std.mem.eql(u8, p, name)) return true;
        return false;
    }

    fn wantsStruct(name: []const u8) bool {
        for (manifest.structs) |r| if (std.mem.eql(u8, r, name)) return true;
        return false;
    }

    /// Reads one dump: a series of top-level JSON objects, one per
    /// declaration whose name matched the filter.
    /// A dump can run to a couple of hundred megabytes, nearly all of it
    /// declarations nobody asked for, so each is skimmed -- its kind and name
    /// read off the text -- and only the wanted ones are parsed.
    fn load(self: *Model, text: []const u8) !void {
        var rest = text;
        // Clang writes a location's file only when it differs from the last
        // one it printed, so the current file is carried from declaration
        // to declaration -- through the ones not parsed as well.
        var file: []const u8 = "";
        // Ends: every step takes at least a pair of braces off `rest`.
        while (nextObject(rest)) |span| {
            assert(span.end >= 2);
            rest = rest[span.end..];
            const skimmed = skim(span.text);
            const decl_file = skimmed.file orelse file;
            if (lastString(span.text, "\"file\": \"")) |last| file = last;

            if (std.mem.eql(u8, skimmed.kind, "TypedefDecl")) {
                try self.noteTypedef(span.text, skimmed);
            }
            if (std.mem.eql(u8, skimmed.kind, "FunctionDecl") or
                std.mem.eql(u8, skimmed.kind, "VarDecl"))
            {
                self.anonymous_fields = null;
                if (skimmed.name != null and fromFramework(decl_file)) {
                    try self.global(
                        try std.json.parseFromSliceLeaky(Value, self.arena, span.text, .{}),
                    );
                }
                continue;
            }
            if (!wanted(skimmed)) {
                // A nameless struct is only ever named by the very next
                // declaration; anything else in between breaks the pair.
                self.anonymous_fields = null;
                continue;
            }
            const value = try std.json.parseFromSliceLeaky(Value, self.arena, span.text, .{});
            try self.declaration(value);
        }
    }

    /// Remembers a typedef whose target is a scalar the mapping knows.
    fn noteTypedef(self: *Model, text: []const u8, skimmed: Skim) !void {
        const name = skimmed.name orelse return;
        const head = text[0 .. std.mem.indexOf(u8, text, "\"inner\"") orelse text.len];
        const target = stringAfter(
            head,
            "\"desugaredQualType\": \"",
        ) orelse stringAfter(head, "\"qualType\": \"") orelse return;
        // Not a typedef of itself (`typedef struct X X`), which would loop.
        if (!std.mem.eql(u8, target, name) and std.mem.indexOf(u8, target, name) == null) {
            try self.typedefs.put(self.arena, name, target);
        }
    }

    const Skim = struct {
        kind: []const u8,
        name: ?[]const u8,
        interface: ?[]const u8,
        file: ?[]const u8,
    };

    /// Whether `file` is a header of one of the manifest's frameworks.
    fn fromFramework(file: []const u8) bool {
        inline for (manifest.frameworks) |framework| {
            if (std.mem.indexOf(u8, file, "/" ++ framework ++ ".framework/") != null) return true;
        }
        return false;
    }

    /// Records a constant or function. `static inline` ones -- `NSMakeRect`,
    /// `MTLClearColorMake` -- have no symbol to link to and are left out,
    /// as is anything variadic.
    fn global(self: *Model, value: Value) !void {
        const name = try requiredString(value, "name");
        if (self.globals.contains(name) or try hasAttr(value, "UnavailableAttr")) return;
        const storage = try optionalString(value, "storageClass") orelse "";
        if (std.mem.eql(u8, storage, "static")) return self.integerConstant(value, name);
        if (!std.mem.eql(u8, storage, "extern") and storage.len != 0) return;
        if (try flag(value, "inline")) return;
        const type_ref: TypeRef = try .from(value, "type");
        // Declared for iOS only: there is no symbol on macOS to link to.
        // The JSON's availability attributes carry no detail, but the macro
        // survives in the type's spelling.
        if (unavailableOnMacos(type_ref.qual)) return;

        if (try isKind(value, "VarDecl")) {
            if (!std.mem.eql(u8, storage, "extern")) return;
            try self.globals.put(
                self.arena,
                name,
                .{ .name = name, .type = type_ref, .params = null },
            );
            return;
        }

        // `R (A, B)`: the result is what comes before the parameter list.
        const result: TypeRef = .{
            .qual = resultOf(type_ref.qual) orelse return,
            .desugared = if (type_ref.desugared) |d| resultOf(d) else null,
        };
        if (std.mem.indexOf(u8, type_ref.qual, "...") != null) return;
        try self.globals.put(
            self.arena,
            name,
            .{ .name = name, .type = result, .params = try self.parameters(value) },
        );
    }

    /// Records `static const NSModalResponse NSModalResponseOK = 1` as a value of the enum made of
    /// the typedef, when the manifest lists that. C has no more than the number, and no symbol.
    fn integerConstant(self: *Model, value: Value, name: []const u8) !void {
        if (!try isKind(value, "VarDecl")) return;
        const type_ref: TypeRef = try .from(value, "type");
        const typedef = stripPointers(type_ref.qual).base;
        if (!wantsInteger(typedef)) return;
        // One that is given as another constant is an old name for it: `NSOnState`.
        const number = try literalValue(value) orelse return;
        const desugared = type_ref.desugared orelse return error.UnexpectedDump;
        const underlying = stripPointers(desugared).base;
        if (scalar(underlying) == null) return error.UnexpectedDump;

        const entry = try self.enums.getOrPut(self.arena, typedef);
        if (!entry.found_existing) entry.value_ptr.* = .{
            .name = typedef,
            .underlying = .{ .qual = underlying },
            .flags = false,
            .constants = &.{},
            .prefix = "",
        };
        // The constants need not all be named after the typedef: `NSAlertFirstButtonReturn`.
        const own = if (std.mem.startsWith(u8, name, typedef))
            name[typedef.len..]
        else
            stripPrefix(name);
        if (own.len == 0) return error.UnexpectedDump;
        const constants = entry.value_ptr.constants;
        for (constants) |constant| if (std.mem.eql(u8, constant.name, own)) return;
        const longer = try self.arena.alloc(Constant, constants.len + 1);
        @memcpy(longer[0..constants.len], constants);
        longer[constants.len] = .{ .name = own, .value = number };
        entry.value_ptr.constants = longer;
    }

    /// The parameters of a function or a method.
    fn parameters(self: *Model, value: Value) ![]Param {
        var params: std.ArrayList(Param) = .empty;
        for (try optionalList(value, "inner") orelse &.{}) |part| {
            if (!try isKind(part, "ParmVarDecl")) continue;
            try params.append(self.arena, .{
                .name = try optionalString(part, "name") orelse "arg",
                .type = try .from(part, "type"),
            });
        }
        return params.items;
    }

    /// The declaration's kind and name, and a category's class, from the
    /// part of its JSON before `inner` -- where clang writes them.
    fn skim(text: []const u8) Skim {
        const head = text[0 .. std.mem.indexOf(u8, text, "\"inner\"") orelse text.len];
        const interface = if (std.mem.indexOf(u8, head, "\"interface\":")) |at|
            stringAfter(head[at..], "\"name\": \"")
        else
            null;
        const name_head = if (std.mem.indexOf(u8, head, "\"interface\":")) |at|
            head[0..at]
        else
            head;
        return .{
            .kind = stringAfter(head, "\"kind\": \"") orelse "",
            .name = stringAfter(name_head, "\"name\": \""),
            .interface = interface,
            .file = stringAfter(head, "\"file\": \""),
        };
    }

    fn wanted(skimmed: Skim) bool {
        const kind = skimmed.kind;
        // By its class, since a category need not have a name.
        if (std.mem.eql(u8, kind, "ObjCCategoryDecl")) {
            return wantsClass(skimmed.interface orelse return false);
        }
        const name = skimmed.name orelse return std.mem.eql(u8, kind, "RecordDecl");
        if (std.mem.eql(u8, kind, "ObjCInterfaceDecl")) return wantsClass(name);
        if (std.mem.eql(u8, kind, "ObjCProtocolDecl")) {
            return wantsProtocol(name) or wantsAdopted(name);
        }
        if (std.mem.eql(u8, kind, "EnumDecl")) return wantsEnum(name);
        if (std.mem.eql(u8, kind, "RecordDecl") or std.mem.eql(u8, kind, "TypedefDecl")) {
            return wantsStruct(name);
        }
        return false;
    }

    fn declaration(self: *Model, value: Value) !void {
        const inner = try optionalList(value, "inner");
        if (try isKind(value, "ObjCCategoryDecl")) return self.category(value, inner orelse &.{});
        const name = try optionalString(value, "name") orelse {
            if (!try isKind(value, "RecordDecl")) return;
            self.anonymous_fields = if (inner) |list| try self.fields(list) else null;
            return;
        };

        if (try isKind(value, "TypedefDecl") and wantsStruct(name) and
            !self.structs.contains(name))
        {
            if (self.anonymous_fields) |pending| {
                if (pending.len > 0) {
                    try self.structs.put(self.arena, name, .{ .name = name, .fields = pending });
                }
            }
            self.anonymous_fields = null;
            return;
        }

        // Without an `inner`, a forward declaration.
        const list = inner orelse return;
        if (try isKind(value, "ObjCInterfaceDecl") and wantsClass(name)) {
            const class = try self.classNamed(name);
            if (try member(value, "super")) |super| {
                class.superclass = try requiredString(super, "name");
            }
            try self.noteAdopted(class, value);
            try self.methods(class, list);
        } else if (try isKind(value, "ObjCProtocolDecl")) {
            if (wantsProtocol(name)) try self.addProtocol(value, name, list);
            if (wantsAdopted(name)) {
                const entry = try self.adopted.getOrPut(self.arena, name);
                if (!entry.found_existing) entry.value_ptr.* = .{ .name = name };
                try self.methods(entry.value_ptr, list);
            }
        } else if (try isKind(value, "RecordDecl") and wantsStruct(name) and
            !self.structs.contains(name))
        {
            const found = try self.fields(list);
            if (found.len > 0) {
                try self.structs.put(self.arena, name, .{ .name = name, .fields = found });
            }
        } else if (try isKind(value, "EnumDecl") and wantsEnum(name) and
            !self.enums.contains(name))
        {
            try self.addEnum(value, name, list);
        }
    }

    /// Adds a category's methods to its class. It may have no name of its own.
    fn category(self: *Model, value: Value, inner: []const Value) !void {
        const interface = try requiredString(
            try member(value, "interface") orelse return error.UnexpectedDump,
            "name",
        );
        if (!wantsClass(interface)) return;
        const class = try self.classNamed(interface);
        try self.noteAdopted(class, value);
        try self.methods(class, inner);
    }

    /// Remembers which `adopted` protocols `value`, a class or a category of it, takes on.
    fn noteAdopted(self: *Model, class: *Class, value: Value) !void {
        for (try optionalList(value, "protocols") orelse &.{}) |protocol| {
            const name = try requiredString(protocol, "name");
            if (!wantsAdopted(name) or contains(class.adopts.items, name)) continue;
            try class.adopts.append(self.arena, name);
        }
    }

    /// Gives each class the methods of the protocols it adopts, after its own, which come first
    /// where both declare one. Called once everything is loaded, since a class can come before
    /// its protocol.
    fn adopt(self: *Model) !void {
        for (self.classes.values()) |*class| {
            for (class.adopts.items) |name| {
                const protocol = self.adopted.get(name) orelse return error.UnexpectedDump;
                for (protocol.methods.items) |method| {
                    const key = try Class.key(self.arena, method);
                    if ((try class.seen.getOrPut(self.arena, key)).found_existing) continue;
                    try class.methods.append(self.arena, method);
                }
            }
        }
    }

    fn addProtocol(self: *Model, value: Value, name: []const u8, inner: []const Value) !void {
        const entry = try self.protocols.getOrPut(self.arena, name);
        if (!entry.found_existing) entry.value_ptr.* = .{ .name = name, .is_protocol = true };
        // A protocol's parent is its "superclass" here: the first one
        // it adopts that is also being generated.
        if (entry.value_ptr.superclass == null) {
            for (try optionalList(value, "protocols") orelse &.{}) |parent| {
                const parent_name = try requiredString(parent, "name");
                if (wantsProtocol(parent_name)) {
                    entry.value_ptr.superclass = parent_name;
                    break;
                }
            }
        }
        try self.methods(entry.value_ptr, inner);
    }

    fn addEnum(self: *Model, value: Value, name: []const u8, inner: []const Value) !void {
        var constants: std.ArrayList(Constant) = .empty;
        var flags = false;
        var next_value: i128 = 0;
        for (inner) |child| {
            if (try isKind(child, "FlagEnumAttr")) flags = true;
            if (!try isKind(child, "EnumConstantDecl")) continue;
            const constant_value = try constantValue(child) orelse next_value;
            try constants.append(self.arena, .{
                .name = try requiredString(child, "name"),
                .value = constant_value,
            });
            next_value = constant_value + 1;
        }
        if (constants.items.len == 0) return; // a redeclaration
        const has_underlying = try member(value, "fixedUnderlyingType") != null;
        try self.enums.put(self.arena, name, .{
            .name = name,
            .underlying = if (has_underlying)
                try TypeRef.from(value, "fixedUnderlyingType")
            else
                null,
            .flags = flags,
            .constants = constants.items,
        });
    }

    fn fields(self: *Model, inner: []const Value) ![]const Param {
        var list: std.ArrayList(Param) = .empty;
        for (inner) |child| {
            if (!try isKind(child, "FieldDecl")) continue;
            try list.append(self.arena, .{
                .name = try requiredString(child, "name"),
                .type = try .from(child, "type"),
            });
        }
        return list.items;
    }

    fn classNamed(self: *Model, name: []const u8) !*Class {
        const entry = try self.classes.getOrPut(self.arena, name);
        if (!entry.found_existing) entry.value_ptr.* = .{ .name = name };
        return entry.value_ptr;
    }

    fn methods(self: *Model, class: *Class, inner: []const Value) !void {
        // Whether each property -- by name, and by getter -- was declared
        // with explicit nullability. See `recoverNullability`.
        var explicit: std.StringHashMapUnmanaged(bool) = .empty;
        for (inner) |child| {
            if (try isKind(child, "ObjCTypeParamDecl")) {
                try self.type_params.put(self.arena, try requiredString(child, "name"), {});
                continue;
            }
            if (!try isKind(child, "ObjCPropertyDecl")) continue;
            const flagged = try flag(child, "nullability");
            try explicit.put(self.arena, try requiredString(child, "name"), flagged);
            if (try member(child, "getter")) |getter| {
                if (try optionalString(getter, "name")) |g| {
                    try explicit.put(self.arena, g, flagged);
                }
            }
        }

        for (inner) |child| {
            if (!try isKind(child, "ObjCMethodDecl")) continue;
            if (try hasAttr(child, "UnavailableAttr")) continue;

            const selector = try requiredString(child, "name");
            if (selector.len == 0) return error.UnexpectedDump;
            const instance = try flag(child, "instance");
            const key = try std.fmt.allocPrint(
                self.arena,
                "{c}{s}",
                .{ @as(u8, if (instance) '-' else '+'), selector },
            );
            if ((try class.seen.getOrPut(self.arena, key)).found_existing) continue;

            const implicit = try flag(child, "isImplicit");
            const accessor = if (implicit) try accessorProperty(self.arena, selector) else "";
            const property: ?bool = if (implicit)
                explicit.get(accessor) orelse explicit.get(selector)
            else
                null;

            const params = try self.parameters(child);
            for (params) |*param| param.type = try self.recoverNullability(param.type, property);
            try class.methods.append(self.arena, .{
                .selector = selector,
                .instance = instance,
                .returns = try self.recoverNullability(try .from(child, "returnType"), property),
                .params = params,
                .variadic = try flag(child, "variadic"),
            });
        }
    }

    /// A property's accessor inside `NS_ASSUME_NONNULL` is non-null, and
    /// clang spells that as `_Nonnull` -- except when the property carries
    /// an availability macro, when the spelling is `API_AVAILABLE(...) T *`
    /// and the implicit nullability is gone. The property declaration still
    /// says whether nullability was written out, which inside those regions
    /// means `nullable`; otherwise the region's non-null applies.
    fn recoverNullability(self: *Model, t: TypeRef, explicitly: ?bool) !TypeRef {
        const flagged = explicitly orelse return t;
        const q = t.qual;
        const annotated = std.mem.indexOf(u8, q, "_Nonnull") != null or
            std.mem.indexOf(u8, q, "_Nullable") != null or
            std.mem.indexOf(u8, q, "_Null_unspecified") != null;
        const macro_spelled = std.mem.indexOf(
            u8,
            q,
            "API_",
        ) != null or std.mem.indexOf(u8, q, "NS_") != null;
        if (annotated or !macro_spelled) return t;
        return .{
            .qual = try std.fmt.allocPrint(
                self.arena,
                "{s} {s}",
                .{ q, if (flagged) "_Nullable" else "_Nonnull" },
            ),
            .desugared = t.desugared,
        };
    }

    // -- writing Zig ---------------------------------------------------

    fn emit(self: *Model, w: *std.Io.Writer) !void {
        try w.print(
            templates.file,
            .{ manifest.framework, lowerFramework(), 8, 9, 5, 11, manifest.framework },
        );

        try self.nameGlobals();
        for (manifest.structs) |name| {
            const record = self.structs.get(name) orelse {
                try w.print("\n// Not generated: struct {s}, which was not found.\n", .{name});
                continue;
            };
            try self.emitStruct(w, record);
        }
        for (manifest.enums) |name| {
            const e = self.enums.get(name) orelse {
                try w.print(
                    "\n// Not generated: enum {s}, which the SDK does not declare as an enum.\n",
                    .{name},
                );
                continue;
            };
            try self.emitEnum(w, e);
        }
        for (manifest.integers) |name| {
            // Each is listed for its constants, so the manifest is wrong if there are none.
            try self.emitEnum(w, self.enums.get(name) orelse return error.UnexpectedDump);
        }
        for (manifest.classes) |name| {
            const class = self.classes.getPtr(name) orelse {
                try w.print("\n// Not generated: class {s}, which was not found.\n", .{name});
                continue;
            };
            try self.emitClass(w, class);
        }
        for (manifest.protocols) |name| {
            const protocol = self.protocols.getPtr(name) orelse {
                try w.print("\n// Not generated: protocol {s}, which was not found.\n", .{name});
                continue;
            };
            try self.emitClass(w, protocol);
        }
        for (manifest.strings) |entry| {
            const s = namedString(entry[0]).?; // It is in the manifest.
            try self.emitNamedString(w, s);
        }
        try self.emitGlobals(w);
    }

    /// A type for one kind of string, with the SDK's constants of that type.
    fn emitNamedString(self: *Model, w: *std.Io.Writer, s: NamedString) !void {
        assert(s.typedef.len > 0);
        const zig_name = stripPrefix(s.typedef);
        try w.print(templates.named_string, .{ s.typedef, zig_name });
        var names: std.ArrayList([]const u8) = .empty;
        // What the template declares, and calls its parameters.
        try names.appendSlice(
            self.arena,
            &.{ "from", "string", "eql", "object", "text", "self", "other" },
        );
        const own = names.items.len;
        for (self.globals.values()) |g| {
            if (g.params != null) continue;
            const cleaned = try clean(self.arena, g.type.qual);
            if (!std.mem.eql(u8, stripPointers(cleaned.text).base, s.typedef)) continue;
            const short = try globalName(self.arena, s.ownPart(g.name));
            const name = try self.unusedName(short, &.{}, names.items);
            try names.append(self.arena, name);
            const global_name = self.global_names.get(g.name).?; // `nameGlobals` names them all.
            try w.print(templates.named_constant, .{ g.name, ident(name), ident(global_name) });
        }
        // Each is listed for its constants, so the manifest is wrong if there are none.
        if (names.items.len == own) return error.UnexpectedDump;
        try w.writeAll("};\n");
    }

    fn nameGlobals(self: *Model) !void {
        const declared = [_][]const u8{
            "objc",          "foundation", "cg",     "io_surface", "core_video",
            "core_media",    "inherits",   "lookUp", "framework",  "missing",
            "uniform_types", "app_kit",
        };
        for (declared) |n| {
            try self.file_scope.put(self.arena, n, {});
        }
        for (self.globals.values()) |g| {
            const name = try self.unusedName(
                try globalName(self.arena, g.name),
                &.{&self.file_scope},
                &.{},
            );
            try self.file_scope.put(self.arena, name, {});
            try self.global_names.put(self.arena, g.name, name);
        }
    }

    /// `name`, with as many underscores after it as it takes to be none of
    /// `used` and in none of `scopes`.
    fn unusedName(
        self: *Model,
        name: []const u8,
        scopes: []const *const std.StringHashMapUnmanaged(void),
        used: []const []const u8,
    ) ![]const u8 {
        var candidate = name;
        for (0..rename_max) |_| {
            const in_scope = for (scopes) |scope| {
                if (scope.contains(candidate)) break true;
            } else false;
            if (!in_scope and !contains(used, candidate)) return candidate;
            candidate = try std.fmt.allocPrint(self.arena, "{s}_", .{candidate});
        }
        return error.TooManyRenames;
    }

    /// Each constant as a function returning it, and each C function as a
    /// Zig one: declared against C types, wrapped with the mapped ones.
    fn emitGlobals(self: *Model, w: *std.Io.Writer) !void {
        if (self.globals.count() == 0) return;
        try w.writeAll(
            "\n// -- constants and functions -----------------------------------------------\n",
        );
        var dummy: Class = .{ .name = manifest.framework };
        var skipped: std.ArrayList([]const u8) = .empty;

        for (self.globals.values()) |g| {
            const zig_type = self.zigType(&dummy, g.type, .result) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unsupported => {
                    try skipped.append(
                        self.arena,
                        try std.fmt.allocPrint(self.arena, "{s}: {s}", .{ g.name, g.type.qual }),
                    );
                    continue;
                },
            };
            const params = g.params orelse {
                try self.emitConstant(w, g, zig_type);
                continue;
            };
            const param_types = self.zigTypes(&dummy, params) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unsupported => {
                    try skipped.append(
                        self.arena,
                        try std.fmt.allocPrint(self.arena, "{s}()", .{g.name}),
                    );
                    continue;
                },
            };
            try self.emitFunction(w, g, zig_type, params, param_types);
        }
        if (skipped.items.len > 0) {
            try w.writeAll("\n// Not generated:\n");
            for (skipped.items) |line| try w.print("//   {s}\n", .{line});
        }
    }

    /// The Zig spelling of each parameter's type, or `error.Unsupported`
    /// when one has none.
    fn zigTypes(
        self: *Model,
        class: *Class,
        params: []const Param,
    ) error{ Unsupported, OutOfMemory }![]const []const u8 {
        const types = try self.arena.alloc([]const u8, params.len);
        for (params, types) |param, *t| t.* = try self.zigType(class, param.type, .param);
        return types;
    }

    fn emitConstant(self: *Model, w: *std.Io.Writer, g: Global, zig_type: []const u8) !void {
        assert(g.params == null);
        assert(zig_type.len > 0);
        // A constant is resolved when the program is linked; one
        // that is not marked nullable is not nil.
        const nullable = std.mem.indexOf(u8, g.type.qual, "_Nullable") != null;
        const constant_type = if (zig_type[0] == '?' and !nullable) zig_type[1..] else zig_type;
        const a = self.arena;
        try w.print("\n/// `{s}`.\n", .{g.name});
        try writeList(
            w,
            0,
            try std.fmt.allocPrint(a, "pub fn {f}(", .{ident(self.global_names.get(g.name).?)}),
            &.{},
            try std.fmt.allocPrint(a, ") {s} {{", .{constant_type}),
        );
        try writeList(w, 4, "const symbol = @extern(", &.{
            try std.fmt.allocPrint(a, "?*const objc.abi.Abi({s})", .{constant_type}),
            try std.fmt.allocPrint(a, ".{{ .name = \"{s}\", .linkage = .weak }}", .{g.name}),
        }, try std.fmt.allocPrint(a, ") orelse missing(\"{s}\");", .{g.name}));
        try writeList(w, 4, "return objc.abi.fromAbi(", &.{ constant_type, "symbol.*" }, ");");
        try w.writeAll("}\n");
    }

    fn emitFunction(
        self: *Model,
        w: *std.Io.Writer,
        g: Global,
        zig_type: []const u8,
        params: []const Param,
        param_types: []const []const u8,
    ) !void {
        assert(params.len == param_types.len);
        const a = self.arena;
        const name = self.global_names.get(g.name).?;
        const owned = std.mem.indexOf(
            u8,
            g.name,
            "Create",
        ) != null or std.mem.indexOf(u8, g.name, "Copy") != null;
        try w.print("\n/// `{s}`.\n", .{g.name});
        if (owned) try w.writeAll("/// What it returns is yours to release.\n");
        var names: std.ArrayList([]const u8) = .empty;
        const declared = try a.alloc([]const u8, params.len);
        const c_types = try a.alloc([]const u8, params.len);
        const converted = try a.alloc([]const u8, params.len);
        for (params, param_types, declared, c_types, converted) |p, t, *d, *c, *v| {
            const pname = try self.unusedName(
                try self.snake(p.name),
                &.{&self.file_scope},
                names.items,
            );
            try names.append(a, pname);
            d.* = try std.fmt.allocPrint(a, "{f}: {s}", .{ ident(pname), t });
            c.* = try std.fmt.allocPrint(a, "objc.abi.Abi({s})", .{t});
            v.* = try std.fmt.allocPrint(a, "objc.abi.toAbi({s}, {f})", .{ t, ident(pname) });
        }
        const head = try std.fmt.allocPrint(a, "pub fn {f}(", .{ident(name)});
        try writeList(w, 0, head, declared, try std.fmt.allocPrint(a, ") {s} {{", .{zig_type}));
        // The C function's type, named, so that the lookup fits on a line.
        try writeList(
            w,
            4,
            "const CFunction = fn (",
            c_types,
            try std.fmt.allocPrint(a, ") callconv(.c) objc.abi.Abi({s});", .{zig_type}),
        );
        try writeList(w, 4, "const function = @extern(", &.{
            "?*const CFunction",
            try std.fmt.allocPrint(a, ".{{ .name = \"{s}\", .linkage = .weak }}", .{g.name}),
        }, try std.fmt.allocPrint(a, ") orelse missing(\"{s}\");", .{g.name}));
        try writeList(
            w,
            4,
            try std.fmt.allocPrint(a, "return objc.abi.fromAbi({s}, function(", .{zig_type}),
            converted,
            "));",
        );
        try w.writeAll("}\n");
    }

    fn emitStruct(self: *Model, w: *std.Io.Writer, record: Record) !void {
        var dummy: Class = .{ .name = record.name };
        try w.print(
            "\n/// `{s}`.\npub const {s} = extern struct {{\n",
            .{ record.name, stripPrefix(record.name) },
        );
        for (record.fields) |field| {
            const t = self.zigType(&dummy, field.type, .param) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unsupported => {
                    try w.print(
                        "    // Not generated: field {s}, of type {s}\n",
                        .{ field.name, field.type.qual },
                    );
                    continue;
                },
            };
            try w.print("    {f}: {s},\n", .{ ident(try self.snake(field.name)), t });
        }
        try w.writeAll("};\n");
    }

    /// `pub const signatures`: each method's Zig function type, without
    /// the receiver, keyed `-selector` or `+selector`.
    /// `objc.Subclass` checks an override against these. A method with a
    /// block parameter has no single type and is left out.
    fn emitSignatures(self: *Model, w: *std.Io.Writer, class: *Class, list: []const Method) !void {
        try w.writeAll(
            "\n    /// Each method's signature, for `objc.Subclass` to check overrides against.\n",
        );
        try w.writeAll("    pub const signatures = struct {\n");
        for (list) |m| {
            if (try self.unsupportedReason(class, m) != null) continue;
            const result = try self.zigType(class, m.returns, .result);
            const params = try self.arena.alloc([]const u8, m.params.len);
            var generic = false;
            for (m.params, params) |p, *t| {
                t.* = try self.zigType(class, p.type, .param);
                if (std.mem.eql(u8, t.*, "anytype")) generic = true;
            }
            if (generic) continue;
            // Keyed as Objective-C writes them, `-drawRect:` and `+new`, so
            // that no key can be the name of a type.
            const key = try std.fmt.allocPrint(self.arena, "pub const @\"{c}{s}\" =", .{
                @as(u8, if (m.instance) '-' else '+'), m.selector,
            });
            const tail = try std.fmt.allocPrint(self.arena, ") {s};", .{result});
            const head_fits = 8 + key.len + " fn (".len <= line_columns_max;
            if (!head_fits or (params.len == 0 and
                8 + key.len + " fn (".len + tail.len > line_columns_max))
            {
                // Breaking inside the parentheses is not enough, so the break goes after the `=`.
                try w.print("        {s}\n", .{key});
                try writeList(w, 12, "fn (", params, tail);
            } else {
                try writeList(
                    w,
                    8,
                    try std.fmt.allocPrint(self.arena, "{s} fn (", .{key}),
                    params,
                    tail,
                );
            }
        }
        try w.writeAll("    };\n");
    }

    fn emitEnum(self: *Model, w: *std.Io.Writer, e: Enum) !void {
        const zig_name = stripPrefix(e.name);
        const backing = if (e.underlying) |u|
            scalar(u.qual) orelse scalar(u.desugared orelse "") orelse "c_int"
        else
            "c_int";
        const prefix = e.prefix orelse constantPrefix(e);

        try w.print("\n/// `{s}`.\n", .{e.name});
        if (e.flags) {
            try self.emitFlags(w, e, zig_name, backing, prefix);
        } else {
            try self.emitChoices(w, e, zig_name, backing, prefix);
        }
    }

    /// A set of flags, as a packed struct of `bool`s.
    fn emitFlags(
        self: *Model,
        w: *std.Io.Writer,
        e: Enum,
        zig_name: []const u8,
        backing: []const u8,
        prefix: []const u8,
    ) !void {
        const bits = backingBits(backing);
        assert(bits <= 64);
        try w.print("pub const {s} = packed struct(u{d}) {{\n", .{ zig_name, bits });
        var owner: [64]?[]const u8 = @splat(null);
        for (e.constants) |c| {
            const unsigned: u64 = @truncate(@as(u128, @bitCast(c.value)));
            if (unsigned != 0 and std.math.isPowerOfTwo(unsigned)) {
                const bit = std.math.log2_int(u64, unsigned);
                if (bit < bits and owner[bit] == null) owner[bit] = c.name;
            }
        }
        var bit: usize = 0;
        while (bit < bits) {
            if (owner[bit]) |name| {
                try w.print(
                    "    {f}: bool = false,\n",
                    .{ident(try self.snake(name[prefix.len..]))},
                );
                bit += 1;
            } else {
                const start = bit;
                while (bit < bits and owner[bit] == null) bit += 1;
                try w.print("    _{d}: u{d} = 0,\n", .{ start, bit - start });
            }
        }
        for (e.constants) |c| {
            const unsigned: u64 = @truncate(@as(u128, @bitCast(c.value)));
            const is_field = unsigned != 0 and std.math.isPowerOfTwo(unsigned) and
                std.mem.eql(u8, owner[std.math.log2_int(u64, unsigned)] orelse "", c.name);
            if (is_field) continue;
            const constant_head = try std.fmt.allocPrint(self.arena, "    pub const {f}: {s} =", .{
                ident(try self.snake(c.name[prefix.len..])), zig_name,
            });
            const value = try std.fmt.allocPrint(
                self.arena,
                "@fromBackingInt(0x{x});",
                .{unsigned},
            );
            // `zig fmt` keeps a break after the `=`, indented.
            const fits = constant_head.len + 1 + value.len <= line_columns_max;
            try w.print("{s}{s}{s}\n", .{ constant_head, if (fits) " " else "\n        ", value });
        }
        try w.writeAll("};\n");
    }

    /// One of several values, as an enum that stays open: a newer macOS may
    /// return one that the SDK did not have.
    fn emitChoices(
        self: *Model,
        w: *std.Io.Writer,
        e: Enum,
        zig_name: []const u8,
        backing: []const u8,
        prefix: []const u8,
    ) !void {
        assert(e.constants.len > 0);
        try w.print("pub const {s} = enum({s}) {{\n", .{ zig_name, backing });
        var seen: std.AutoHashMapUnmanaged(i128, []const u8) = .empty;
        var aliases: std.ArrayList(Constant) = .empty;
        for (e.constants) |c| {
            const found = try seen.getOrPut(self.arena, c.value);
            if (found.found_existing) {
                try aliases.append(self.arena, c);
                continue;
            }
            found.value_ptr.* = c.name;
            try w.print(
                "    {f} = {d},\n",
                .{ ident(try self.snake(c.name[prefix.len..])), c.value },
            );
        }
        try w.writeAll("    _,\n");
        for (aliases.items) |c| {
            const original = seen.get(c.value).?;
            const alias = try self.snake(c.name[prefix.len..]);
            const target = try self.snake(original[prefix.len..]);
            if (std.mem.eql(u8, alias, target)) continue;
            try w.print(
                "    pub const {f}: {s} = .{f};\n",
                .{ ident(alias), zig_name, ident(target) },
            );
        }
        try w.writeAll("};\n");
    }

    fn isGenerated(name: []const u8) bool {
        return wantsClass(name) or wantsProtocol(name);
    }

    /// A generated class or protocol by name.
    fn container(self: *Model, name: []const u8) ?*Class {
        return self.classes.getPtr(name) orelse self.protocols.getPtr(name);
    }

    /// Everything in a wrapper that comes before the SDK's own methods.
    fn emitClassStart(w: *std.Io.Writer, class: *const Class) !void {
        assert(class.name.len > 0);
        const zig_name = stripPrefix(class.name);
        const super: []const u8 = if (class.superclass) |s|
            (if (isGenerated(s)) stripPrefix(s) else externalClass(s) orelse "objc.Object")
        else
            "objc.Object";

        if (class.is_protocol) try w.print(templates.protocol, .{
            class.name,
            if (class.superclass != null) ", which extends `" else "",
            class.superclass orelse "",
            if (class.superclass != null) "`" else "",
            zig_name,
            super,
            class.name,
            class.name,
        }) else try w.print(templates.class, .{
            class.name,
            if (class.superclass != null) ", a subclass of `" else "",
            class.superclass orelse "",
            if (class.superclass != null) "`" else "",
            zig_name,
            super,
            class.name,
            class.name,
            class.name,
        });
    }

    fn emitClass(self: *Model, w: *std.Io.Writer, class: *Class) !void {
        try emitClassStart(w, class);

        // Names the struct already uses, which a method must not take.
        var taken: std.StringHashMapUnmanaged(void) = .empty;
        const declared = [_][]const u8{
            "object", "Self",    "Super",       "class_name", "protocol_name",
            "class",  "alloc",   "new",         "from",       "into",
            "retain", "release", "autorelease", "signatures", "classExists",
        };
        for (declared) |n| {
            try taken.put(self.arena, n, {});
        }

        const all = try self.inheritedMethods(class);
        var skipped: std.ArrayList([]const u8) = .empty;
        var method_names: std.ArrayList([]const u8) = .empty;
        for (all) |entry| {
            const m = entry.method;
            var name = try methodName(self.arena, m.selector);
            if (!m.instance and taken.contains(name)) {
                const initial = std.ascii.toUpper(name[0]);
                name = try std.fmt.allocPrint(self.arena, "class{c}{s}", .{ initial, name[1..] });
            }
            name = try self.unusedName(name, &.{&taken}, &.{});
            try taken.put(self.arena, name, {});
            try method_names.append(self.arena, name);
        }

        for (all, method_names.items) |entry, name| {
            const m = entry.method;
            if (try self.unsupportedReason(class, m)) |why| {
                // An ancestor's gaps are listed on the ancestor.
                if (entry.origin.ptr != class.name.ptr) continue;
                const line = try std.fmt.allocPrint(self.arena, "{c}[{s} {s}]: {s}", .{
                    @as(u8, if (m.instance) '-' else '+'), class.name, m.selector, why,
                });
                try skipped.append(self.arena, line);
            } else {
                try self.emitMethod(w, class, entry.origin, m, name, &taken);
            }
        }
        try self.emitSignatures(w, class, class.methods.items);
        if (skipped.items.len > 0) {
            try w.writeAll("\n    // Not generated:\n");
            for (skipped.items) |line| try w.print("    //   {s}\n", .{line});
        }
        try w.writeAll("};\n");
    }

    /// A method, and the class or protocol that declares it.
    const Entry = struct { method: Method, origin: []const u8 };

    fn inheritedMethods(self: *Model, class: *Class) ![]const Entry {
        // Its own methods, then each generated ancestor's that it does not
        // redeclare -- so that `window.becomeFirstResponder()` works without
        // `into(Responder)` first.
        var all: std.ArrayList(Entry) = .empty;
        var keys: std.StringHashMapUnmanaged(void) = .empty;
        var current = class;
        for (0..ancestors_max) |_| {
            for (current.methods.items) |m| {
                // A protocol's class methods have no class to be sent to.
                if (class.is_protocol and !m.instance) continue;
                if ((try keys.getOrPut(self.arena, try Class.key(self.arena, m))).found_existing) {
                    continue;
                }
                try all.append(self.arena, .{ .method = m, .origin = current.name });
            }
            const next = current.superclass orelse return all.items;
            if (!isGenerated(next)) return all.items;
            current = self.container(next) orelse return all.items;
        }
        return error.TooManyAncestors;
    }

    /// Why `m` cannot be generated, or null when it can.
    fn unsupportedReason(self: *Model, class: *Class, m: Method) Allocator.Error!?[]const u8 {
        if (m.variadic) return "variadic";
        if (!try self.isSupported(class, m.returns, .result)) return typeReason(m.returns);
        for (m.params) |p| {
            if (!try self.isSupported(class, p.type, .param)) return typeReason(p.type);
        }
        return null;
    }

    fn isSupported(
        self: *Model,
        class: *Class,
        t: TypeRef,
        position: Position,
    ) Allocator.Error!bool {
        // Only whether there is a spelling matters here, not what it is.
        _ = self.zigType(class, t, position) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported => return false,
        };
        return true;
    }

    /// A skipped method is described by the C type that stopped it.
    fn typeReason(t: TypeRef) []const u8 {
        return t.qual;
    }

    fn emitMethod(
        self: *Model,
        w: *std.Io.Writer,
        class: *Class,
        origin: []const u8,
        m: Method,
        name: []const u8,
        taken: *std.StringHashMapUnmanaged(void),
    ) !void {
        const result = try self.zigType(class, m.returns, .result);

        const a = self.arena;
        try w.writeAll("\n");
        try writeSelectorDoc(w, 4, if (m.instance) '-' else '+', origin, m.selector);

        // `self` is taken before the first of them.
        var names: std.ArrayList([]const u8) = .empty;
        try names.append(a, "self");
        var declared: std.ArrayList([]const u8) = .empty;
        if (m.instance) try declared.append(a, "self: Self");
        for (m.params) |p| {
            const pname = try self.unusedName(
                try self.snake(p.name),
                &.{ taken, &self.file_scope },
                names.items,
            );
            try names.append(a, pname);
            try declared.append(
                a,
                try std.fmt.allocPrint(
                    a,
                    "{f}: {s}",
                    .{ ident(pname), try self.zigType(class, p.type, .param) },
                ),
            );
        }
        const head = try std.fmt.allocPrint(a, "pub fn {f}(", .{ident(name)});
        try writeList(w, 4, head, declared.items, try std.fmt.allocPrint(a, ") {s} {{", .{result}));

        var args: std.ArrayList(u8) = .empty;
        for (names.items[1..], 0..) |pname, i| {
            try args.appendSlice(a, if (i == 0) " " else ", ");
            try args.print(a, "{f}", .{ident(pname)});
        }
        if (names.items.len > 1) try args.append(a, ' ');
        const receiver = if (m.instance) "self.object" else "class()";
        try writeList(w, 8, try std.fmt.allocPrint(a, "return {s}.msgSend(", .{receiver}), &.{
            result,
            try std.fmt.allocPrint(a, "\"{s}\"", .{m.selector}),
            try std.fmt.allocPrint(a, ".{{{s}}}", .{args.items}),
        }, ");");
        try w.writeAll("    }\n");
    }

    // -- types ---------------------------------------------------------

    const Position = enum { param, result };

    /// The Zig spelling of a C type, or `error.Unsupported`.
    fn zigType(
        self: *Model,
        class: *Class,
        t: TypeRef,
        position: Position,
    ) error{ Unsupported, OutOfMemory }![]const u8 {
        if (try self.spell(class, t.qual, position)) |s| return s;
        if (t.desugared) |d| if (try self.spell(class, d, position)) |s| return s;
        return error.Unsupported;
    }

    // R1 exception: `spell` and `callable` MAY call each other, because a block's parameters can be
    // blocks, and what is worked out for one needs a frame's worth of state. `type_depth_max` MUST
    // bound how deep they go.
    fn spell(
        self: *Model,
        class: *Class,
        raw_type: []const u8,
        position: Position,
    ) Allocator.Error!?[]const u8 {
        // Every type now maps the same way in and out; blocks, which once
        // could only go in, were the last to differ.
        _ = position;
        // A typedef can lead back to itself; nothing real nests this deep.
        if (self.type_depth == type_depth_max) return null;
        self.type_depth += 1;
        defer self.type_depth -= 1;

        const cleaned = try clean(self.arena, raw_type);
        const text = cleaned.text;
        const optional = !cleaned.nonnull;

        // A block or a C function pointer -- whichever comes first, since
        // either can take the other. Checked on the spelling as clang gave
        // it: cleaning moves the spaces in `(^ _Nonnull)`.
        const block_at = std.mem.indexOf(u8, raw_type, "(^");
        const pointer_at = std.mem.indexOf(u8, raw_type, "(*");
        if (block_at != null or pointer_at != null) {
            const is_block = pointer_at == null or (block_at != null and block_at.? < pointer_at.?);
            return try self.callable(class, raw_type, if (is_block) .block else .function_pointer);
        }
        if (std.mem.indexOfScalar(u8, text, '(') != null) return null;

        const pointer = stripPointers(text);
        return switch (pointer.depth) {
            0 => try self.spellValue(class, pointer.base, optional),
            1 => try self.spellPointer(raw_type, pointer.base, pointer.is_const, optional),
            2 => try self.spellDoublePointer(pointer.base),
            else => null,
        };
    }

    const Pointer = struct { base: []const u8, depth: usize, is_const: bool };

    /// What `text` points at, how many pointers away, and whether it is
    /// const.
    fn stripPointers(text: []const u8) Pointer {
        var depth: usize = 0;
        var base = text;
        // `NSString *const`: the pointer itself is const, which a value
        // read out of it does not care about.
        if (std.mem.endsWith(u8, base, "const") and base.len > 5 and
            (base[base.len - 6] == ' ' or base[base.len - 6] == '*'))
        {
            base = std.mem.trimEnd(u8, base[0 .. base.len - "const".len], " ");
        }
        while (std.mem.endsWith(u8, base, "*")) {
            depth += 1;
            base = std.mem.trimEnd(u8, base[0 .. base.len - 1], " ");
        }
        var is_const = std.mem.startsWith(u8, base, "const ");
        if (is_const) base = base["const ".len..];
        if (std.mem.endsWith(u8, base, " const")) {
            is_const = true;
            base = base[0 .. base.len - " const".len];
        }
        return .{ .base = base, .depth = depth, .is_const = is_const };
    }

    /// A type that is not a pointer, as C spells it.
    // R1 exception: this MAY call `spell`, which calls it, because a typedef names another type.
    // `type_depth_max` MUST bound how deep they go.
    fn spellValue(
        self: *Model,
        class: *Class,
        base: []const u8,
        optional: bool,
    ) Allocator.Error!?[]const u8 {
        if (std.mem.eql(u8, base, "void")) return "void";
        if (std.mem.eql(u8, base, "instancetype")) {
            return try self.maybeOptional(
                if (class.is_protocol) "objc.Object" else stripPrefix(class.name),
                optional,
            );
        }
        if (cgHandle(base)) |handle| return try self.maybeOptional(handle, optional);
        if (std.mem.startsWith(u8, base, "id<") and std.mem.endsWith(u8, base, ">")) {
            // One generated protocol: its wrapper. Otherwise a bare object.
            const inside = std.mem.trim(u8, base[3 .. base.len - 1], " ");
            const single = std.mem.indexOfScalar(u8, inside, ',') == null;
            const generated = single and wantsProtocol(inside);
            const wrapper = if (generated) stripPrefix(inside) else "objc.Object";
            return try self.maybeOptional(wrapper, optional);
        }
        if (std.mem.eql(u8, base, "id") or self.type_params.contains(base))
            return try self.maybeOptional("objc.Object", optional);
        if (std.mem.eql(u8, base, "SEL")) return try self.maybeOptional("objc.Sel", optional);
        // `Class<NSWindowRestoration>` is a class that adopts a protocol.
        if (std.mem.eql(u8, base, "Class") or std.mem.startsWith(u8, base, "Class<"))
            return try self.maybeOptional("objc.Class", optional);
        if (scalar(base)) |s| return s;
        // Before the typedefs, which would make a plain number of one.
        if (externalClass(base)) |wrapper| return wrapper;
        if (namedString(base)) |s| return try self.maybeOptional(stripPrefix(s.typedef), optional);
        if (wantsInteger(base) and self.enums.contains(base)) return stripPrefix(base);
        if (self.typedefs.get(base)) |target| {
            // Inside a block's parameters, where clang did not
            // desugar it: `NSModalResponse`, `NSErrorUserInfoKey`.
            if (scalar(target)) |s| return s;
            if (std.mem.indexOfScalar(u8, target, '*') != null and
                std.mem.indexOfScalar(u8, target, '(') == null)
            {
                return try self.spell(class, try std.fmt.allocPrint(self.arena, "{s}{s}", .{
                    target, if (optional) " _Nullable" else " _Nonnull",
                }), .param);
            }
        }
        if (structType(base)) |s| return s;
        const struct_name = if (std.mem.startsWith(u8, base, "struct "))
            base["struct ".len..]
        else
            base;
        if (self.structs.contains(struct_name)) return stripPrefix(struct_name);
        const enum_name = if (std.mem.startsWith(u8, base, "enum ")) base["enum ".len..] else base;
        if (self.enums.contains(enum_name)) return stripPrefix(enum_name);
        return null;
    }

    /// A pointer to `base`.
    fn spellPointer(
        self: *Model,
        raw_type: []const u8,
        base: []const u8,
        is_const: bool,
        optional: bool,
    ) Allocator.Error!?[]const u8 {
        if (std.mem.eql(u8, base, "char")) {
            return if (optional) "?[*:0]const u8" else "[*:0]const u8";
        }
        if (std.mem.eql(u8, base, "void")) {
            return if (is_const) "?*const anyopaque" else "?*anyopaque";
        }
        const unqualified = if (std.mem.indexOfScalar(u8, base, '<')) |a| base[0..a] else base;
        if (std.mem.eql(u8, base, "id") or std.mem.startsWith(u8, base, "id<") or
            self.type_params.contains(unqualified))
        {
            return try self.objectArray(raw_type, base, is_const);
        }
        if (scalar(base) orelse structType(base) orelse self.generatedStruct(base)) |s| {
            // An input handed over by pointer is, in C, nearly always
            // an array -- offsets, viewports, lengths -- and so are
            // bytes. A pointer to be written through is one value:
            // `BOOL *stop`, `NSRect *out`.
            const many = is_const or std.mem.eql(u8, s, "u8") or std.mem.eql(u8, s, "i8");
            return try std.fmt.allocPrint(self.arena, "?{s}{s}{s}", .{
                if (many) "[*]" else "*", if (is_const) "const " else "", s,
            });
        }
        // An opaque C handle -- `CGImageRef`, `NSModalSession` --
        // which Zig can carry without knowing what it points at.
        if (std.mem.startsWith(u8, base, "struct ")) {
            return if (is_const) "?*const anyopaque" else "?*anyopaque";
        }
        if (try self.objectType(base)) |object| return try self.maybeOptional(object, optional);
        return null;
    }

    /// A pointer to a pointer to `base`.
    fn spellDoublePointer(self: *Model, base: []const u8) Allocator.Error!?[]const u8 {
        // `NSError **` and friends: an out-parameter for an object.
        if (try self.objectType(base) != null or self.type_params.contains(base)) {
            return "?*objc.abi.Id";
        }
        // `unsigned char **`: an array of byte buffers, like the
        // planes of a bitmap.
        if (scalar(base)) |s| if (std.mem.eql(u8, s, "u8")) return "?[*]?[*]u8";
        return null;
    }

    /// A C function pointer, `R (*)(A, B)`, as a Zig one. The pieces go
    /// through the same mapping as any other type, and since every wrapper
    /// is the size of the pointer it holds, a Zig function taking wrappers
    /// is what the C caller expects.
    /// A block, `R (^ _Nonnull)(A, B)`, as `objc.BlockRef(fn (A, B) R)` --
    /// so only a block of that exact signature can be passed -- or a C
    /// function pointer, `R (* _Nonnull)(A, B)`, as a Zig one. The pieces
    /// go through the same mapping as any other type; every wrapper is the
    /// size of the pointer it holds, so a Zig function taking wrappers is
    /// what the C caller expects.
    // R1 exception: this MAY call `spell`, which calls it, because a block's parameters can be
    // blocks. `type_depth_max` MUST bound how deep they go.
    fn callable(
        self: *Model,
        class: *Class,
        text: []const u8,
        kind: enum { block, function_pointer },
    ) Allocator.Error!?[]const u8 {
        const marker = std.mem.indexOf(u8, text, if (kind == .block) "(^" else "(*").?;
        const marker_close = std.mem.indexOfScalarPos(u8, text, marker, ')') orelse return null;
        const result = try self.spell(
            class,
            std.mem.trim(u8, text[0..marker], " "),
            .result,
        ) orelse return null;
        const open = std.mem.indexOfScalarPos(u8, text, marker_close, '(') orelse return null;
        const close = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;

        var params: std.ArrayList(u8) = .empty;
        var pieces = TopLevel.init(text[open + 1 .. close]);
        var first = true;
        while (pieces.next()) |piece| {
            const trimmed = std.mem.trim(u8, piece, " ");
            if (trimmed.len == 0 or std.mem.eql(u8, trimmed, "void")) continue;
            const param = try self.spell(class, trimmed, .param) orelse return null;
            if (!first) try params.appendSlice(self.arena, ", ");
            try params.appendSlice(self.arena, param);
            first = false;
        }
        const qualifiers = text[marker..marker_close];
        const a = self.arena;
        return switch (kind) {
            // Unannotated is taken as nullable: passing null is then allowed
            // where it might be wrong, rather than refused where it is right.
            .block => block: {
                const nonnull = std.mem.indexOf(u8, qualifiers, "_Nonnull") != null;
                const optional = if (nonnull) "" else "?";
                break :block try std.fmt.allocPrint(a, "{s}objc.BlockRef(fn ({s}) {s})", .{
                    optional, params.items, result,
                });
            },
            .function_pointer => pointer: {
                const nullable = std.mem.indexOf(u8, qualifiers, "_Nullable") != null;
                const optional = if (nullable) "?" else "";
                break :pointer try std.fmt.allocPrint(a, "{s}*const fn ({s}) callconv(.c) {s}", .{
                    optional, params.items, result,
                });
            },
        };
    }

    fn generatedStruct(self: *Model, base: []const u8) ?[]const u8 {
        const name = if (std.mem.startsWith(u8, base, "struct ")) base["struct ".len..] else base;
        return if (self.structs.contains(name)) stripPrefix(name) else null;
    }

    /// A C array of objects, `id<MTLTexture> _Nullable const *`: a pointer
    /// to wrappers, which are pointer-sized, or to `objc.Nullable` wrappers
    /// where an element may be nil.
    fn objectArray(
        self: *Model,
        raw_type: []const u8,
        element: []const u8,
        is_const: bool,
    ) ![]const u8 {
        // Before the last `*` is the elements' nullability; after it, the
        // pointer's own.
        const last_star = std.mem.lastIndexOfScalar(u8, raw_type, '*').?;
        const elements_nullable = std.mem.indexOf(u8, raw_type[0..last_star], "_Nullable") != null;
        const optional = std.mem.indexOf(u8, raw_type[last_star..], "_Nonnull") == null;
        var wrapper: []const u8 = "objc.Object";
        if (std.mem.startsWith(u8, element, "id<")) {
            const inside = std.mem.trim(u8, element[3 .. element.len - 1], " ");
            if (std.mem.indexOfScalar(u8, inside, ',') == null and wantsProtocol(inside)) {
                wrapper = stripPrefix(inside);
            }
        }
        const item = if (elements_nullable)
            try std.fmt.allocPrint(self.arena, "objc.Nullable({s})", .{wrapper})
        else
            wrapper;
        return try std.fmt.allocPrint(self.arena, "{s}[*]{s}{s}", .{
            if (optional) "?" else "", if (is_const) "const " else "", item,
        });
    }

    fn maybeOptional(self: *Model, name: []const u8, optional: bool) ![]const u8 {
        return if (optional) try std.fmt.allocPrint(self.arena, "?{s}", .{name}) else name;
    }

    /// The wrapper for a pointer to class `base` -- which may carry
    /// generic arguments, `NSArray<NSWindow *>`, or protocols,
    /// `NSObject<NSCopying>` -- or null when `base` is not a class.
    fn objectType(self: *Model, base: []const u8) Allocator.Error!?[]const u8 {
        const angle = std.mem.indexOfScalar(u8, base, '<');
        const name = std.mem.trim(u8, if (angle) |a| base[0..a] else base, " ");
        if (!isClassName(name)) return null;

        const generics = if (angle) |a|
            base[a + 1 .. std.mem.lastIndexOfScalar(u8, base, '>') orelse base.len]
        else
            "";
        if (std.mem.eql(u8, name, "NSArray") or std.mem.eql(u8, name, "NSMutableArray")) {
            const element = try self.elementType(generics);
            return try std.fmt.allocPrint(self.arena, "foundation.{s}({s})", .{
                if (name.len == "NSArray".len) "Array" else "MutableArray", element,
            });
        }
        if (std.mem.eql(u8, name, "NSDictionary") or std.mem.eql(u8, name, "NSMutableDictionary")) {
            var key: []const u8 = "objc.Object";
            var value: []const u8 = "objc.Object";
            if (splitTopLevelComma(generics)) |parts| {
                key = try self.elementType(parts[0]);
                value = try self.elementType(parts[1]);
            }
            const mutable = name.len != "NSDictionary".len;
            const wrapper = if (mutable) "MutableDictionary" else "Dictionary";
            return try std.fmt.allocPrint(self.arena, "foundation.{s}({s}, {s})", .{
                wrapper, key, value,
            });
        }
        return plainClass(name);
    }

    /// A collection's element type: a known wrapper, or `objc.Object`.
    fn elementType(self: *Model, text: []const u8) Allocator.Error![]const u8 {
        const cleaned = try clean(self.arena, text);
        var t = cleaned.text;
        // `id<MTLDevice>`: the protocol's wrapper, when it is generated.
        if (std.mem.startsWith(u8, t, "id<") and std.mem.endsWith(u8, t, ">")) {
            const inside = std.mem.trim(u8, t[3 .. t.len - 1], " ");
            return if (std.mem.indexOfScalar(u8, inside, ',') == null and wantsProtocol(inside))
                stripPrefix(inside)
            else
                "objc.Object";
        }
        if (!std.mem.endsWith(u8, t, "*")) return "objc.Object";
        t = std.mem.trimEnd(u8, t[0 .. t.len - 1], " ");
        if (std.mem.indexOfScalar(u8, t, '<') != null) return "objc.Object";
        return if (isClassName(t)) plainClass(t) else "objc.Object";
    }

    /// The wrapper for class `name`, spelled without generic arguments.
    fn plainClass(name: []const u8) []const u8 {
        assert(std.mem.indexOfScalar(u8, name, '<') == null);
        const collections = .{
            .{ "NSArray", "foundation.Array(objc.Object)" },
            .{ "NSMutableArray", "foundation.MutableArray(objc.Object)" },
            .{ "NSDictionary", "foundation.Dictionary(objc.Object, objc.Object)" },
            .{ "NSMutableDictionary", "foundation.MutableDictionary(objc.Object, objc.Object)" },
        };
        inline for (collections) |entry| if (std.mem.eql(u8, name, entry[0])) return entry[1];
        if (foundationType(name)) |f| return f;
        if (std.mem.eql(u8, name, "Protocol")) return "objc.Protocol";
        if (wantsClass(name)) return stripPrefix(name);
        if (externalClass(name)) |wrapper| return wrapper;
        // Foundation's, generated there. In its own file, the line above has found it already.
        if (std.mem.eql(u8, name, "NSAttributedString")) return "foundation.all.AttributedString";
        return "objc.Object";
    }

    fn snake(self: *Model, raw_name: []const u8) ![]const u8 {
        // `BGRA8Unorm_sRGB` should read `bgra8_unorm_srgb`, not `..._s_rgb`.
        const name = try std.mem.replaceOwned(u8, self.arena, raw_name, "sRGB", "Srgb");
        var out: std.ArrayList(u8) = .empty;
        for (name, 0..) |c, i| {
            if (std.ascii.isUpper(c) and i > 0) {
                const previous = name[i - 1];
                const next_lower = i + 1 < name.len and std.ascii.isLower(name[i + 1]);
                if (std.ascii.isLower(previous) or std.ascii.isDigit(previous) or
                    (std.ascii.isUpper(previous) and next_lower)) try out.append(self.arena, '_');
            }
            try out.append(self.arena, std.ascii.toLower(c));
        }
        if (out.items.len == 0) try out.appendSlice(self.arena, "none");
        return out.items;
    }
};

// -- helpers ----------------------------------------------------------------

/// Writes `item` and a comma at `indent`. An item too long for the line is broken inside its first
/// `fn (...)` or `.{ ... }`, a part to a line, which is as far as the generated code ever needs.
fn writeItem(w: *std.Io.Writer, indent: usize, item: []const u8) std.Io.Writer.Error!void {
    assert(item.len > 0);
    try w.splatByteAll(' ', indent);
    const inside = if (indent + item.len + 1 <= line_columns_max) null else innerList(item);
    const span = inside orelse return w.print("{s},\n", .{item});
    assert(span.start <= span.end);
    try w.print("{s}\n", .{item[0..span.start]});
    var parts = TopLevel.init(item[span.start..span.end]);
    // Ends: each part takes at least its comma off the text.
    for (0..item.len + 1) |_| {
        const part = std.mem.trim(u8, parts.next() orelse break, " ");
        if (part.len == 0) continue;
        try w.splatByteAll(' ', indent + 4);
        try w.print("{s},\n", .{part});
    }
    try w.splatByteAll(' ', indent);
    try w.print("{s},\n", .{item[span.end..]});
}

const Inside = struct { start: usize, end: usize };

/// Where the inside of the first `fn (...)` or `.{ ... }` in `text` starts and ends.
fn innerList(text: []const u8) ?Inside {
    const function = std.mem.indexOf(u8, text, "fn (");
    const tuple = std.mem.indexOf(u8, text, ".{");
    const opener_at = if (function != null and (tuple == null or
        function.? < tuple.?)) function.? + 4 else (tuple orelse return null) + 2;
    var depth: usize = 1;
    for (text[opener_at..], opener_at..) |c, i| switch (c) {
        '(', '{' => depth += 1,
        ')', '}' => {
            depth -= 1;
            if (depth == 0) return .{ .start = opener_at, .end = i };
        },
        else => {},
    };
    return null;
}

/// Writes a method's doc comment, `-[Class selector:]`, at `indent`. A selector too long for one
/// line is broken after a colon, and loses its backticks, which cannot span lines.
fn writeSelectorDoc(
    w: *std.Io.Writer,
    indent: usize,
    kind: u8,
    origin: []const u8,
    selector: []const u8,
) !void {
    assert(selector.len > 0);
    const whole = indent + "/// `-[".len + origin.len + 1 + selector.len + "]`".len;
    if (whole <= line_columns_max) {
        try w.splatByteAll(' ', indent);
        return w.print("/// `{c}[{s} {s}]`\n", .{ kind, origin, selector });
    }
    try w.splatByteAll(' ', indent);
    try w.print("/// {c}[{s} ", .{ kind, origin });
    var column = indent + "/// -[ ".len + origin.len;
    var pieces = std.mem.splitScalar(u8, selector, ':');
    var first = true;
    // Ends: each piece takes a colon off the selector.
    for (0..selector.len + 1) |_| {
        const piece = pieces.next() orelse break;
        if (piece.len == 0) continue;
        const width = piece.len + 1;
        if (!first and column + width > line_columns_max - 1) {
            try w.writeAll("\n");
            try w.splatByteAll(' ', indent);
            try w.writeAll("/// ");
            column = indent + "/// ".len;
        }
        // A selector with arguments ends every piece with a colon; one without has one piece.
        try w.print("{s}{s}", .{ piece, if (selector[selector.len - 1] == ':') ":" else "" });
        column += width;
        first = false;
    }
    try w.writeAll("]\n");
}

/// Writes a line at `indent`: `head`, `items` separated by commas, and `tail`. When that is longer
/// than `line_columns_max`, each item goes on a line of its own with a trailing comma, which is
/// how `zig fmt` lays such a list out, so it keeps it.
fn writeList(
    w: *std.Io.Writer,
    indent: usize,
    head: []const u8,
    items: []const []const u8,
    tail: []const u8,
) std.Io.Writer.Error!void {
    assert(indent < line_columns_max);
    assert(head.len > 0);
    var width = indent + head.len + tail.len;
    for (items, 0..) |item, i| width += item.len + @as(usize, if (i > 0) 2 else 0);
    try w.splatByteAll(' ', indent);
    try w.writeAll(head);
    if (width <= line_columns_max or items.len == 0) {
        for (items, 0..) |item, i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll(item);
        }
    } else {
        try w.writeAll("\n");
        for (items) |item| try writeItem(w, indent + 4, item);
        try w.splatByteAll(' ', indent);
    }
    try w.print("{s}\n", .{tail});
}

const Span = struct { text: []const u8, end: usize };

/// The next complete `{...}` in `text`, skipping anything before it --
/// the dump prints each declaration as its own top-level object.
fn nextObject(text: []const u8) ?Span {
    const start = std.mem.indexOfScalar(u8, text, '{') orelse return null;
    var depth: usize = 0;
    var in_string = false;
    var i = start;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (in_string) {
            if (c == '\\') i += 1 else if (c == '"') in_string = false;
            continue;
        }
        switch (c) {
            '"' => in_string = true,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if (depth == 0) return .{ .text = text[start .. i + 1], .end = i + 1 };
            },
            else => {},
        }
    }
    return null;
}

/// Whether a spelling carries `API_UNAVAILABLE(..., macos, ...)` or
/// `__API_UNAVAILABLE`-style macros naming macOS.
fn unavailableOnMacos(spelling: []const u8) bool {
    var rest = spelling;
    while (std.mem.indexOf(u8, rest, "UNAVAILABLE(")) |at| {
        const open = at + "UNAVAILABLE(".len;
        const close = std.mem.indexOfScalarPos(u8, rest, open, ')') orelse return false;
        if (std.mem.indexOf(u8, rest[open..close], "macos") != null) return true;
        rest = rest[close..];
    }
    return false;
}

/// The string after the *last* `marker` in `text`.
fn lastString(text: []const u8, marker: []const u8) ?[]const u8 {
    const at = std.mem.lastIndexOf(u8, text, marker) orelse return null;
    return stringAfter(text[at..], marker);
}

/// The result type in a function type's spelling, `R (A, B)`: everything
/// before the parameter list's opening parenthesis.
fn resultOf(function_type: []const u8) ?[]const u8 {
    const trimmed = std.mem.trimEnd(u8, function_type, " ");
    if (trimmed.len == 0 or trimmed[trimmed.len - 1] != ')') return null;
    var depth: usize = 0;
    var i = trimmed.len;
    while (i > 0) {
        i -= 1;
        switch (trimmed[i]) {
            ')' => depth += 1,
            '(' => {
                depth -= 1;
                if (depth == 0) return std.mem.trim(u8, trimmed[0..i], " ");
            },
            else => {},
        }
    }
    return null;
}

/// The JSON string that follows `marker` in `text`, unescaped only as far
/// as identifiers need -- which is not at all.
fn stringAfter(text: []const u8, marker: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, text, marker) orelse return null;
    const start = at + marker.len;
    const end = std.mem.indexOfScalarPos(u8, text, start, '"') orelse return null;
    return text[start..end];
}

fn hasAttr(value: Value, kind: []const u8) DumpError!bool {
    for (try optionalList(value, "inner") orelse &.{}) |child| {
        if (try isKind(child, kind)) return true;
    }
    return false;
}

/// The integer an enum constant was given, from the constant expression
/// clang evaluated for it.
fn constantValue(declared: Value) (DumpError || error{TooDeep})!?i128 {
    // Depth first, with what is left to visit of each level.
    var levels: [constant_depth_max][]const Value = undefined;
    levels[0] = (&declared)[0..1];
    var depth: usize = 1;
    // Ends: every step takes a node off a level, or takes off a level.
    while (depth > 0) {
        const level = &levels[depth - 1];
        if (level.len == 0) {
            depth -= 1;
            continue;
        }
        const value = level.*[0];
        level.* = level.*[1..];
        if (try isKind(value, "ConstantExpr")) {
            if (try optionalString(value, "value")) |digits| {
                return std.fmt.parseInt(i128, digits, 10) catch error.UnexpectedDump;
            }
        }
        const inner = try optionalList(value, "inner") orelse continue;
        if (depth == constant_depth_max) return error.TooDeep;
        levels[depth] = inner;
        depth += 1;
    }
    return null;
}

/// The integer that a constant's declaration gives it, such as `= (-1000)`, or null when that is
/// anything but a number, or minus one.
fn literalValue(declared: Value) DumpError!?i128 {
    var node = declared;
    var is_negative = false;
    for (0..constant_depth_max) |_| {
        if (try isKind(node, "IntegerLiteral")) {
            const digits = try requiredString(node, "value");
            const number = std.fmt.parseInt(i128, digits, 10) catch return error.UnexpectedDump;
            return if (is_negative) -number else number;
        }
        if (try isKind(node, "UnaryOperator")) {
            if (!std.mem.eql(u8, try requiredString(node, "opcode"), "-")) return null;
            is_negative = !is_negative;
        }
        // The attributes of the declaration are beside the expression.
        const inner = try optionalList(node, "inner") orelse return null;
        node = for (inner) |child| {
            const kind = try requiredString(child, "kind");
            if (!std.mem.endsWith(u8, kind, "Attr")) break child;
        } else return null;
    }
    return null;
}

const Cleaned = struct { text: []const u8, nonnull: bool };

/// A C type spelling with the availability macros, ownership qualifiers
/// and nullability removed -- nullability noted on the way.
fn clean(arena: Allocator, text: []const u8) !Cleaned {
    var out: std.ArrayList(u8) = .empty;
    var nonnull = false;
    var i: usize = 0;
    while (i < text.len) {
        // Macros with arguments: API_AVAILABLE(...), NS_SWIFT_NAME(...).
        if (std.ascii.isUpper(text[i]) and (i == 0 or text[i - 1] == ' ')) {
            var j = i;
            while (j < text.len and (std.ascii.isUpper(text[j]) or text[j] == '_')) j += 1;
            // Attribute macros without arguments: NS_RETURNS_INNER_POINTER.
            if (j < text.len and text[j] == ' ' and j - i > 3 and
                std.mem.indexOfScalar(u8, text[i..j], '_') != null)
            {
                i = j + 1;
                continue;
            }
            if (j < text.len and text[j] == '(' and j - i > 3) {
                var depth: usize = 0;
                while (j < text.len) : (j += 1) {
                    if (text[j] == '(') depth += 1;
                    if (text[j] == ')') {
                        depth -= 1;
                        if (depth == 0) break;
                    }
                }
                i = j + 1;
                continue;
            }
        }
        try out.append(arena, text[i]);
        i += 1;
    }
    var result: []const u8 = out.items;
    const qualifiers = [_][]const u8{
        "_Nonnull", "_Nullable_result", "_Nullable",           "_Null_unspecified", "__kindof",
        "__strong", "__weak",           "__unsafe_unretained", "__autoreleasing",   "__unused",
    };
    for (qualifiers) |word| {
        if (std.mem.indexOf(u8, result, word) != null) {
            if (std.mem.eql(u8, word, "_Nonnull")) nonnull = true;
            result = try std.mem.replaceOwned(u8, arena, result, word, "");
        }
    }
    // Collapse the spaces left behind.
    var collapsed: std.ArrayList(u8) = .empty;
    for (std.mem.trim(u8, result, " "), 0..) |c, k| {
        if (c == ' ' and k > 0 and collapsed.items.len > 0 and
            collapsed.items[collapsed.items.len - 1] == ' ') continue;
        try collapsed.append(arena, c);
    }
    const final = try std.mem.replaceOwned(u8, arena, collapsed.items, " *", "*");
    const spaced = try std.mem.replaceOwned(u8, arena, final, "*", " *");
    return .{
        .text = std.mem.trim(u8, try std.mem.replaceOwned(u8, arena, spaced, "  ", " "), " "),
        .nonnull = nonnull,
    };
}

fn scalar(name: []const u8) ?[]const u8 {
    const table = .{
        .{ "BOOL", "bool" },                      .{ "bool", "bool" },
        .{ "_Bool", "bool" },                     .{ "NSInteger", "objc.Integer" },
        .{ "long", "objc.Integer" },              .{ "NSUInteger", "objc.UInteger" },
        .{ "unsigned long", "objc.UInteger" },    .{ "int", "c_int" },
        .{ "unsigned int", "c_uint" },            .{ "short", "c_short" },
        .{ "unsigned short", "c_ushort" },        .{ "long long", "c_longlong" },
        .{ "unsigned long long", "c_ulonglong" }, .{ "char", "u8" },
        .{ "signed char", "i8" },                 .{ "unsigned char", "u8" },
        .{ "float", "f32" },                      .{ "double", "f64" },
        .{ "CGFloat", "cg.Float" },               .{ "int8_t", "i8" },
        .{ "int16_t", "i16" },                    .{ "int32_t", "i32" },
        .{ "int64_t", "i64" },                    .{ "uint8_t", "u8" },
        .{ "uint16_t", "u16" },                   .{ "uint32_t", "u32" },
        .{ "uint64_t", "u64" },                   .{ "size_t", "usize" },
        .{ "unichar", "u16" },                    .{ "NSTimeInterval", "f64" },
        .{ "pid_t", "c_int" },                    .{ "CGDirectDisplayID", "u32" },
        .{ "CFTimeInterval", "f64" },             .{ "CFAbsoluteTime", "f64" },
    };
    inline for (table) |entry| if (std.mem.eql(u8, name, entry[0])) return entry[1];
    return null;
}

fn structType(name: []const u8) ?[]const u8 {
    const table = .{
        .{ "NSRect", "cg.Rect" },                              .{ "CGRect", "cg.Rect" },
        .{ "struct CGRect", "cg.Rect" },                       .{ "NSPoint", "cg.Point" },
        .{ "CGPoint", "cg.Point" },                            .{ "struct CGPoint", "cg.Point" },
        .{ "NSSize", "cg.Size" },                              .{ "CGSize", "cg.Size" },
        .{ "struct CGSize", "cg.Size" },                       .{ "CGVector", "cg.Vector" },
        .{ "struct CGVector", "cg.Vector" },
        .{
            "CGAffineTransform",
            "cg.AffineTransform",
        },
        .{ "struct CGAffineTransform", "cg.AffineTransform" }, .{ "NSRange", "objc.Range" },
        .{ "struct _NSRange", "objc.Range" },                  .{ "CMTime", "core_media.Time" },
    };
    inline for (table) |entry| if (std.mem.eql(u8, name, entry[0])) return entry[1];
    return null;
}

/// A CoreGraphics, IOSurface, CoreVideo or CoreMedia handle, as the type that wraps it. Each is a
/// struct over one pointer, which `objc.abi` passes as the pointer.
fn cgHandle(name: []const u8) ?[]const u8 {
    const table = .{
        .{ "CGImageRef", "cg.Image" },                     .{ "CGColorRef", "cg.Color" },
        .{ "CGColorSpaceRef", "cg.ColorSpace" },           .{ "CGContextRef", "cg.Context" },
        .{ "CGPathRef", "cg.Path" },
        .{
            "CGMutablePathRef",
            "cg.MutablePath",
        },
        .{ "CGGradientRef", "cg.Gradient" },               .{ "CGLayerRef", "cg.Layer" },
        .{ "IOSurfaceRef", "io_surface.Surface" },
        .{
            "CVPixelBufferRef",
            "core_video.PixelBuffer",
        },
        .{ "CVImageBufferRef", "core_video.PixelBuffer" },
        .{
            "CMSampleBufferRef",
            "core_media.SampleBuffer",
        },
    };
    inline for (table) |entry| if (std.mem.eql(u8, name, entry[0])) return entry[1];
    return null;
}

/// The property an implicit accessor belongs to: `setTitle:` to `title`,
/// `title` to itself.
fn accessorProperty(arena: Allocator, selector: []const u8) ![]const u8 {
    if (std.mem.startsWith(u8, selector, "set") and std.mem.endsWith(u8, selector, ":") and
        selector.len > 4)
    {
        const name = try arena.dupe(u8, selector[3 .. selector.len - 1]);
        name[0] = std.ascii.toLower(name[0]);
        return name;
    }
    return selector;
}

fn foundationType(name: []const u8) ?[]const u8 {
    const table = .{
        .{ "NSString", "foundation.String" },     .{ "NSNumber", "foundation.Number" },
        .{ "NSData", "foundation.Data" },         .{ "NSURL", "foundation.Url" },
        .{ "NSError", "foundation.ErrorObject" },
    };
    inline for (table) |entry| if (std.mem.eql(u8, name, entry[0])) return entry[1];
    return null;
}

fn backingBits(backing: []const u8) u16 {
    if (std.mem.indexOf(u8, backing, "Integer") != null or
        std.mem.indexOf(u8, backing, "longlong") != null or
        std.mem.endsWith(u8, backing, "64"))
    {
        return 64;
    }
    if (std.mem.endsWith(u8, backing, "16") or std.mem.endsWith(u8, backing, "short")) return 16;
    if (std.mem.endsWith(u8, backing, "8")) return 8;
    return 32;
}

/// The part every constant of `e` starts with, cut back to a word
/// boundary: `NSWindowStyleMask` for `NSWindowStyleMaskTitled`.
fn constantPrefix(e: Enum) []const u8 {
    var prefix: []const u8 = if (e.constants.len == 1) e.name else e.constants[0].name;
    for (e.constants) |c| {
        const n = std.mem.indexOfDiff(u8, prefix, c.name) orelse prefix.len;
        prefix = prefix[0..@min(n, prefix.len)];
    }
    if (e.constants.len == 1 and !std.mem.startsWith(u8, e.constants[0].name, prefix)) {
        prefix = manifest.prefixes[0];
    }
    while (prefix.len > 0) {
        var ok = true;
        for (e.constants) |c| {
            if (c.name.len <= prefix.len or
                !(std.ascii.isUpper(c.name[prefix.len]) or std.ascii.isDigit(c.name[prefix.len])))
            {
                ok = false;
            }
        }
        if (ok) break;
        prefix = prefix[0 .. prefix.len - 1];
    }
    return prefix;
}

fn stripPrefix(name: []const u8) []const u8 {
    // Only before a word: `MTL4CounterHeapType` keeps its prefix, since
    // `4CounterHeapType` is not a name.
    for (manifest.prefixes) |prefix| {
        if (std.mem.startsWith(u8, name, prefix) and name.len > prefix.len and
            std.ascii.isUpper(name[prefix.len]))
        {
            return name[prefix.len..];
        }
    }
    return name;
}

fn lowerFramework() []const u8 {
    const Lower = struct {
        const value = blk: {
            var buffer: [manifest.framework.len]u8 = undefined;
            for (manifest.framework, &buffer) |c, *slot| slot.* = std.ascii.toLower(c);
            const final = buffer;
            break :blk &final;
        };
    };
    return Lower.value;
}

/// `MTLCreateSystemDefaultDevice` to `createSystemDefaultDevice`,
/// `kCAGravityTopLeft` to `gravityTopLeft`, `NSURLErrorDomain` to
/// `urlErrorDomain`: the prefix off, then lower camel case.
fn globalName(arena: Allocator, c_name: []const u8) ![]const u8 {
    var name = c_name;
    if (name.len > 1 and name[0] == 'k' and std.ascii.isUpper(name[1])) name = name[1..];
    name = stripPrefix(name);
    var out = try arena.dupe(u8, name);
    // Lower the leading capitals: all of them, or all but the last when a
    // lower-case letter follows -- `URLFor` to `urlFor`, `Create` to `create`.
    var run: usize = 0;
    while (run < out.len and std.ascii.isUpper(out[run])) run += 1;
    const lower = if (run > 1 and run < out.len and std.ascii.isLower(out[run])) run - 1 else run;
    for (out[0..@max(lower, 1)]) |*c| c.* = std.ascii.toLower(c.*);
    return out;
}

/// `initWithContentRect:styleMask:backing:defer:` to
/// `initWithContentRectStyleMaskBackingDefer`.
fn methodName(arena: Allocator, selector: []const u8) ![]const u8 {
    const name = try joinedSelector(arena, selector);
    // Lower camel case, as Zig functions are: `UUID` to `uuid`,
    // `CGContext` to `cgContext`, `URLByAppendingPathComponent` to
    // `urlByAppendingPathComponent` -- and never the name of a type.
    var run: usize = 0;
    while (run < name.len and std.ascii.isUpper(name[run])) run += 1;
    // An acronym's plural is part of it: `URLs` to `urls`, not `urLs`.
    const is_plural = run > 1 and run < name.len and name[run] == 's' and
        (run + 1 == name.len or std.ascii.isUpper(name[run + 1]));
    const has_word = run > 1 and run < name.len and std.ascii.isLower(name[run]);
    const lower = if (has_word and !is_plural) run - 1 else run;
    for (name[0..lower]) |*c| c.* = std.ascii.toLower(c.*);
    return name;
}

fn joinedSelector(arena: Allocator, selector: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, selector, ':');
    var first = true;
    while (it.next()) |piece| {
        if (piece.len == 0) continue;
        if (first) {
            try out.appendSlice(arena, piece);
            first = false;
        } else {
            try out.append(arena, std.ascii.toUpper(piece[0]));
            try out.appendSlice(arena, piece[1..]);
        }
    }
    return out.items;
}

/// The comma-separated pieces of a parameter list, split only at the top
/// level: `NSDictionary<K, V> *` and a block's own parameters stay whole.
const TopLevel = struct {
    text: []const u8,
    at: usize = 0,

    fn init(text: []const u8) TopLevel {
        return .{ .text = text };
    }

    fn next(self: *TopLevel) ?[]const u8 {
        if (self.at > self.text.len) return null;
        var depth: usize = 0;
        var i = self.at;
        while (i < self.text.len) : (i += 1) switch (self.text[i]) {
            '<', '(' => depth += 1,
            '>', ')' => depth -|= 1,
            ',' => if (depth == 0) break,
            else => {},
        };
        const piece = self.text[self.at..i];
        self.at = i + 1;
        return piece;
    }
};

fn splitTopLevelComma(text: []const u8) ?[2][]const u8 {
    var depth: usize = 0;
    for (text, 0..) |c, i| switch (c) {
        '<' => depth += 1,
        '>' => depth -|= 1,
        ',' => if (depth == 0) return .{
            std.mem.trim(u8, text[0..i], " "),
            std.mem.trim(u8, text[i + 1 ..], " "),
        },
        else => {},
    };
    return null;
}

/// Whether `name` is spelled like an Objective-C class: a capital-letter
/// prefix, then more of an identifier -- `NSWindow`, `NSURL`, `CIFilter`.
/// Scalars and C structs are matched before this is asked.
fn isClassName(name: []const u8) bool {
    if (std.mem.eql(u8, name, "Protocol")) return true;
    if (name.len < 3 or !std.ascii.isUpper(name[0]) or !std.ascii.isUpper(name[1])) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    return true;
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
}

/// An identifier, quoted with `@"..."` when it is a keyword or a
/// primitive type name.
fn ident(name: []const u8) std.fmt.Alt([]const u8, formatIdent) {
    return .{ .data = name };
}

fn formatIdent(name: []const u8, w: *std.Io.Writer) std.Io.Writer.Error!void {
    if (std.zig.isValidId(name) and !std.zig.primitives.isPrimitive(name)) {
        try w.writeAll(name);
    } else {
        try w.print("@\"{s}\"", .{name});
    }
}

test "an enum constant's value is found, and too deep a search is an error" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const nested =
        \\{"kind":"EnumConstantDecl","inner":[{"kind":"FullComment"},
        \\ {"kind":"ImplicitCastExpr","inner":[{"kind":"ConstantExpr","value":"-7"}]}]}
    ;
    const declared = try std.json.parseFromSliceLeaky(Value, arena, nested, .{});
    try std.testing.expectEqual(@as(?i128, -7), try constantValue(declared));

    const bare = try std.json.parseFromSliceLeaky(
        Value,
        arena,
        "{\"kind\":\"EnumConstantDecl\"}",
        .{},
    );
    try std.testing.expectEqual(@as(?i128, null), try constantValue(bare));

    const no_kind = try std.json.parseFromSliceLeaky(Value, arena, "{\"inner\":[]}", .{});
    try std.testing.expectError(error.UnexpectedDump, constantValue(no_kind));

    // The deepest that is read, and one more.
    for ([_]usize{ constant_depth_max - 1, constant_depth_max }) |parents| {
        var text: std.ArrayList(u8) = .empty;
        for (0..parents) |_| try text.appendSlice(arena, "{\"kind\":\"ParenExpr\",\"inner\":[");
        try text.appendSlice(arena, "{\"kind\":\"ConstantExpr\",\"value\":\"3\"}");
        for (0..parents) |_| try text.appendSlice(arena, "]}");
        const value = try std.json.parseFromSliceLeaky(Value, arena, text.items, .{});
        if (parents < constant_depth_max) {
            try std.testing.expectEqual(@as(?i128, 3), try constantValue(value));
        } else {
            try std.testing.expectError(error.TooDeep, constantValue(value));
        }
    }
}

test "a constant's number is read, with its sign, and nothing but a number is" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { ?i128, []const u8 }{
        .{ 7, "{\"kind\":\"IntegerLiteral\",\"value\":\"7\"}" },
        .{
            -7,
            \\{"kind":"ParenExpr","inner":[{"kind":"UnaryOperator","opcode":"-",
            \\ "inner":[{"kind":"IntegerLiteral","value":"7"}]}]}
        },
        .{
            null,
            \\{"kind":"UnaryOperator","opcode":"~",
            \\ "inner":[{"kind":"IntegerLiteral","value":"7"}]}
        },
        .{ null, "{\"kind\":\"DeclRefExpr\"}" },
    };
    for (cases) |case| {
        const text = try std.fmt.allocPrint(
            arena,
            "{{\"kind\":\"VarDecl\",\"inner\":[{{\"kind\":\"AvailabilityAttr\"}},{s}]}}",
            .{case[1]},
        );
        const declared = try std.json.parseFromSliceLeaky(Value, arena, text, .{});
        try std.testing.expectEqual(case[0], try literalValue(declared));
    }
}

test "constants of a listed integer typedef make an enum, which its methods then take" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{ .arena = arena };
    var class: Class = .{ .name = "NSObject" };
    try model.typedefs.put(arena, "NSModalResponse", "long");
    try std.testing.expectEqualStrings(
        "objc.Integer",
        (try model.spell(&class, "NSModalResponse", .param)).?,
    );

    const format =
        \\{{"kind":"VarDecl","name":"{s}","storageClass":"static",
        \\ "type":{{"qualType":"const {s}","desugaredQualType":"const long"}},
        \\ "inner":[{{"kind":"IntegerLiteral","value":"{d}"}}]}}
    ;
    const declared = [_]struct { []const u8, []const u8, u32 }{
        .{ "NSModalResponseOK", "NSModalResponse", 1 },
        .{ "NSAlertFirstButtonReturn", "NSModalResponse", 1000 },
        .{ "NSModalResponseOK", "NSModalResponse", 1 }, // Again, as another dump would have it.
        .{ "NSSomethingElse", "NSOther", 5 }, // Not in the manifest.
    };
    for (declared) |d| {
        const text = try std.fmt.allocPrint(arena, format, .{ d[0], d[1], d[2] });
        try model.global(try std.json.parseFromSliceLeaky(Value, arena, text, .{}));
    }
    try std.testing.expectEqual(1, model.enums.count());
    const made = model.enums.get("NSModalResponse").?; // It was just read.
    try std.testing.expectEqual(2, made.constants.len);
    try std.testing.expectEqualStrings("OK", made.constants[0].name);
    try std.testing.expectEqualStrings("AlertFirstButtonReturn", made.constants[1].name);
    try std.testing.expectEqual(1000, made.constants[1].value);
    // As wide as the typedef, which is what is passed.
    try std.testing.expectEqualStrings("objc.Integer", scalar(made.underlying.?.qual).?);
    for ([_][]const u8{ "NSModalResponse", "const NSModalResponse" }) |spelling| {
        try std.testing.expectEqualStrings(
            "ModalResponse",
            (try model.spell(&class, spelling, .param)).?,
        );
    }
}

test "a type is spelled in Zig, nested blocks included, up to a limit" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{ .arena = arena };
    var class: Class = .{ .name = "NSObject" };

    const cases = [_][2][]const u8{
        .{ "NSInteger", "objc.Integer" },
        .{ "NSArray<NSString *> * _Nonnull", "foundation.Array(foundation.String)" },
        .{ "NSArray<NSArray *> *", "?foundation.Array(foundation.Array(objc.Object))" },
        .{ "NSError **", "?*objc.abi.Id" },
        .{
            "void (^ _Nonnull)(void (^ _Nonnull)(BOOL))",
            "objc.BlockRef(fn (objc.BlockRef(fn (bool) void)) void)",
        },
    };
    for (cases) |case| {
        try std.testing.expectEqualStrings(case[1], (try model.spell(&class, case[0], .param)).?);
    }
    try std.testing.expectEqual(
        @as(?[]const u8, null),
        try model.spell(&class, "NSError ***", .param),
    );

    // A typedef that leads back to itself stops.
    try model.typedefs.put(arena, "Loop", "Pool *");
    try model.typedefs.put(arena, "Pool", "Loop *");
    try std.testing.expectEqual(@as(?[]const u8, null), try model.spell(&class, "Loop", .param));
    try std.testing.expectEqual(@as(usize, 0), model.type_depth);
}

test "a selector becomes a method's name, in lower camel case" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const cases = [_][2][]const u8{
        .{ "initWithTitle:action:", "initWithTitleAction" },
        .{ "UUID", "uuid" },
        .{ "URLByResolvingAlias", "urlByResolvingAlias" },
        .{ "URLs", "urls" },
        .{ "URLsForDirectory:inDomains:", "urlsForDirectoryInDomains" },
        .{ "CGColor", "cgColor" },
    };
    for (cases) |case| {
        try std.testing.expectEqualStrings(
            case[1],
            try methodName(arena_state.allocator(), case[0]),
        );
    }
}

test "a name that is taken gets underscores, up to a limit" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{ .arena = arena };

    var scope: std.StringHashMapUnmanaged(void) = .empty;
    try std.testing.expectEqualStrings("a", try model.unusedName("a", &.{&scope}, &.{}));
    try scope.put(arena, "a", {});
    try std.testing.expectEqualStrings("a__", try model.unusedName("a", &.{&scope}, &.{"a_"}));

    var name: []const u8 = "a";
    for (0..rename_max) |_| {
        try scope.put(arena, name, {});
        name = try std.fmt.allocPrint(arena, "{s}_", .{name});
    }
    try std.testing.expectError(error.TooManyRenames, model.unusedName("a", &.{&scope}, &.{}));
}

test "a category's methods go to its class, whether or not it has a name" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{ .arena = arena };

    const format =
        \\{{"kind": "ObjCCategoryDecl", {s}
        \\ "interface": {{"kind": "ObjCInterfaceDecl", "name": "{s}"}},
        \\ "inner": [{{"kind": "ObjCMethodDecl", "name": "{s}", "instance": true,
        \\ "returnType": {{"qualType": "NSInteger"}}}}]}}
        \\
    ;
    try model.load(try std.fmt.allocPrint(arena, format ++ format ++ format, .{
        "\"name\": \"NSNamed\", ", "NSScreen", "first",
        "",                        "NSScreen", "second",
        "", "NSToolbar", "third", // Not in the manifest.
    }));
    try std.testing.expectEqual(1, model.classes.count());
    const found = model.classes.get("NSScreen").?.methods.items; // It was just loaded.
    try std.testing.expectEqual(2, found.len);
    try std.testing.expectEqualStrings("first", found[0].selector);
    try std.testing.expectEqualStrings("second", found[1].selector);
}

test "a class gets the listed protocols it adopts, once each, after its own methods" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{ .arena = arena };

    // The class comes first, as it can in a dump, and declares one of the methods itself. The
    // category takes the protocol on again, and another that the manifest does not list.
    try model.load(
        \\{"kind": "ObjCInterfaceDecl", "name": "NSView", "protocols": [
        \\ {"kind": "ObjCProtocolDecl", "name": "NSAppearanceCustomization"}],
        \\ "inner": [{"kind": "ObjCMethodDecl", "name": "appearance", "instance": true,
        \\ "returnType": {"qualType": "NSInteger"}}]}
        \\{"kind": "ObjCCategoryDecl", "name": "More", "interface": {"name": "NSView"},
        \\ "protocols": [{"name": "NSAppearanceCustomization"}, {"name": "NSCoding"}]}
        \\{"kind": "ObjCProtocolDecl", "name": "NSAppearanceCustomization", "inner": [
        \\ {"kind": "ObjCMethodDecl", "name": "appearance", "instance": true,
        \\ "returnType": {"qualType": "BOOL"}},
        \\ {"kind": "ObjCMethodDecl", "name": "effectiveAppearance", "instance": true,
        \\ "returnType": {"qualType": "BOOL"}}]}
    );
    const class = model.classes.getPtr("NSView").?; // It was just loaded.
    try std.testing.expectEqual(1, class.methods.items.len);
    try model.adopt();
    try std.testing.expectEqual(1, class.adopts.items.len);
    try std.testing.expectEqual(2, class.methods.items.len);
    try std.testing.expectEqualStrings("NSInteger", class.methods.items[0].returns.qual);
    try std.testing.expectEqualStrings("effectiveAppearance", class.methods.items[1].selector);

    // Listed, adopted, and in no header: the manifest is wrong.
    model.adopted.clearRetainingCapacity();
    try std.testing.expectError(error.UnexpectedDump, model.adopt());
}

test "a listed string typedef is a type of its own, with each constant under its short name" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model: Model = .{ .arena = arena };
    var class: Class = .{ .name = "NSObject" };
    try std.testing.expectEqualStrings(
        "?AccessibilityRole",
        (try model.spell(&class, "NSAccessibilityRole _Nullable", .param)).?,
    );
    try std.testing.expectEqualStrings(
        "AccessibilityRole",
        (try model.spell(&class, "NSAccessibilityRole _Nonnull", .param)).?,
    );

    const role = Model.namedString("NSAccessibilityRole").?;
    try std.testing.expectEqual(null, Model.namedString("NSAccessibilityLoadingToken"));
    try std.testing.expectEqualStrings("Button", role.ownPart("NSAccessibilityButtonRole"));
    // One named another way, and one that would have nothing left.
    try std.testing.expectEqualStrings("Button", role.ownPart("NSAccessibilityButton"));
    try std.testing.expectEqualStrings("NSAccessibilityRole", role.ownPart("NSAccessibilityRole"));
    // None of its constants was read, so the manifest is wrong.
    var out: std.Io.Writer.Allocating = .init(arena);
    try std.testing.expectError(
        error.UnexpectedDump,
        model.emitNamedString(&out.writer, role),
    );
    for ([_][]const u8{ "NSAccessibilitySwitchRole", "NSAccessibilityFromRole" }) |name| {
        try model.globals.put(arena, name, .{
            .name = name,
            .type = .{ .qual = "NSAccessibilityRole _Nonnull const" },
            .params = null,
        });
    }
    try model.nameGlobals();
    try model.emitNamedString(&out.writer, role);
    // A word of Zig's is quoted, and what the type declares itself is not declared again.
    const written = out.written();
    try std.testing.expect(std.mem.indexOf(u8, written, "pub fn @\"switch\"() Self") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "pub fn from_() Self") != null);
}
