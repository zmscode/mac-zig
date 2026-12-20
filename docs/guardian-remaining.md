# What `guardian lint` still reports

`guardian lint` is down from 113 rule violations to 3, all R5: too few assertions for the
number of non-trivial functions, two per function counted over the whole file. Each one needs
real checks of arguments, results or state. Filler such as `assert(x == x)` does not count, and
neither does repeating a check the callee already makes.

| File | Now | Needed | Notes |
| ---- | --- | ------ | ----- |
| `src/foundation/collections.zig` | 29 | 30 | One more. A good place: `Array.toOwnedSlice` checks one thing; `MutableArray.orderedRemove` could check that the count dropped by one |
| `src/appkit/metal_view.zig` | 4 | 20 | Not started. Main-thread checks (`dispatch.isMainThread()`), the forwarder's state (`pending`, the link running), drawable sizes not zero or NaN |
| `tools/objc_gen/main.zig` | 14 | 160 | Not started. The SDK generator, 80 functions. Decide first: real assertions throughout (names not empty, depth inside `type_depth_max`, output lines inside 100 columns), or an R5 exception for the generator next to its R3 one, with the reason written in `docs/exceptions.md` |

Each new function or longer body raises the count it needs, so recount after every change with
`guardian lint <file>`, and `guardian lint --advice <file>` to see the functions with none (S2).

## Done in this pass

- Erased callback contexts are `cast.Context` (C's `void *`, named once with its R9 exception)
  in place of `?*anyopaque` at each handler.
- Optional handlers are found with `cast.hasHandler` and `cast.requireHandler`, so the
  reflection stays in `cast.zig`. Call `hasHandler` as `comptime cast.hasHandler(...)`, or the
  untaken branch still compiles.
- Every skipped test says where it does run (R10), and the table lists them.
- `compile_test.zig` fails if a namespace gives it no function to reference.
- `src/objc/` has real assertions throughout. Checks that cost a runtime call, such as a
  `Sel`'s arity or a superclass check in `sendSuper`, run only when `std.debug.runtime_safety`
  is on, so the send path stays as it was in release builds.
- `src/objc/abi.zig` has a file-wide R5 exception for its arity table (`Arity0To7` to
  `Arity15To16`), whose functions only forward C arguments as a tuple. It is file-wide because
  R5 is counted per file: guardian cannot waive just those functions. The other functions in
  the file assert what they rely on.
