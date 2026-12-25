# mac-zig

Zig 0.17 bindings for the macOS system frameworks. One package, one translated C layer, one
`Error` set, and a namespace per framework.

Today that is:

| Namespace                    | Framework              | Covers                                                                                                                            |
| ---------------------------- | ---------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `mac.cg`                     | CoreGraphics           | contexts, paths, colours and colour spaces, images, gradients, layers, PDF in and out, displays, the window list, synthetic input |
| `mac.cg.imageio`             | ImageIO                | reading and writing image files, and turning photos upright, under `-Dimageio`                                                    |
| `mac.cg.text`                | CoreText               | drawing and measuring a line of text, under `-Dcoretext`                                                                          |
| `mac.iokit`                  | IOKit                  | power sources: battery charge, mains or battery, time remaining, under `-Diokit`                                                  |
| `mac.objc`                   | libobjc                | the Objective-C runtime: messages, classes defined in Zig, blocks — the bridge to Foundation, AppKit, Metal, under `-Dobjc`       |
| `mac.foundation`             | Foundation             | strings, numbers, data, URLs, typed arrays and dictionaries, errors — as Zig types, under `-Dobjc`                                |
| `mac.appkit`                 | AppKit                 | windows, views, the application, events, menus, screens — generated from the SDK, under `-Dappkit`                                |
| `mac.metal`                  | Metal, QuartzCore      | devices, queues, buffers, textures, shaders, pipelines, `CAMetalLayer` — generated from the SDK, under `-Dmetal`                  |
| `mac.iosurface`              | IOSurface              | pixel buffers shared between processes, the CPU, the GPU and Core Animation, under `-Diosurface`                                  |
| `mac.corevideo`              | CoreVideo              | video pixel buffers, Metal textures over them without a copy, the display link, under `-Dcorevideo`                               |
| `mac.coremedia`              | CoreMedia              | the sample buffers video frames arrive in, and their timing, under `-Dcorevideo`                                                  |
| `mac.screencapturekit`       | ScreenCaptureKit       | capturing displays, windows and apps as a stream of frames or a screenshot — generated from the SDK, under `-Dscreencapturekit`   |
| `mac.uniformtypeidentifiers` | UniformTypeIdentifiers | kinds of files and data, by extension, identifier or MIME type — generated from the SDK, under `-Duniformtypeidentifiers`         |
| `mac.quicklookui`            | QuickLookUI            | the panel that previews files without opening them — generated from the SDK, under `-Dquicklookui`                                |
| `mac.fsevents`               | FSEvents               | what changed in a directory and everything in it, told on a dispatch queue, under `-Dfsevents`                                    |
| `mac.keyboard`               | Carbon                 | which character a key types in a keyboard layout, also for a dead key, under `-Dkeyboard`                                         |
| `mac.dispatch`               | libdispatch            | Grand Central Dispatch: the main queue, global and private queues, semaphores                                                     |
| `mac.cf`                     | CoreFoundation         | just enough to work the frameworks above it, `FileDescriptor`, which wakes the main run loop, and `Tokenizer`, which finds breaks |

Everything links what macOS already ships, so there is nothing to fetch and nothing to build.

AI coding agents can use the repository's installable [`mac-zig` skill](SKILL.md) for concise,
version-specific integration guidance.

macOS only, and the Xcode command line tools must be installed — the headers live in the SDK.

## Why one package

These frameworks share CoreFoundation's types. A `CFStringRef` that CoreGraphics produces has
to be the _same Zig type_ as one IOKit consumes, or the two cannot be passed between. Separate
packages, each running `translate-c` over its own headers, would each emit their own
incompatible `CFStringRef`.

So there is one translation unit covering every framework that is switched on, one `mac.cf`
namespace they all share, and one `mac.Error`. Adding a framework is a build option and a
namespace, not another dependency.

## What is not here

AppKit and Metal are wrapped for what their manifests in `tools/objc_gen/` list, not all of
them; adding a class or protocol is a line there and `zig build generate`. Other Objective-C
frameworks — AVFoundation, CoreImage, ScreenCaptureKit — have no manifest yet, and are reached
through `mac.objc` by sending messages by name. A new framework is a new manifest.

## Use as a dependency

```sh
zig fetch --save=mac git+https://github.com/zmscode/mac-zig.git
```

For local development the equivalent path dependency is:

```zig
.dependencies = .{
    .mac = .{ .path = "../mac-zig" },
},
```

Then expose the module to your executable in `build.zig`:

```zig
const mac_dependency = b.dependency("mac", .{
    .target = target,
    .optimize = optimize,
});

exe.root_module.addImport("mac", mac_dependency.module("mac"));
```

Nothing else is needed — the frameworks are linked for you.

## A drawing

```zig
const mac = @import("mac");

const ctx = try mac.cg.Context.initBitmap(.{ .width = 400, .height = 300 });
defer ctx.deinit();

ctx.setFillColor(.hex(0x1E2430));
ctx.fillRect(ctx.bitmapBounds());

ctx.setFillColor(.hex(0x2ECC71));
ctx.fillEllipseInRect(.init(150, 100, 100, 100));

try mac.cg.imageio.writeContext(ctx, "out.png", .png, .{});
```

A program that wants one framework can pull the namespace out and forget the umbrella is
there, which is how the rest of this file is written:

```zig
const cg = @import("mac").cg;
```

`Context`, `Image`, `Path` and the rest are one-pointer handles passed by value. Most of
them need no allocator, because CoreFoundation owns its own memory — the allocator-taking
calls in this package are the ones that copy data _out_ of CoreFoundation and into memory
you own, and they say so.

## What the wrapper changes

| CoreGraphics                                       | mac-zig                                          |
| -------------------------------------------------- | ------------------------------------------------ |
| `CGBitmapContextCreate` / `CGContextRelease`       | `Context.initBitmap` / `deinit`, with `defer`    |
| `NULL` returns with no error code                  | an `Error` set; `?T` where null is a real answer |
| `CGError` codes from the display calls             | the same `Error` set, with the codes named       |
| `CGBitmapInfo` as or-ed constants from three enums | a `packed struct` with four named fields         |
| `kCGBlendMode*`, `kCGLineCap*`, `kCGPathFill`      | `BlendMode`, `LineCap`, `DrawingMode` enums      |
| `CGPathApply` with an untyped points array         | `path.Element`, a `union(enum)`                  |
| `CGPathRef` and `CGMutablePathRef` by `const`      | `Path` and `MutablePath`, two types              |
| `ptr, count` argument pairs                        | slices                                           |
| `CFStringRef` everywhere                           | `[]const u8` in, `toOwnedSlice(allocator)` out   |
| `CFDictionary` of `CFNumber` for the window list   | `window.Window`, a plain struct                  |
| `CGRectDivide` with two out-parameters             | `Rect.divide` returning a `Division`             |

Anything not yet wrapped is reachable through `mac.raw`, the complete translated API.

## Two things to get right

**The y axis points up.** A context's origin is at the bottom left. Shapes, images and text
drawn into a fresh context all come out correct, including once written to a PNG — the
coordinates simply count from the bottom. `Context.flipVertically` switches to top-left,
y-down coordinates when that suits the numbers better, and the cost is that it flips
everything: use `drawImageUpright` for images and `setTextMatrix(.scaling(1, -1))` for text.

**Create means you own it.** A CoreFoundation call with `Create` or `Copy` in its name hands
over a reference that is yours to release; one with `Get` lends you a reference that you must
not. The wrapper keeps that visible: anything with a `deinit` is yours, and anything returned
without one is borrowed from something that is.

## The bitmap info word

`CGBitmapInfo` is one `uint32_t` holding four unrelated fields, built by or-ing constants
from three different enums:

```c
kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little
```

Get it wrong and `CGBitmapContextCreate` returns `NULL` with no explanation, or succeeds and
gives you an image with red and blue swapped. Here the fields are named and the working
combinations have names:

```zig
const info: cg.BitmapInfo = .bgra8888;   // the layout a Mac composites fastest
const other: cg.BitmapInfo = .rgba8888;  // R, G, B, A in memory order

// And a layout a bitmap context cannot accept is an error here rather
// than a silent null from CoreGraphics:
_ = cg.Context.initBitmap(.{
    .width = 4,
    .height = 4,
    .bitmap_info = .{ .alpha = .last },  // error.IllegalArgument
});
```

## Paths

`Path` is immutable and `MutablePath` is being built, so the two cannot be confused:

```zig
const star = try cg.MutablePath.init();
defer star.deinit();

star.moveTo(.init(0, 0));
star.lineTo(.init(10, 0));
star.curveTo(.init(10, 5), .init(5, 10), .init(0, 10));
star.closeSubpath();

ctx.addPath(star.asPath());
ctx.fillPath();
```

Walking one is a tagged union rather than an array whose length you infer from a tag:

```zig
const elements = try star.asPath().toOwnedElements(allocator);
defer allocator.free(elements);

for (elements) |element| switch (element) {
    .move_to => |p| moveTo(p),
    .line_to => |p| lineTo(p),
    .quad_curve_to => |c| quadTo(c.control, c.end),
    .curve_to => |c| cubicTo(c.control1, c.control2, c.end),
    .close_subpath => close(),
};
```

Boolean operations, stroking to an outline, dashing and flattening all produce new paths:

```zig
const carved = try square.subtracting(circle, false);
defer carved.deinit();

const outline = try line.stroked(.{ .line_width = 4, .cap = .round });
defer outline.deinit();
```

## Graphics state

`save` and `restore` pair exactly with `defer`, which is what makes clipping and transforms
safe to nest:

```zig
ctx.save();
defer ctx.restore();

ctx.addEllipseInRect(.init(0, 0, 120, 120));
ctx.clip();                      // clipping only ever shrinks
ctx.drawLinearGradient(ramp, .init(0, 120), .init(120, 0), .both);
```

The current path is the one thing _not_ in the graphics state, which is why every call that
draws it also clears it. Build a `Path` once and `addPath` it to draw the same shape twice.

## PDF

Out:

```zig
const ctx = try cg.Context.initPdfFile(allocator, "out.pdf", .{
    .media_box = .init(0, 0, 612, 792),
    .title = "report",
});
defer ctx.deinit();
defer ctx.closePdf();            // without this the file has no trailer

ctx.beginPdfPage();
ctx.setFillColor(.white);
ctx.fillRect(.init(0, 0, 612, 792));
ctx.endPdfPage();
```

And back in, which is how a page gets rasterised:

```zig
const document = try cg.pdf.Document.initFile("out.pdf");
defer document.deinit();

const page = document.page(1).?;     // pages count from 1
const box = page.box(.media);

ctx.concat(page.drawingTransform(.media, box, 0, true));
ctx.drawPdfPage(page);
```

## Power

```zig
const state = try mac.iokit.power.snapshot(allocator);
defer state.deinit(allocator);

if (state.battery()) |b| {
    std.debug.print("{d}%{s}\n", .{ b.percent, if (b.is_charging) " charging" else "" });
}
if (mac.iokit.power.timeRemaining()) |minutes| { ... }
```

In C this is an opaque blob, then a `CFArray` of opaque handles, then a `CFDictionary` per
handle whose keys are plain C strings and whose values are boxed `CFNumber`s. Here it is one
call returning plain structs. A desktop with no battery gives an empty source list rather than
an error, and nothing here needs a permission.

## Displays and windows

Finding the display something is on, which is what "go fullscreen where the cursor is" needs:

```zig
const now = try cg.event.Event.initCurrentState(null);
defer now.deinit();
const under_cursor = cg.Display.containing(now.location()) orelse .main();

// Or, for a window: the display it mostly sits on. SDL reports window
// positions in this same global space on macOS, so its rectangle goes
// straight in.
const window_screen = cg.Display.bestFor(window_rect) orelse .main();
```

```zig
var buffer: [64]cg.Display = undefined;
for (try cg.Display.active(&buffer)) |screen| {
    const mode = try screen.currentMode();
    defer mode.deinit();
    std.debug.print("{f} at {d}Hz\n", .{ mode.size(), mode.refreshRate() });
}
```

The window list arrives as plain structs rather than a `CFArray` of `CFDictionary`:

```zig
const windows = try cg.window.list(allocator, .visible, 0);
defer windows.deinit(allocator);

for (windows.windows) |w| {
    std.debug.print("{s} {f}\n", .{ w.owner_name orelse "?", w.bounds });
}
```

Window _titles_ need Screen Recording permission; everything else does not, and a `null`
title means the permission is missing rather than that the window is untitled.
`cg.window.hasScreenCaptureAccess()` answers that directly, and `requestScreenCaptureAccess()`
prompts — once only, since a process that has been refused is never re-prompted.

## Text

Under `-Dcoretext` (on by default). CoreGraphics cannot lay text out — the calls that took a
string were deprecated in macOS 10.9 — so this is a thin CoreText bridge covering one line,
which is enough to label, caption and measure:

```zig
const font = try cg.text.Font.initSystem(24);
defer font.deinit();

const metrics = try cg.text.measure("mac-zig", font);   // for alignment
ctx.setFillColor(.white);
try cg.text.draw(ctx, "mac-zig", font, .init(40, 40), null);
```

A renderer that keeps its own pictures of glyphs can have a line in several fonts, read where each
glyph goes, and draw each run with one call. Nothing here allocates:

```zig
const bold = try cg.text.Font.initChoice(.{ .family = "Helvetica Neue", .points = 24, .weight = 0.4 });
defer bold.deinit();
const line = try cg.text.Line.initSpans(&.{
    .{ .text = "mac-", .font = font },
    .{ .text = "zig", .font = bold },
});
defer line.deinit();

ctx.setGlyphQuality(.{});   // smooth edges, between pixels, the same in every colour
var ids: [32]cg.text.GlyphId = undefined;
var positions: [32]cg.Point = undefined;
var runs = line.runs();
while (runs.next()) |run| {
    const count = run.glyphCount();   // no more than the buffers hold, for a line this short
    run.copyGlyphs(ids[0..count]);
    run.copyPositions(positions[0..count]);
    const from = run.font().?;        // another font, for characters the line's own ones lack
    from.drawGlyphs(ctx, ids[0..count], positions[0..count]);
}
```

`Font.initChoice` takes the face that CoreText thinks nearest, which for a medium Menlo is its bold.
To choose by rules of your own, look at the faces that a family has:

```zig
const faces = try cg.text.Faces.init("Menlo") orelse return error.NoSuchFamily;
defer faces.deinit();
for (0..faces.count()) |index| {
    const face = faces.at(index);   // .weight, .slant and .width, each 0 for regular
    if (face.weight == 0 and face.slant > 0) return cg.text.Font.initFace(face, 13);
}
```

What an OpenType font can do in more than one way is chosen by its four-letter tag:

```zig
const code = try font.withFeatures(&.{ .{ .tag = "liga", .value = 0 }, .{ .tag = "zero" } });
defer code.deinit();   // no ligatures, and a zero with a slash
```

A tag that the font does not know changes nothing, and the result is then `eql` to the font.

A program can bring its own fonts. `registerFonts` makes those in a file findable by name and family,
in this process only:

```zig
try cg.text.registerFonts("/path/to/Fonts/Example.ttf");   // or error.FileNotFound, .NotFontFile...
const own = try cg.text.Font.initChoice(.{ .family = "Example", .points = 13 });
defer own.deinit();
```

A font inside the program, as from `@embedFile`, needs no file: `Faces.initData` lists its faces, and
`Font.initFace` makes a font of one. Nothing finds such a font by name.

Chinese, Japanese and Korean share characters that each draws in its own way. A span with
`.language = "ja"` says which; without one, the user's own languages decide.

A line also says which place in the text is at a point, and where to draw a caret for one. Places
count UTF-16 units, as CoreText does:

```zig
const index = line.indexAt(.init(click.x - origin.x, 0)) orelse 0;   // null without text
const caret = line.offsetsAt(index);
drawCaret(caret.primary);
if (caret.isSplit()) drawCaret(caret.secondary);   // between left-to-right and right-to-left
```

A line that is too long for its place can be cut, with an ellipsis where the rest was:

```zig
const ellipsis = try cg.text.Line.init("…", font, null);
defer ellipsis.deinit();
const cut = line.truncated(120, .end, ellipsis) orelse return;   // null: no room for the ellipsis
defer cut.deinit();                                              // also when nothing was cut
```

`.start` and `.middle` cut there instead. For places in the text, ask the whole line and not the cut
one.

`offsetsAt` walks the line from its start each time. For every character of a line, `copyCarets` walks
it once, and gives the edge that each one starts on:

```zig
var carets: [256]cg.Float = undefined;
line.copyCarets(carets[0..unit_count]);   // exactly the line's length, in UTF-16 units
```

A text of several rows is laid out as a whole, and each row is a line of its own. That is what puts
the rows of Arabic and Hebrew in order. You say where each row ends:

```zig
const typesetter = try cg.text.Typesetter.init(&.{.{ .text = text, .font = font }}, .{});
defer typesetter.deinit();
const row = try typesetter.line(0, 12);   // 12 units from the first
defer row.deinit();
```

Places in a row count from the start of the whole text. A space that ends a row from right to left is
drawn left of the row's start, at less than 0.

Where a row can end is what `mac.cf.Tokenizer` finds, also in Thai, which has no spaces between words:

```zig
const string = try mac.cf.String.init(text);
defer string.deinit();
const tokenizer = try mac.cf.Tokenizer.init(string, .line_break, null);   // or .word, .sentence...
defer tokenizer.deinit();
while (tokenizer.next()) |token| addBreak(token.location + token.length);   // UTF-16 units
```

## Objective-C

Under `-Dobjc` (on by default), which links libobjc and Foundation. This is the runtime, not a
binding of any one framework: it is how any Objective-C API is reached from Zig.

```zig
const objc = mac.objc;

const pool = objc.AutoreleasePool.init();
defer pool.deinit();

const NSString = objc.getClass("NSString").?;
const hello = NSString.msgSend(objc.Object, "stringWithUTF8String:", .{"hello".ptr});
const length = hello.msgSend(objc.UInteger, "length", .{});

// Structs go through as themselves -- NSRect is cg.Rect.
const boxed = objc.getClass("NSValue").?.msgSend(objc.Object, "valueWithRect:", .{rect});
const back = boxed.msgSend(cg.Rect, "rectValue", .{});
```

`msgSend(Return, selector, args)` builds the exact C function type of the call at compile time
and casts `objc_msgSend` to it, which is the only correct way to call it — on arm64 a varargs
call puts floats in the wrong registers. Along the way:

- a string selector is checked against the argument tuple: `"setFrame:display:"` with one
  argument does not compile;
- `bool`, `Object`, `Class` and `Sel` become `BOOL`, `id`, `Class` and `SEL` and back;
- an integer or float literal is a compile error naming the fix, since the method's parameter
  types are not known here — write `@as(objc.Integer, 3)`;
- `Object` is never nil; ask for `?Object` where nil is an answer.

A struct whose only field is an `objc.Object` is treated as one, which is how a class gets a Zig
type of its own:

```zig
const Window = struct {
    object: objc.Object,

    fn setTitle(self: Window, title: objc.Object) void {
        self.object.msgSend(void, "setTitle:", .{title});
    }
};

const window = app.msgSend(Window, "mainWindow", .{});
```

### Blocks

`objc.Block(Captures, fn (...) R)` lays a block out by hand, following the Block ABI, around
an ordinary Zig function. Its signature is a Zig function type:

```zig
const Visit = objc.Block(struct { total: *i64 }, fn (objc.Object, objc.UInteger, *bool) void);

var total: i64 = 0;
var block = Visit.init(.{ .total = &total }, struct {
    fn body(captures: *const Visit.Captures, item: objc.Object, _: objc.UInteger, _: *bool) void {
        captures.total.* += item.msgSend(i64, "longLongValue", .{});
    }
}.body);
array.msgSend(void, "enumerateObjectsUsingBlock:", .{&block});
```

A generated method that takes a block takes an `objc.BlockRef` of the SDK's signature, and
`block.ref()` passes one — so a block of any other signature does not compile:

```zig
const Done = objc.Block(struct { done: *dispatch.Semaphore }, fn (metal.CommandBuffer) void);
var handler = Done.init(.{ .done = &semaphore }, onCompleted);
commands.addCompletedHandler(handler.ref());   // takes ?objc.BlockRef(fn (CommandBuffer) void)
```

`init` makes a stack block that lives as long as the variable. An API that keeps the block —
a completion handler, an observer — copies it to the heap itself, and the copy retains any
`Object` among the captures, as a C compiler's would. A block among them, captured as its `ref()`, is
copied to the heap too. `objc.BlockRef(fn (...) R)` is also the
other direction: a block handed _to_ a method you implemented, which you call with `.call(.{...})`.

### Classes

A class is a Zig struct: its fields are every instance's state, and its `pub fn`s are methods.

```zig
const Counter = objc.Subclass(.{ .name = "MyCounter", .protocols = &.{"NSCopying"} }, struct {
    total: objc.Integer = 0,
    history: std.ArrayList(objc.Integer) = .empty,

    pub fn increment(self: *@This()) void {
        self.total += 1;
    }

    pub fn @"add:"(self: *@This(), amount: objc.Integer) objc.Integer {
        self.total += amount;
        return self.total;
    }

    pub fn deinit(self: *@This()) void {          // runs from -dealloc
        self.history.deinit(gpa);
    }
});

const counter = Counter.new();
defer counter.release();
_ = counter.msgSend(objc.Integer, "add:", .{@as(objc.Integer, 2)});
counter.state().total;   // 2
```

- The class is registered on first use, once, however many threads race to be first.
- Fields get their **default values** when an instance is allocated — every field needs one —
  and `deinit`, if there is one, runs when it is freed.
- A method's first parameter says what it is: `*State` or the `Counter` type for an instance
  method, `objc.Class` for a class method. There is no `_cmd`. A `pub fn` with no receiver is
  a helper, and is left alone.
- **Overrides are checked against the SDK** when the superclass or a protocol is given as a
  generated type rather than a name — see below.
- Zig does not let a field and a function share a name, so a getter is named apart from its
  field: a `count` method over a `total` field.

Given `.superclass = appkit.View` or `.protocols = .{appkit.WindowDelegate}`, every method the
struct defines whose selector the SDK declares — anywhere up the superclass chain, or in the
protocol — is compared with the SDK's signature when the program compiles:

```zig
const Canvas = objc.Subclass(.{ .name = "Canvas", .superclass = appkit.View }, struct {
    pub fn @"drawRect:"(self: *@This(), dirty: cg.Point) void { ... }
});
// error: Canvas.drawRect: overrides NSView's drawRect:, whose argument 1 is cg.geometry.Rect;
//        this takes cg.geometry.Point
```

The comparison is of what each type is at the C boundary, not of its name: an object may be
declared as any object wrapper, an enum as its integer, but an `f32` for a `CGFloat`, a `Point`
for a `Rect` or a `bool` for an `NSInteger` is an error — each of those would read garbage. Given
by name (`.superclass = "NSDocument"`), nothing is checked.

Underneath is the runtime's own API — `allocateClassPair`, `addMethod`, `addIvar`,
`registerClassPair` — for when the struct form does not fit. `msgSendSuper` is `[super ...]`.

### Exceptions

An Objective-C exception that nothing catches ends the process. `tryMsgSend` catches it:

```zig
var caught: objc.Exception = undefined;
const item = array.tryMsgSend(objc.Object, "objectAtIndex:", .{index}, &caught) catch {
    defer caught.deinit();
    std.log.err("{f}", .{caught});   // NSRangeException: *** index 99 beyond bounds [0 .. 3]
    return;
};
```

`objc.tryCall(f, args, &caught)` does the same around a whole Zig function. The `@try` lives in
`vendor/mac_objc_exception.m`, the package's one Objective-C file, and costs nothing unless
something is thrown. The exception unwinds through Zig frames to get there, and **their
`defer`s do not run** — keep a function run under `tryCall` free of cleanup that must happen.

### Ownership

The same rule as CoreFoundation's, in the method name: **alloc**, **new**, **copy** and
**mutableCopy** hand you an object to `release`; everything else is autoreleased and lives until
the innermost `AutoreleasePool` drains. A `cf` value _is_ its Objective-C counterpart —
`Object.fromCf(string)` is an `NSString`, and `asCf(cf.String)` goes back — sharing one
reference rather than copying.

## Foundation

`mac.foundation` is Foundation's everyday classes, wrapped by hand to be Zig-shaped:

```zig
const foundation = mac.foundation;

const words = foundation.Array(foundation.String).init(&.{ .literal("b"), .literal("a") });
defer words.deinit();

var it = words.iterator();
while (it.next()) |word| std.debug.print("{f}\n", .{word});

var details: foundation.ErrorObject = undefined;
const text = foundation.String.initContentsOfFile(path, &details) catch {
    defer details.deinit();
    std.log.err("{f}", .{details});   // NSCocoaErrorDomain 260: The file ... couldn't be opened
    return;
};
defer text.deinit();
```

- `String`, `Number`, `Data`, `Url`, and `ErrorObject` for `NSError`.
- `Array(T)`, `MutableArray(T)`, `Dictionary(K, V)`, `MutableDictionary(K, V)`, typed by what
  they hold and bounds-checked: past the end is `null` or an assertion, not an exception.
- Slices in and out; `toOwnedSlice(allocator)` to copy; `{f}` to print.
- An `error:` out-parameter becomes `error.Failed`, with the `NSError` handed over through an
  optional `details` pointer.
- **Anything from an `init...` is yours to `deinit`**; everything else is autoreleased.
  `String.literal("...")` is made once and never freed, like `@"..."`.

### The rest of Foundation

Behind the hand-written types, `foundation.all` is generated from the headers: the full method
lists of those same classes, reached with `.all()`, and the long tail nobody wraps by hand —
`FileManager`, `UserDefaults`, `NotificationCenter`, `Timer`, `RunLoop`, `Bundle`,
`ProcessInfo`, `Task`, `FileHandle`, `JSONSerialization`, `URLSession` and more:

```zig
const text = foundation.String.literal("Mac, Zig");
_ = text.all().lowercaseString();                       // every NSString method

const files = foundation.all.FileManager.defaultManager();
const listing = files.contentsOfDirectoryAtPathError(path, null).?;   // Array(String)
_ = foundation.all.ProcessInfo.processInfo().operatingSystemVersion();
_ = foundation.all.UUID.uuid().uuidString();
```

Generated methods take and return the hand-written types, so the two mix freely. Methods whose
selectors start with an acronym are lower camel case, as Zig functions are: `+[NSUUID UUID]` is
`uuid()`, `URLByAppendingPathComponent:` is `urlByAppendingPathComponent`.

### Waiting on a completion handler

Apple's asynchronous APIs call a block when they are done, on a thread of their choosing.
`objc.Completion` is that block and a `std.Io` wait for it:

```zig
var done = try objc.Completion(fn (?metal.Library, ?foundation.ErrorObject) void).init(gpa, io);
defer done.deinit();

device.newLibraryWithSourceOptionsCompletionHandler(source, null, done.handler());
const library = try foundation.valueOrError(try done.wait(), &details);
```

`wait` is an ordinary `Io` wait — it blocks a thread on `Io.Threaded` and suspends a task on an
evented `Io` — so it is cancelable, and `waitTimeout` bounds it. It returns the handler's
arguments (a tuple when there are several: `const a, const b = try done.wait();`), with objects
among them retained until `deinit`. `foundation.valueOrError` turns the common `(value, NSError)`
pair into a Zig error union.

Giving up — a timeout, a cancel — does not stop the handler running later, so the state the two
share is reference-counted and freed by whichever finishes last. That is why the allocator must be
usable from another thread (`std.heap.smp_allocator`, not `std.testing.allocator`), and why the
handler must be one that is called once.

## AppKit

`mac.appkit` is generated from the SDK's headers:

```zig
const appkit = mac.appkit;

const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
    .init(0, 0, 480, 320),
    .{ .titled = true, .closable = true, .resizable = true },
    .buffered,
    false,
);
window.setTitle(.literal("mac-zig"));
window.makeKeyAndOrderFront(null);

var screens = appkit.Screen.screens().iterator();   // foundation.Array(appkit.Screen)
```

A class loses its `NS`; a method is its selector with the colons removed and each later piece
capitalised; an enum's constants go to snake case; an option set is a `packed struct` of flags.
The types map through: `NSString *` is `foundation.String`, `NSArray<NSScreen *> *` is
`foundation.Array(Screen)`, `NSRect` is `cg.Rect`, `CGImageRef` is `cg.Image`, `NSEdgeInsets` is a
generated `EdgeInsets`, and a `_Nullable` object is an optional. Inherited methods are on every
subclass too — `window.nextResponder()` — and `window.into(appkit.Responder)` converts where a
superclass's type is wanted, refusing at compile time to convert to anything but an ancestor.

Each class also carries `signatures`, the SDK's signature for each of its methods, and the
delegate protocols the manifest lists (`ApplicationDelegate`, `WindowDelegate`, `MenuDelegate`)
are generated as types holding theirs. Those are what `objc.Subclass` checks overrides against.

### An application

`appkit.app.run` is what a nib and `NSApplicationMain` would do: the shared application, a
standard menu bar (About, Hide, Quit ⌘Q; Minimize ⌘M, Close ⌘W), a delegate written in Zig, and the
event loop. Handlers are plain Zig functions on a context pointer:

```zig
const App = struct {
    window: ?appkit.Window = null,

    pub fn launched(self: *App) void {
        const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
            .init(0, 0, 560, 360), .{ .titled = true, .closable = true }, .buffered, false);
        const canvas = Canvas.initWith("initWithFrame:", .{.init(0, 0, 560, 360)});
        window.setContentView(appkit.View.from(canvas.object));
        window.makeKeyAndOrderFront(null);
        self.window = window;
    }

    pub fn shouldQuit(_: *App) bool { return true; }   // optional, like willQuit and reopened
};

pub fn main() void {
    var app: App = .{};
    defer app.deinit();                               // runs: see below
    appkit.app.run(.{ .name = "Demo" }, &app, App);
}
```

**Quitting returns.** In Objective-C, `-[NSApp terminate:]` ends in `exit()`, so nothing after the
event loop runs. Here the delegate turns every way of quitting of your own — the menu, the Dock, the
last window closing — into a stop of the loop, and `run` returns with your `defer`s still to come.
`appkit.app.stop()` stops without asking; `requestQuit()` asks `shouldQuit` first.

**A log out does not return.** Nor does a restart or a shutdown: macOS takes a stopped loop for a
refusal, and cancels it for every app. So then the process ends after `willQuit`, and nothing after
`run` runs. Save in `willQuit`. An app that cannot say yet has `quitAnswer` in place of `shouldQuit`,
and answers any kind of quit when it can:

```zig
pub fn quitAnswer(self: *App) appkit.app.QuitAnswer {
    return if (self.is_saving) .later else .yes;   // or .no
}
fn saved(_: *App) void { appkit.app.replyToQuit(true); }   // willQuit, and then it quits
```

While a log out waits, the main queue and the timers in the common modes still run. With a sheet open,
AppKit refuses it without asking, unless the sheet has
`setPreventsApplicationTerminationWhenModal(false)`.

A view is an `objc.Subclass` of `NSView`, and draws with `cg`:

```zig
const Canvas = objc.Subclass(.{ .name = "DemoCanvas", .superclass = appkit.View }, struct {
    clicks: usize = 0,

    pub fn @"drawRect:"(self: *@This(), _: cg.Rect) void {
        const ctx = appkit.app.currentContext() orelse return;   // borrowed
        ctx.setFillColor(.hex(0x2ECC71));
        ctx.fillEllipseInRect(.init(20, 20, 80, 80));
    }

    pub fn @"mouseDown:"(self: *@This(), event: appkit.Event) void { ... }
    pub fn acceptsFirstResponder(_: *@This()) bool { return true; }
});
```

### Threads and dispatch

AppKit belongs to the main thread. `mac.dispatch` is Grand Central Dispatch, and the way back
to it:

```zig
dispatch.Queue.global(.utility).async(state, struct {
    fn work(s: *State) void {
        s.result = compute();
        appkit.app.onMain(s, show);        // = dispatch.Queue.main().async
    }
}.work);
```

`Queue.main()`, `Queue.global(qos)`, `Queue.initSerial(label)` and `initConcurrent`, each with
`async`, `sync` and `after(seconds, ...)`; `asyncOwned` copies its context to the heap for work
that outlives the caller; `Semaphore` waits for it. The context is always a pointer — the work
runs later, and a value on the caller's stack would be gone.

### Waking the main run loop

A thread that has only a file descriptor to signal with, such as the write end of a pipe, wakes the
main thread through `mac.cf.FileDescriptor`:

```zig
const woken = try mac.cf.FileDescriptor.init(pipe_read_end, app, App.wake); // fn (*App) void
defer woken.deinit();
try woken.addToMainRunLoop();
woken.listen();
```

The handler runs on the main thread, also while a window is resized or a menu is open. It is called
once for each `listen`, so it has to read what is there and call `listen` again. `deinit` belongs to
the main thread; the handler is never called after it, and the descriptor is still open and still
yours to close. Use this and not `NSFileHandle`'s notifications, which can crash, or tell of data
that is not there.

### Prompts

Alerts and panels come from AppKit as they are, with their answers typed:

```zig
const alert = appkit.Alert.new();
defer alert.release();
alert.setMessageText(.literal("Save the changes?"));
_ = alert.addButtonWithTitle(.literal("Save"));
_ = alert.addButtonWithTitle(.literal("Cancel"));

const Handler = objc.Block(struct { editor: *Editor }, fn (appkit.ModalResponse) void);
var handler = Handler.init(.{ .editor = editor }, struct {
    fn ended(captures: *const Handler.Captures, response: appkit.ModalResponse) void {
        if (response == .alert_first_button_return) captures.editor.save();
    }
}.ended);
alert.beginSheetModalForWindowCompletionHandler(window, handler.ref());   // AppKit copies the block
```

An open or save panel answers `.ok` or `.cancel`, and takes the types it allows as
`mac.uniformtypeidentifiers.Type`. `appkit.OpenSavePanelDelegate` and `appkit.MenuItemValidation`
are protocols for an `objc.Subclass`, checked like any other.

### Dragging out of a window

```zig
const item = appkit.DraggingItem.alloc().initWithPasteboardWriter(.from(url.object));
defer item.release();
item.setDraggingFrameContents(frame, image.object);
const session = view.beginDraggingSessionWithItemsEventSource(.init(&.{item}), event, source);
```

What is dragged is an `appkit.PasteboardWriting`: a string, a URL, an image, a `PasteboardItem`, or a
class of your own. `source` is an `objc.Subclass` that adopts `appkit.DraggingSource`, and hears how
the drag ended. `appkit.FilePromiseProvider` drags a file that is written only when it is dropped.

### The system's services

`appkit.Workspace` opens URLs, shows files in Finder, has the icon of a file or a type, and knows the
display settings that the user chose. A change of those is a notification on the workspace's own
centre, not the default one:

```zig
const workspace = appkit.Workspace.sharedWorkspace();
if (workspace.accessibilityDisplayShouldReduceMotion()) stopAnimations();
const token = workspace.notificationCenter().addObserverForNameObjectQueueUsingBlock(
    appkit.all.workspaceAccessibilityDisplayOptionsDidChangeNotification(),
    null,
    null,
    changed.ref(),   // an objc.Block of fn (foundation.all.Notification) void
);
```

`appkit.Sound`, `HapticFeedbackManager`, `VisualEffectView` and `ColorSampler` are wrapped too.

### Spelling

`appkit.SpellChecker` finds misspelled words, guesses and completes them, and checks a text for
several things at once, now or in the background. What to look for is a
`foundation.all.TextCheckingType`, and what is found a `foundation.all.TextCheckingResult`, whose
range is in UTF-16 units.

### Accessibility

`appkit.Accessibility` is the whole `NSAccessibility` protocol. Every view and window has it already:
`appkit.Accessibility.from(view.object)` asks and sets, and an `objc.Subclass` that lists it has each
method it defines checked. A role, a subrole, a notification and an attribute each have a type, with
a function for each of the SDK's constants. A view that draws its own controls gives an
`appkit.AccessibilityElement` for each:

```zig
const Button = objc.Subclass(.{
    .name = "DrawnButton",
    .superclass = appkit.AccessibilityElement,
    .protocols = .{ appkit.Accessibility, appkit.AccessibilityObject },
}, struct {
    pub fn isAccessibilityElement(_: *@This()) bool {
        return true;
    }
    pub fn accessibilityRole(_: *@This()) ?appkit.AccessibilityRole {
        return .button();
    }
    pub fn accessibilityPerformPress(self: *@This()) bool {
        return self.press();
    }
});
```

`appkit.AccessibilityObject` holds the few methods that the SDK declares outside the protocol, such
as `accessibilityHitTest:`. The protocol is not generated onto each class that adopts it, since it
has about 270 methods.

### Quick Look

`mac.quicklookui.PreviewPanel` is the panel that shows a file when the space bar is pressed. It
belongs to whatever in the responder chain accepts it, so a view adopts
`quicklookui.PreviewPanelController`, and sets the data source when the panel begins and clears it
when it ends. A file's URL is a `PreviewItem` as it is.

### Changes to files

```zig
const queue = mac.dispatch.Queue.initSerial("com.example.files");
const stream = try mac.fsevents.Stream.init(
    &.{"/Users/me/project"},
    .{ .queue = queue, .flags = .{ .file_events = true }, .exclude = &.{"/Users/me/project/.git"} },
    watcher,
    Watcher.filesChanged,   // fn (*Watcher, fsevents.Changes) void, called on the queue
);
defer stream.deinit();
```

A `Change` has a path, typed flags and an `Id`; keep the last one, and a later stream given it as
`since` is told what happened in between. Paths come back with symbolic links followed.

### Keyboard layouts

```zig
const layout = try mac.keyboard.Layout.initCurrent() orelse return; // null: no Unicode data
defer layout.deinit();

const key = try layout.translate(event.keyCode(), .{ .command = true }) orelse return;
if (key.character() == '^') zoomIn();
```

A dead key, such as ^ on a French keyboard, has no text in its key event. Here it has `is_dead` and
its own character. `Layout.init("com.apple.keylayout.French")` finds any layout of macOS, and selects
nothing. A layout stays what it was when the user switches: ask `isCurrent` when a key is pressed,
and make another when it says no. All of this is for the main thread, which is asserted.

### The generator

`zig build generate` runs `tools/objc_gen` once per manifest — `tools/objc_gen/appkit.zig`,
`tools/objc_gen/metal.zig` and `tools/objc_gen/foundation.zig` — and writes `src/<framework>/generated.zig`, which is checked in, so
building the package never needs it. It has clang dump every declaration whose name carries
one of the manifest's prefixes (`NS`; `MTL` and `CA`) as JSON, one parse per prefix, then skims
the dump — a couple of hundred megabytes for AppKit and Foundation — and parses only the
declarations the manifest lists. Both frameworks take about ten seconds.

Because the dump is by prefix and not by name, a class's categories are found whatever they are
called — `-[NSView displayLinkWithTarget:selector:]` is declared in `NSView (NSDisplayLink)`.

A protocol is generated like a class: `id<MTLDevice>` is a `Device`, with `MTLDevice`'s methods
and those of any protocol it extends. Much of Metal is nothing but protocols.

Hand-written or generated was the decision to make before AppKit, and the answer is both.
Foundation is hand-written: it is small, used everywhere, and worth shaping — slices,
iterators, `details` out-parameters. AppKit is generated: it is thousands of methods, and a
wrapper that is a straight transcription is what is wanted. Hand-made conveniences go beside
`generated.zig`, never in it.

Some of the SDK's "enums" are a typedef of an integer and loose `static` constants, such as
`NSModalResponse`. A manifest lists those as `integers`, and each becomes an enum of its constants.
A class that another manifest generates is listed as `external`, with its wrapper's name. A typedef
of `NSString *` whose values are constants, such as `NSAccessibilityRole`, is listed in `strings`, and
becomes a type of its own.

Constants and C functions come through too, from the frameworks each manifest names, in lower
camel case under `all`: `foundation.all.runLoopCommonModes()`, `foundation.all.homeDirectory()`,
`appkit.all.windowWillCloseNotification()`, `metal.all.currentMediaTime()`,
`metal.all.createSystemDefaultDevice()` — about 900, 1,500 and 170 of them. A constant is a
function returning it. Each is linked _weakly_: built against a newer SDK than the macOS it runs
on, a program still starts, and only calling something that macOS lacks panics, by name.
`static inline` functions (`NSMakeRect`) have no symbol and are left out; so is anything marked
unavailable on macOS.

C types map through as far as they go: a C array of objects, `id<MTLTexture> const *`, is a
`[*]const Texture`, or `[*]const objc.Nullable(Texture)` where an element may be nil — a `?T` is
not pointer-sized, `Nullable` is; a `const T *` input is a `[*]const T`; a C function pointer is
a Zig one over the same mapped types; a block is `objc.BlockRef(fn (...) R)`. Anything the
generator still cannot type safely is left out
and listed in a comment at the end of the struct — at present nothing is, across about 2,000
AppKit and 1,500 Metal methods. A test takes the address of every generated method, so each
one is compiled, and each selector checked against its arguments, on every `zig build test`.

Nullability comes from clang, with one repair. Inside Apple's `NS_ASSUME_NONNULL` regions an
unannotated pointer is non-null, and clang says so — except for a property carrying an
availability macro, whose type spelling loses it. The property declaration still records
whether nullability was written out, so the generator reads it from there.

## Metal

`mac.metal` is Metal, generated from the SDK like AppKit, plus QuartzCore's `CAMetalLayer`:

```zig
const metal = mac.metal;

const device = metal.createSystemDefaultDevice() orelse return error.NoGpu;
defer device.release();

const library = try metal.newLibrary(device, shader_source, &details);   // compiled at run time
const pipeline_descriptor = metal.RenderPipelineDescriptor.new();
pipeline_descriptor.setVertexFunction(metal.function(library, "vertex_main").?);
pipeline_descriptor.colorAttachments().objectAtIndexedSubscript(0).setPixelFormat(.bgra8_unorm);
const pipeline = try metal.newRenderPipelineState(device, pipeline_descriptor, null);
```

Names lose `MTL` or `CA` — `CAMetalLayer` is `MetalLayer` — and `new...` methods hand back what
you own, as the naming rule says. The calls that take `error:` have wrappers returning
`error.Failed`, with the compiler's messages in `details`.

`appkit.MetalView` puts it on screen: a view backed by a `CAMetalLayer`, redrawn by a display
link at the screen's refresh rate, calling your `draw` with the frame's drawable, texture, size
in pixels and timing:

```zig
const Renderer = struct {
    pub fn draw(self: *Renderer, frame: appkit.MetalView.Frame) void {
        const commands = frame.queue.commandBuffer().?;
        const encoder = commands.renderCommandEncoderWithDescriptor(frame.renderPass(background)).?;
        // ... set the pipeline, draw ...
        encoder.endEncoding();
        frame.present(commands);
    }
    pub fn resized(self: *Renderer, pixels: cg.Size) void { ... }   // optional
    pub fn wantsFrame(self: *Renderer) bool { ... }                 // optional
};

const view = try appkit.MetalView.init(.{ .frame = rect }, &renderer, Renderer);
defer view.deinit();
window.setContentView(view.asView());
```

The loop starts when the view goes into a window and stops when it leaves one, skips frames
while the window is hidden or covered, and gives each frame its own autorelease pool.

A view with nothing to draw need not work. `wantsFrame` is asked before each frame, and no drawable
is taken when it says no. `view.setPaused(true)` stops the display link until `setPaused(false)`, and
can be called from `draw`. `Frame.time` goes on over a pause, and the first `Frame.delta` after it is 0.
`view.setFrameRate(30)` draws fewer frames, and null draws as many as the screen shows again; only a
display link follows it.

Before macOS 14,
which has no display link for a view, CoreVideo's `CVDisplayLink` stands in — at the display's
real rate, its ticks forwarded to the main thread and dropped while one is still waiting there —
or, without `-Dcorevideo`, a 60 Hz timer. `.timing = .core_video` or `.timer` picks one on any
macOS; the tests run all three.

```sh
zig build run-metal                              # a spinning triangle
zig build run-metal -- --snapshot metal.png      # one frame, offscreen, to a PNG
```

## IOSurface

`mac.iosurface` is memory the kernel shares on everyone's behalf: the CPU through a lock, the
GPU through a Metal texture over it, Core Animation as a layer's contents, and another process by
ID or Mach port. Nothing is copied between them — which is how a renderer hands frames to a
window, and how Ghostty's Metal renderer shows its output.

```zig
const surface = try iosurface.Surface.init(.{ .width = 640, .height = 480 });   // BGRA by default
defer surface.deinit();

{
    const locked = try surface.lock(.{});      // the only way to the bytes
    defer locked.unlock();
    const ctx = try locked.initContext();      // cg, drawing straight into the surface
    defer ctx.deinit();
    ctx.fillRect(.init(0, 0, 320, 480));
    _ = locked.row(0);                         // or the pixels themselves, row by row
}

const texture = device.newTextureWithDescriptorIosurfacePlane(descriptor, surface, 0).?;   // Metal
layer.setContents(objc.Object.fromCf(surface));                                           // a layer
```

A test runs the whole round trip on one surface: `cg` draws, a Metal texture over it reads the
drawing, the GPU renders into it, the CPU reads that back through a lock, and a `CALayer` takes it
as contents. Rows are padded for the GPU, so index by `bytesPerRow()`, or use `row(y)`.

## CoreVideo and CoreMedia

`mac.corevideo` is the form video takes on the platform. A `PixelBuffer` is what a camera, a
decoder or ScreenCaptureKit hands out and what an encoder takes; the ones made here sit on an
IOSurface, so a `MetalTextureCache` gives the GPU the same memory with no copy.

```zig
const buffer = try corevideo.PixelBuffer.init(.{ .width = 1280, .height = 720 });   // BGRA, on an IOSurface
defer buffer.deinit();
{
    const locked = try buffer.lock(.{});
    defer locked.unlock();
    const ctx = try locked.initContext();      // cg into it, or locked.row(y) / locked.plane(i)
    defer ctx.deinit();
}

const cache = try corevideo.MetalTextureCache.init(device);
defer cache.deinit();
const texture = try cache.texture(buffer, .{});                // .{ .pixel_format = .r8_unorm, .plane = 0 } for luma
defer texture.deinit();                                        // hold it while the GPU reads
encoder.setFragmentTextureAtIndex(texture.texture(), 0);
```

`DisplayLink` calls a Zig function once per refresh, on CoreVideo's own thread, with the time
the frame will reach the screen. Apple deprecated it in macOS 15 in favour of AppKit's per-view
display links (which `MetalView` uses, falling back to this one before macOS 14); it remains
the one that needs no view.

```zig
const link = try corevideo.DisplayLink.init();
defer link.deinit();
try link.setCallback(&renderer, Renderer.tick);   // fn (*Renderer, corevideo.Tick) void
try link.start();
```

`mac.coremedia` has the `SampleBuffer` those frames arrive in — `imageBuffer()`,
`presentationTime()`, `sampleAttachment(key)` — and `Time`, CoreMedia's rational `CMTime`.

## ScreenCaptureKit

`mac.screencapturekit` is generated from the SDK, like AppKit, with the everyday parts wrapped:
listing content and taking a screenshot are `std.Io` waits, and a `Stream` calls Zig handlers.

```zig
const content = try sck.shareableContent(gpa, io, .{}, &details);
defer content.release();
const display = content.displays().first().?;

const filter = sck.ContentFilter.alloc().initWithDisplayExcludingWindows(display, .init(&.{}));
defer filter.release();
const config = sck.StreamConfiguration.new();
defer config.release();
config.setWidth(1920);
config.setHeight(1080);

const image = try sck.screenshot(gpa, io, filter, config, &details);   // a cg.Image, macOS 14+
defer image.deinit();

const stream = try sck.Stream.init(filter, config, &recorder, Recorder, &details);
defer stream.deinit();
try stream.start(gpa, io, &details);
// Recorder.frame(&recorder, frame) runs for each new frame, on the stream's own queue:
// frame.pixelBuffer() is a corevideo.PixelBuffer on an IOSurface, ready for the texture cache.
try stream.stop(gpa, io, &details);
```

Capturing needs Screen Recording permission, granted to an app (a signed bundle from
`addAppBundle`) or to the terminal a command-line program runs in. `hasPermission()` asks without
prompting; `requestPermission()` prompts once. The capture test skips without it.

`zig build run-capture` streams the main display for two seconds and wraps every frame as a Metal
texture: 6016x3384 at 53 fps on a Retina display. `-- --screenshot screen.png` writes a still.

## Application bundles

A bare executable runs, but a Mac app is a bundle: an `Info.plist` naming it, an identifier that
permissions, preferences and notifications are keyed to, an icon, and a signature over the lot.
`addAppBundle` makes one:

```zig
// build.zig, in a program that depends on mac-zig
const mac_build = @import("mac");

const bundle = mac_build.addAppBundle(b, exe, .{
    .name = "Demo",
    .identifier = "com.example.demo",
    .version = "1.2",
    .icon = b.path("assets/AppIcon.icns"),          // optional
    .info = &.{.{ .key = "NSCameraUsageDescription", .value = .{ .string = "To see you." } }},
});
b.getInstallStep().dependOn(bundle.step);           // zig-out/Demo.app
b.step("run-app", "Run the app").dependOn(&bundle.run.step);
```

It writes `Info.plist` and `PkgInfo`, lays out `Contents/MacOS` and `Contents/Resources`, and
signs the bundle — ad hoc by default, which is enough to run locally and to keep a granted
permission across rebuilds; pass a Developer ID as `.sign` to hand the app to anyone else.
`bundle.run` runs the executable inside the bundle, so the app has its bundle identity and its
output stays in the terminal. `appkit.app.run` takes its menu-bar name from the bundle when no
`.name` is given.

```sh
zig build window-app        # zig-out/mac-zig Window.app
zig build run-window-app    # runs it
```

## Traps

- **`clipToPath` replaces the current path.** CoreGraphics has no call that clips to a path
  directly, so it goes through the current one. Take a `copyPath` first if you still need it.
- **A PDF context is not finished when it is released.** Call `closePdf` or the file is
  truncated.
- **`Event.post` is a silent no-op without Accessibility permission.** No error, no code.
  If synthetic input appears to do nothing, that is almost always why.
- **A display's current mode is usually absent from `modes(.{})`.** On a Retina display the
  current mode is a scaled one, and CoreGraphics leaves those out unless you pass
  `.{ .include_scaled = true }`.
- **`intersection` returns a _null_ rectangle, not an empty one, when two rectangles miss.**
  Check it with `isNull`, not `isEmpty`.
- **`Image.cropped` measures from the top left**, unlike everything else in the framework.
- **`Display.pixelSize()` is not `CGDisplayPixelsWide`.** That call predates Retina and answers
  in _points_ — on a 6016x3384 panel it says 3008x1692, and a capture buffer sized from it holds
  a quarter of the pixels. `pixelSize()` reads the current mode instead; `legacyPixelSize()` is
  the old number if you need to match it.
- **ImageIO's default JPEG quality is not maximum.** A 6016x3384 screenshot came out at 2.0 MB
  with `.{}` and 5.3 MB with `.{ .quality = 1.0 }`. PNG is lossless regardless.
- **A phone's photos are stored on their side**, with an orientation beside the pixels.
  `imageio.readImage`, `decodeImage` and `Source.imageAt` ignore it, and so does `sizeAt`. Use
  `decodeUprightImage` or `Source.uprightImageAt` for the picture as it is meant to be seen, and
  `Source.orientationAt` to learn which of the eight it is without decoding.
- **The screen-capture calls are obsoleted as of macOS 15**, not merely deprecated —
  `obsoleted=15.0`, which in C is a hard compile error. Zig ignores availability attributes, so
  they compile and link, and they still worked on macOS 26.6. There will be no warning on the
  day they stop, only a null return.
- **An uncaught Objective-C exception ends the process** — a message the receiver does not
  understand, an index out of range. Use `tryMsgSend` where one is possible, and remember that
  unwinding skips the `defer`s in the Zig frames it passes through.
- **`getClass("NSWindow")` is null unless AppKit is linked.** `-Dappkit` links it; any other
  framework has to be linked by the program that uses it, with `linkFramework`.
- **A raw `addIvar` instance variable starts zero-filled**, and a Zig struct's default values
  are never applied. `objc.Subclass` does apply them; with the low-level API, make zero the
  starting state.
- **AppKit is main-thread only.** `appkit.app.run` checks; the wrappers do not.
- **A click on an inactive window only activates it.** Override `acceptsFirstMouse:` to take the
  click too.
- **A window that is not on screen drops mouse events** sent to it with `sendEvent:`. The tests
  order theirs in at zero alpha.
- **`launched` runs on the first `run` only** — AppKit finishes launching once per process.
- **Pass the defining class's superclass to `msgSendSuper`**, spelled out — not
  `self.getClass().superclass()`, which recurses forever once your class is subclassed.
- **ScreenCaptureKit does not register its protocols** with the Objective-C runtime — it leaves
  that to each client, as the compiler would for `@protocol(SCStreamOutput)`. `objc.Subclass`
  registers a missing protocol itself when it is given as a generated type; given as a name,
  it panics.
- **A completion handler's arguments die with the handler** unless retained. `objc.Completion`
  retains objects and CF handles (`cg.Image`, `coremedia.SampleBuffer`) until its `deinit`.
- **ScreenCaptureKit sends frames only when the screen changes.** A still screen gives few or
  none; `Stream` passes on only complete frames.
- **IOKit reports a time-to-empty of 0 while on mains**, which is not an estimate that the
  machine is about to die. `Source.time_to_empty` is null unless the source is actually
  discharging, and `time_to_full` unless it is actually charging.

## Examples

```sh
zig build run-info        # displays, modes and the windows on screen
zig build run-power       # battery, mains, time remaining
zig build run-shapes      # paths, dashes, clipping, shadows, boolean ops
zig build run-gradient    # gradients, transforms and layers
zig build run-text        # measuring, aligning, the flipped-context fix
zig build run-pdf         # a PDF written, read back and rasterised
zig build run-objc        # Foundation, a class defined in Zig, exceptions, AppKit
zig build run-window      # a window: a view drawing with cg, mouse, keys, menus, dispatch
zig build run-metal       # Metal: a shader, a pipeline, a triangle at the display's rate
zig build run-capture     # ScreenCaptureKit: stream the screen into Metal textures, or a screenshot
```

## Build options

| Option                           | Default | Effect                                                                                    |
| -------------------------------- | ------- | ----------------------------------------------------------------------------------------- |
| `-Dimageio=false`                | on      | Drops `mac.cg.imageio`; no reading or writing of image files                              |
| `-Dcoretext=false`               | on      | Drops `mac.cg.text`; no string drawing                                                    |
| `-Diokit=false`                  | on      | Drops `mac.iokit`; no power-source reading                                                |
| `-Dobjc=false`                   | on      | Drops `mac.objc` and `mac.foundation`, and their links                                    |
| `-Dappkit=false`                 | on      | Drops `mac.appkit` and the AppKit link; needs `-Dobjc`                                    |
| `-Dmetal=false`                  | on      | Drops `mac.metal`, `appkit.MetalView`, and the Metal and QuartzCore links; needs `-Dobjc` |
| `-Diosurface=false`              | on      | Drops `mac.iosurface` and the IOSurface link; `-Dmetal` and `-Dcorevideo` need it         |
| `-Dcorevideo=false`              | on      | Drops `mac.corevideo` and `mac.coremedia`, and their links; needs `-Diosurface`           |
| `-Dscreencapturekit=false`       | on      | Drops `mac.screencapturekit` and its link; needs `-Dobjc` and `-Dcorevideo`               |
| `-Duniformtypeidentifiers=false` | on      | Drops `mac.uniformtypeidentifiers` and its link; needs `-Dobjc`                           |
| `-Dquicklookui=false`            | on      | Drops `mac.quicklookui` and its link; needs `-Dappkit`                                    |
| `-Dfsevents=false`               | on      | Drops `mac.fsevents` and the CoreServices link                                            |
| `-Dkeyboard=false`               | on      | Drops `mac.keyboard` and the Carbon link                                                  |

Every namespace still exists when switched off, holding only `enabled = false`, so a
dependent can check `mac.features.imageio` rather than failing to compile.

## Steps

| Step                   | Effect                                                               |
| ---------------------- | -------------------------------------------------------------------- |
| `zig build`            | Builds every example into `zig-out/bin`                              |
| `zig build test`       | Runs every test in Debug and ReleaseSafe, then checks the formatting |
| `zig build unit`       | Runs every test in Debug only                                        |
| `zig build fmt`        | Formats the sources                                                  |
| `zig build bindings`   | Writes the translated C bindings to `zig-out/bindings`               |
| `zig build generate`   | Regenerates every `generated.zig` from the SDK                       |
| `zig build window-app` | Builds the window example as a signed `.app` bundle                  |

## Layout

| Path                                        | What is in it                                                         |
| ------------------------------------------- | --------------------------------------------------------------------- |
| `src/mac.zig`                               | Umbrella root: the framework namespaces and feature flags             |
| `src/errors.zig`                            | The `Error` set, shared by every framework                            |
| `src/cast.zig`                              | The pointer casts at the boundary with C, in one place                |
| `src/compile_test.zig`                      | Makes the compiler check every wrapper, called or not                 |
| `src/cf.zig`                                | Just enough CoreFoundation, with `FileDescriptor` and `Tokenizer`     |
| `src/cg/cg.zig`                             | CoreGraphics namespace root and re-exports                            |
| `src/cg/geometry.zig`                       | `Point`, `Size`, `Rect`, `AffineTransform`                            |
| `src/cg/color.zig`                          | `ColorSpace`, `Color`, `Rgba`                                         |
| `src/cg/image.zig`                          | `Image`, `BitmapInfo`, `DataProvider`                                 |
| `src/cg/path.zig`                           | `Path`, `MutablePath`, `Element`                                      |
| `src/cg/context.zig`                        | `Context`, `Gradient`, `Layer` — the drawing surface                  |
| `src/cg/pdf.zig`                            | Reading PDFs                                                          |
| `src/cg/display.zig`                        | Displays and display modes                                            |
| `src/cg/window.zig`                         | The window list                                                       |
| `src/cg/event.zig`                          | Synthetic input and event taps                                        |
| `src/cg/imageio.zig`                        | Image files and their `Orientation`, under `-Dimageio`                |
| `src/cg/text.zig`                           | The CoreText bridge, under `-Dcoretext`                               |
| `src/iokit/iokit.zig`                       | IOKit namespace root                                                  |
| `src/iokit/power.zig`                       | Power sources, under `-Diokit`                                        |
| `src/objc/objc.zig`                         | Objective-C runtime namespace root, `Range`, `Integer`                |
| `src/objc/object.zig`                       | `Object`: messages, properties, ivars, bridging to `cf`               |
| `src/objc/class.zig`                        | `Class`, and defining classes from Zig                                |
| `src/objc/message.zig`                      | The `objc_msgSend` call, typed at compile time                        |
| `src/objc/block.zig`                        | `Block` and `BlockRef`, laid out by the Block ABI                     |
| `src/objc/abi.zig`                          | Zig types to C types and back; method trampolines                     |
| `src/objc/encoding.zig`                     | Type encodings, computed from Zig types                               |
| `src/objc/sel.zig`                          | `Sel`, cached per call site                                           |
| `src/objc/protocol.zig`                     | `Protocol`                                                            |
| `src/objc/autorelease.zig`                  | `AutoreleasePool`                                                     |
| `src/objc/subclass.zig`                     | `Subclass`: a class defined as a Zig struct                           |
| `src/objc/exception.zig`                    | `Exception`, `tryCall`, and `tryMsgSend` underneath                   |
| `src/objc/completion.zig`                   | `Completion`: a completion handler to wait on with `std.Io`           |
| `src/foundation/generated.zig`              | Foundation's full method lists, long tail and constants — do not edit |
| `src/foundation/`                           | `String`, `Number`, `Data`, `Url`, collections, errors                |
| `src/appkit/appkit.zig`                     | AppKit namespace root                                                 |
| `src/appkit/generated.zig`                  | The generated wrappers — do not edit                                  |
| `src/appkit/app.zig`                        | `run`, the delegate and menu bar, `currentContext`                    |
| `src/appkit/event.zig`                      | Mouse and keyboard events made by hand, for tests                     |
| `src/appkit/accessibility.zig`              | What any object is asked for, that no protocol declares               |
| `src/dispatch/dispatch.zig`                 | Grand Central Dispatch                                                |
| `tools/objc_gen/main.zig`                   | The generator behind `zig build generate`                             |
| `tools/objc_gen/templates.zig`              | The fixed text of a generated file                                    |
| `tools/objc_gen/appkit.zig`                 | What the generator wraps from AppKit                                  |
| `tools/objc_gen/metal.zig`                  | What the generator wraps from Metal and QuartzCore                    |
| `tools/objc_gen/foundation.zig`             | What the generator wraps from Foundation                              |
| `src/metal/metal.zig`                       | Metal namespace root, and the calls that are not methods              |
| `src/iosurface/iosurface.zig`               | `Surface` and `Locked`: shared pixel buffers                          |
| `src/metal/generated.zig`                   | The generated Metal wrappers — do not edit                            |
| `src/appkit/metal_view.zig`                 | `MetalView`: a Metal layer and a display-link render loop             |
| `src/corevideo/`                            | `PixelBuffer`, `MetalTextureCache`, `DisplayLink`                     |
| `src/coremedia/coremedia.zig`               | `SampleBuffer` and `Time`                                             |
| `src/screencapturekit/`                     | Content, screenshots and `Stream`; `generated.zig` — do not edit      |
| `src/uniformtypeidentifiers/`               | `UTType` and its constants; `generated.zig` — do not edit             |
| `src/quicklookui/`                          | The preview panel and its protocols; `generated.zig` — do not edit    |
| `src/fsevents/`                             | `Stream`, and the changes it tells of                                 |
| `src/keyboard/`                             | `Layout`, and the `Key` it gives                                      |
| `tools/objc_gen/screencapturekit.zig`       | What the generator wraps from ScreenCaptureKit                        |
| `tools/objc_gen/uniformtypeidentifiers.zig` | What the generator wraps from UniformTypeIdentifiers                  |
| `tools/objc_gen/quicklookui.zig`            | What the generator wraps from QuickLookUI                             |
| `vendor/mac_objc_exception.m`               | The `@try` that `tryMsgSend` runs under                               |
| `vendor/mac_translate.h`                    | The umbrella header, and the header workarounds                       |
| `docs/exceptions.md`                        | Where the code breaks guardian's rules, and why                       |

## Where the frameworks come from

They are already on the machine. The package links `CoreGraphics`, `CoreFoundation`, and
optionally `ImageIO`, `CoreText`, `IOKit`, `IOSurface`, `CoreVideo`, `CoreMedia`, `libobjc`,
`Foundation`, `AppKit`, `Metal`, `QuartzCore`, `ScreenCaptureKit`, `UniformTypeIdentifiers` and
`QuickLookUI`, `CoreServices` for FSEvents, and `Carbon` for keyboard layouts, from the macOS SDK
that `xcode-select` points at.
One small Objective-C file is compiled, for `@try`.

The one piece worth knowing about is `vendor/mac_translate.h`. Several of Apple's spellings do
not survive Zig 0.17's C translator, and all are handled there rather than in
`build.zig`, so the workaround sits next to the thing it works around:

1. **Nullability on bounded array parameters** — `const CGFloat wp[_Nonnull 3]` in
   `CGColorSpace.h`. The translator reports the feature as supported and then rejects the
   syntax, so the spellings are blanked.
2. **Blocks** — the translator has no blocks support. The few C headers carrying block
   declarations claim their own include guards and re-declare everything except the block APIs,
   each omission documented with the non-block equivalent. CoreText is block-infested
   throughout, which is why `src/cg/text.zig` declares its thirteen functions by hand instead.
   (Blocks as _values_ are another matter: `mac.objc` builds them by hand, to the Block ABI.)
3. **Struct-size assertions on bitfield structs** — CoreFoundation reaches `mach/message.h`,
   whose descriptors carry bitfields that translate-c can only render as `opaque`, leaving a
   top-level `comptime` block asking for `@sizeOf` of an opaque type. The assertion macros are
   blanked at the source.
4. **Objective-C's `BOOL`** — `objc/objc.h` makes it `bool` only when the compiler predefines
   `__OBJC_BOOL_IS_BOOL`, which clang does for arm64 and the translator does not. Left alone,
   `BOOL` would be `signed char` on Apple silicon: the call still works, but every type
   encoding says `c` where the runtime's say `B`. The macro is defined up front, as clang would.
5. **XPC's array nullability** — IOSurface's header reaches `xpc.h`, whose
   `const uuid_t XPC_NONNULL_ARRAY` parameters are the first problem again under another macro.
   `xpc/base.h` is included first, the way `xpc.h` includes it, and the macro blanked.
6. **CoreVideo** — `CVImageBuffer.h` includes `ApplicationServices.h` "for legacy reasons",
   which reaches CoreServices sub-frameworks the translator cannot find; its guard is claimed.
   `CVDisplayLink.h` brackets itself in `API_DEPRECATED_BEGIN`, a `_Pragma` the translator
   rejects, so those are blanked around the include; and it names its block type outside the
   `__BLOCKS__` guard that defines it, so the type stands in as `void *`. The Metal texture
   cache is declared to Objective-C only, and `mac.corevideo` declares its calls itself.
   Only `CMSampleBuffer.h` is taken from CoreMedia; the umbrella reaches CoreAudio.
