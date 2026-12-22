//! [FSEvents](https://developer.apple.com/documentation/coreservices/file_system_events):
//! what changed in a directory, and in everything in it -- reached as
//! `mac.fsevents`, under `-Dfsevents`.
//!
//! ```zig
//! const queue = mac.dispatch.Queue.initSerial("com.example.files");
//! const stream = try mac.fsevents.Stream.init(
//!     &.{"/Users/me/project"},
//!     .{ .queue = queue, .flags = .{ .file_events = true } },
//!     watcher,
//!     filesChanged,
//! );
//! defer stream.deinit();
//!
//! // On the queue, not on the main thread.
//! fn filesChanged(watcher: *Watcher, changes: fsevents.Changes) void {
//!     var iterator = changes.iterator();
//!     while (iterator.next()) |change| {
//!         if (change.flags.item_removed) watcher.forget(change.path);
//!     }
//! }
//! ```
//!
//! ## What a change says
//!
//! Without `file_events`, a change names a directory, and something in it
//! changed. With it, a change names the file. Either way it is a hint to go
//! and look, not a record: changes close together are told as one, whose
//! flags are all of theirs together, so a file that was made and removed has
//! both `item_created` and `item_removed`. When `must_scan_subdirs` is set,
//! some were lost, and everything under the path has to be read again.
//!
//! The paths are as the volume has them, with symbolic links followed: watch
//! `/tmp/a`, and the changes are in `/private/tmp/a`.
//!
//! No permission is needed to watch, but a change in a folder that the user
//! has not let the program into is not told.
//!
//! R8 exception: a callback's context MAY be `anytype`, because the caller's state can be any
//! type. It MUST be a pointer to one item, which `cast.checkPointer` checks.

const std = @import("std");
const raw = @import("mac_raw");
const cast = @import("../cast.zig");
const cf = @import("../cf.zig");
const dispatch = @import("../dispatch/dispatch.zig");
const errors = @import("../errors.zig");

const Error = errors.Error;

/// True when the package was built with `-Dfsevents` (the default).
pub const enabled = true;

/// The most directories that a stream can leave out.
pub const exclude_max = 8;

/// Where in the volume's history a change is. Later changes have higher ones, across restarts too.
pub const Id = enum(u64) {
    /// Not a change: the time that a stream is made, to be told only of what comes after.
    now = raw.kFSEventStreamEventIdSinceNow,
    _,
};

/// How a stream tells of changes.
pub const StreamFlags = packed struct(u32) {
    /// Left out, because it changes what the callback is given.
    _use_cf_types: u1 = 0,
    /// Tell of the first change after a quiet time at once, and let only the ones that follow wait
    /// for `latency`.
    no_defer: bool = false,
    /// Tell, with `root_changed`, when a watched path itself is moved or removed.
    watch_root: bool = false,
    /// Leave out what this process changes.
    ignore_self: bool = false,
    /// Name the files that changed, not only the directories they are in.
    file_events: bool = false,
    /// Set `own_event` on what this process changes.
    mark_self: bool = false,
    _use_extended_data: u1 = 0,
    /// Look through all of the history when `since` is an earlier change, which is slower.
    full_history: bool = false,
    _8: u24 = 0,
};

/// What happened. The ones that start with `item_` are set only with `file_events`.
pub const ChangeFlags = packed struct(u32) {
    /// Some changes were lost or put together: read everything under the path again.
    must_scan_subdirs: bool = false,
    /// Why `must_scan_subdirs` is set, when this process was too slow.
    user_dropped: bool = false,
    /// Why `must_scan_subdirs` is set, when the system was too busy.
    kernel_dropped: bool = false,
    /// The ids started again from zero, so an old one is of no use.
    event_ids_wrapped: bool = false,
    /// Not a change: everything since `since` has been told, and what follows is new.
    history_done: bool = false,
    /// The watched path itself was moved or removed. The path is the one that was given.
    root_changed: bool = false,
    mount: bool = false,
    unmount: bool = false,
    item_created: bool = false,
    item_removed: bool = false,
    item_inode_meta_mod: bool = false,
    /// It has this name now, or had it: both are told, each with its own path.
    item_renamed: bool = false,
    item_modified: bool = false,
    item_finder_info_mod: bool = false,
    item_change_owner: bool = false,
    item_xattr_mod: bool = false,
    item_is_file: bool = false,
    item_is_dir: bool = false,
    item_is_symlink: bool = false,
    own_event: bool = false,
    item_is_hardlink: bool = false,
    item_is_last_hardlink: bool = false,
    item_cloned: bool = false,
    _23: u9 = 0,
};

pub const Change = struct {
    /// Borrowed: copy it to keep it after the callback returns.
    path: []const u8,
    flags: ChangeFlags,
    id: Id,
};

// R9 exception: this MAY be a many-item pointer, because FSEvents gives a list of C strings. It
// MUST be read only up to its zero, which `std.mem.span` finds.
const Path = [*:0]const u8;

/// What a callback is told of, in the order it happened. Only there until the callback returns.
pub const Changes = struct {
    paths: []const Path,
    flags: []const u32,
    ids: []const u64,

    pub fn count(self: Changes) usize {
        std.debug.assert(self.paths.len == self.flags.len);
        std.debug.assert(self.paths.len == self.ids.len);
        return self.paths.len;
    }

    pub fn at(self: Changes, index: usize) Change {
        std.debug.assert(index < self.count());
        const path = std.mem.span(self.paths[index]);
        std.debug.assert(path.len > 0);
        return .{
            .path = path,
            .flags = @bitCast(self.flags[index]),
            .id = @fromBackingInt(self.ids[index]),
        };
    }

    pub fn iterator(self: Changes) Iterator {
        return .{ .changes = self };
    }

    pub const Iterator = struct {
        changes: Changes,
        index: usize = 0,

        pub fn next(self: *Iterator) ?Change {
            std.debug.assert(self.index <= self.changes.count());
            if (self.index == self.changes.count()) return null;
            defer self.index += 1;
            return self.changes.at(self.index);
        }
    };
};

pub const Options = struct {
    /// Where the callback runs. A serial one, so that changes arrive in order and one at a time.
    queue: dispatch.Queue,
    /// The last change that is already known, to be told of the later ones first.
    since: Id = .now,
    /// Seconds to wait for more changes, to tell of them together.
    latency: f64 = 0.1,
    flags: StreamFlags = .{},
    /// Directories to say nothing of, at most `exclude_max`, such as one that a build writes to.
    exclude: []const []const u8 = &.{},
};

/// Directories being watched, until `deinit`.
pub const Stream = struct {
    handle: *raw.struct___FSEventStream,

    /// Watches `paths`, each an absolute one, and everything in them, and calls
    /// `callback(context, changes)` on the queue. `context` is a pointer, which has to be good
    /// until the last call: see `deinit`.
    pub fn init(
        paths: []const []const u8,
        options: Options,
        context: anytype,
        comptime callback: fn (@TypeOf(context), Changes) void,
    ) Error!Stream {
        std.debug.assert(paths.len > 0);
        std.debug.assert(options.latency >= 0);
        std.debug.assert(options.exclude.len <= exclude_max);
        const watched = try createPaths(paths);
        defer watched.deinit();
        var stream_context: raw.FSEventStreamContext = .{ .info = cast.erase(context) };
        const handle = try errors.checkPtr(raw.FSEventStreamCreate(
            null,
            Trampoline(@TypeOf(context), callback).call,
            &stream_context,
            watched.toRaw(),
            @backingInt(options.since),
            options.latency,
            @bitCast(options.flags),
        ));
        errdefer raw.FSEventStreamRelease(handle);
        if (options.exclude.len > 0) {
            const excluded = try createPaths(options.exclude);
            defer excluded.deinit();
            const ok = raw.FSEventStreamSetExclusionPaths(handle, excluded.toRaw());
            try errors.check(ok != 0);
        }
        const queue = cast.restore(std.meta.Child(raw.dispatch_queue_t), options.queue.handle);
        raw.FSEventStreamSetDispatchQueue(handle, queue);
        errdefer raw.FSEventStreamInvalidate(handle);
        try errors.check(raw.FSEventStreamStart(handle) != 0);
        return .{ .handle = handle };
    }

    /// Stops watching. No call starts after this, but one may be running on the queue. Before the
    /// context goes, wait for it: `queue.sync` does, or call this on the queue.
    pub fn deinit(self: Stream) void {
        raw.FSEventStreamStop(self.handle);
        raw.FSEventStreamInvalidate(self.handle);
        raw.FSEventStreamRelease(self.handle);
    }

    /// Tells now of what has happened, not waiting for `latency`, and returns once it is told.
    /// Never call it on the stream's own queue, which would wait for itself.
    pub fn flush(self: Stream) void {
        raw.FSEventStreamFlushSync(self.handle);
    }

    /// The last change that was told, to give as `since` to a later stream. Until there is one, it
    /// is the `since` that this was made with.
    pub fn latestId(self: Stream) Id {
        return @fromBackingInt(raw.FSEventStreamGetLatestEventId(self.handle));
    }
};

/// The last change on any volume, to give as `since` later.
pub fn currentId() Id {
    return @fromBackingInt(raw.FSEventsGetCurrentEventId());
}

/// The paths as CoreFoundation strings. Yours.
fn createPaths(paths: []const []const u8) Error!cf.Array {
    std.debug.assert(paths.len > 0);
    const list = try errors.checkPtr(raw.CFArrayCreateMutable(
        null,
        0,
        &raw.kCFTypeArrayCallBacks,
    ));
    errdefer raw.CFRelease(list);
    for (paths) |path| {
        std.debug.assert(std.fs.path.isAbsolute(path));
        const string = try cf.String.init(path);
        defer string.deinit(); // The array keeps it.
        raw.CFArrayAppendValue(list, string.handle);
    }
    const array = cf.Array.fromRaw(list).?; // Checked above.
    std.debug.assert(array.count() == paths.len);
    return array;
}

fn Trampoline(comptime Context: type, comptime callback: fn (Context, Changes) void) type {
    return struct {
        fn call(
            _: raw.ConstFSEventStreamRef,
            context: cast.Context,
            count: usize,
            paths: cast.Context,
            flags: [*c]const raw.FSEventStreamEventFlags,
            ids: [*c]const raw.FSEventStreamEventId,
        ) callconv(.c) void {
            if (count == 0) return;
            // An array of pointers is aligned for them.
            const names = cast.itemsAt(Path, paths.?, count).?;
            const changes: Changes = .{
                .paths = names,
                .flags = flags[0..count],
                .ids = ids[0..count],
            };
            std.debug.assert(changes.count() == count);
            callback(cast.restore(Context, context), changes);
        }
    };
}

test {
    _ = @import("tests.zig");
}
