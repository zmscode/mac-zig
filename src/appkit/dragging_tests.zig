//! Dragging out of a window: the source, the items, and files that are promised.
//!
//! No drag is begun, since a drag takes the user's mouse. What a drag would carry goes through a
//! pasteboard with a name of its own, where AppKit asks the same questions of the same objects.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
const appkit = @import("appkit.zig");

const String = foundation.String;
const Writers = foundation.Array(appkit.PasteboardWriting);

const Source = objc.Subclass(.{
    .name = "MacZigTestDraggingSource",
    .protocols = .{appkit.DraggingSource},
}, struct {
    ended: ?appkit.all.DragOperation = null,
    at: cg.Point = .init(0, 0),

    pub fn @"draggingSession:sourceOperationMaskForDraggingContext:"(
        _: *@This(),
        _: appkit.DraggingSession,
        context: appkit.all.DraggingContext,
    ) appkit.all.DragOperation {
        return switch (context) {
            .within_application => .{ .move = true, .copy = true },
            else => .{ .copy = true },
        };
    }

    pub fn @"draggingSession:endedAtPoint:operation:"(
        self: *@This(),
        _: appkit.DraggingSession,
        point: cg.Point,
        operation: appkit.all.DragOperation,
    ) void {
        self.ended = operation;
        self.at = point;
    }
});

test "a source says what may be done with its drag, and hears how it ended" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const object = Source.new();
    defer object.release();
    const source = object.into(appkit.DraggingSource);
    // Only AppKit makes a session, when a drag begins. The source above does not use it, so any
    // object stands in.
    const session = appkit.DraggingSession.from(object.object);
    try std.testing.expectEqual(
        appkit.all.DragOperation{ .copy = true },
        source.draggingSessionSourceOperationMaskForDraggingContext(session, .outside_application),
    );
    try std.testing.expectEqual(
        appkit.all.DragOperation{ .move = true, .copy = true },
        source.draggingSessionSourceOperationMaskForDraggingContext(session, .within_application),
    );
    source.draggingSessionEndedAtPointOperation(session, .init(3, 4), .{ .move = true });
    try std.testing.expectEqual(
        appkit.all.DragOperation{ .move = true },
        object.state().ended,
    );
    try std.testing.expectEqual(cg.Point.init(3, 4), object.state().at);
}

const Writer = objc.Subclass(.{
    .name = "MacZigTestPasteboardWriter",
    .protocols = .{appkit.PasteboardWriting},
}, struct {
    asked: usize = 0,

    pub fn @"writableTypesForPasteboard:"(
        _: *@This(),
        _: appkit.Pasteboard,
    ) foundation.Array(objc.Object) {
        const text = appkit.all.pasteboardTypeString();
        const html = appkit.all.pasteboardTypeHTML();
        return foundation.Array(objc.Object).init(&.{ text.object, html.object }).autorelease();
    }

    pub fn @"writingOptionsForType:pasteboard:"(
        _: *@This(),
        kind: String,
        _: appkit.Pasteboard,
    ) appkit.all.PasteboardWritingOptions {
        return .{ .promised = kind.eql(appkit.all.pasteboardTypeHTML()) };
    }

    pub fn @"pasteboardPropertyListForType:"(self: *@This(), kind: String) ?objc.Object {
        self.asked += 1;
        const text = kind.eql(appkit.all.pasteboardTypeString());
        return if (text) String.literal("plain").object else String.literal("<i>rich</i>").object;
    }
});

test "a pasteboard asks a Zig writer for its types, and for a promised one only when it is read" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const pasteboard = appkit.Pasteboard.pasteboardWithUniqueName();
    defer pasteboard.releaseGlobally();
    const writer = Writer.new();
    defer writer.release();
    const writers = Writers.init(&.{writer.into(appkit.PasteboardWriting)});
    defer writers.deinit();

    _ = pasteboard.clearContents();
    try std.testing.expect(pasteboard.writeObjects(writers));
    try std.testing.expectEqual(1, writer.state().asked);
    const text = pasteboard.stringForType(appkit.all.pasteboardTypeString()).?;
    try std.testing.expect(text.eql(.literal("plain")));
    try std.testing.expectEqual(1, writer.state().asked);
    const html = pasteboard.stringForType(appkit.all.pasteboardTypeHTML()).?;
    try std.testing.expect(html.eql(.literal("<i>rich</i>")));
    try std.testing.expectEqual(2, writer.state().asked);
}

test "a dragging item has the frame and the picture that it is given" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const writer = Writer.new();
    defer writer.release();
    const item = appkit.DraggingItem.alloc().initWithPasteboardWriter(
        writer.into(appkit.PasteboardWriting),
    );
    defer item.release();
    try std.testing.expect(item.item().eql(writer.object));
    const image = appkit.Image.alloc().initWithSize(.init(20, 10));
    defer image.release();
    const frame = cg.Rect.init(5, 6, 20, 10);
    item.setDraggingFrameContents(frame, image.object);
    try std.testing.expectEqual(frame, item.draggingFrame());
    const single = item.imageComponents().?; // It has a picture.
    try std.testing.expectEqual(1, single.count());
    try std.testing.expect(single.at(0).?.contents().?.eql(image.object));
    // A component is placed in the item, not in the window.
    try std.testing.expectEqual(cg.Rect.init(0, 0, 20, 10), single.at(0).?.frame());

    const Components = foundation.Array(appkit.all.DraggingImageComponent);
    const Provide = objc.Block(struct { asked: *usize }, fn () Components);
    var asked: usize = 0;
    var provide = Provide.init(.{ .asked = &asked }, struct {
        fn provide(captures: *const Provide.Captures) Components {
            captures.asked.* += 1;
            const component = appkit.all.DraggingImageComponent;
            const icon = component.draggingImageComponentWithKey(
                appkit.all.draggingImageComponentIconKey(),
            );
            const label = component.draggingImageComponentWithKey(
                appkit.all.draggingImageComponentLabelKey(),
            );
            label.setFrame(.init(0, 10, 20, 5));
            return Components.init(&.{ icon, label }).autorelease();
        }
    }.provide);
    // AppKit keeps the pictures that it has made, so the block goes to an item without any.
    const other = appkit.DraggingItem.alloc().initWithPasteboardWriter(
        writer.into(appkit.PasteboardWriting),
    );
    defer other.release();
    other.setDraggingFrame(frame);
    other.setImageComponentsProvider(provide.ref());
    const both = other.imageComponents().?; // The block returns two.
    try std.testing.expectEqual(2, both.count());
    try std.testing.expectEqual(cg.Rect.init(0, 10, 20, 5), both.at(1).?.frame());
    try std.testing.expect(asked >= 1);
}

const Promiser = objc.Subclass(.{
    .name = "MacZigTestFilePromiser",
    .protocols = .{appkit.FilePromiseProviderDelegate},
}, struct {
    written: usize = 0,

    pub fn @"filePromiseProvider:fileNameForType:"(
        _: *@This(),
        _: appkit.FilePromiseProvider,
        _: String,
    ) String {
        return .literal("promised.txt");
    }

    pub fn @"filePromiseProvider:writePromiseToURL:completionHandler:"(
        self: *@This(),
        _: appkit.FilePromiseProvider,
        url: foundation.Url,
        completed: objc.BlockRef(fn (?foundation.ErrorObject) void),
    ) void {
        const contents = foundation.Data.init("as promised");
        defer contents.deinit();
        if (contents.all().writeToURLAtomically(url, true)) self.written += 1;
        completed.call(.{null});
    }

    pub fn @"operationQueueForFilePromiseProvider:"(
        _: *@This(),
        _: appkit.FilePromiseProvider,
    ) foundation.all.OperationQueue {
        return foundation.all.OperationQueue.new().autorelease();
    }
});

const Written = objc.Block(struct { failed: *?bool }, fn (?foundation.ErrorObject) void);

fn noteWritten(captures: *const Written.Captures, failure: ?foundation.ErrorObject) void {
    captures.failed.* = failure != null;
}

test "a promised file is on the pasteboard by its type, and its delegate writes it" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    const promiser = Promiser.new();
    defer promiser.release();
    const provider = appkit.FilePromiseProvider.alloc().initWithFileTypeDelegate(
        .literal("public.plain-text"),
        promiser.into(appkit.FilePromiseProviderDelegate),
    );
    defer provider.release();
    const pasteboard = appkit.Pasteboard.pasteboardWithUniqueName();
    defer pasteboard.releaseGlobally();
    _ = pasteboard.clearContents();
    const writers = Writers.init(&.{.from(provider.object)});
    defer writers.deinit();
    try std.testing.expect(pasteboard.writeObjects(writers));

    const classes = foundation.Array(objc.Object).init(&.{
        appkit.FilePromiseReceiver.class().asObject(),
    });
    defer classes.deinit();
    const read = pasteboard.readObjectsForClassesOptions(classes, null).?; // A promise is there.
    try std.testing.expectEqual(1, read.count());
    const receiver = appkit.FilePromiseReceiver.from(read.at(0).?);
    try std.testing.expect(receiver.fileTypes().at(0).?.eql(.literal("public.plain-text")));
    try std.testing.expectEqual(0, promiser.state().written);

    // A receiver raises an exception outside a drop, so this asks as AppKit would in one.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(folder);
    const path = try std.fs.path.join(std.testing.allocator, &.{ folder, "promised.txt" });
    defer std.testing.allocator.free(path);
    const url = try foundation.Url.initFilePath(path);
    defer url.deinit();
    var failed: ?bool = null;
    var written = Written.init(.{ .failed = &failed }, noteWritten);
    const delegate = provider.delegate().?; // It was made with one.
    const name = delegate.filePromiseProviderFileNameForType(provider, provider.fileType());
    try std.testing.expect(name.eql(.literal("promised.txt")));
    delegate.filePromiseProviderWritePromiseToURLCompletionHandler(provider, url, written.ref());
    try std.testing.expectEqual(false, failed);
    try std.testing.expectEqual(1, promiser.state().written);
    var buffer: [32]u8 = undefined;
    const contents = try tmp.dir.readFile(std.testing.io, "promised.txt", &buffer);
    try std.testing.expectEqualStrings("as promised", contents);
}

/// Never called, since it would take the user's mouse: that it compiles shows that the items, the
/// source and the session have their types.
fn beginDrag(view: appkit.View, event: appkit.Event, source: appkit.DraggingSource) void {
    const image = appkit.Image.alloc().initWithSize(.init(1, 1));
    defer image.release();
    const item = appkit.DraggingItem.alloc().initWithPasteboardWriter(
        .from(String.literal("dragged").object),
    );
    defer item.release();
    item.setDraggingFrameContents(view.bounds(), image.object);
    const items = foundation.Array(appkit.DraggingItem).init(&.{item});
    defer items.deinit();
    const session = view.beginDraggingSessionWithItemsEventSource(items, event, source);
    session.setDraggingFormation(.pile);
    session.setAnimatesToStartingPositionsOnCancelOrFail(false);
    std.debug.assert(session.draggingPasteboard().changeCount() > 0);
}

/// Never called, since AppKit allows it only while something is dropped.
fn receivePromise(
    receiver: appkit.FilePromiseReceiver,
    folder: foundation.Url,
    read: objc.BlockRef(fn (foundation.Url, ?foundation.ErrorObject) void),
) void {
    const queue = foundation.all.OperationQueue.new();
    defer queue.release();
    const options = foundation.Dictionary(objc.Object, objc.Object).init(&.{}, &.{});
    defer options.deinit();
    receiver.receivePromisedFilesAtDestinationOptionsOperationQueueReader(
        folder,
        options,
        queue,
        read,
    );
}

test "beginning a drag compiles, and returns a typed session" {
    std.mem.doNotOptimizeAway(&beginDrag);
    std.mem.doNotOptimizeAway(&receivePromise);
    const Begin = appkit.View.signatures.@"-beginDraggingSessionWithItems:event:source:";
    try std.testing.expectEqual(
        fn (
            foundation.Array(appkit.DraggingItem),
            appkit.Event,
            appkit.DraggingSource,
        ) appkit.DraggingSession,
        Begin,
    );
}
