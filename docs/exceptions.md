# Allowed exceptions to guardian's rules

Where this package breaks the rules `guardian lint` and `guardian check` enforce, and why. Each one
is marked in the code with an `R<n> exception:` comment, on the line or in the comment block just
above it (or a `//!` line for a whole file), which also says what has to stay true. Anything not
listed here needs a row here, and a comment there, when it is written. Guardian reads this table:
a row approves its rule's exceptions in the files and folders it names.

Most of them come from what the package is: a wrapper for C and Objective-C interfaces that are
not typed, whose results have lengths that only the system knows.

| Rule | Where | Reason |
| ---- | ----- | ------ |
| R1 | `tools/objc_gen/main.zig`, where spelling a type and spelling a block call each other | A block's parameters can be blocks. `type_depth_max` bounds it |
| R1 | `src/objc/encoding.zig`, `src/objc/abi.zig`, `src/objc/completion.zig`, `src/objc/subclass.zig` | A type is made of types. Bounded by `type_depth_max`, or one call deep |
| R2 | `src/cf.zig`, mutable data with a capacity of 0 | An encoder's output size is not known beforehand |
| R3 | `src/cf.zig`, `src/cg/path.zig`, `src/cg/text.zig`, `src/cg/window.zig`, `src/iokit/power.zig`, `src/foundation/string.zig`, `src/foundation/collections.zig`, `src/objc/exception.zig`, `src/objc/object.zig` | Copying out a result whose length only the system knows |
| R3 | `src/cg/context.zig`, `src/cg/text.zig`, `src/cg/window.zig`, `src/iokit/power.zig`, `src/objc/exception.zig` | Helpers of a copying function, which take its allocator and free on every failure |
| R3 | `src/objc/exception.zig`, when formatting | An allocator over a buffer on the stack |
| R3 | `src/dispatch/dispatch.zig` | Work that outlives its caller's stack |
| R3 | `src/screencapturekit/screencapturekit.zig` | Waiting for a completion handler that may outlive the wait |
| R3 | `src/appkit/metal_view.zig` | A global allocator: AppKit decides when a view enters a window, and has none to pass |
| R3 | Tests in `src/objc/completion.zig`, `src/metal/tests.zig`, `src/screencapturekit/screencapturekit.zig` | A global allocator: the handler may free on its own thread |
| R3 | `build.zig`, `tools/objc_gen/main.zig`, `examples/` | Short-lived programs |
| R4 | `src/foundation/collections.zig`, `src/objc/block.zig`, `src/objc/completion.zig`, `src/objc/subclass.zig` | Functions that return a type, whose methods all count. Each method is 60 lines or fewer |
| R5 | `src/appkit/generated.zig`, `src/foundation/generated.zig`, `src/metal/generated.zig`, `src/screencapturekit/generated.zig`, `src/uniformtypeidentifiers/generated.zig`, `src/quicklookui/generated.zig` | Each wrapper only converts its arguments and hands them to foreign code |
| R5 | `src/objc/abi.zig`, the arity table only | Each arity's function passes its C arguments on as a tuple, and nothing else |
| R5 | `examples/` | They only show the calls, and what those return is outside data |
| R5 | `src/appkit/app.zig`, `src/cf.zig`, `src/cg/color.zig`, `src/cg/context.zig`, `src/cg/display.zig`, `src/cg/event.zig`, `src/cg/image.zig`, `src/cg/imageio.zig`, `src/cg/pdf.zig`, `src/cg/text.zig`, `src/cg/window.zig`, `src/coremedia/coremedia.zig`, `src/corevideo/corevideo.zig`, `src/corevideo/display_link.zig`, `src/corevideo/metal_texture_cache.zig`, `src/corevideo/pixel_buffer.zig`, `src/dispatch/dispatch.zig`, `src/errors.zig`, `src/foundation/data.zig`, `src/foundation/error_object.zig`, `src/foundation/number.zig`, `src/foundation/string.zig`, `src/foundation/url.zig`, `src/iokit/power.zig`, `src/iosurface/iosurface.zig`, `src/metal/metal.zig`, `src/screencapturekit/screencapturekit.zig` | Most functions only convert their arguments and call Apple's API. What comes back is outside data |
| R6 | `src/objc/sel.zig`, `src/foundation/string.zig`, `src/objc/subclass.zig` | A selector, a literal and a class are each made once per process |
| R6 | `src/dispatch/dispatch.zig` | Variables that libdispatch exports |
| R6 | `src/objc/tests.zig` | A class shared by several tests, and a count read after its object is gone |
| R8 | `src/cast.zig`, `src/objc/` | Reflection: signatures, encodings, blocks and classes are built from Zig types, and `cast.hasHandler` finds which handlers a caller declares |
| R8 | `src/foundation/collections.zig`, `src/foundation/error_object.zig`, `src/cf.zig`, `src/errors.zig` | Generic over the wrapper types, whose layout or pointer type it has to know |
| R8 | `src/appkit/`, `src/cg/`, `src/corevideo/`, `src/dispatch/`, `src/screencapturekit/` | A callback's context: the caller's state can be any type. It has to be a pointer, which is checked |
| R8 | `build.zig`, `src/mac.zig`, `src/cg/cg.zig`, `src/appkit/`, `src/corevideo/corevideo.zig` | Feature flags: a dependent links only the frameworks it asks for |
| R8 | `tools/objc_gen/main.zig`, `src/appkit/generated.zig`, `src/foundation/generated.zig`, `src/metal/generated.zig`, `src/screencapturekit/generated.zig`, `src/uniformtypeidentifiers/generated.zig`, `src/quicklookui/generated.zig` | Generated code: the SDK has thousands of methods |
| R8 | `src/compile_test.zig`, `src/appkit/tests.zig`, `src/metal/tests.zig`, `src/foundation/generated_tests.zig` | Tests that reflect, to reach every declaration |
| R9 | `src/cast.zig`, `src/cf.zig`, `src/cg/`, `src/objc/`, `src/foundation/url.zig`, `src/screencapturekit/screencapturekit.zig` | Pointer casts that C and the Objective-C runtime need |
| R9 | `src/cast.zig` | `Erased` and `Context`: C's `void *`, named once. Every handler's context is one, made by `erase` and read only by `restore` |
| R9 | `src/foundation/data.zig`, `src/foundation/number.zig`, `src/foundation/string.zig` | Bytes and C strings, as Foundation answers them, each sliced or spanned at once |
| R9 | `src/iokit/power.zig` | IOKit's power-source blob, a `CFTypeRef` with no type of its own |
| R9 | `src/appkit/app.zig`, `src/appkit/metal_view.zig`, `src/screencapturekit/screencapturekit.zig` | Stored function pointers, each the handler of one event |
| R9 | `src/objc/block.zig` | Function pointers where the Block ABI puts them |
| R9 | `src/dispatch/dispatch.zig`, `src/objc/exception.zig`, `src/objc/abi.zig` | Function pointers that libdispatch, the C `@try` and the runtime's entry points take |
| R9 | `src/appkit/generated.zig`, `src/foundation/generated.zig`, `src/metal/generated.zig`, `src/screencapturekit/generated.zig`, `src/uniformtypeidentifiers/generated.zig`, `src/quicklookui/generated.zig` | Many-item pointers, which is what the C functions take |
| R9 | `src/appkit/tests.zig` | A made-up pointer, only compared |
| R10 | `src/metal/tests.zig`, `src/corevideo/metal_texture_cache.zig`, `src/appkit/tests.zig` | Skipped without a Metal device. They run on any Mac with a GPU |
| R10 | `src/appkit/tests.zig`, `src/corevideo/display_link.zig`, `src/screencapturekit/screencapturekit.zig` | Skipped with no display. They run on any Mac with one |
| R10 | `src/cg/event.zig`, `src/screencapturekit/screencapturekit.zig` | Skipped without Input Monitoring or Screen Recording permission, since asking would prompt. They run once the terminal has it |
| R10 | `src/appkit/tests.zig`, `tests/smoke.zig` | Skipped when the build leaves a framework out. `zig build test` links them all, so they run there |
| R11 | `src/appkit/generated.zig`, `src/foundation/generated.zig`, `src/metal/generated.zig`, `src/screencapturekit/generated.zig`, `src/uniformtypeidentifiers/generated.zig`, `src/quicklookui/generated.zig` | Selectors, and the method names made from them, longer than 100 columns |
