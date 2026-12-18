//! Zig analyses only what is used, so a wrapper that no test calls can be
//! broken without anyone knowing. This names every one of them.

// P8 exception (this file): this test MAY reflect on the package, because a declaration it has to be
// told about is one it can miss. It MUST NOT be used outside a test.

const std = @import("std");
const mac = @import("mac.zig");

/// References everything in the namespace `Space`, and everything in each
/// type declared there. The translated and generated files are left out:
/// the first has declarations that do not compile until they are used, and
/// the second have tests of their own.
fn referenceAll(comptime Space: type) void {
    @setEvalBranchQuota(1_000_000);
    inline for (@typeInfo(Space).@"struct".decl_names) |name| {
        if (comptime isSkipped(name)) continue;
        const member = @field(Space, name);
        reference(&member);
        if (@TypeOf(member) == type) referenceType(member);
    }
}

fn isSkipped(comptime name: []const u8) bool {
    return std.mem.eql(u8, name, "raw") or std.mem.eql(u8, name, "all");
}

fn referenceType(comptime T: type) void {
    const names = switch (@typeInfo(T)) {
        .@"struct" => |s| s.decl_names,
        .@"enum" => |e| e.decl_names,
        .@"union" => |u| u.decl_names,
        else => return,
    };
    inline for (names) |name| reference(&@field(T, name));
}

/// Makes the compiler analyse a function's body, which its name alone does
/// not.
fn reference(comptime pointer: anytype) void {
    const info = @typeInfo(@TypeOf(pointer.*));
    if (info == .@"fn" and !info.@"fn".is_generic) std.mem.doNotOptimizeAway(pointer);
}

test "every hand-written wrapper compiles, whether or not a test calls it" {
    referenceAll(mac.cf);
    referenceAll(mac.cg);
    referenceAll(mac.cg.geometry);
    referenceAll(mac.cg.color);
    referenceAll(mac.cg.image);
    referenceAll(mac.cg.path);
    referenceAll(mac.cg.context);
    referenceAll(mac.cg.pdf);
    referenceAll(mac.cg.display);
    referenceAll(mac.cg.window);
    referenceAll(mac.cg.event);
    referenceAll(mac.dispatch);
    if (mac.features.imageio) referenceAll(mac.cg.imageio);
    if (mac.features.coretext) referenceAll(mac.cg.text);
    if (mac.features.iokit) referenceAll(mac.iokit.power);
    if (mac.features.iosurface) referenceAll(mac.iosurface);
    if (mac.features.corevideo) referenceAll(mac.corevideo);
    if (mac.features.corevideo) referenceAll(mac.coremedia);
    if (mac.features.objc) referenceAll(mac.objc);
    if (mac.features.objc) referenceAll(mac.foundation);
    if (mac.features.metal) referenceAll(mac.metal);
    if (mac.features.appkit) referenceAll(mac.appkit.app);
    if (mac.features.screencapturekit) referenceAll(mac.screencapturekit);
}
