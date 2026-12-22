//! FSEvents, on temporary directories of the tests' own.

const std = @import("std");
const raw = @import("mac_raw");
const dispatch = @import("../dispatch/dispatch.zig");
const fsevents = @import("fsevents.zig");

const io = std.testing.io;
const gpa = std.testing.allocator;

fn wordOf(flags: fsevents.ChangeFlags) u32 {
    return @bitCast(flags);
}

fn streamWord(flags: fsevents.StreamFlags) u32 {
    return @bitCast(flags);
}

test "stream flags pack into the word that FSEvents takes" {
    const flags: fsevents.StreamFlags = .{
        .no_defer = true,
        .watch_root = true,
        .ignore_self = true,
        .file_events = true,
        .mark_self = true,
        .full_history = true,
    };
    const expected: u32 = raw.kFSEventStreamCreateFlagNoDefer |
        raw.kFSEventStreamCreateFlagWatchRoot |
        raw.kFSEventStreamCreateFlagIgnoreSelf |
        raw.kFSEventStreamCreateFlagFileEvents |
        raw.kFSEventStreamCreateFlagMarkSelf |
        raw.kFSEventStreamCreateFlagFullHistory;
    try std.testing.expectEqual(expected, streamWord(flags));
    try std.testing.expectEqual(0, streamWord(.{}));
    const bit: u32 = raw.kFSEventStreamCreateFlagFileEvents;
    try std.testing.expectEqual(bit, streamWord(.{ .file_events = true }));
}

test "each change flag is the bit that the header gives it" {
    const Flags = fsevents.ChangeFlags;
    const cases = [_]struct { Flags, u32 }{
        .{ .{ .must_scan_subdirs = true }, raw.kFSEventStreamEventFlagMustScanSubDirs },
        .{ .{ .user_dropped = true }, raw.kFSEventStreamEventFlagUserDropped },
        .{ .{ .kernel_dropped = true }, raw.kFSEventStreamEventFlagKernelDropped },
        .{ .{ .event_ids_wrapped = true }, raw.kFSEventStreamEventFlagEventIdsWrapped },
        .{ .{ .history_done = true }, raw.kFSEventStreamEventFlagHistoryDone },
        .{ .{ .root_changed = true }, raw.kFSEventStreamEventFlagRootChanged },
        .{ .{ .mount = true }, raw.kFSEventStreamEventFlagMount },
        .{ .{ .unmount = true }, raw.kFSEventStreamEventFlagUnmount },
        .{ .{ .item_created = true }, raw.kFSEventStreamEventFlagItemCreated },
        .{ .{ .item_removed = true }, raw.kFSEventStreamEventFlagItemRemoved },
        .{ .{ .item_inode_meta_mod = true }, raw.kFSEventStreamEventFlagItemInodeMetaMod },
        .{ .{ .item_renamed = true }, raw.kFSEventStreamEventFlagItemRenamed },
        .{ .{ .item_modified = true }, raw.kFSEventStreamEventFlagItemModified },
        .{ .{ .item_finder_info_mod = true }, raw.kFSEventStreamEventFlagItemFinderInfoMod },
        .{ .{ .item_change_owner = true }, raw.kFSEventStreamEventFlagItemChangeOwner },
        .{ .{ .item_xattr_mod = true }, raw.kFSEventStreamEventFlagItemXattrMod },
        .{ .{ .item_is_file = true }, raw.kFSEventStreamEventFlagItemIsFile },
        .{ .{ .item_is_dir = true }, raw.kFSEventStreamEventFlagItemIsDir },
        .{ .{ .item_is_symlink = true }, raw.kFSEventStreamEventFlagItemIsSymlink },
        .{ .{ .own_event = true }, raw.kFSEventStreamEventFlagOwnEvent },
        .{ .{ .item_is_hardlink = true }, raw.kFSEventStreamEventFlagItemIsHardlink },
        .{ .{ .item_is_last_hardlink = true }, raw.kFSEventStreamEventFlagItemIsLastHardlink },
        .{ .{ .item_cloned = true }, raw.kFSEventStreamEventFlagItemCloned },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], wordOf(case[0]));
}

/// Waits for one change: the name of a path's last part, and flags that it has to have.
const Watcher = struct {
    name: []const u8,
    wanted: fsevents.ChangeFlags,
    /// A name that must not be told of.
    unwanted: []const u8 = "",
    found: dispatch.Semaphore,
    done: bool = false,
    leaked: bool = false,
    on_main: bool = false,
    path_buffer: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    id: fsevents.Id = .now,

    fn init(name: []const u8, wanted: fsevents.ChangeFlags) Watcher {
        return .{ .name = name, .wanted = wanted, .found = .init(0) };
    }

    fn deinit(self: *Watcher) void {
        self.found.deinit();
    }

    fn changed(self: *Watcher, changes: fsevents.Changes) void {
        self.on_main = self.on_main or dispatch.isMainThread();
        var iterator = changes.iterator();
        while (iterator.next()) |change| {
            const name = std.fs.path.basename(change.path);
            if (std.mem.eql(u8, name, self.unwanted)) self.leaked = true;
            if (self.done or !std.mem.eql(u8, name, self.name)) continue;
            if (wordOf(change.flags) & wordOf(self.wanted) != wordOf(self.wanted)) continue;
            @memcpy(self.path_buffer[0..change.path.len], change.path);
            self.path_len = change.path.len;
            self.id = change.id;
            self.done = true;
            self.found.signal();
        }
    }

    fn path(self: *const Watcher) []const u8 {
        return self.path_buffer[0..self.path_len];
    }

    /// After `deinit` of the stream: a call may still be running on the queue.
    fn drain(self: *Watcher, queue: dispatch.Queue) void {
        queue.sync(self, struct {
            fn nothing(_: *Watcher) void {}
        }.nothing);
    }
};

const Folder = struct {
    tmp: std.testing.TmpDir,
    path: [:0]u8,

    fn init() !Folder {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        return .{ .tmp = tmp, .path = try tmp.dir.realPathFileAlloc(io, ".", gpa) };
    }

    fn deinit(self: *Folder) void {
        gpa.free(self.path);
        self.tmp.cleanup();
    }

    fn write(self: *Folder, name: []const u8) !void {
        try self.tmp.dir.writeFile(io, .{ .sub_path = name, .data = "contents" });
    }
};

/// Seconds that a change may take to arrive on a busy machine.
const patience = 20;

test "a file that is made, renamed and removed is told of, on the queue" {
    var folder = try Folder.init();
    defer folder.deinit();
    const queue = dispatch.Queue.initSerial("mac-zig.fsevents");
    defer queue.deinit();
    const Step = struct { []const u8, fsevents.ChangeFlags };
    const steps = [_]Step{
        .{ "first.txt", .{ .item_created = true, .item_is_file = true, .own_event = true } },
        .{ "second.txt", .{ .item_renamed = true, .item_is_file = true } },
        .{ "second.txt", .{ .item_removed = true, .item_is_file = true } },
        .{ "folder", .{ .item_created = true, .item_is_dir = true } },
    };
    for (steps, 0..) |step, index| {
        var watcher = Watcher.init(step[0], step[1]);
        defer watcher.deinit();
        const stream = try fsevents.Stream.init(
            &.{folder.path},
            .{
                .queue = queue,
                .latency = 0.01,
                .flags = .{ .file_events = true, .no_defer = true, .mark_self = true },
            },
            &watcher,
            Watcher.changed,
        );
        switch (index) {
            0 => try folder.write("first.txt"),
            1 => try folder.tmp.dir.rename("first.txt", folder.tmp.dir, "second.txt", io),
            2 => try folder.tmp.dir.deleteFile(io, "second.txt"),
            else => try folder.tmp.dir.createDir(io, "folder", .default_dir),
        }
        const found = watcher.found.wait(patience);
        const latest = stream.latestId();
        stream.deinit();
        watcher.drain(queue);
        try std.testing.expect(found);
        try std.testing.expect(!watcher.on_main);
        const parent = std.fs.path.dirname(watcher.path()).?; // It has the folder before the name.
        try std.testing.expectEqualStrings(folder.path, parent);
        try std.testing.expect(@backingInt(latest) >= @backingInt(watcher.id));
        try std.testing.expect(@backingInt(fsevents.currentId()) >= @backingInt(watcher.id));
    }
}

test "without file events, the directory is named" {
    var folder = try Folder.init();
    defer folder.deinit();
    const queue = dispatch.Queue.initSerial("mac-zig.fsevents");
    defer queue.deinit();
    // The path ends in a slash, which `basename` leaves out.
    var watcher = Watcher.init(std.fs.path.basename(folder.path), .{});
    defer watcher.deinit();
    const stream = try fsevents.Stream.init(
        &.{folder.path},
        .{ .queue = queue, .latency = 0.01 },
        &watcher,
        Watcher.changed,
    );
    const written = folder.write("file.txt");
    const found = watcher.found.wait(patience);
    stream.deinit();
    watcher.drain(queue);
    try written;
    try std.testing.expect(found);
}

test "an excluded directory is not told of, and flushing does not wait for the latency" {
    var folder = try Folder.init();
    defer folder.deinit();
    try folder.tmp.dir.createDir(io, "cache", .default_dir);
    const cache = try std.fs.path.join(gpa, &.{ folder.path, "cache" });
    defer gpa.free(cache);
    const queue = dispatch.Queue.initSerial("mac-zig.fsevents");
    defer queue.deinit();
    var watcher = Watcher.init("seen.txt", .{ .item_created = true });
    watcher.unwanted = "hidden.txt";
    defer watcher.deinit();
    const stream = try fsevents.Stream.init(
        &.{folder.path},
        .{
            .queue = queue,
            .latency = 3600,
            .flags = .{ .file_events = true },
            .exclude = &.{cache},
        },
        &watcher,
        Watcher.changed,
    );
    const hidden = folder.write("cache/hidden.txt");
    const seen = folder.write("seen.txt");
    // The kernel takes a moment to say what happened, and only that can be flushed.
    const found = for (0..patience * 10) |_| {
        stream.flush();
        if (watcher.found.wait(0.1)) break true;
    } else false;
    stream.deinit();
    watcher.drain(queue);
    try hidden;
    try seen;
    try std.testing.expect(found);
    try std.testing.expect(!watcher.leaked);
}

test "a stream made later is told what it missed, and then that it has caught up" {
    var folder = try Folder.init();
    defer folder.deinit();
    const queue = dispatch.Queue.initSerial("mac-zig.fsevents");
    defer queue.deinit();
    var first = Watcher.init("before.txt", .{ .item_created = true });
    defer first.deinit();
    const flags: fsevents.StreamFlags = .{ .file_events = true };
    const options: fsevents.Options = .{ .queue = queue, .latency = 0.01, .flags = flags };
    const stream = try fsevents.Stream.init(&.{folder.path}, options, &first, Watcher.changed);
    const written = folder.write("before.txt");
    const found = first.found.wait(patience);
    stream.deinit();
    first.drain(queue);
    try written;
    try std.testing.expect(found);

    try folder.write("missed.txt");
    var missed = Watcher.init("missed.txt", .{ .item_created = true });
    defer missed.deinit();
    var later = options;
    later.since = first.id;
    const second = try fsevents.Stream.init(&.{folder.path}, later, &missed, Watcher.changed);
    const caught_up = missed.found.wait(patience);
    second.deinit();
    missed.drain(queue);
    try std.testing.expect(caught_up);
    try std.testing.expect(@backingInt(missed.id) > @backingInt(first.id));
}
