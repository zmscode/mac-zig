//! Zig analyses only what is used, so a wrapper that no test calls can be
//! broken without anyone knowing. This names every one of them.
//!
//! R8 exception: this test MAY reflect on the package, because a declaration it has to be
//! told about is one it can miss. It MUST NOT be used outside a test.

const std = @import("std");
const mac = @import("mac.zig");

/// References everything in the namespace `Space`, and everything in each
/// type declared there, and answers how many functions it made the compiler
/// analyse. The translated and generated files are left out: the first has
/// declarations that do not compile until they are used, and the second have
/// tests of their own.
fn referenceAll(comptime Space: type) usize {
    @setEvalBranchQuota(1_000_000);
    comptime var functions: usize = 0;
    inline for (@typeInfo(Space).@"struct".decl_names) |name| {
        if (comptime isSkipped(name)) continue;
        const member = @field(Space, name);
        functions += reference(&member);
        if (@TypeOf(member) == type) functions += referenceType(member);
    }
    return functions;
}

fn isSkipped(comptime name: []const u8) bool {
    return std.mem.eql(u8, name, "raw") or std.mem.eql(u8, name, "all");
}

fn referenceType(comptime T: type) usize {
    const names = switch (@typeInfo(T)) {
        .@"struct" => |s| s.decl_names,
        .@"enum" => |e| e.decl_names,
        .@"union" => |u| u.decl_names,
        else => return 0,
    };
    comptime var functions: usize = 0;
    inline for (names) |name| functions += reference(&@field(T, name));
    return functions;
}

/// Makes the compiler analyse a function's body, which its name alone does
/// not. Answers 1 for a function it did that to, else 0.
fn reference(comptime pointer: anytype) usize {
    const info = @typeInfo(@TypeOf(pointer.*));
    if (info != .@"fn" or info.@"fn".is_generic) return 0;
    std.mem.doNotOptimizeAway(pointer);
    return 1;
}

/// Fails the test when `Space` gave the compiler no function to analyse:
/// a namespace that comes back empty is one this file no longer reaches.
fn expectFunctions(comptime Space: type) !void {
    const functions = comptime referenceAll(Space);
    try std.testing.expect(functions > 0);
}

test "every hand-written wrapper compiles, whether or not a test calls it" {
    try expectFunctions(mac.cf);
    try expectFunctions(mac.cg);
    try expectFunctions(mac.cg.geometry);
    try expectFunctions(mac.cg.color);
    try expectFunctions(mac.cg.image);
    try expectFunctions(mac.cg.path);
    try expectFunctions(mac.cg.context);
    try expectFunctions(mac.cg.pdf);
    try expectFunctions(mac.cg.display);
    try expectFunctions(mac.cg.window);
    try expectFunctions(mac.cg.event);
    try expectFunctions(mac.dispatch);
    if (mac.features.imageio) try expectFunctions(mac.cg.imageio);
    if (mac.features.coretext) try expectFunctions(mac.cg.text);
    if (mac.features.iokit) try expectFunctions(mac.iokit.power);
    if (mac.features.iosurface) try expectFunctions(mac.iosurface);
    if (mac.features.corevideo) try expectFunctions(mac.corevideo);
    if (mac.features.corevideo) try expectFunctions(mac.coremedia);
    if (mac.features.objc) try expectFunctions(mac.objc);
    if (mac.features.objc) try expectFunctions(mac.foundation);
    if (mac.features.metal) try expectFunctions(mac.metal);
    if (mac.features.appkit) try expectFunctions(mac.appkit.app);
    if (mac.features.screencapturekit) try expectFunctions(mac.screencapturekit);
    if (mac.features.uniformtypeidentifiers) {
        try expectFunctions(mac.uniformtypeidentifiers);
        try expectFunctions(mac.uniformtypeidentifiers.all);
    }
    if (mac.features.quicklookui) {
        try expectFunctions(mac.quicklookui);
        try expectFunctions(mac.quicklookui.all);
    }
    if (mac.features.fsevents) try expectFunctions(mac.fsevents);
    if (mac.features.keyboard) try expectFunctions(mac.keyboard);
}
