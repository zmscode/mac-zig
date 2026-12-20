//! Completion handlers, turned into something to wait on with `std.Io`.
//!
//! Apple's asynchronous APIs take a block and call it when they are done
//! -- on a thread of their choosing, some time later. `Completion` is that
//! block, plus the waiting:
//!
//! ```zig
//! var done = try objc.Completion(fn (?metal.Library, ?foundation.ErrorObject) void).init(gpa, io);
//! defer done.deinit();
//!
//! device.newLibraryWithSourceOptionsCompletionHandler(source, null, done.handler());
//! const library, const failure = try done.wait();     // an Io wait: cancelable
//! ```
//!
//! `wait` is an ordinary `std.Io` wait -- on `Io.Threaded` it blocks the
//! thread; on an evented `Io` it suspends the task -- and like any other it
//! can be canceled, or bounded with `waitTimeout`.
//!
//! ## What is kept
//!
//! The handler's arguments are kept when it runs, and objects and handles
//! (`cg.Image`, `coremedia.SampleBuffer`) among them are retained, so they
//! are still there when `wait` returns -- until `deinit`. `retain` one to
//! keep it longer.
//!
//! ## Giving up
//!
//! Waiting can stop before the handler runs -- canceled, or timed out --
//! and the handler may still run later. So the state the two share is
//! counted: `deinit` drops the waiter's claim, the handler drops its own
//! when it has run, and whichever is last frees it. The allocator must
//! therefore be usable from the thread the handler runs on.
//!
//! The handler must be one that is called once. Most completion handlers
//! are; a progress or enumeration block is not.
//!
//! R8 exception: this module MAY reflect on types, because a handler's arguments depend on its
//! signature. It MUST run at compile time, and reject a signature that returns something.

const std = @import("std");
const raw = @import("mac_raw");
const Io = std.Io;
const abi = @import("abi.zig");
const block = @import("block.zig");

const Object = @import("object.zig").Object;

/// A completion handler of the signature `Signature`, and the wait for it.
/// See the top of this file.
// R4 exception: this function MAY be over 60 lines, because it returns a type and each of that
// type's methods counts towards it. Every function inside it MUST be 60 lines or fewer.
pub fn Completion(comptime Signature_: type) type {
    const info = @typeInfo(Signature_).@"fn";
    // A block's parameters are fixed: neither generic nor C varargs.
    std.debug.assert(!info.is_generic);
    std.debug.assert(!info.attrs.varargs);
    if (info.return_type.? != void) {
        @compileError("a completion handler returns void; found " ++ @typeName(Signature_));
    }
    const Args = blk: {
        var list: [info.param_types.len]type = undefined;
        for (info.param_types, &list) |P, *slot| slot.* = P.?;
        const final = list;
        break :blk &final;
    };

    return struct {
        state: *State,

        const Self = @This();

        pub const Signature = Signature_;

        /// What `wait` returns: nothing, the one argument, or a tuple of
        /// them -- which destructures: `const a, const b = try done.wait();`.
        pub const Result = switch (Args.len) {
            0 => void,
            1 => Args[0],
            else => @Tuple(Args),
        };

        const Handler = block.Block(struct { state: *State }, Signature_);

        /// The waiter's and the handler's.
        const claims_max = 2;

        const State = struct {
            allocator: std.mem.Allocator,
            io: Io,
            event: Io.Event = .unset,
            /// The waiter's claim, plus the handler's once it is handed out.
            claims: std.atomic.Value(u8) = .init(1),
            handed_out: bool = false,
            fired: bool = false,
            result: Result = undefined,
            handler: Handler = undefined,

            fn drop(state: *State) void {
                const claims = state.claims.fetchSub(1, .acq_rel);
                std.debug.assert(claims == 1 or claims == claims_max);
                // A second claim is the handler's, which exists once the block is handed out.
                std.debug.assert(state.handed_out or claims == 1);
                if (claims != 1) return;
                // The last claim: a handed-out handler has run and dropped its own.
                std.debug.assert(state.fired or !state.handed_out);
                if (state.fired) releaseObjects(state);
                state.allocator.destroy(state);
            }
        };

        pub fn init(allocator: std.mem.Allocator, io: Io) std.mem.Allocator.Error!Self {
            const state = try allocator.create(State);
            state.* = .{ .allocator = allocator, .io = io };
            state.handler = Handler.initTuple(.{ .state = state }, Body.run);
            // Only the waiter's claim until `handler` hands the block out.
            std.debug.assert(state.claims.load(.monotonic) == 1);
            std.debug.assert(!state.event.isSet());
            return .{ .state = state };
        }

        /// The block to hand to the API. Once only: it is the one block
        /// this completion waits for.
        pub fn handler(self: Self) block.BlockRef(Signature_) {
            std.debug.assert(!self.state.handed_out);
            self.state.handed_out = true;
            const claims = self.state.claims.fetchAdd(1, .acq_rel);
            std.debug.assert(claims == 1);
            return self.state.handler.ref();
        }

        /// Waits for the handler to run, and returns what it was given.
        pub fn wait(self: Self) Io.Cancelable!Result {
            std.debug.assert(self.state.handed_out);
            try self.state.event.wait(self.state.io);
            std.debug.assert(self.state.fired);
            return self.state.result;
        }

        /// `wait`, giving up after `timeout` with `error.Timeout`. The
        /// handler may still run afterwards; see the note on giving up.
        pub fn waitTimeout(self: Self, timeout: Io.Timeout) Io.Event.WaitTimeoutError!Result {
            std.debug.assert(self.state.handed_out);
            try self.state.event.waitTimeout(self.state.io, timeout);
            std.debug.assert(self.state.fired);
            return self.state.result;
        }

        /// Whether the handler has run.
        pub fn isDone(self: Self) bool {
            return self.state.event.isSet();
        }

        /// Gives up this side's claim. Objects in the result are released
        /// with the state.
        pub fn deinit(self: Self) void {
            self.state.drop();
        }

        const Body = struct {
            fn run(captures: *const Handler.Captures, args: Handler.Arguments) void {
                const state = captures.state;
                std.debug.assert(state.handed_out);
                if (state.fired) return; // called twice: not a completion handler
                // The handler's own claim is still held: it drops it below.
                std.debug.assert(state.claims.load(.acquire) >= 1);
                inline for (0..Args.len) |i| retainObject(Args[i], args[i]);
                state.result = switch (Args.len) {
                    0 => {},
                    1 => args[0],
                    else => args,
                };
                state.fired = true;
                state.event.set(state.io);
                std.debug.assert(state.event.isSet());
                state.drop();
            }
        };

        fn releaseObjects(state: *State) void {
            // Only what the handler retained, which it did when it ran.
            std.debug.assert(state.fired);
            switch (Args.len) {
                0 => {},
                1 => releaseObject(Args[0], state.result),
                else => inline for (0..Args.len) |i| releaseObject(Args[i], state.result[i]),
            }
        }
    };
}

/// A CoreFoundation-style handle among the handler's arguments -- a
/// `cg.Image`, a `coremedia.SampleBuffer` -- or an object, as the pointer
/// to retain and release. Handles are CF types, so `CFRetain` covers both.
///
/// Calls itself at most once, for an optional's child, which is checked not
/// to be optional; the depth is settled at compile time.
// R1 exception: this MAY call itself once, because an optional handle is retained as the handle is.
// The child MUST be an object or a handle, which is checked, and neither is an optional.
// R9 exception: this MAY answer `const void *`, because `CFRetain` and `CFRelease` take one
// for objects and handles alike.
fn retainedPointer(comptime T: type, value: T) ?*const anyopaque {
    // An optional of an optional would be followed twice, past the one call R1 allows.
    if (@typeInfo(T) == .optional) {
        comptime std.debug.assert(@typeInfo(@typeInfo(T).optional.child) != .optional);
    }
    if (comptime abi.isObject(T)) return abi.unwrap(value).value;
    if (comptime abi.handleField(T)) |field| {
        comptime std.debug.assert(@typeInfo(@FieldType(T, field)) == .pointer);
        // R9 exception: this MAY forget the handle's type, because CFRetain takes any. `field` MUST
        // come from `handleField`, and the handle MUST be a CoreFoundation type.
        return @ptrCast(@field(value, field));
    }
    if (@typeInfo(T) == .optional) {
        const Child = @typeInfo(T).optional.child;
        if (comptime abi.isObject(Child) or abi.handleField(Child) != null) {
            return if (value) |present| retainedPointer(Child, present) else null;
        }
    }
    return null;
}

fn retainObject(comptime T: type, value: T) void {
    if (retainedPointer(T, value)) |pointer| {
        const retained = raw.CFRetain(pointer);
        std.debug.assert(retained == pointer); // `CFRetain` returns its argument.
        std.debug.assert(raw.CFGetRetainCount(pointer) > 1);
    }
}

fn releaseObject(comptime T: type, value: T) void {
    if (retainedPointer(T, value)) |pointer| {
        std.debug.assert(raw.CFGetRetainCount(pointer) > 0);
        raw.CFRelease(pointer);
    }
}

// The handler may free the state on its own thread, so these use a
// thread-safe allocator; `std.testing.allocator` is not one.

test "a completion waited on, with the handler run from another thread" {
    const dispatch = @import("../dispatch/dispatch.zig");
    const io = std.testing.io;

    // R3 exception: this test MAY use a global allocator, because the handler may free the state on
    // its own thread, which `std.testing.allocator` does not allow. The test MUST free what it
    // allocates.
    var done = try Completion(fn (i64, bool) void).init(std.heap.smp_allocator, io);
    defer done.deinit();

    // Stands in for an Apple API: keeps the block, calls it later, elsewhere.
    const handler = try done.handler().copy();
    dispatch.Queue.global(.default).after(0.02, handler.object.value, struct {
        // R9 exception: the test MAY take `void *`, because that is the context a dispatch work
        // function is given.
        fn later(pointer: *anyopaque) void {
            const kept: block.BlockRef(fn (i64, bool) void) = .{ .object = .{ .value = pointer } };
            kept.call(.{ 42, true });
            kept.release();
        }
    }.later);

    const number, const flag = try done.wait();
    try std.testing.expectEqual(@as(i64, 42), number);
    try std.testing.expect(flag);
    try std.testing.expect(done.isDone());
}

test "giving up before the handler runs leaves it safe to run later" {
    const dispatch = @import("../dispatch/dispatch.zig");
    const io = std.testing.io;

    var finished: dispatch.Semaphore = .init(0);
    defer finished.deinit();

    {
        // R3 exception: this test MAY use a global allocator, because the handler may free the
        // state on its own thread, which `std.testing.allocator` does not allow. The test MUST free
        // what it allocates.
        var done = try Completion(fn () void).init(std.heap.smp_allocator, io);
        defer done.deinit(); // before the handler runs: the handler frees the state

        // R9 exception: the test MAY hold the block as `void *`, because it is handed to dispatch,
        // which carries it as one.
        const Late = struct { handler: *anyopaque, finished: *dispatch.Semaphore };
        var late: Late = .{
            .handler = (try done.handler().copy()).object.value,
            .finished = &finished,
        };
        dispatch.Queue.global(.default).after(0.1, &late, struct {
            fn later(context: *Late) void {
                const kept: block.BlockRef(fn () void) = .{
                    .object = .{ .value = context.handler },
                };
                kept.call(.{});
                kept.release();
                context.finished.signal();
            }
        }.later);

        try std.testing.expectError(error.Timeout, done.waitTimeout(.{ .duration = .{
            .raw = .fromMilliseconds(5),
            .clock = .awake,
        } }));
        // `late` must outlive the dispatch; wait for it below, after deinit.
        try std.testing.expect(finished.wait(5));
    }
}

test "a completion never handed out frees on deinit" {
    // R3 exception: this test MAY use a global allocator, because the handler may free the state on
    // its own thread, which `std.testing.allocator` does not allow. The test MUST free what it
    // allocates.
    var done = try Completion(fn (Object) void).init(std.heap.smp_allocator, std.testing.io);
    done.deinit();
}
