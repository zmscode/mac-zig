//! [Grand Central Dispatch](https://developer.apple.com/documentation/dispatch):
//! queues, and the main thread -- reached as `mac.dispatch`.
//!
//! The one thing most programs need from it is getting back onto the main
//! thread, which AppKit insists on:
//!
//! ```zig
//! mac.dispatch.Queue.main().async(state, struct {
//!     fn run(s: *State) void {
//!         s.window.setTitle(.literal("done"));
//!     }
//! }.run);
//! ```
//!
//! libdispatch is part of libSystem, so there is nothing to link and no
//! build option. Its headers are written in terms of blocks, which the C
//! translator cannot read, so the handful of calls here are declared by
//! hand -- every one of them the `_f` variant that takes a function pointer
//! and a context pointer, which is what a Zig function is.
//!
//! R8 exception: the functions that send work MAY take `anytype`, because the caller's
//! state can be any type. A context MUST be a pointer to one item, which `cast.checkPointer`
//! checks.
//!
//! R5 exception: a function MAY have no assertion, because most of them only convert their
//! arguments and call Apple's API. What comes back is outside data, so it MUST be handled as
//! an error or a null, not asserted. A function with a contract of its own MUST assert it.

const std = @import("std");
const cast = @import("../cast.zig");

// -- the C API --------------------------------------------------------------

// R9 exception: this MAY be a function pointer, because libdispatch's `_f` calls take the work as
// one. It MUST be passed only to them.
const Work = *const fn (context: ?*anyopaque) callconv(.c) void;

// R6 exception: this MAY be a mutable global, because libdispatch exports it; the main queue's
// handle is the address. This package MUST NOT read or write through it.
extern var _dispatch_main_q: u8;
// R6 exception: this MAY be a mutable global, because libdispatch exports it; the attribute's
// handle is the address. This package MUST NOT read or write through it.
extern var _dispatch_queue_attr_concurrent: u8;
extern fn dispatch_get_global_queue(identifier: isize, flags: usize) ?*anyopaque;
extern fn dispatch_queue_create(label: ?[*:0]const u8, attr: ?*anyopaque) ?*anyopaque;
extern fn dispatch_release(object: *anyopaque) void;
extern fn dispatch_async_f(queue: *anyopaque, context: ?*anyopaque, work: Work) void;
extern fn dispatch_sync_f(queue: *anyopaque, context: ?*anyopaque, work: Work) void;
extern fn dispatch_after_f(when: u64, queue: *anyopaque, context: ?*anyopaque, work: Work) void;
extern fn dispatch_time(when: u64, delta: i64) u64;
extern fn dispatch_semaphore_create(value: isize) ?*anyopaque;
extern fn dispatch_semaphore_signal(semaphore: *anyopaque) isize;
extern fn dispatch_semaphore_wait(semaphore: *anyopaque, timeout: u64) isize;
extern fn pthread_main_np() c_int;

const time_now: u64 = 0;
const time_forever: u64 = std.math.maxInt(u64);

/// True on the process's main thread: the one AppKit runs on.
pub fn isMainThread() bool {
    return pthread_main_np() != 0;
}

/// `seconds` as dispatch counts time. Too many to count becomes the most
/// there can be, which is centuries.
fn nanoseconds(seconds: f64) i64 {
    std.debug.assert(!std.math.isNan(seconds));
    return std.math.lossyCast(i64, seconds * std.time.ns_per_s);
}

/// How urgent a global queue's work is.
pub const Qos = enum(isize) {
    /// Work the user is waiting to see: animation, event handling.
    user_interactive = 0x21,
    /// Work the user asked for and is waiting on.
    user_initiated = 0x19,
    default = 0x15,
    /// Long-running work the user can see progress of.
    utility = 0x11,
    /// Work the user is not waiting for at all.
    background = 0x09,
};

/// A queue of work, run in order (serial) or in parallel (concurrent) on
/// threads the system manages.
pub const Queue = struct {
    // R9 exception: the handle MAY be untyped, because `dispatch_queue_t` is opaque to C callers.
    // It MUST be a queue from libdispatch.
    handle: *anyopaque,
    owned: bool = false,

    /// The main thread's queue. Work sent here runs on the main thread,
    /// in order, from the main run loop -- so only once the program is
    /// running one, which `appkit.app.run` does.
    pub fn main() Queue {
        return .{ .handle = &_dispatch_main_q };
    }

    /// One of the shared concurrent queues. Nothing to release.
    pub fn global(qos: Qos) Queue {
        return .{ .handle = dispatch_get_global_queue(@backingInt(qos), 0).? };
    }

    /// A new queue that runs one piece of work at a time, in order.
    /// Yours to `deinit`; work already sent to it still runs.
    pub fn initSerial(label: [:0]const u8) Queue {
        return .{ .handle = dispatch_queue_create(label.ptr, null).?, .owned = true };
    }

    /// A new queue that runs work in parallel. Yours to `deinit`.
    pub fn initConcurrent(label: [:0]const u8) Queue {
        return .{
            .handle = dispatch_queue_create(label.ptr, &_dispatch_queue_attr_concurrent).?,
            .owned = true,
        };
    }

    pub fn deinit(self: Queue) void {
        if (self.owned) dispatch_release(self.handle);
    }

    /// Runs `f(context)` on this queue, soon, and returns at once.
    /// `context` is a pointer, and whatever it points at has to live until
    /// `f` has run -- see `asyncOwned` for work that outlives its caller.
    pub fn async(self: Queue, context: anytype, comptime f: fn (@TypeOf(context)) void) void {
        dispatch_async_f(self.handle, cast.erase(context), Trampoline(@TypeOf(context), f).run);
    }

    /// Runs `f(context)` on this queue and waits for it. Never do this to
    /// the queue you are already on -- `main()` from the main thread
    /// included -- which waits forever.
    pub fn sync(self: Queue, context: anytype, comptime f: fn (@TypeOf(context)) void) void {
        // R9 exception: this MAY compare as `void *`, because that is how a queue's handle is held.
        std.debug.assert(!(self.handle == @as(*anyopaque, &_dispatch_main_q) and isMainThread()));
        dispatch_sync_f(self.handle, cast.erase(context), Trampoline(@TypeOf(context), f).run);
    }

    /// Runs `f(context)` on this queue once `seconds` have passed.
    pub fn after(
        self: Queue,
        seconds: f64,
        context: anytype,
        comptime f: fn (@TypeOf(context)) void,
    ) void {
        dispatch_after_f(
            dispatch_time(time_now, nanoseconds(seconds)),
            self.handle,
            cast.erase(context),
            Trampoline(@TypeOf(context), f).run,
        );
    }

    /// `async`, for work that outlives the caller: `value` is copied to
    /// memory from `allocator`, `f` gets a pointer to the copy, and the
    /// copy is freed after `f` returns. `allocator` must be usable from
    /// the queue's thread.
    // R3 exception: this MAY allocate outside setup, because the work outlives its caller's stack.
    // The copy MUST be freed by `Box.run`, once, on the queue.
    pub fn asyncOwned(
        self: Queue,
        allocator: std.mem.Allocator,
        value: anytype,
        comptime f: fn (*@TypeOf(value)) void,
    ) std.mem.Allocator.Error!void {
        const T = @TypeOf(value);
        const Box = struct {
            allocator: std.mem.Allocator,
            value: T,

            fn run(box: *@This()) void {
                f(&box.value);
                box.allocator.destroy(box);
            }
        };
        const box = try allocator.create(Box);
        box.* = .{ .allocator = allocator, .value = value };
        self.async(box, Box.run);
    }
};

/// A counting semaphore: `wait` blocks until someone has `signal`ed.
/// The usual way to wait for work sent to another queue.
pub const Semaphore = struct {
    // R9 exception: the handle MAY be untyped, because `dispatch_semaphore_t` is opaque to C
    // callers. It MUST be a semaphore from libdispatch.
    handle: *anyopaque,

    /// Yours to `deinit`. `value` is the number of `wait`s that go through
    /// before the first `signal`. libdispatch traps if it is released with a
    /// count lower than this, so `signal` once for each `wait` by then.
    pub fn init(value: usize) Semaphore {
        std.debug.assert(value <= std.math.maxInt(isize));
        return .{ .handle = dispatch_semaphore_create(@intCast(value)).? };
    }

    pub fn deinit(self: Semaphore) void {
        dispatch_release(self.handle);
    }

    pub fn signal(self: Semaphore) void {
        // Only says whether a waiting thread was woken.
        _ = dispatch_semaphore_signal(self.handle);
    }

    /// Waits for a `signal`, or for `timeout` seconds; null waits for
    /// ever. False when it timed out.
    pub fn wait(self: Semaphore, timeout: ?f64) bool {
        const deadline = if (timeout) |seconds|
            dispatch_time(time_now, nanoseconds(seconds))
        else
            time_forever;
        return dispatch_semaphore_wait(self.handle, deadline) == 0;
    }
};

fn Trampoline(comptime C: type, comptime f: fn (C) void) type {
    return struct {
        fn run(context: ?*anyopaque) callconv(.c) void {
            f(cast.restore(C, context));
        }
    };
}

test "work on a global queue, waited for" {
    const Job = struct {
        total: std.atomic.Value(u32) = .init(0),
        done: Semaphore,

        fn run(job: *@This()) void {
            _ = job.total.fetchAdd(1, .monotonic);
            job.done.signal();
        }
    };
    var job: Job = .{ .done = .init(0) };
    defer job.done.deinit();

    const queue = Queue.global(.user_initiated);
    for (0..4) |_| queue.async(&job, Job.run);
    for (0..4) |_| try std.testing.expect(job.done.wait(5));
    try std.testing.expectEqual(@as(u32, 4), job.total.load(.monotonic));
}

test "a serial queue keeps order, and sync waits" {
    const Log = struct {
        items: [3]u8 = undefined,
        len: usize = 0,

        fn a(log: *@This()) void {
            log.items[log.len] = 'a';
            log.len += 1;
        }
        fn b(log: *@This()) void {
            log.items[log.len] = 'b';
            log.len += 1;
        }
    };
    const queue = Queue.initSerial("mac-zig.test");
    defer queue.deinit();

    var log: Log = .{};
    queue.async(&log, Log.a);
    queue.async(&log, Log.b);
    queue.sync(&log, Log.a);
    try std.testing.expectEqualStrings("aba", log.items[0..log.len]);
}

test "owned work frees its copy" {
    const Message = struct {
        value: u64,
        out: *std.atomic.Value(u64),
        done: Semaphore,

        fn run(message: *@This()) void {
            message.out.store(message.value, .monotonic);
            message.done.signal();
        }
    };
    var out: std.atomic.Value(u64) = .init(0);
    const done: Semaphore = .init(0);
    defer done.deinit();

    // The testing allocator is not thread-safe; a global queue's work runs
    // on another thread, so a serial queue that is waited on stands in.
    const queue = Queue.initSerial("mac-zig.owned");
    defer queue.deinit();
    try queue.asyncOwned(
        std.testing.allocator,
        Message{ .value = 42, .out = &out, .done = done },
        Message.run,
    );
    try std.testing.expect(done.wait(5));
    queue.sync(&out, struct {
        fn drain(_: *std.atomic.Value(u64)) void {}
    }.drain);
    try std.testing.expectEqual(@as(u64, 42), out.load(.monotonic));
}

test "a semaphore times out" {
    const semaphore: Semaphore = .init(0);
    defer semaphore.deinit();
    try std.testing.expect(!semaphore.wait(0.01));
    semaphore.signal();
    try std.testing.expect(semaphore.wait(0.01));
}

test "a delay too long to count is capped rather than overflowing" {
    try std.testing.expectEqual(@as(i64, 0), nanoseconds(0));
    try std.testing.expectEqual(@as(i64, 1_500_000_000), nanoseconds(1.5));
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), nanoseconds(1e300));
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), nanoseconds(std.math.inf(f64)));

    // A wait that long still goes through when there is a signal.
    const semaphore: Semaphore = .init(0);
    defer semaphore.deinit();
    semaphore.signal();
    try std.testing.expect(semaphore.wait(1e300));
}
