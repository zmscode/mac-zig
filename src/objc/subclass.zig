//! Defining an Objective-C class as a Zig struct.
//!
//! ```zig
//! const Counter = objc.Subclass(.{ .name = "MyCounter" }, struct {
//!     count: objc.Integer = 0,
//!     history: std.ArrayList(objc.Integer) = .empty,
//!
//!     pub fn increment(self: *@This()) void {
//!         self.count += 1;
//!     }
//!
//!     pub fn @"add:"(self: *@This(), amount: objc.Integer) objc.Integer {
//!         self.count += amount;
//!         return self.count;
//!     }
//!
//!     pub fn deinit(self: *@This()) void {
//!         self.history.deinit(allocator);
//!     }
//! });
//!
//! const counter = Counter.new();
//! defer counter.release();
//! _ = counter.msgSend(objc.Integer, "add:", .{@as(objc.Integer, 2)});
//! counter.state().count; // 2
//! ```
//!
//! The struct is the class's state: its fields live inside every instance,
//! set to their default values when the instance is allocated, and its
//! `deinit` runs when the instance is freed. Every `pub fn` whose first
//! parameter is a receiver becomes a method, named by the function -- use
//! `@"name:with:"` for a selector with colons. The receiver may be:
//!
//! | First parameter            | Kind            | What it is                   |
//! | -------------------------- | --------------- | ---------------------------- |
//! | `*State` / `*const State`  | instance method | the instance's state         |
//! | the `Subclass` type itself | instance method | the instance, typed          |
//! | `objc.Object`              | instance method | the instance, untyped        |
//! | `objc.Class`               | class method    | the class                    |
//!
//! There is no `_cmd` parameter. Any other `pub` declaration is left alone,
//! so helpers are free to live in the struct.
//!
//! Zig does not let a field and a function share a name, so a getter for a
//! field has to be named differently from it: a `count` method over a
//! `total` field, not over a `count` field.
//!
//! The class is registered with the runtime the first time `class()` is
//! called -- by `new`, or by anything else that needs it -- and once only,
//! even with several threads racing to be first.
//!
//! R8 exception: this module MAY reflect on types, because a class is built from a struct's
//! declarations. It MUST run at compile time, and reject a method that does not match the SDK's.

const std = @import("std");
const raw = @import("mac_raw");
const abi = @import("abi.zig");
const encoding = @import("encoding.zig");
const message = @import("message.zig");
const sel = @import("sel.zig");

const Object = @import("object.zig").Object;
const class_ = @import("class.zig");
const Class = class_.Class;
const Sel = sel.Sel;
const protocol = @import("protocol.zig");

/// `Subclass`'s options, once read. The options themselves are an
/// anonymous struct:
///
/// - `.name` -- the class's name, which is process-wide. Prefix it so it
///   will not collide with anyone else's.
/// - `.superclass` -- the class to inherit from: a generated wrapper such
///   as `appkit.View`, or a name such as `"NSDocument"`. Defaults to
///   `NSObject`. It must be loaded -- an AppKit class needs AppKit linked.
/// - `.protocols` -- a tuple of the protocols the class adopts: generated
///   ones such as `appkit.WindowDelegate`, or names such as `"NSCopying"`.
///
/// Given as a type, a superclass or protocol also *checks*: each method
/// the struct defines whose selector the SDK declares there must take and
/// return what the SDK's does, or the program does not compile. Given as a
/// name, nothing is checked.
pub const Options = struct {
    name: [:0]const u8,
    superclass_name: [:0]const u8,
    superclass: ?type,
    protocol_names: []const [:0]const u8,
    protocols: []const type,

    fn read(comptime options: anytype) Options {
        std.debug.assert(options.name.len > 0);
        const O = @TypeOf(options);
        var result: Options = .{
            .name = options.name,
            .superclass_name = "NSObject",
            .superclass = null,
            .protocol_names = &.{},
            .protocols = &.{},
        };
        if (@hasField(O, "superclass")) {
            if (@TypeOf(options.superclass) == type) {
                result.superclass = options.superclass;
                result.superclass_name = options.superclass.class_name;
            } else {
                result.superclass_name = options.superclass;
            }
        }
        if (@hasField(O, "protocols")) {
            const list = if (@typeInfo(@TypeOf(options.protocols)) == .pointer)
                options.protocols.*
            else
                options.protocols;
            var names: []const [:0]const u8 = &.{};
            var types: []const type = &.{};
            for (list) |entry| {
                if (@TypeOf(entry) == type) {
                    names = names ++ .{entry.protocol_name};
                    types = types ++ .{entry};
                } else {
                    names = names ++ .{@as([:0]const u8, entry)};
                }
            }
            result.protocol_names = names;
            result.protocols = types;
            std.debug.assert(types.len <= names.len); // One given by name has no type.
        }
        return result;
    }
};

/// The most generated types above a type that `into` and the signature
/// check follow. The SDK's deepest is about ten.
const supers_max = 64;

/// How many times a thread asks whether another has finished registering a
/// class, giving way in between: seconds, for work that takes microseconds.
const adopt_tries_max = 10_000_000;

/// An Objective-C class whose instance state is `State_`. See the top of
/// this file, and `Options` for what `options` holds.
// R4 exception: this function MAY be over 60 lines, because it returns a type and each of that
// type's methods counts towards it. Every function inside it MUST be 60 lines or fewer.
pub fn Subclass(comptime options_: anytype, comptime State_: type) type {
    const options = comptime Options.read(options_);
    comptime std.debug.assert(options.name.len > 0);
    comptime std.debug.assert(options.superclass_name.len > 0);
    // `extern` so that a slice of them is a C array of object pointers,
    // which is what lets one go in a `foundation.Array`.
    return extern struct {
        object: Object,

        const Self = @This();

        pub const State = State_;
        pub const name = options.name;

        const ivar_name = "zig_state";

        /// Every field's default value, applied when an instance is
        /// allocated. The runtime would otherwise leave zeroes, which is
        /// not a valid value of most Zig types.
        const initial: State = blk: {
            const info = @typeInfo(State).@"struct";
            for (info.field_names, info.field_attrs) |field, attrs| {
                if (attrs.default_value_ptr == null) @compileError(
                    "field '" ++ field ++ "' of " ++ options.name ++ "'s state needs a default " ++
                        "value: the runtime allocates the instance, so there is nowhere else " ++
                        "for its first value to come from",
                );
            }
            break :blk .{};
        };

        // Set once, by `register`, before `registered` is published.
        // R6 exception: this MAY be a mutable global, because a class is registered with the
        // runtime once for the process. It MUST be read and written only with atomics.
        var registered: ?*raw.struct_objc_class = null;
        // R6 exception: this MAY be a mutable global, because the runtime chooses it when the class
        // is registered. It MUST be written only before `registered`, with the same value every
        // time.
        var state_offset: usize = undefined;

        /// The class, once `publish` has set it.
        fn published() ?*raw.struct_objc_class {
            return @atomicLoad(?*raw.struct_objc_class, &registered, .acquire);
        }

        /// The class, registered with the runtime on first use.
        pub fn class() Class {
            if (@atomicLoad(?*raw.struct_objc_class, &registered, .acquire)) |value| {
                // Published after the offset, which is the state's place in an instance.
                std.debug.assert(state_offset % @alignOf(State) == 0);
                return .{ .value = value };
            }
            const cls = register();
            std.debug.assert(published() == cls.value);
            return cls;
        }

        /// An uninitialised instance, for an `init...` message. `initWith`
        /// does both. The state already has its defaults. Yours to
        /// `release`.
        pub fn alloc() Self {
            return class().msgSend(Self, "alloc", .{});
        }

        /// A new instance made with one of the superclass's initialisers,
        /// which is yours to `release`:
        ///
        /// ```zig
        /// const canvas = Canvas.initWith("initWithFrame:", .{.init(0, 0, 640, 480)});
        /// ```
        ///
        /// The arguments have the types the SDK declares, and the result is
        /// optional where the SDK's is. The superclass has to be given as a
        /// type, such as `appkit.View`, since a name says nothing about
        /// its initialisers.
        pub fn initWith(
            comptime selector: [:0]const u8,
            args: Initialiser(selector).Args,
        ) Initialiser(selector).Result {
            const made = alloc().object.msgSend(?Self, selector, args);
            // An initialiser may answer another object, which would not have the state.
            if (made) |self| std.debug.assert(self.object.isKindOf(class()));
            return if (Initialiser(selector).Result == Self) made.? else made;
        }

        /// What `initWith` takes for `selector`, as a tuple, and answers: this
        /// class, in place of the one that declares the initialiser.
        fn Initialiser(comptime selector: [:0]const u8) type {
            // `initialFirstResponder` starts with `init` too, and is no initialiser.
            if (!std.mem.startsWith(u8, selector, "init") or
                (selector.len > 4 and std.ascii.isLower(selector[4]))) @compileError(
                options.name ++ ".initWith takes an initialiser; found " ++ selector,
            );
            const found = findSignature("-" ++ selector) orelse @compileError(
                options.name ++ " has no superclass, given as a type, that declares " ++ selector,
            );
            const signature = @typeInfo(found.Signature).@"fn";
            std.debug.assert(!signature.is_generic); // Its parameters all have types.
            std.debug.assert(signature.param_types.len == std.mem.countScalar(u8, selector, ':'));
            var types: [signature.param_types.len]type = undefined;
            for (signature.param_types, &types) |P, *slot| slot.* = P.?;
            const final = types;
            const Declared = signature.return_type.?; // It has one.
            const can_fail = @typeInfo(Declared) == .optional;
            const Answer = if (can_fail) @typeInfo(Declared).optional.child else Declared;
            std.debug.assert(abi.isObject(Answer));
            return struct {
                const Args = @Tuple(&final);
                const Result = if (can_fail) ?Self else Self;
            };
        }

        /// `[[Class alloc] init]`: a new instance, which is yours to
        /// `release`.
        pub fn new() Self {
            return class().msgSend(Self, "new", .{});
        }

        /// The instance's Zig state, inside the object.
        pub fn state(self: Self) *State {
            // `state_offset` is set only once the class is, and is past the `isa` pointer.
            std.debug.assert(published() != null);
            std.debug.assert(state_offset >= @sizeOf(usize));
            // R9 exception: this MAY do arithmetic on the address, because the runtime gives a
            // variable's place only as an offset. `object` MUST be an instance of this class.
            return @ptrFromInt(@intFromPtr(self.object.value) + state_offset);
        }

        /// The instance whose state this is.
        pub fn fromState(state_pointer: *const State) Self {
            std.debug.assert(published() != null);
            std.debug.assert(state_offset >= @sizeOf(usize));
            return .{
                // R9 exception: this MAY do arithmetic on the address, because it undoes `state`.
                // `state_pointer` MUST have come from `state`, not from a `State` of the caller's
                // own.
                .object = .{ .value = @ptrFromInt(@intFromPtr(state_pointer) - state_offset) },
            };
        }

        /// This object as `T`: its superclass or an ancestor of it, a
        /// protocol it adopts or a parent of one -- each given as a type in
        /// the options -- or `objc.Object`. Anything else does not compile.
        ///
        /// ```zig
        /// app.setDelegate(delegate.into(appkit.ApplicationDelegate));
        /// window.setContentView(canvas.into(appkit.View));
        /// ```
        pub fn into(self: Self, comptime T: type) T {
            if (!comptime isA(T)) @compileError(options.name ++ " is not declared to be a " ++
                @typeName(T) ++
                ": give it as .superclass or in .protocols, as a type");
            comptime std.debug.assert(abi.isObject(T));
            const result = abi.wrap(T, self.object);
            std.debug.assert(abi.unwrap(result).value == self.object.value);
            return result;
        }

        fn isA(comptime T: type) bool {
            // A wrapper: `Object`, or a struct around one.
            std.debug.assert(abi.isObject(T));
            if (T == Object or T == Self) return true;
            const roots = (if (options.superclass) |S| &[_]type{S} else &[_]type{}) ++
                options.protocols;
            for (roots) |root| {
                var current: type = root;
                for (0..supers_max) |_| {
                    if (current == T) return true;
                    if (!@hasDecl(current, "Super") or current.Super == Object) break;
                    current = current.Super;
                } else @compileError(@typeName(root) ++ " has more ancestors than supers_max");
            }
            return false;
        }

        pub inline fn msgSend(
            self: Self,
            comptime Return: type,
            selector: anytype,
            args: anytype,
        ) Return {
            comptime std.debug.assert(@typeInfo(@TypeOf(args)) == .@"struct");
            comptime std.debug.assert(@typeInfo(Return) != .error_union);
            return self.object.msgSend(Return, selector, args);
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

        fn register() Class {
            comptime checkOverrides();
            const superclass = class_.getClass(options.superclass_name) orelse std.debug.panic(
                "{s}: superclass {s} is not loaded -- is its framework linked?",
                .{ options.name, options.superclass_name },
            );

            const cls = class_.allocateClassPair(superclass, options.name) catch
                return adoptExisting();

            cls.addIvar(State, ivar_name) catch
                std.debug.panic("{s}: could not add its state", .{options.name});

            inline for (@typeInfo(State).@"struct".decl_names) |decl| {
                const Receiver = receiverOf(decl);
                if (Receiver == Class) {
                    addMethod(cls.metaclass(), decl);
                } else if (Receiver != void) {
                    addMethod(cls, decl);
                }
            }

            cls.metaclass().addMethod("allocWithZone:", allocWithZone) catch
                std.debug.panic(
                    "{s}: defines allocWithZone: itself, which Subclass needs",
                    .{options.name},
                );
            cls.addMethod("dealloc", dealloc) catch
                std.debug.panic(
                    "{s}: defines dealloc; put cleanup in deinit instead",
                    .{options.name},
                );

            inline for (options.protocol_names) |protocol_name| {
                const adopted = protocol.getProtocol(
                    protocol_name,
                ) orelse defineProtocol(protocol_name) orelse std.debug.panic(
                    "{s}: protocol {s} is not loaded -- is its framework linked?",
                    .{ options.name, protocol_name },
                );
                // Fails only when the class already adopts it, through a
                // protocol listed before it, which is just as good.
                cls.addProtocol(adopted) catch |err| {
                    std.debug.assert(err == error.Failed); // addProtocol has no other.
                };
            }

            class_.registerClassPair(cls);
            std.debug.assert(cls.superclass().?.value == superclass.value);
            std.debug.assert(cls.instanceSize() >= @sizeOf(State));
            publish(cls);
            return cls;
        }

        /// A protocol the runtime does not have, registered from its
        /// generated wrapper. A framework only registers the protocols its
        /// own code names with `@protocol`, and a Swift-implemented one such
        /// as ScreenCaptureKit may name none -- leaving it to each client to
        /// bring its own definition, as the Objective-C compiler would.
        /// Only a protocol given as a type can be defined this way: its
        /// signature table says what the methods are. Each is registered as
        /// optional, since the table does not say which are required.
        fn defineProtocol(comptime protocol_name: [:0]const u8) ?protocol.Protocol {
            inline for (options.protocols) |P| {
                if (comptime !std.mem.eql(u8, P.protocol_name, protocol_name)) continue;
                const created = raw.objc_allocateProtocol(protocol_name) orelse
                    return protocol.getProtocol(protocol_name); // registered meanwhile
                if (protocol.getProtocol("NSObject")) |base| {
                    raw.protocol_addProtocol(created, base.toRaw());
                }
                inline for (@typeInfo(P.signatures).@"struct".decl_names) |key| {
                    comptime std.debug.assert(key[0] == '-' or key[0] == '+');
                    const info = @typeInfo(@field(P.signatures, key)).@"fn";
                    const types = comptime blk: {
                        var args: [info.param_types.len]type = undefined;
                        for (info.param_types, &args) |A, *slot| slot.* = A.?;
                        break :blk encoding.methodFrom(info.return_type.?, &args);
                    };
                    raw.protocol_addMethodDescription(
                        created,
                        Sel.cached(key[1..]).value,
                        types,
                        cBool(false),
                        cBool(key[0] == '-'),
                    );
                }
                raw.objc_registerProtocol(created);
                const defined = protocol.getProtocol(protocol_name);
                std.debug.assert(defined != null);
                return defined;
            }
            return null;
        }

        fn cBool(value: bool) raw.BOOL {
            return if (raw.BOOL == bool) value else @intFromBool(value);
        }

        /// Another thread got there first, or a class of this name already
        /// exists. The first is fine: wait for it to be registered. The
        /// second is a name collision, and a class without our state is no
        /// use to us.
        fn adoptExisting() Class {
            const existing = for (0..adopt_tries_max) |_| {
                if (class_.getClass(options.name)) |found| break found;
                // A thread that cannot give way asks again at once.
                std.Thread.yield() catch |err| switch (err) {
                    // Nothing is lost: the loop tries again, up to its bound.
                    error.SystemCannotYield => {},
                };
            } else std.debug.panic("{s}: the runtime would not make the class", .{options.name});
            std.debug.assert(std.mem.eql(u8, existing.name(), options.name));

            if (raw.class_getInstanceVariable(existing.value, ivar_name) == null or
                existing.instanceSize() < @sizeOf(State))
            {
                std.debug.panic(
                    "a class named {s} already exists and is not this one",
                    .{options.name},
                );
            }
            publish(existing);
            std.debug.assert(published() == existing.value);
            return existing;
        }

        fn publish(cls: Class) void {
            const variable = raw.class_getInstanceVariable(cls.value, ivar_name).?;
            const offset: usize = @intCast(raw.ivar_getOffset(variable));
            std.debug.assert(offset % @alignOf(State) == 0);
            std.debug.assert(offset + @sizeOf(State) <= cls.instanceSize());
            state_offset = offset;
            @atomicStore(?*raw.struct_objc_class, &registered, cls.value, .release);
        }

        /// Compares every method with the SDK's signature for its selector,
        /// where the superclass or a protocol was given as a type.
        fn checkOverrides() void {
            @setEvalBranchQuota(100_000);
            std.debug.assert(@typeInfo(State) == .@"struct");
            for (@typeInfo(State).@"struct".decl_names) |decl| {
                const Receiver = receiverOf(decl);
                if (Receiver == void) continue;
                const key = (if (Receiver == Class) "+" else "-") ++ decl;
                const found = findSignature(key) orelse continue;
                std.debug.assert(found.owner.len > 0);
                checkSignature(decl, found.owner, found.Signature, @TypeOf(@field(State, decl)));
            }
        }

        const Found = struct { owner: []const u8, Signature: type };

        fn findSignature(comptime key: []const u8) ?Found {
            std.debug.assert(key.len > 1); // `-` or `+`, then the selector.
            if (options.superclass) |first| {
                var current: type = first;
                for (0..supers_max) |_| {
                    if (@hasDecl(current, "signatures") and @hasDecl(current.signatures, key)) {
                        return .{
                            .owner = current.class_name,
                            .Signature = @field(current.signatures, key),
                        };
                    }
                    if (!@hasDecl(current, "Super") or current.Super == Object) break;
                    current = current.Super;
                } else @compileError(@typeName(first) ++ " has more ancestors than supers_max");
            }
            std.debug.assert(key[0] == '-' or key[0] == '+');
            for (options.protocols) |P| {
                if (@hasDecl(P.signatures, key)) return .{
                    .owner = P.protocol_name,
                    .Signature = @field(P.signatures, key),
                };
            }
            return null;
        }

        fn checkSignature(
            comptime decl: []const u8,
            comptime owner: []const u8,
            comptime Expected: type,
            comptime Actual: type,
        ) void {
            const expected = @typeInfo(Expected).@"fn";
            const actual = @typeInfo(Actual).@"fn";
            std.debug.assert(actual.param_types.len == expected.param_types.len + 1);
            std.debug.assert(expected.return_type != null);
            const where = options.name ++ "." ++ decl ++ " overrides " ++ owner ++ "'s " ++ decl;
            // The receiver is not in the SDK's signature.
            for (expected.param_types, actual.param_types[1..], 1..) |E, A, i| {
                if (!sameShape(E.?, A.?)) @compileError(std.fmt.comptimePrint(
                    "{s}, whose argument {d} is {s}; this takes {s}",
                    .{ where, i, @typeName(E.?), @typeName(A.?) },
                ));
            }
            const E = expected.return_type.?;
            const A = actual.return_type.?;
            if (!sameShape(E, A)) @compileError(std.fmt.comptimePrint(
                "{s}, which returns {s}; this returns {s}",
                .{ where, @typeName(E), @typeName(A) },
            ));
        }

        /// The receiver type of the `pub` declaration `decl`, or `void`
        /// when it is not a method.
        fn receiverOf(comptime decl: [:0]const u8) type {
            std.debug.assert(decl.len > 0);
            std.debug.assert(@hasDecl(State, decl));
            if (std.mem.eql(u8, decl, "deinit")) return void;
            const F = @TypeOf(@field(State, decl));
            const info = switch (@typeInfo(F)) {
                .@"fn" => |f| f,
                else => return void,
            };
            if (info.param_types.len == 0) return void;
            const P = info.param_types[0] orelse return void;
            if (P == *State or P == *const State or P == Self or P == Object or P == Class)
                return P;
            return void;
        }

        fn addMethod(target: Class, comptime decl: [:0]const u8) void {
            const f = @field(State, decl);
            const params = @typeInfo(@TypeOf(f)).@"fn".param_types;
            comptime std.debug.assert(params.len >= 1); // The receiver.
            comptime sel.checkArity(decl, params.len - 1, "the method " ++ decl);
            // The class is new, so there was no implementation to return.
            _ = raw.class_replaceMethod(
                target.value,
                Sel.cached(decl).value,
                imp(f),
                comptime methodEncoding(@TypeOf(f)),
            );
            const added = raw.class_getInstanceMethod(target.value, Sel.cached(decl).value);
            std.debug.assert(added != null);
        }

        /// A C method implementation for `f`: the receiver converted to
        /// whatever `f` takes first, `_cmd` dropped, everything else
        /// through `abi`.
        fn imp(comptime f: anytype) raw.IMP {
            const F = @TypeOf(f);
            const params = @typeInfo(F).@"fn".param_types;
            const R = abi.ReturnOf(F);
            comptime std.debug.assert(params.len >= 1); // The receiver.
            const Receiver = params[0].?;

            const c_params = comptime blk: {
                var list: [params.len + 1]type = undefined;
                list[0] = abi.Id;
                list[1] = abi.Abi(Sel);
                for (params[1..], list[2..]) |P, *slot| slot.* = abi.Abi(P.?);
                const final = list;
                break :blk &final;
            };

            comptime std.debug.assert(c_params.len == params.len + 1);

            const Body = struct {
                fn call(c_args: anytype) abi.Abi(R) {
                    // The receiver, the selector, then the method's own.
                    comptime std.debug.assert(c_args.len == params.len + 1);
                    std.debug.assert(c_args[0] != null);
                    var args: std.meta.ArgsTuple(F) = undefined;
                    const object: Object = .{ .value = c_args[0].? };
                    args[0] = if (Receiver == Class)
                        // R9 exception: this MAY cast the receiver to a class, because the runtime
                        // passes both as `id`. The method MUST have been added to the metaclass.
                        Class{ .value = @ptrCast(object.value) }
                    else if (Receiver == Object)
                        object
                    else if (Receiver == Self)
                        Self{ .object = object }
                    else
                        (Self{ .object = object }).state();
                    inline for (params[1..], 1..) |P, i| args[i] = abi.fromAbi(P.?, c_args[i + 1]);
                    return abi.toAbi(R, @call(.auto, f, args));
                }
            };
            // R9 exception: this MAY cast the function to `IMP`, because the runtime stores every
            // method as one type. `methodEncoding` MUST be given the same function's type.
            return @ptrCast(abi.cFunction(c_params, abi.Abi(R), Body.call));
        }

        fn sameShape(comptime Expected: type, comptime Actual: type) bool {
            return Expected == Actual or std.mem.eql(u8, shape(Expected), shape(Actual));
        }

        fn methodEncoding(comptime F: type) [:0]const u8 {
            const params = @typeInfo(F).@"fn".param_types;
            comptime std.debug.assert(params.len >= 1); // The receiver.
            var args: [params.len - 1]type = undefined;
            for (params[1..], &args) |P, *slot| slot.* = P.?;
            const final = args;
            const encoded = encoding.methodFrom(abi.ReturnOf(F), &final);
            std.debug.assert(encoded.len >= 3); // The result, `@` and `:`.
            return encoded;
        }

        // R9 exception: `zone` MAY be untyped, because `NSZone *` is ignored by the runtime and
        // only passed on.
        fn allocWithZone(cls: Class, _: Sel, zone: ?*anyopaque) ?Object {
            // Our superclass, not `cls`'s: when `cls` is a subclass of this
            // one, its superclass is us, and asking it would recurse.
            std.debug.assert(!cls.isMetaclass());
            std.debug.assert(cls.isSubclassOf(class()));
            const superclass = class().superclass().?.metaclass();
            const object = message.sendSuper(
                cls.value,
                superclass,
                ?Object,
                "allocWithZone:",
                .{zone},
            ) orelse
                return null;
            // A subclass of this class runs this too, through `super`, and
            // its own state lives at its own offset -- so this is always
            // our offset, whatever class `cls` is.
            (Self{ .object = object }).state().* = initial;
            return object;
        }

        fn dealloc(self: Object, _: Sel) void {
            std.debug.assert(self.getClass().isSubclassOf(class()));
            if (@hasDecl(State, "deinit")) (Self{ .object = self }).state().deinit();
            const superclass = class().superclass().?;
            // Our own `dealloc` again would never end.
            std.debug.assert(superclass.value != class().value);
            message.sendSuper(self.value, superclass, void, "dealloc", .{});
        }
    };
}

/// What a type is at the C boundary, as far as a mismatch would matter:
/// any object or pointer is a pointer, integers and enums and flag sets
/// are integers of a width, floats are floats of a width, and a struct is
/// its layout. Two types of the same shape are interchangeable in a
/// method's signature -- `appkit.View` for `objc.Object`, say -- and two of
/// different shapes are a bug that would read garbage.
// R1 exception: this MAY call itself once, because an enum and a packed struct have the shape of
// the integer they are stored in. It is at compile time, and MUST call itself only with that
// integer.
fn shape(comptime T: type) []const u8 {
    const A = abi.Abi(T);
    // A function crosses as a pointer to one, never as itself.
    comptime std.debug.assert(@typeInfo(A) != .@"fn");
    comptime std.debug.assert(@typeInfo(A) != .error_union);
    return comptime switch (@typeInfo(A)) {
        .void => "void",
        .bool => "int8",
        .int => |i| std.fmt.comptimePrint("int{d}", .{(i.bits + 7) / 8 * 8}),
        .float => |f| std.fmt.comptimePrint("float{d}", .{f.bits}),
        .@"enum" => |e| shape(e.tag_type),
        .pointer => "pointer",
        .optional => |o| if (@typeInfo(o.child) == .pointer) "pointer" else @typeName(A),
        .@"struct" => |s| if (s.layout == .@"packed")
            shape(s.backing_integer.?)
        else
            layout(encoding.encode(A)),
        else => @typeName(A),
    };
}

/// A struct's fields, flattened, from its encoding: `CGRect`,
/// `{CGRect={CGPoint=dd}{CGSize=dd}}`, and four doubles, `{?=dddd}`, are
/// both `struct dddd` -- the same in memory, and so the same to the ABI.
fn layout(comptime encoded: []const u8) []const u8 {
    comptime std.debug.assert(encoded.len > 0);
    return comptime blk: {
        var out: []const u8 = "struct ";
        var i: usize = 0;
        while (i < encoded.len) : (i += 1) {
            switch (encoded[i]) {
                '{' => i = std.mem.indexOfScalarPos(u8, encoded, i, '=') orelse i,
                '}' => {},
                else => out = out ++ encoded[i .. i + 1],
            }
        }
        // At least one field, or it was no struct.
        std.debug.assert(out.len > "struct ".len);
        break :blk out;
    };
}

test "shapes: what an override may and may not change" {
    const cg = @import("../cg/cg.zig");
    try std.testing.expectEqualStrings(shape(Object), shape(struct { object: Object }));
    try std.testing.expectEqualStrings(shape(?Object), shape(*u8));
    try std.testing.expectEqualStrings(
        shape(cg.Rect),
        shape(extern struct { a: f64, b: f64, c: f64, d: f64 }),
    );
    try std.testing.expect(!std.mem.eql(u8, shape(cg.Rect), shape(cg.Point)));
    try std.testing.expect(!std.mem.eql(u8, shape(f32), shape(f64)));
    try std.testing.expect(!std.mem.eql(u8, shape(bool), shape(c_long)));
    try std.testing.expectEqualStrings(shape(c_ulong), shape(enum(c_long) { a, _ }));
}
