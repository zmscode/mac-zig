//! `cf.FileDescriptor`, on pipes of the tests' own and the main run loop. The test runner is on the
//! main thread, so a test runs that loop itself. Then `cf.Tokenizer`, on texts in several scripts.

const std = @import("std");
const raw = @import("mac_raw");
const cast = @import("cast.zig");
const cf = @import("cf.zig");
const dispatch = @import("dispatch/dispatch.zig");

/// How often a test looks for a call that has to come, for a second each.
const wait_rounds_max = 10;
/// How long to look for a call that must not come: far longer than one that does come takes.
const quiet_seconds = 0.05;

const Pipe = struct {
    read_end: std.posix.fd_t,
    write_end: std.posix.fd_t,

    fn init() !Pipe {
        var ends: [2]std.posix.fd_t = undefined;
        if (std.c.pipe(&ends) != 0) return error.PipeFailed;
        return .{ .read_end = ends[0], .write_end = ends[1] };
    }

    fn deinit(self: Pipe) void {
        std.debug.assert(std.c.close(self.read_end) == 0);
        std.debug.assert(std.c.close(self.write_end) == 0);
    }

    /// Runs on a thread of the test's own too, so a failure is an assertion.
    fn writeByte(self: Pipe) void {
        std.debug.assert(std.c.write(self.write_end, "x", 1) == 1);
    }

    fn writeFromThread(self: Pipe) !void {
        const thread = try std.Thread.spawn(.{}, writeByte, .{self});
        thread.join();
    }

    fn isOpen(self: Pipe) bool {
        return std.c.fcntl(self.read_end, std.c.F.GETFD) != -1;
    }
};

/// Counts the calls, and reads a byte on each.
const Reader = struct {
    pipe: Pipe,
    calls: u32 = 0,
    bytes_read: u32 = 0,
    on_main: bool = true,

    fn readable(self: *Reader) void {
        self.calls += 1;
        self.on_main = self.on_main and dispatch.isMainThread();
        var byte: [1]u8 = undefined;
        if (std.c.read(self.pipe.read_end, &byte, byte.len) == 1) self.bytes_read += 1;
    }

    /// Runs the main run loop until there were `count` calls, or it takes too long.
    fn waitFor(self: *const Reader, count: u32) !void {
        for (0..wait_rounds_max) |_| {
            if (self.calls >= count) break;
            _ = raw.CFRunLoopRunInMode(raw.kCFRunLoopDefaultMode, 1, 1);
        }
        try std.testing.expectEqual(count, self.calls);
    }

    /// Runs the main run loop for a while, in which there must be no more calls.
    fn expectQuiet(self: *const Reader) !void {
        const before = self.calls;
        _ = raw.CFRunLoopRunInMode(raw.kCFRunLoopDefaultMode, quiet_seconds, 0);
        try std.testing.expectEqual(before, self.calls);
    }
};

test "a byte from another thread calls the handler once, and again after listen" {
    const pipe: Pipe = try .init();
    defer pipe.deinit();
    var reader: Reader = .{ .pipe = pipe };
    const descriptor: cf.FileDescriptor = try .init(pipe.read_end, &reader, Reader.readable);
    defer descriptor.deinit();
    try descriptor.addToMainRunLoop();
    descriptor.listen();
    try reader.expectQuiet(); // There is nothing to read yet.

    try pipe.writeFromThread();
    try reader.waitFor(1);
    try reader.expectQuiet();

    descriptor.listen();
    try reader.expectQuiet(); // The byte was read, so this waits for the next.
    try pipe.writeFromThread();
    try reader.waitFor(2);
    try reader.expectQuiet();
    try std.testing.expectEqual(2, reader.bytes_read);
    try std.testing.expect(reader.on_main);
}

test "a second byte does not call the handler without listen" {
    const pipe: Pipe = try .init();
    defer pipe.deinit();
    var reader: Reader = .{ .pipe = pipe };
    const descriptor: cf.FileDescriptor = try .init(pipe.read_end, &reader, Reader.readable);
    defer descriptor.deinit();
    try descriptor.addToMainRunLoop();
    descriptor.listen();
    try pipe.writeFromThread();
    try reader.waitFor(1);

    try pipe.writeFromThread();
    try reader.expectQuiet();
    try std.testing.expectEqual(1, reader.bytes_read);

    // The byte is still there, and the next `listen` hears of it.
    descriptor.listen();
    try reader.waitFor(2);
    try std.testing.expectEqual(2, reader.bytes_read);
}

test "a byte written before addToMainRunLoop is still heard, whichever is called first" {
    for ([_]bool{ true, false }) |listen_first| {
        const pipe: Pipe = try .init();
        defer pipe.deinit();
        var reader: Reader = .{ .pipe = pipe };
        const descriptor: cf.FileDescriptor = try .init(pipe.read_end, &reader, Reader.readable);
        defer descriptor.deinit();

        if (listen_first) descriptor.listen();
        try pipe.writeFromThread();
        try reader.expectQuiet(); // The run loop does not have it yet.
        try descriptor.addToMainRunLoop();
        if (!listen_first) descriptor.listen();
        try reader.waitFor(1);
        try std.testing.expectEqual(1, reader.bytes_read);
    }
}

test "the handler is called in every common mode, as a resize or a menu needs" {
    // A mode of this test's own, made a common one as AppKit does with its event tracking mode.
    const mode = try cf.String.init("mac-zig test mode");
    defer mode.deinit();
    raw.CFRunLoopAddCommonMode(raw.CFRunLoopGetMain(), mode.toRaw());

    const pipe: Pipe = try .init();
    defer pipe.deinit();
    var reader: Reader = .{ .pipe = pipe };
    const descriptor: cf.FileDescriptor = try .init(pipe.read_end, &reader, Reader.readable);
    defer descriptor.deinit();
    try descriptor.addToMainRunLoop();
    descriptor.listen();
    try pipe.writeFromThread();
    for (0..wait_rounds_max) |_| {
        if (reader.calls > 0) break;
        _ = raw.CFRunLoopRunInMode(mode.toRaw(), 1, 1);
    }
    try std.testing.expectEqual(1, reader.calls);
}

test "after deinit nothing is called, and the next pipe with the same number works" {
    // Many times, because NSFileHandle's notifications crashed at this only now and then.
    const repeat_count = 1000;
    var number_reused = false;
    for (0..repeat_count) |index| {
        // Half of these are let go of with a byte that nobody has heard of yet, as it is written.
        var dropped: Reader = .{ .pipe = try .init() };
        {
            defer dropped.pipe.deinit();
            const thread = try dropLate(&dropped, index % 2 == 0);
            defer thread.join();
            try std.testing.expect(dropped.pipe.isOpen());
        }
        const calls_before = dropped.calls;

        const pipe: Pipe = try .init();
        defer pipe.deinit();
        number_reused = number_reused or pipe.read_end == dropped.pipe.read_end;
        var reader: Reader = .{ .pipe = pipe };
        const descriptor: cf.FileDescriptor = try .init(pipe.read_end, &reader, Reader.readable);
        defer descriptor.deinit();
        try descriptor.addToMainRunLoop();
        descriptor.listen();
        try pipe.writeFromThread();
        try reader.waitFor(1);
        try std.testing.expectEqual(1, reader.bytes_read);
        try std.testing.expectEqual(calls_before, dropped.calls);
    }
    try std.testing.expect(number_reused);
}

/// Listens to `reader`'s pipe while a thread writes a byte to it, and stops, after the call if
/// `heard` and else at once. Answers the thread, which may still be writing.
fn dropLate(reader: *Reader, heard: bool) !std.Thread {
    const read_end = reader.pipe.read_end;
    const descriptor: cf.FileDescriptor = try .init(read_end, reader, Reader.readable);
    defer descriptor.deinit();
    try descriptor.addToMainRunLoop();
    descriptor.listen();
    const thread = try std.Thread.spawn(.{}, Pipe.writeByte, .{reader.pipe});
    errdefer thread.join();
    if (heard) try reader.waitFor(1);
    return thread;
}

test "deinit leaves no reference, and neither does the run loop" {
    const pipe: Pipe = try .init();
    defer pipe.deinit();
    var reader: Reader = .{ .pipe = pipe };
    const descriptor: cf.FileDescriptor = try .init(pipe.read_end, &reader, Reader.readable);
    // The test's own reference, to count with after `deinit` has given up the other.
    const handle = cast.retain(descriptor.handle);
    defer raw.CFRelease(handle);
    try std.testing.expectEqual(2, cast.retainCount(handle));

    try descriptor.addToMainRunLoop();
    descriptor.listen();
    descriptor.deinit();
    try std.testing.expectEqual(1, cast.retainCount(handle));
}

/// Lets go of its own descriptor when it is called.
const Closer = struct {
    descriptor: cf.FileDescriptor,
    calls: u32 = 0,

    fn readable(self: *Closer) void {
        self.calls += 1;
        self.descriptor.deinit();
    }
};

test "the handler can call deinit itself" {
    const repeat_count = 100;
    for (0..repeat_count) |_| {
        const pipe: Pipe = try .init();
        defer pipe.deinit();
        var closer: Closer = .{ .descriptor = undefined };
        closer.descriptor = try .init(pipe.read_end, &closer, Closer.readable);
        try closer.descriptor.addToMainRunLoop();
        closer.descriptor.listen();
        try pipe.writeFromThread();
        for (0..wait_rounds_max) |_| {
            if (closer.calls > 0) break;
            _ = raw.CFRunLoopRunInMode(raw.kCFRunLoopDefaultMode, 1, 1);
        }
        try std.testing.expectEqual(1, closer.calls);
        try std.testing.expect(pipe.isOpen());
    }
}

/// Checks where each token of `text` ends, and that they are next to each other.
fn testExpectEnds(text: []const u8, unit: cf.Tokenizer.Unit, ends: []const usize) !void {
    const string = try cf.String.init(text);
    defer string.deinit();
    const tokenizer = try cf.Tokenizer.init(string, unit, null);
    defer tokenizer.deinit();
    var start: usize = 0;
    for (ends) |end| {
        const token = tokenizer.next() orelse return error.TestExpectedEqual;
        try std.testing.expectEqual(start, token.location);
        try std.testing.expectEqual(end, token.location + token.length);
        start = end;
    }
    try std.testing.expectEqual(null, tokenizer.next());
    try std.testing.expectEqual(null, tokenizer.next()); // It stays at the end.
}

test "a tokenizer finds where a line can break, also in Thai" {
    // "Thai is a very beautiful language", without a space.
    const thai = "\u{e20}\u{e32}\u{e29}\u{e32}\u{e44}\u{e17}\u{e22}" ++
        "\u{e40}\u{e1b}\u{e47}\u{e19}\u{e20}\u{e32}\u{e29}\u{e32}\u{e17}\u{e35}\u{e48}" ++
        "\u{e2a}\u{e27}\u{e22}\u{e07}\u{e32}\u{e21}\u{e21}\u{e32}\u{e01}";
    try testExpectEnds(thai, .line_break, &.{ 4, 7, 11, 15, 18, 24, 27 });
    try testExpectEnds("one two-three", .line_break, &.{ 4, 8, 13 });
    try testExpectEnds("", .line_break, &.{});
    try testExpectEnds(" ", .line_break, &.{1});
    // Hebrew, and an emoji of two units with a mark on a letter after it.
    try testExpectEnds("\u{5d0}\u{5d1} \u{5d2}", .line_break, &.{ 3, 4 });
    try testExpectEnds("\u{1f600} e\u{301}", .line_break, &.{ 3, 5 });
}

test "a tokenizer finds words, sentences and paragraphs" {
    const string = try cf.String.init("One two. Three!\nFour");
    defer string.deinit();
    const Case = struct { unit: cf.Tokenizer.Unit, count: usize, first: usize };
    for ([_]Case{
        .{ .unit = .word, .count = 4, .first = 3 },
        .{ .unit = .sentence, .count = 3, .first = 9 },
        .{ .unit = .paragraph, .count = 2, .first = 16 },
        .{ .unit = .word_boundary, .count = 9, .first = 3 },
    }) |case| {
        const tokenizer = try cf.Tokenizer.init(string, case.unit, "en");
        defer tokenizer.deinit();
        try std.testing.expectEqual(case.first, tokenizer.next().?.length); // There is text.
        var count: usize = 1;
        while (tokenizer.next()) |token| : (count += 1) {
            try std.testing.expect(token.location + token.length <= string.length());
        }
        try std.testing.expectEqual(case.count, count);
    }
}

test "a tokenizer keeps its string, and lets it go" {
    const string = try cf.String.init("a string that is long enough to be an object of its own");
    defer string.deinit();
    const before = string.asType().retainCount();
    for (0..10) |_| {
        const tokenizer = try cf.Tokenizer.init(string, .word, "th");
        try std.testing.expect(string.asType().retainCount() > before);
        try std.testing.expectEqual(1, tokenizer.next().?.length); // There is text.
        tokenizer.deinit();
    }
    try std.testing.expectEqual(before, string.asType().retainCount());
}
