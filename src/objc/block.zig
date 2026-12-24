//! Blocks: Objective-C's closures, built from Zig.
//!
//! The translator cannot read block syntax, so `^{ ... }` has no Zig
//! spelling. It does not need one: a block is a struct with a documented
//! layout -- the [Block ABI][abi] -- and this file lays one out by hand:
//!
//! ```text
//! isa         &_NSConcreteStackBlock, until copied to the heap
//! flags       has copy/dispose helpers, has a signature
//! reserved
//! invoke      a C function taking the block, then the arguments
//! descriptor  size, copy and dispose helpers, type signature
//! captures    whatever the closure closed over
//! ```
//!
//! `Block` makes one; `BlockRef` calls one that Objective-C handed over.
//!
//! [abi]: https://clang.llvm.org/docs/Block-ABI-Apple.html
//!
//! R8 exception: this module MAY reflect on types, because a block's layout is built from its
//! signature. It MUST run at compile time, and reject a signature that has no C form.

const std = @import("std");
const builtin = @import("builtin");
const raw = @import("mac_raw");
const abi = @import("abi.zig");
const encoding = @import("encoding.zig");
const errors = @import("../errors.zig");

const Error = errors.Error;
const Object = @import("object.zig").Object;

const block_has_copy_dispose: c_int = 1 << 25;
const block_has_stret: c_int = 1 << 29;
const block_has_signature: c_int = 1 << 30;

/// A block with the signature `Signature` -- a function type, like
/// `fn (objc.Object, objc.UInteger, *bool) void` -- which carries a
/// `Captures` along with it.
///
/// ```zig
/// const Sum = objc.Block(struct { total: *i64 }, fn (objc.Object, objc.UInteger, *bool) void);
///
/// var total: i64 = 0;
/// var block = Sum.init(.{ .total = &total }, struct {
///     fn body(captures: *const Sum.Captures, item: objc.Object, _: objc.UInteger, _: *bool) void {
///         captures.total.* += item.msgSend(i64, "longLongValue", .{});
///     }
/// }.body);
///
/// array.msgSend(void, "enumerateObjectsUsingBlock:", .{&block});
/// ```
///
/// A generated method that takes a block takes a `BlockRef` of the SDK's
/// signature; `ref()` is how a block goes to one, and only a block of that
/// exact signature fits:
///
/// ```zig
/// // done: objc.Block(..., fn (metal.CommandBuffer) void)
/// commands.addCompletedHandler(done.ref());
/// ```
///
/// `init` makes a *stack* block: it lives exactly as long as the Zig
/// variable holding it, which is right for a call that uses the block and
/// returns, like the enumeration above. A method that keeps the block to
/// call later -- a completion handler, a notification observer -- copies
/// it to the heap itself, as the Block ABI requires, and that copy is
/// independent of the variable. `copy` makes such a heap copy from Zig.
///
/// `Captures` is copied bit for bit when the block is, except that any
/// field that is an `Object` (or `?Object`, or a wrapper) is retained by
/// the copy and released when the copy is freed -- as a C compiler does.
/// A field that is a `BlockRef` is copied to the heap too, so that the copy
/// can outlive the stack that the block was on. Capture a block as that, and
/// not as an `Object`, which would only be retained.
/// A pointer captured to Zig memory is just a pointer: it had better
/// outlive every copy of the block.
// R4 exception: this function MAY be over 60 lines, because it returns a type and each of that
// type's methods counts towards it. Every function inside it MUST be 60 lines or fewer.
pub fn Block(comptime Captures_: type, comptime Signature_: type) type {
    const Args = paramsOf(Signature_);
    const Return = returnOf(Signature_);
    return extern struct {
        // R9 exception: `isa` MAY be untyped, because the Block ABI declares it as `void *`.
        isa: ?*anyopaque,
        flags: c_int,
        reserved: c_int = 0,
        invoke: *const Invoke,
        descriptor: *const Descriptor,
        captured: [@sizeOf(Captures)]u8 align(@alignOf(Captures)),

        const Self = @This();

        pub const Captures = Captures_;
        pub const Signature = Signature_;
        /// What a method taking this block takes.
        pub const Ref = BlockRef(Signature_);

        /// Marks this type for the encoder, which spells a block `@?`.
        pub const is_objc_block = {};

        const Invoke = abi.CFn(invokeParams(*Self, Args), abi.Abi(Return));

        // R9 exception: these MAY be stored function pointers, because the Block ABI fixes the
        // layout and the runtime calls them. They MUST stay as the ABI declares them.
        const Descriptor = extern struct {
            reserved: c_ulong = 0,
            size: c_ulong,
            // R9 exception: see above; the Block ABI puts the copy helper here.
            copy_helper: *const fn (dst: *Self, src: *const Self) callconv(.c) void,
            // R9 exception: see above; the Block ABI puts the dispose helper here.
            dispose_helper: *const fn (block: *const Self) callconv(.c) void,
            // R9 exception: the signature MAY be a C string, because the Block ABI puts one
            // here. It MUST be a literal from `encoding`.
            signature: [*:0]const u8,
        };

        const block_descriptor: Descriptor = .{
            .size = @sizeOf(Self),
            .copy_helper = &copyHelper,
            .dispose_helper = &disposeHelper,
            .signature = encoding.block(Return, Args),
        };

        const block_flags: c_int = block_has_copy_dispose | block_has_signature |
            (if (usesStret(Return)) block_has_stret else 0);

        /// A stack block running `body`, which takes a pointer to the
        /// captures and then `Args`:
        ///
        /// ```zig
        /// fn body(captures: *const Captures, a: Args[0], b: Args[1]) Return
        /// ```
        ///
        /// `*Captures` works as well, if the body changes them.
        pub fn init(captures_value: Captures, comptime body: anytype) Self {
            // Where the Block ABI puts them on every 64-bit target.
            comptime {
                std.debug.assert(@offsetOf(Self, "isa") == 0);
                std.debug.assert(@offsetOf(Self, "flags") == 8);
                std.debug.assert(@offsetOf(Self, "invoke") == 16);
                std.debug.assert(@offsetOf(Self, "descriptor") == 24);
            }
            // The Block ABI's header is 32 bytes, with the captures after it, and a heap copy is
            // from malloc, which aligns to 16.
            comptime std.debug.assert(@offsetOf(Self, "captured") == 32);
            comptime std.debug.assert(@alignOf(Captures) <= 16);
            var self: Self = .{
                // R9 exception: this MAY cast the class symbol's address, because the Block ABI
                // calls that address the `isa`. It MUST stay `_NSConcreteStackBlock` until a copy
                // is made.
                .isa = @ptrCast(&raw._NSConcreteStackBlock),
                .flags = block_flags,
                .invoke = invokeFor(body),
                .descriptor = &block_descriptor,
                .captured = undefined,
            };
            self.captures().* = captures_value;
            return self;
        }

        /// `init`, for a body that takes the arguments as one tuple --
        /// `fn (captures: *const Captures, args: Arguments) Return` -- which
        /// is what generic code can write when it does not know how many
        /// there are.
        pub fn initTuple(
            captures_value: Captures,
            comptime body: fn (*const Captures, Arguments) Return,
        ) Self {
            // The Block ABI's header is 32 bytes, with the captures after it, and a heap copy is
            // from malloc, which aligns to 16.
            comptime std.debug.assert(@offsetOf(Self, "captured") == 32);
            comptime std.debug.assert(@alignOf(Captures) <= 16);
            var self: Self = .{
                // R9 exception: this MAY cast the class symbol's address, because the Block ABI
                // calls that address the `isa`. It MUST stay `_NSConcreteStackBlock` until a copy
                // is made.
                .isa = @ptrCast(&raw._NSConcreteStackBlock),
                .flags = block_flags,
                .invoke = invokeTupleFor(body),
                .descriptor = &block_descriptor,
                .captured = undefined,
            };
            self.captures().* = captures_value;
            return self;
        }

        /// The signature's parameters, as a tuple type.
        pub const Arguments = @Tuple(Args);

        fn invokeTupleFor(comptime body: fn (*const Captures, Arguments) Return) *const Invoke {
            // The runtime calls the block from C: a Zig error has nowhere to go.
            comptime std.debug.assert(@typeInfo(Return) != .error_union);
            comptime std.debug.assert(@typeInfo(Arguments).@"struct".field_types.len == Args.len);
            const Body = struct {
                fn run(c_args: anytype) abi.Abi(Return) {
                    // The block, then its arguments.
                    comptime std.debug.assert(c_args.len == Args.len + 1);
                    std.debug.assert(c_args[0].isa != null);
                    var args: Arguments = undefined;
                    inline for (Args, 1..) |A, i| args[i - 1] = abi.fromAbi(A, c_args[i]);
                    return abi.toAbi(Return, body(c_args[0].captures(), args));
                }
            };
            return abi.cFunction(invokeParams(*Self, Args), abi.Abi(Return), Body.run);
        }

        /// This block, for a method that takes a `BlockRef` of its
        /// signature. A stack block is copied by the method if it keeps it.
        pub fn ref(self: *const Self) Ref {
            std.debug.assert(self.isa != null);
            // R9 exception: this MAY cast a block to `id`, because a block is an object. `isa` MUST
            // be the first field of `Self`, as the Block ABI has it.
            return .{ .object = .{ .value = @ptrCast(@constCast(self)) } };
        }

        pub fn captures(self: *Self) *Captures {
            // R9 exception: this MAY read the bytes as `Captures`, because an `extern struct`
            // cannot hold an ordinary Zig one. `captured` MUST have its size and alignment.
            return @ptrCast(&self.captured);
        }

        /// Calls the block, as Objective-C would.
        pub fn call(self: *Self, args: @Tuple(Args)) Return {
            std.debug.assert(self.isa != null);
            std.debug.assert(self.descriptor == &block_descriptor);
            return callBlock(*Self, self, self.invoke, Args, Return, args);
        }

        /// A heap copy, which is yours to `release`. Copying a heap block
        /// only retains it.
        pub fn copy(self: *const Self) Error!*Self {
            // R9 exception: this MAY cast what _Block_copy returns, because C has it as `void *`.
            // The argument MUST be a `Self`, so that the copy is one too.
            const copied: *Self = @ptrCast(@alignCast(raw._Block_copy(self) orelse
                return Error.Failed));
            // The same code and layout, now on the heap.
            std.debug.assert(copied.invoke == self.invoke);
            std.debug.assert(copied.descriptor == self.descriptor);
            return copied;
        }

        /// Gives up a heap copy from `copy`. Never call this on a stack
        /// block made by `init`.
        pub fn release(self: *Self) void {
            raw._Block_release(self);
        }

        fn invokeFor(comptime body: anytype) *const Invoke {
            const F = @TypeOf(body);
            comptime std.debug.assert(!@typeInfo(F).@"fn".is_generic);
            comptime std.debug.assert(@typeInfo(Return) != .error_union);
            const params = @typeInfo(F).@"fn".param_types;
            if (params.len != Args.len + 1) @compileError(std.fmt.comptimePrint(
                "a block body takes a pointer to the captures and then {d} argument(s); found {s}",
                .{ Args.len, @typeName(F) },
            ));
            if (abi.ReturnOf(F) != Return) @compileError(
                "a block body must return " ++ @typeName(Return) ++ "; found " ++ @typeName(F),
            );

            const Body = struct {
                fn run(c_args: anytype) abi.Abi(Return) {
                    comptime std.debug.assert(c_args.len == Args.len + 1);
                    std.debug.assert(c_args[0].isa != null);
                    var args: std.meta.ArgsTuple(F) = undefined;
                    args[0] = c_args[0].captures();
                    inline for (Args, 1..) |A, i| args[i] = abi.fromAbi(A, c_args[i]);
                    return abi.toAbi(Return, @call(.auto, body, args));
                }
            };
            return abi.cFunction(invokeParams(*Self, Args), abi.Abi(Return), Body.run);
        }

        fn copyHelper(dst: *Self, src: *const Self) callconv(.c) void {
            // The runtime has already copied the bytes. The counts and captured blocks are left.
            std.debug.assert(dst.invoke == src.invoke);
            std.debug.assert(dst.descriptor == &block_descriptor);
            forEachObject(dst.captures(), .keep);
        }

        fn disposeHelper(block: *const Self) callconv(.c) void {
            std.debug.assert(block.descriptor == &block_descriptor);
            std.debug.assert(block.isa != null);
            // R9 exception: this MAY drop the const, because the runtime passes a block it is about
            // to free, and nothing else reads it. Only the captures' counts MUST change.
            forEachObject(@constCast(block).captures(), .drop);
        }
    };
}

/// A reference to a block with the signature `Signature`, a function type.
/// It is what a generated method takes for a block parameter -- so a block
/// of any other signature does not compile -- and what a method you
/// implement receives: the completion handler handed to it, say.
///
/// ```zig
/// const Handler = objc.BlockRef(fn (objc.Object) void);
///
/// fn load(self: objc.Object, _: objc.Sel, done: Handler) void {
///     done.call(.{result});
/// }
/// ```
///
/// A block kept past the method's return has to be copied with `copy`
/// and later released, as in C.
pub fn BlockRef(comptime Signature_: type) type {
    const Args = paramsOf(Signature_);
    const Return = returnOf(Signature_);
    return extern struct {
        object: Object,

        const Self = @This();

        pub const is_objc_block = {};
        pub const Signature = Signature_;

        // R9 exception: the block MAY be passed as `void *`, because that is the first argument the
        // Block ABI gives its invoke function.
        const Invoke = abi.CFn(invokeParams(*anyopaque, Args), abi.Abi(Return));

        // R9 exception: this MAY hold a function pointer, because the Block ABI puts the block's
        // code there. It MUST be called only through `callBlock`, with the block first.
        const Header = extern struct {
            // R9 exception: `isa` MAY be untyped, because the Block ABI declares it as `void *`.
            isa: ?*anyopaque,
            flags: c_int,
            reserved: c_int,
            invoke: *const Invoke,
        };

        /// Calls the block.
        pub fn call(self: Self, args: @Tuple(Args)) Return {
            // Where the Block ABI puts it.
            comptime std.debug.assert(@offsetOf(Header, "invoke") == 16);
            const head = self.header();
            std.debug.assert(head.isa != null);
            // R9 exception: the block MAY be passed as `void *`, because that is the first
            // argument the Block ABI gives its invoke function.
            return callBlock(*anyopaque, self.object.value, head.invoke, Args, Return, args);
        }

        /// A heap copy that outlives the call it arrived in. Yours to
        /// `release`.
        pub fn copy(self: Self) Error!Self {
            const copied = raw._Block_copy(self.object.value) orelse return Error.Failed;
            const result: Self = .{ .object = .{ .value = copied } };
            // A copy runs the same code.
            std.debug.assert(result.header().invoke == self.header().invoke);
            return result;
        }

        fn header(self: Self) *const Header {
            // R9 exception: this MAY read an object as a block's header, because the Block ABI
            // fixes how every block begins. `object` MUST be a block.
            return @ptrCast(@alignCast(self.object.value));
        }

        pub fn release(self: Self) void {
            std.debug.assert(self.header().isa != null);
            raw._Block_release(self.object.value);
        }
    };
}

fn paramsOf(comptime Signature: type) []const type {
    const info = switch (@typeInfo(Signature)) {
        .@"fn" => |f| f,
        else => @compileError(
            "a block's signature is a function type, like fn (objc.Object) void; found " ++
                @typeName(
                    Signature,
                ),
        ),
    };
    // A block's parameters are fixed: neither generic nor C varargs.
    std.debug.assert(!info.is_generic);
    std.debug.assert(!info.attrs.varargs);
    var params: [info.param_types.len]type = undefined;
    for (info.param_types, &params) |P, *slot| slot.* = P orelse @compileError(
        "a block cannot take anytype",
    );
    const final = params;
    return &final;
}

fn returnOf(comptime Signature: type) type {
    std.debug.assert(@typeInfo(Signature) == .@"fn");
    return @typeInfo(Signature).@"fn".return_type.?;
}

fn invokeParams(comptime Receiver: type, comptime Args: []const type) []const type {
    // The block goes in the first argument register, as a pointer.
    std.debug.assert(@sizeOf(Receiver) == @sizeOf(usize));
    var params: [Args.len + 1]type = undefined;
    params[0] = Receiver;
    for (Args, params[1..]) |A, *slot| slot.* = abi.Abi(A);
    const final = params;
    return &final;
}

fn callBlock(
    comptime Receiver: type,
    receiver: anytype,
    invoke: anytype,
    comptime Args: []const type,
    comptime Return: type,
    args: @Tuple(Args),
) Return {
    comptime std.debug.assert(@TypeOf(receiver) == Receiver);
    comptime std.debug.assert(@typeInfo(@TypeOf(invoke)) == .pointer);
    var c_args: @Tuple(invokeParams(Receiver, Args)) = undefined;
    c_args[0] = receiver;
    inline for (Args, 1..) |A, i| c_args[i] = abi.toAbi(A, args[i - 1]);
    return abi.fromAbi(Return, @call(.auto, invoke, c_args));
}

/// Whether a block returning `Return` returns it through memory, which
/// the block's flags must say on Intel.
fn usesStret(comptime Return: type) bool {
    // The two targets this package builds for.
    const arch = builtin.target.cpu.arch;
    comptime std.debug.assert(arch == .x86_64 or arch == .aarch64);
    if (arch != .x86_64) return false;
    const R = abi.Abi(Return);
    return switch (@typeInfo(R)) {
        .@"struct", .@"union", .array => @sizeOf(R) > 16,
        else => false,
    };
}

/// What becomes of the objects that a block captured: a copy of the block keeps them, and drops
/// them when it is freed.
const Action = enum { keep, drop };

/// Does `action` to each object held in `captures`: the value itself if
/// it is an object, or each field of a struct that is one.
fn forEachObject(captures: anytype, comptime action: Action) void {
    comptime std.debug.assert(@typeInfo(@TypeOf(captures)).pointer.size == .one);
    const T = @typeInfo(@TypeOf(captures)).pointer.child;
    if (abi.isObject(T)) {
        captures.* = keepOrDrop(T, captures.*, action);
    } else switch (@typeInfo(T)) {
        .optional => |optional| if (abi.isObject(optional.child)) {
            if (captures.*) |present| captures.* = keepOrDrop(optional.child, present, action);
        },
        .@"struct" => |s| inline for (s.field_names, s.field_types) |name, F| {
            const field = &@field(captures.*, name);
            if (abi.isObject(F)) {
                field.* = keepOrDrop(F, field.*, action);
            } else if (@typeInfo(F) == .optional and abi.isObject(@typeInfo(F).optional.child)) {
                const Child = @typeInfo(F).optional.child;
                if (field.*) |present| field.* = keepOrDrop(Child, present, action);
            }
        },
        else => {},
    }
}

/// Does `action` to one object, and answers what to hold in its place. Keeping a block that is on
/// the stack moves it to the heap, where `retain` would do nothing.
fn keepOrDrop(comptime T: type, captured: T, comptime action: Action) T {
    comptime std.debug.assert(abi.isObject(T));
    const object = abi.unwrap(captured);
    const is_block = comptime T != Object and @hasDecl(T, "is_objc_block");
    switch (action) {
        .keep => {
            if (!is_block) return abi.wrap(T, object.retain());
            // It fails only without memory, and the runtime gives this no way to say so.
            const copied = raw._Block_copy(object.value) orelse @panic("no memory for a block");
            return abi.wrap(T, .{ .value = copied });
        },
        .drop => {
            if (is_block) raw._Block_release(object.value) else object.release();
            return captured;
        },
    }
}

test "a block calls its body with its captures" {
    const Add = Block(struct { offset: i32 }, fn (i32, i32) i32);
    var block = Add.init(.{ .offset = 100 }, struct {
        fn body(captures: *const Add.Captures, a: i32, b: i32) i32 {
            return captures.offset + a + b;
        }
    }.body);
    try std.testing.expectEqual(@as(i32, 103), block.call(.{ 1, 2 }));
}

test "a heap copy is independent of the stack block" {
    const Get = Block(struct { value: f64 }, fn () f64);
    var stack = Get.init(.{ .value = 2.5 }, struct {
        fn body(captures: *const Get.Captures) f64 {
            return captures.value;
        }
    }.body);

    const heap = try stack.copy();
    defer heap.release();

    stack.captures().value = 0;
    try std.testing.expectEqual(@as(f64, 2.5), heap.call(.{}));
    try std.testing.expect(heap != &stack);
}

test "a block can change what it captured" {
    const Count = Block(struct { hits: u32 }, fn () void);
    var block = Count.init(.{ .hits = 0 }, struct {
        fn body(captures: *Count.Captures) void {
            captures.hits += 1;
        }
    }.body);
    block.call(.{});
    block.call(.{});
    try std.testing.expectEqual(@as(u32, 2), block.captures().hits);
}

test "a block's signature is its type encoding" {
    const B = Block(struct {}, fn (Object, bool) void);
    const expected = if (raw.BOOL == bool) "v@?@B" else "v@?@c";
    try std.testing.expectEqualStrings(expected, std.mem.span(B.block_descriptor.signature));
}

test "a block's ref is the BlockRef of its signature" {
    const Add = Block(struct {}, fn (i32, i32) i32);
    var block = Add.init(.{}, struct {
        fn body(_: *const Add.Captures, a: i32, b: i32) i32 {
            return a + b;
        }
    }.body);
    // The same function type, written anywhere, is the same BlockRef.
    const ref: BlockRef(fn (i32, i32) i32) = block.ref();
    try std.testing.expectEqual(@as(i32, 5), ref.call(.{ 2, 3 }));
}
