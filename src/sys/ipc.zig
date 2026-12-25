//! Dazzle's protocol between its processes: a service listens on a Unix
//! socket (/os/sockets/<service>), and its clients make calls to it, each
//! answered in its own time (so a client may have several waiting, and
//! answers come back in any order), and subscribe to its topics, whose
//! events it sends as they happen (the current value first).
//!
//! Every message is a frame:
//!
//!     u32  length of the rest (little endian, as every number is)
//!     u8   kind (`Kind`)
//!     u32  id: the call's, chosen by the client (its reply and error
//!          carry it back); 0 for one-way calls, events and hello
//!     u8   length of the name, then the name: the method (in a call),
//!          the topic (in an event), the service (in hello); none in a
//!          reply or an error, which its id says is whose
//!     ...  the payload: the call's arguments, the reply, the error, the
//!          event, encoded from its Zig type (`encode`)
//!
//! The service sends hello first (its name, and `version`). Errors are
//! `Error`: a short code ("denied", "unknown_method", "bad_arguments", or
//! the service's own: "busy") and a message. Subscribing is a call,
//! `subscribe` (or `unsubscribe`), whose argument is the topic.
//!
//! Payloads are binary, from the types both ends are built with: integers
//! little endian, at their size rounded up to whole bytes; enums as their
//! values; bools and optionals' presence as a byte; slices as a u32 count
//! then their elements; structs as their fields in order; tagged unions as
//! their tag, then its payload. A struct read from fewer bytes than it
//! takes gets its later fields' defaults, and bytes left over are ignored:
//! so fields are only ever added at the end, with defaults, and a client
//! built with an older Dazzle still understands a newer service. `format`
//! shows a payload as text, for logs.
//!
//! A payload can carry file descriptors (`Fd`): each is encoded as a byte,
//! its place among the descriptors sent with the frame (SCM_RIGHTS, with
//! the frame's first bytes). The receiver gets its own, and owns it once
//! it has read it from the frame (`Frame.as`); one not read so is closed.
//! A service can so hand a client a pipe, say, to send a stream through.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

/// The protocol's version (sent in hello).
pub const version: u16 = 1;

/// The longest frame read (a frame said to be longer ends the connection).
pub const max_frame: u32 = 1 << 20;

pub const Kind = enum(u8) {
    hello = 0,
    call = 1,
    /// A call needing no answer.
    oneway = 2,
    reply = 3,
    @"error" = 4,
    event = 5,
};

/// The most file descriptors one frame carries.
pub const max_fds = 4;

/// A file descriptor in a payload, sent along with its frame (see the
/// top). The sender keeps its own (to close when it is done with it).
pub const Fd = struct { fd: linux.fd_t };

/// The descriptors a frame being encoded carries.
const Fds = struct {
    items: [max_fds]linux.fd_t = undefined,
    len: u8 = 0,

    fn slice(f: *const Fds) []const linux.fd_t {
        return f.items[0..f.len];
    }
};

/// What hello carries.
pub const Hello = struct { version: u16 = version };

/// What an error carries.
pub const Error = struct {
    code: []const u8,
    message: []const u8 = "",
};

/// A frame, its name and payload in the buffer it was read into.
pub const Frame = struct {
    kind: Kind,
    id: u32,
    name: []const u8,
    payload: []const u8,
    /// The descriptors that came with it (-1 once read from it).
    fds: []linux.fd_t = &.{},

    /// Its payload as a `T` (see `decode`); its descriptors, read, are
    /// the caller's.
    pub fn as(f: Frame, comptime T: type, arena: std.mem.Allocator) DecodeError!T {
        var r: Reader = .{ .bytes = f.payload, .arena = arena, .fds = f.fds };
        return r.read(T);
    }
};

// --- Encoding ----------------------------------------------------------------

/// Appends `value` to `out`, encoded as the protocol has it (descriptors
/// in it are not sent: see `appendFrame`).
pub fn encode(out: *std.ArrayList(u8), gpa: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!void {
    return encodeWith(out, gpa, null, value);
}

/// `encode`, the descriptors in `value` added to `fds` (to send with it).
/// More than `max_fds` cannot be (OutOfMemory).
fn encodeWith(out: *std.ArrayList(u8), gpa: std.mem.Allocator, fds: ?*Fds, value: anytype) std.mem.Allocator.Error!void {
    const T = @TypeOf(value);
    if (T == Fd) {
        const f = fds orelse return out.append(gpa, 0xff);
        if (f.len == max_fds) return error.OutOfMemory;
        f.items[f.len] = value.fd;
        f.len += 1;
        return out.append(gpa, f.len - 1);
    }
    switch (@typeInfo(T)) {
        .void => {},
        .bool => try out.append(gpa, @intFromBool(value)),
        .int => {
            const W = std.math.ByteAlignedInt(T);
            var bytes: [@sizeOf(W)]u8 = undefined;
            std.mem.writeInt(W, &bytes, value, .little);
            try out.appendSlice(gpa, &bytes);
        },
        .float => |f| try encodeWith(out, gpa, fds, @as(@Int(.unsigned, f.bits), @bitCast(value))),
        .@"enum" => |e| try encodeWith(out, gpa, fds, @as(e.tag_type, @intFromEnum(value))),
        .optional => if (value) |v| {
            try out.append(gpa, 1);
            try encodeWith(out, gpa, fds, v);
        } else try out.append(gpa, 0),
        .array => |a| if (a.child == u8) try out.appendSlice(gpa, &value) else for (value) |v| try encodeWith(out, gpa, fds, v),
        .pointer => |p| switch (p.size) {
            .slice => {
                try encodeWith(out, gpa, fds, @as(u32, @intCast(value.len)));
                if (p.child == u8) try out.appendSlice(gpa, value) else for (value) |v| try encodeWith(out, gpa, fds, v);
            },
            .one => try encodeWith(out, gpa, fds, value.*),
            else => @compileError("ipc: cannot send " ++ @typeName(T)),
        },
        .@"struct" => |s| inline for (s.field_names, s.field_attrs) |name, attrs| {
            if (!attrs.@"comptime") try encodeWith(out, gpa, fds, @field(value, name));
        },
        .@"union" => |u| {
            const Tag = u.tag_type orelse @compileError("ipc: an untagged union cannot be sent: " ++ @typeName(T));
            const tag: Tag = value;
            try encodeWith(out, gpa, fds, tag);
            switch (value) {
                inline else => |payload| try encodeWith(out, gpa, fds, payload),
            }
        },
        else => @compileError("ipc: cannot send " ++ @typeName(T)),
    }
}

pub const DecodeError = error{ Truncated, Invalid } || std.mem.Allocator.Error;

/// `bytes` as a `T`. Byte slices in it are `bytes`' own (they last as long
/// as it does); slices of anything else are made with `arena`.
pub fn decode(comptime T: type, bytes: []const u8, arena: std.mem.Allocator) DecodeError!T {
    var r: Reader = .{ .bytes = bytes, .arena = arena };
    return r.read(T);
}

const Reader = struct {
    bytes: []const u8,
    at: usize = 0,
    arena: std.mem.Allocator,
    /// The frame's descriptors (taken as they are read); null where there
    /// are none to take (an `Fd` read is then -1).
    fds: ?[]linux.fd_t = null,

    fn take(r: *Reader, n: usize) DecodeError![]const u8 {
        if (r.bytes.len - r.at < n) return error.Truncated;
        defer r.at += n;
        return r.bytes[r.at..][0..n];
    }

    fn read(r: *Reader, comptime T: type) DecodeError!T {
        if (T == Fd) {
            const i = (try r.take(1))[0];
            const fds = r.fds orelse return .{ .fd = -1 };
            if (i >= fds.len or fds[i] < 0) return error.Invalid;
            defer fds[i] = -1;
            return .{ .fd = fds[i] };
        }
        switch (@typeInfo(T)) {
            .void => return {},
            .bool => return switch ((try r.take(1))[0]) {
                0 => false,
                1 => true,
                else => error.Invalid,
            },
            .int => {
                const W = std.math.ByteAlignedInt(T);
                const v = std.mem.readInt(W, (try r.take(@sizeOf(W)))[0..@sizeOf(W)], .little);
                return std.math.cast(T, v) orelse error.Invalid;
            },
            .float => |f| return @bitCast(try r.read(@Int(.unsigned, f.bits))),
            .@"enum" => |e| return std.enums.fromInt(T, try r.read(e.tag_type)) orelse error.Invalid,
            .optional => |o| return switch ((try r.take(1))[0]) {
                0 => null,
                1 => try r.read(o.child),
                else => error.Invalid,
            },
            .array => |a| {
                var out: T = undefined;
                if (a.child == u8) @memcpy(&out, try r.take(a.len)) else for (&out) |*v| {
                    v.* = try r.read(a.child);
                }
                return out;
            },
            .pointer => |p| switch (p.size) {
                .slice => {
                    if (!p.attrs.@"const") @compileError("ipc: slices received are const: " ++ @typeName(T));
                    const n = try r.read(u32);
                    if (p.child == u8) return r.take(n);
                    if (n > r.bytes.len - r.at) return error.Truncated;
                    const out = try r.arena.alloc(p.child, n);
                    for (out) |*v| v.* = try r.read(p.child);
                    return out;
                },
                else => @compileError("ipc: cannot receive " ++ @typeName(T)),
            },
            .@"struct" => |s| {
                var out: T = undefined;
                inline for (s.field_names, s.field_types, s.field_attrs) |name, F, attrs| {
                    if (attrs.@"comptime") continue;
                    // Ended early: the rest are fields added since (their
                    // defaults).
                    if (r.at == r.bytes.len) {
                        if (attrs.defaultValue(F)) |d| @field(out, name) = d else return error.Truncated;
                    } else @field(out, name) = try r.read(F);
                }
                return out;
            },
            .@"union" => |u| {
                const Tag = u.tag_type orelse @compileError("ipc: an untagged union cannot be received: " ++ @typeName(T));
                const tag = try r.read(Tag);
                inline for (u.field_names, u.field_types) |name, F| {
                    if (tag == @field(Tag, name)) return @unionInit(T, name, try r.read(F));
                }
                return error.Invalid;
            },
            else => @compileError("ipc: cannot receive " ++ @typeName(T)),
        }
    }
};

/// A `T` encoded in `bytes`, as text (for logs): its fields as Zig shows
/// them, or why it could not be read.
pub fn format(comptime T: type, bytes: []const u8, out: []u8) []const u8 {
    var scratch: [4096]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
    const value = decode(T, bytes, fba.allocator()) catch |err| return std.fmt.bufPrint(out, "({s}: {d} bytes)", .{ @errorName(err), bytes.len }) catch out[0..0];
    var w: std.Io.Writer = .fixed(out);
    writeValue(&w, value) catch {};
    return w.buffered();
}

/// `value` as a Zig literal would say it: strings in quotes, structs
/// `.{ .name = ... }`, enums `.name`.
fn writeValue(w: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .void => try w.writeAll("{}"),
        .bool, .int, .float => try w.print("{}", .{value}),
        .@"enum" => try w.print(".{s}", .{@tagName(value)}),
        .optional => if (value) |v| try writeValue(w, v) else try w.writeAll("null"),
        .array => |a| if (a.child == u8) try w.print("{x}", .{value}) else try writeSeq(w, &value),
        .pointer => |p| if (p.size == .slice and p.child == u8) try w.print("\"{f}\"", .{std.zig.fmtString(value)}) else if (p.size == .slice) try writeSeq(w, value) else try writeValue(w, value.*),
        .@"struct" => |st| {
            try w.writeAll(".{");
            inline for (st.field_names, 0..) |name, i| {
                try w.print("{s} .{s} = ", .{ if (i > 0) "," else "", name });
                try writeValue(w, @field(value, name));
            }
            try w.writeAll(" }");
        },
        .@"union" => switch (value) {
            inline else => |payload, tag| {
                try w.print(".{{ .{s} = ", .{@tagName(tag)});
                try writeValue(w, payload);
                try w.writeAll(" }");
            },
        },
        else => try w.print("{any}", .{value}),
    }
}

fn writeSeq(w: *std.Io.Writer, items: anytype) std.Io.Writer.Error!void {
    try w.writeAll("{");
    for (items, 0..) |v, i| {
        try w.writeAll(if (i > 0) ", " else " ");
        try writeValue(w, v);
    }
    try w.writeAll(" }");
}

/// Appends a whole frame (its header, and `payload` encoded) to `out`.
pub fn appendFrame(out: *std.ArrayList(u8), gpa: std.mem.Allocator, kind: Kind, id: u32, name: []const u8, payload: anytype) std.mem.Allocator.Error!void {
    return appendFrameWith(out, gpa, null, kind, id, name, payload);
}

/// `appendFrame`, the descriptors in `payload` added to `fds`.
fn appendFrameWith(out: *std.ArrayList(u8), gpa: std.mem.Allocator, fds: ?*Fds, kind: Kind, id: u32, name: []const u8, payload: anytype) std.mem.Allocator.Error!void {
    std.debug.assert(name.len <= 255);
    const start = out.items.len;
    try out.appendNTimes(gpa, 0, 4);
    try out.append(gpa, @intFromEnum(kind));
    try encode(out, gpa, id);
    try out.append(gpa, @intCast(name.len));
    try out.appendSlice(gpa, name);
    try encodeWith(out, gpa, fds, payload);
    std.mem.writeInt(u32, out.items[start..][0..4], @intCast(out.items.len - start - 4), .little);
}

/// The first whole frame in `bytes`, and how many bytes it takes; null if
/// it is not all there yet.
pub fn parseFrame(bytes: []const u8) error{Invalid}!?struct { frame: Frame, len: usize } {
    if (bytes.len < 4) return null;
    const len = std.mem.readInt(u32, bytes[0..4], .little);
    if (len > max_frame or len < 6) return error.Invalid;
    if (bytes.len < 4 + len) return null;
    const body = bytes[4..][0..len];
    const kind = std.enums.fromInt(Kind, body[0]) orelse return error.Invalid;
    const id = std.mem.readInt(u32, body[1..5], .little);
    const name_len = body[5];
    if (6 + name_len > body.len) return error.Invalid;
    return .{ .frame = .{ .kind = kind, .id = id, .name = body[6..][0..name_len], .payload = body[6 + name_len ..] }, .len = 4 + len };
}

// --- Connections -------------------------------------------------------------

/// A connection's frames coming in: read when its socket is readable,
/// taken one at a time (each lasting until the next is taken).
const Inbox = struct {
    buf: std.ArrayList(u8) = .empty,
    /// The bytes of the frame last taken (dropped when the next is).
    taken: usize = 0,
    /// The descriptors that came, in order, each with where in `buf` the
    /// frame it came with starts.
    fds: std.ArrayList(linux.fd_t) = .empty,
    fds_at: std.ArrayList(usize) = .empty,
    /// How many of `fds` the frame last taken has (closed with it, those
    /// not read from it).
    taken_fds: usize = 0,

    fn deinit(b: *Inbox, gpa: std.mem.Allocator) void {
        for (b.fds.items) |fd| if (fd >= 0) sys.close(fd);
        b.fds.deinit(gpa);
        b.fds_at.deinit(gpa);
        b.buf.deinit(gpa);
    }

    /// Reads what there is; false if the other end has gone (or broke the
    /// protocol).
    fn fill(b: *Inbox, gpa: std.mem.Allocator, fd: linux.fd_t) bool {
        b.drop();
        var chunk: [4096]u8 = undefined;
        var iov = [_]std.posix.iovec{.{ .base = &chunk, .len = chunk.len }};
        var control: FdMessage = undefined;
        var msg: linux.msghdr = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = &control, .controllen = @sizeOf(FdMessage), .flags = 0 };
        const n = linux.recvmsg(fd, &msg, linux.MSG.CMSG_CLOEXEC);
        switch (linux.errno(n)) {
            .SUCCESS => {},
            .AGAIN, .INTR => return true,
            else => return false,
        }
        const fds = control.received(&msg);
        if (n == 0) {
            for (fds) |f| sys.close(f);
            return false;
        }
        b.buf.appendSlice(gpa, chunk[0..n]) catch {
            for (fds) |f| sys.close(f);
            return false;
        };
        if (fds.len == 0) return true;
        // The kernel gives a frame's descriptors with the read that ends
        // with (some of) its first bytes: they are the last frame's that
        // starts in what has been read.
        const at = lastFrameStart(b.buf.items);
        for (fds) |f| {
            b.fds.append(gpa, f) catch {
                sys.close(f);
                continue;
            };
            b.fds_at.append(gpa, at) catch {
                b.fds.items.len -= 1;
                sys.close(f);
            };
        }
        return true;
    }

    fn drop(b: *Inbox) void {
        if (b.taken == 0) return;
        for (b.fds.items[0..b.taken_fds]) |fd| if (fd >= 0) sys.close(fd);
        const left = b.fds.items.len - b.taken_fds;
        std.mem.copyForwards(linux.fd_t, b.fds.items[0..left], b.fds.items[b.taken_fds..]);
        std.mem.copyForwards(usize, b.fds_at.items[0..left], b.fds_at.items[b.taken_fds..]);
        b.fds.items.len = left;
        b.fds_at.items.len = left;
        for (b.fds_at.items) |*at| at.* -= b.taken;
        b.taken_fds = 0;
        const rest = b.buf.items.len - b.taken;
        std.mem.copyForwards(u8, b.buf.items[0..rest], b.buf.items[b.taken..]);
        b.buf.items.len = rest;
        b.taken = 0;
    }

    /// The next frame read, if all of it is here; error if it is not one.
    fn next(b: *Inbox) error{Invalid}!?Frame {
        b.drop();
        const got = try parseFrame(b.buf.items) orelse return null;
        b.taken = got.len;
        var frame = got.frame;
        while (b.taken_fds < b.fds_at.items.len and b.fds_at.items[b.taken_fds] < got.len) b.taken_fds += 1;
        frame.fds = b.fds.items[0..b.taken_fds];
        return frame;
    }
};

/// Where the last frame that starts in `bytes` (whole frames from its
/// start) starts. The lengths here have not been checked yet (`parseFrame`
/// does that, and ends the connection over one): added as 64 bits, so that
/// a made-up one cannot wrap and walk this backwards, round and round.
fn lastFrameStart(bytes: []const u8) usize {
    var at: usize = 0;
    while (at + 4 <= bytes.len) {
        const after = @as(u64, at) + 4 + std.mem.readInt(u32, bytes[at..][0..4], .little);
        if (after >= bytes.len) break;
        at = @intCast(after);
    }
    return at;
}

/// A control message carrying descriptors (struct cmsghdr, then them).
const FdMessage = extern struct {
    header: linux.cmsghdr,
    fds: [max_fds]linux.fd_t,

    fn of(fds: []const linux.fd_t) FdMessage {
        var m: FdMessage = .{ .header = .{ .len = @sizeOf(linux.cmsghdr) + fds.len * @sizeOf(linux.fd_t), .level = linux.SOL.SOCKET, .type = linux.SCM.RIGHTS }, .fds = undefined };
        @memcpy(m.fds[0..fds.len], fds);
        return m;
    }

    /// The descriptors received (into it, by `msg`).
    fn received(m: *FdMessage, msg: *const linux.msghdr) []const linux.fd_t {
        if (msg.controllen < @sizeOf(linux.cmsghdr) or m.header.level != linux.SOL.SOCKET or m.header.type != linux.SCM.RIGHTS) return &.{};
        if (m.header.len < @sizeOf(linux.cmsghdr)) return &.{};
        const n = @min((m.header.len - @sizeOf(linux.cmsghdr)) / @sizeOf(linux.fd_t), max_fds);
        return m.fds[0..n];
    }
};

/// Writes all of `bytes`, `fds` with its first (the socket blocks while
/// the other end is behind); false if it has gone.
fn writeAll(fd: linux.fd_t, bytes: []const u8, fds_to_send: []const linux.fd_t) bool {
    var at: usize = 0;
    var fds = fds_to_send;
    while (at < bytes.len) {
        const n = if (fds.len == 0) linux.sendto(fd, bytes[at..].ptr, bytes.len - at, linux.MSG.NOSIGNAL, null, 0) else blk: {
            var iov = [_]std.posix.iovec_const{.{ .base = bytes[at..].ptr, .len = bytes.len - at }};
            const control: FdMessage = .of(fds);
            const msg: linux.msghdr_const = .{ .name = null, .namelen = 0, .iov = &iov, .iovlen = 1, .control = &control, .controllen = std.mem.alignForward(usize, control.header.len, @sizeOf(usize)), .flags = 0 };
            break :blk linux.sendmsg(fd, &msg, linux.MSG.NOSIGNAL);
        };
        switch (linux.errno(n)) {
            .SUCCESS => {
                at += n;
                fds = &.{};
            },
            .INTR => {},
            .AGAIN => {
                var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
                _ = linux.poll(&pfd, 1, 1000);
            },
            else => return false,
        }
    }
    return true;
}

/// Sends `method`'s one-way call on `fd` without waiting, for a client
/// that must never be held up (an app telling the screen reader what has
/// the focus): false if it could not all go at once (the other end is
/// behind, or gone). Then part of the frame may have gone: the connection
/// is to be closed (and made again for the next).
pub fn onewayNow(fd: linux.fd_t, method: []const u8, args: anytype) bool {
    var buf: [4096]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    var out: std.ArrayList(u8) = .empty;
    appendFrame(&out, fba.allocator(), .oneway, 0, method, args) catch return false;
    const n = linux.sendto(fd, out.items.ptr, out.items.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
    return linux.errno(n) == .SUCCESS and n == out.items.len;
}

/// Connects to the socket at `path` (blocking only while it does).
pub fn connectTo(path: []const u8) !linux.fd_t {
    const fd: linux.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
    errdefer sys.close(fd);
    var addr: linux.sockaddr.un = .{ .path = @splat(0) };
    if (path.len >= addr.path.len) return error.NameTooLong;
    @memcpy(addr.path[0..path.len], path);
    _ = try sys.check(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
    return fd;
}

fn send(gpa: std.mem.Allocator, fd: linux.fd_t, kind: Kind, id: u32, name: []const u8, payload: anytype) bool {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var fds: Fds = .{};
    appendFrameWith(&out, gpa, &fds, kind, id, name, payload) catch return false;
    return writeAll(fd, out.items, fds.slice());
}

// --- Services ----------------------------------------------------------------

/// Who a client is: its process (as the kernel says, when it connected),
/// and the program it runs. No program is named unless it is certainly
/// the caller's, so a service that goes by the program (most do) turns
/// a caller it cannot be sure of away.
pub const Peer = struct {
    pid: linux.pid_t = 0,
    uid: linux.uid_t = 0,
    program_buf: [128]u8 = undefined,
    program_len: u8 = 0,

    /// SO_PEERPIDFD (Linux 6.5): a handle on the very process that
    /// connected, whatever has become of its number since.
    const so_peerpidfd = 77;

    pub fn program(p: *const Peer) []const u8 {
        return p.program_buf[0..p.program_len];
    }

    pub fn of(fd: linux.fd_t) Peer {
        var p: Peer = .{};
        // struct ucred.
        const Ucred = extern struct { pid: i32, uid: u32, gid: u32 };
        var cred: Ucred = undefined;
        var len: linux.socklen_t = @sizeOf(Ucred);
        if (linux.errno(linux.getsockopt(fd, linux.SOL.SOCKET, linux.SO.PEERCRED, @ptrCast(&cred), &len)) != .SUCCESS) return p;
        p.pid = cred.pid;
        p.uid = cred.uid;
        // A number is all a pid is: the process that connected can have
        // ended and another taken its number, and /proc/<pid>/exe be that
        // one's program — a program of its own, named as one the service
        // trusts. So the process itself is held while its program is
        // read, and the program kept only if it was still there
        // afterwards: it was then there throughout, so its number was
        // never free to be given away, and what was read is its own.
        var pidfd: i32 = -1;
        var fd_len: linux.socklen_t = @sizeOf(i32);
        const held = linux.errno(linux.getsockopt(fd, linux.SOL.SOCKET, so_peerpidfd, @ptrCast(&pidfd), &fd_len)) == .SUCCESS;
        defer if (held) sys.close(pidfd);
        var path_buf: [32]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/exe", .{cred.pid}, 0) catch return p;
        const n = sys.check(linux.readlink(path.ptr, &p.program_buf, p.program_buf.len)) catch return p;
        // Gone, so what was read may be another program's: unnamed.
        // (A kernel without the handle leaves the pid to be trusted;
        // Dazzle's own is far past 6.5.)
        if (held and !stillThere(pidfd)) return p;
        p.program_len = @intCast(n);
        return p;
    }

    /// Whether the process `pidfd` holds is still there. Signal 0 sends
    /// nothing: it says whether there is a process to send it to, and
    /// being refused the right to (`PERM`) says so just as well.
    fn stillThere(pidfd: linux.fd_t) bool {
        return switch (linux.errno(linux.pidfd_send_signal(pidfd, @enumFromInt(0), null, 0))) {
            .SUCCESS, .PERM => true,
            else => false,
        };
    }
};

/// A service's end: it listens, says hello to each client, and gives
/// their calls (`next`) to be answered (`reply`, `fail`); and sends its
/// topics' events to those subscribed (`publish`).
pub const Server = struct {
    gpa: std.mem.Allocator,
    name: []const u8,
    listener: linux.fd_t,
    clients: [max_clients]?Conn = @splat(null),
    /// The client whose frames `next` is giving.
    at: usize = 0,
    /// Clients taken so far (each client's `serial`).
    accepted: u32 = 0,

    pub const max_clients = 16;
    const max_topics = 8;

    /// A client, as the service has it.
    const Conn = struct {
        fd: linux.fd_t,
        peer: Peer,
        inbox: Inbox = .{},
        topics: [max_topics]?[]u8 = @splat(null),
        /// Gone (or broke the protocol): closed once its frames are done.
        gone: bool = false,
        /// Which client this is, of all taken (its slot is reused).
        serial: u32,
    };

    /// A call (or one-way call), and who made it. Its frame lasts until
    /// the next call is taken; it can be answered after that (`reply`,
    /// `fail` need only its client, id and kind).
    pub const Call = struct {
        client: usize,
        peer: *const Peer,
        frame: Frame,
    };

    /// Listens at `path` as service `name`, its socket's permissions
    /// `mode` (who may connect at all).
    pub fn listen(gpa: std.mem.Allocator, path: [:0]const u8, name: []const u8, mode: linux.mode_t) !Server {
        const fd: linux.fd_t = @intCast(try sys.check(linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0)));
        errdefer sys.close(fd);
        _ = linux.unlink(path);
        var addr: linux.sockaddr.un = .{ .path = @splat(0) };
        if (path.len >= addr.path.len) return error.NameTooLong;
        @memcpy(addr.path[0..path.len], path);
        _ = try sys.check(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un)));
        _ = linux.fchmodat(linux.AT.FDCWD, path, mode);
        _ = try sys.check(linux.listen(fd, 8));
        return .{ .gpa = gpa, .name = name, .listener = fd };
    }

    pub fn deinit(s: *Server) void {
        for (&s.clients) |*c| if (c.*) |_| s.drop(c);
        sys.close(s.listener);
    }

    /// The sockets to poll for reading (the listener's, then each
    /// client's), in `out`; returns how many.
    pub fn pollFds(s: *const Server, out: []linux.pollfd) usize {
        out[0] = .{ .fd = s.listener, .events = linux.POLL.IN, .revents = 0 };
        for (s.clients, out[1..][0..max_clients]) |c, *f| f.* = .{ .fd = if (c) |cl| cl.fd else -1, .events = linux.POLL.IN, .revents = 0 };
        return 1 + max_clients;
    }

    /// After a poll of `pollFds`' sockets (`fds`): takes new clients, and
    /// reads what has come (for `next`).
    pub fn ready(s: *Server, fds: []const linux.pollfd) void {
        if (fds[0].revents != 0) s.accept();
        for (&s.clients, fds[1..][0..max_clients]) |*c, f| {
            const cl = &(c.* orelse continue);
            if (f.revents == 0) continue;
            if (!cl.inbox.fill(s.gpa, cl.fd)) cl.gone = true;
        }
    }

    /// Takes new clients, and reads what each has sent, without waiting:
    /// for a loop that does not know which of `pollFds`' sockets woke it.
    pub fn readAll(s: *Server) void {
        s.accept();
        for (&s.clients) |*c| {
            const cl = &(c.* orelse continue);
            if (!cl.inbox.fill(s.gpa, cl.fd)) cl.gone = true;
        }
    }

    fn accept(s: *Server) void {
        while (true) {
            const rc = linux.accept4(s.listener, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
            if (linux.errno(rc) != .SUCCESS) return;
            const fd: linux.fd_t = @intCast(rc);
            const slot = for (&s.clients) |*c| {
                if (c.* == null) break c;
            } else {
                sys.close(fd);
                continue;
            };
            s.accepted +%= 1;
            slot.* = .{ .fd = fd, .peer = .of(fd), .serial = s.accepted };
            // Gone already (a one-way call sent, and hung up): what it
            // sent is still read.
            if (!send(s.gpa, fd, .hello, 0, s.name, Hello{})) {
                const cl = &slot.*.?;
                _ = cl.inbox.fill(s.gpa, fd);
                cl.gone = true;
            }
        }
    }

    fn drop(s: *Server, c: *?Conn) void {
        const cl = &c.*.?;
        for (cl.topics) |t| if (t) |name| s.gpa.free(name);
        cl.inbox.deinit(s.gpa);
        sys.close(cl.fd);
        c.* = null;
    }

    /// The next call made (it lasts until the next is taken); null when
    /// there are none for now. Subscribing is done here (and answered);
    /// what else comes but calls is ignored.
    pub fn next(s: *Server) ?Call {
        while (s.at < max_clients) : (s.at += 1) {
            const c = &s.clients[s.at];
            const cl = &(c.* orelse continue);
            while (true) {
                const frame = (cl.inbox.next() catch blk: {
                    cl.gone = true;
                    break :blk null;
                }) orelse break;
                if (frame.kind != .call and frame.kind != .oneway) continue;
                const call: Call = .{ .client = s.at, .peer = &cl.peer, .frame = frame };
                if (std.mem.eql(u8, frame.name, "subscribe") or std.mem.eql(u8, frame.name, "unsubscribe")) {
                    s.subscription(call);
                    continue;
                }
                return call;
            }
            if (cl.gone) s.drop(c);
        }
        s.at = 0;
        return null;
    }

    fn subscription(s: *Server, call: Call) void {
        const cl = &s.clients[call.client].?;
        var scratch: [64]u8 = undefined;
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        const topic = call.frame.as([]const u8, fba.allocator()) catch return s.fail(call, "bad_arguments", "a topic");
        for (&cl.topics) |*t| if (t.*) |name| if (std.mem.eql(u8, name, topic)) {
            if (call.frame.name[0] == 'u') {
                s.gpa.free(name);
                t.* = null;
            }
            return s.reply(call, {});
        };
        if (call.frame.name[0] == 'u') return s.reply(call, {});
        for (&cl.topics) |*t| if (t.* == null) {
            t.* = s.gpa.dupe(u8, topic) catch return s.fail(call, "failed", "out of memory");
            return s.reply(call, {});
        };
        s.fail(call, "failed", "too many topics");
    }

    /// Which client is in slot `client` (`Call.client`), of all taken; null
    /// if none is. A service keeping something for each client checks it
    /// is still the same one.
    pub fn serial(s: *const Server, client: usize) ?u32 {
        return if (s.clients[client]) |cl| cl.serial else null;
    }

    /// Who the client in slot `client` is, if there is one.
    pub fn peer(s: *const Server, client: usize) ?*const Peer {
        return if (s.clients[client]) |*cl| &cl.peer else null;
    }

    /// Whether `call`'s client is subscribed to `topic` (a service sends
    /// a new subscriber the current value with `eventTo`).
    pub fn subscribed(s: *const Server, client: usize, topic: []const u8) bool {
        const cl = &(s.clients[client] orelse return false);
        for (cl.topics) |t| if (t) |name| if (std.mem.eql(u8, name, topic)) return true;
        return false;
    }

    /// Answers `call` (not a one-way call) with `value`.
    pub fn reply(s: *Server, call: Call, value: anytype) void {
        if (call.frame.kind == .oneway) return;
        s.sendTo(call.client, .reply, call.frame.id, "", value);
    }

    /// Answers `call` with an error.
    pub fn fail(s: *Server, call: Call, code: []const u8, message: []const u8) void {
        if (call.frame.kind == .oneway) return;
        s.sendTo(call.client, .@"error", call.frame.id, "", Error{ .code = code, .message = message });
    }

    /// Sends `topic`'s event (`value`) to the clients subscribed to it.
    pub fn publish(s: *Server, topic: []const u8, value: anytype) void {
        for (0..max_clients) |i| if (s.subscribed(i, topic)) s.sendTo(i, .event, 0, topic, value);
    }

    /// Sends one client `topic`'s event (its current value, as it
    /// subscribes).
    pub fn eventTo(s: *Server, client: usize, topic: []const u8, value: anytype) void {
        s.sendTo(client, .event, 0, topic, value);
    }

    fn sendTo(s: *Server, client: usize, kind: Kind, id: u32, name: []const u8, value: anytype) void {
        const cl = &(s.clients[client] orelse return);
        if (cl.gone) return;
        if (!send(s.gpa, cl.fd, kind, id, name, value)) cl.gone = true;
    }
};

// --- Clients -----------------------------------------------------------------

/// A client's end: calls (answered later, by id), one-way calls, and the
/// events of topics subscribed to.
pub const Client = struct {
    gpa: std.mem.Allocator,
    fd: linux.fd_t,
    inbox: Inbox = .{},
    /// The service said hello, with the name expected.
    greeted: bool = false,
    service: []const u8,
    last_id: u32 = 0,

    /// Connects to service `name` at `path`.
    pub fn connect(gpa: std.mem.Allocator, path: []const u8, name: []const u8) !Client {
        return .{ .gpa = gpa, .fd = try connectTo(path), .service = name };
    }

    pub fn deinit(c: *Client) void {
        c.inbox.deinit(c.gpa);
        sys.close(c.fd);
    }

    /// Calls `method` with `args`; returns the call's id (its reply or
    /// error has it).
    pub fn call(c: *Client, method: []const u8, args: anytype) error{Disconnected}!u32 {
        c.last_id +%= 1;
        if (c.last_id == 0) c.last_id = 1;
        if (!send(c.gpa, c.fd, .call, c.last_id, method, args)) return error.Disconnected;
        return c.last_id;
    }

    /// Calls `method` with `args`, needing no answer.
    pub fn oneway(c: *Client, method: []const u8, args: anytype) error{Disconnected}!void {
        if (!send(c.gpa, c.fd, .oneway, 0, method, args)) return error.Disconnected;
    }

    /// Subscribes to `topic` (its events come as `next` frames; the
    /// returned id's reply says it is done).
    pub fn subscribe(c: *Client, topic: []const u8) error{Disconnected}!u32 {
        return c.call("subscribe", topic);
    }

    /// Reads what has come, when its socket is readable (`fd`).
    pub fn ready(c: *Client) error{Disconnected}!void {
        if (!c.inbox.fill(c.gpa, c.fd)) return error.Disconnected;
    }

    /// The next reply, error or event read (it lasts until the next is
    /// taken); null when there are none for now.
    pub fn next(c: *Client) error{ Disconnected, WrongService }!?Frame {
        while (true) {
            const frame = (c.inbox.next() catch return error.Disconnected) orelse return null;
            if (frame.kind == .hello) {
                if (!std.mem.eql(u8, frame.name, c.service)) return error.WrongService;
                c.greeted = true;
                continue;
            }
            if (frame.kind == .reply or frame.kind == .@"error" or frame.kind == .event) return frame;
        }
    }

    /// A call's outcome: its reply, or the service's error.
    pub fn Result(comptime T: type) type {
        return union(enum) { ok: T, err: Error };
    }

    /// Calls `method` and waits up to `timeout_ms` for its answer (for a
    /// connection made for it alone: other frames that come meanwhile are
    /// dropped). Slices in it are the client's, until its next read.
    pub fn callWait(c: *Client, comptime Reply: type, method: []const u8, args: anytype, arena: std.mem.Allocator, timeout_ms: u64) !Result(Reply) {
        const id = try c.call(method, args);
        const deadline = sys.nowNs() + timeout_ms * std.time.ns_per_ms;
        while (true) {
            while (try c.next()) |f| {
                if (f.id != id or f.kind == .event) continue;
                if (f.kind == .@"error") return .{ .err = try f.as(Error, arena) };
                return .{ .ok = try f.as(Reply, arena) };
            }
            const now = sys.nowNs();
            if (now >= deadline) return error.Timeout;
            var pfd = [_]linux.pollfd{.{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 }};
            if (linux.poll(&pfd, 1, @intCast(@min((deadline - now) / std.time.ns_per_ms + 1, std.math.maxInt(i32)))) == 0) return error.Timeout;
            try c.ready();
        }
    }
};

/// A subscription to service `service`'s `topic` at `path` (another path
/// can be given, for testing), whose events are each a `T`: the latest
/// is what is wanted (a manager's status, say). Its `fd`, while connected,
/// is readable when `poll` has something.
pub fn Subscription(comptime T: type, comptime path: []const u8, comptime service: []const u8, comptime topic: []const u8) type {
    return struct {
        const Self = @This();

        client: ?Client = null,
        fd: ?linux.fd_t = null,

        pub fn deinit(s: *Self) void {
            if (s.client) |*c| c.deinit();
            s.client = null;
            s.fd = null;
        }

        /// Connects and subscribes if not already connected.
        pub fn connect(s: *Self) void {
            _ = s.connectTo(path);
        }

        pub fn connectTo(s: *Self, at: []const u8) ?linux.fd_t {
            if (s.fd) |fd| return fd;
            var c = Client.connect(std.heap.page_allocator, at, service) catch return null;
            _ = c.subscribe(topic) catch {
                c.deinit();
                return null;
            };
            s.client = c;
            s.fd = c.fd;
            return c.fd;
        }

        /// Reads what has come without blocking (connecting first if need
        /// be), returning the latest event's value if one came.
        pub fn poll(s: *Self) ?T {
            return s.pollFrom(path);
        }

        pub fn pollFrom(s: *Self, at: []const u8) ?T {
            _ = s.connectTo(at) orelse return null;
            const c = &s.client.?;
            var latest: ?T = null;
            while (true) {
                var pfd = [_]linux.pollfd{.{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 }};
                if (linux.poll(&pfd, 1, 0) == 0) break;
                c.ready() catch {
                    s.deinit();
                    break;
                };
                while (c.next() catch {
                    s.deinit();
                    return latest;
                }) |f| {
                    if (f.kind != .event or !std.mem.eql(u8, f.name, topic)) continue;
                    var scratch: [256]u8 = undefined;
                    var arena: std.heap.FixedBufferAllocator = .init(&scratch);
                    latest = f.as(T, arena.allocator()) catch continue;
                }
            }
            return latest;
        }
    };
}

// --- Tests -------------------------------------------------------------------

const testing = std.testing;

test "values encoded and decoded, as their types say" {
    const Mode = enum(u8) { off = 0, on = 1, auto = 7 };
    const Thing = union(enum) { none, count: u16, name: []const u8 };
    const Message = struct {
        flag: bool,
        small: u3,
        big: i64,
        ratio: f32,
        mode: Mode,
        maybe: ?u32,
        none: ?u32,
        name: []const u8,
        samples: []const i16,
        mac: [6]u8,
        things: []const Thing,
    };
    const m: Message = .{
        .flag = true,
        .small = 5,
        .big = -1234567890123,
        .ratio = 0.25,
        .mode = .auto,
        .maybe = 42,
        .none = null,
        .name = "USB Stick",
        .samples = &.{ -1, 0, 32767 },
        .mac = .{ 0xb8, 0x27, 0xeb, 1, 2, 3 },
        .things = &.{ .none, .{ .count = 9 }, .{ .name = "x y\nz" } },
    };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try encode(&out, testing.allocator, m);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const back = try decode(Message, out.items, arena.allocator());
    try testing.expectEqual(m.flag, back.flag);
    try testing.expectEqual(m.small, back.small);
    try testing.expectEqual(m.big, back.big);
    try testing.expectEqual(m.ratio, back.ratio);
    try testing.expectEqual(m.mode, back.mode);
    try testing.expectEqual(m.maybe, back.maybe);
    try testing.expectEqual(m.none, back.none);
    try testing.expectEqualStrings(m.name, back.name);
    try testing.expectEqualSlices(i16, m.samples, back.samples);
    try testing.expectEqual(m.mac, back.mac);
    try testing.expectEqual(@as(usize, 3), back.things.len);
    try testing.expectEqual(@as(u16, 9), back.things[1].count);
    try testing.expectEqualStrings("x y\nz", back.things[2].name);
    // Too short, or a value it cannot be.
    try testing.expectError(error.Truncated, decode(Message, out.items[0..5], arena.allocator()));
    try testing.expectError(error.Invalid, decode(Mode, &.{3}, arena.allocator()));
    try testing.expectError(error.Invalid, decode(bool, &.{2}, arena.allocator()));
}

test "a struct with fields added since: their defaults; bytes left over ignored" {
    const Old = struct { folder: []const u8 };
    const New = struct { folder: []const u8, force: bool = false, retries: u8 = 3 };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try encode(&out, testing.allocator, Old{ .folder = "a" });
    const newer = try decode(New, out.items, testing.allocator);
    try testing.expectEqualStrings("a", newer.folder);
    try testing.expectEqual(@as(u8, 3), newer.retries);
    out.clearRetainingCapacity();
    try encode(&out, testing.allocator, New{ .folder = "b", .force = true });
    try testing.expectEqualStrings("b", (try decode(Old, out.items, testing.allocator)).folder);
}

test "frames, whole and in parts; shown as text" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try appendFrame(&out, testing.allocator, .call, 7, "eject", struct { folder: []const u8 }{ .folder = "USB Stick" });
    try appendFrame(&out, testing.allocator, .event, 0, "drives", @as(u8, 2));
    for (0..out.items.len) |n| {
        if (n < out.items.len - 9) {
            // Not all there yet (but for the first frame, once it is).
            const got = try parseFrame(out.items[0..n]);
            if (got) |g| try testing.expect(g.len <= n);
        }
    }
    const first = (try parseFrame(out.items)).?;
    try testing.expectEqual(Kind.call, first.frame.kind);
    try testing.expectEqual(@as(u32, 7), first.frame.id);
    try testing.expectEqualStrings("eject", first.frame.name);
    var text_buf: [128]u8 = undefined;
    try testing.expectEqualStrings(".{ .folder = \"USB Stick\" }", format(struct { folder: []const u8 }, first.frame.payload, &text_buf));
    const second = (try parseFrame(out.items[first.len..])).?;
    try testing.expectEqualStrings("drives", second.frame.name);
    // Too long to be a frame.
    var bad: [8]u8 = @splat(0xff);
    try testing.expectError(error.Invalid, parseFrame(&bad));
}

test "a made-up frame length does not walk the frame search round and round" {
    // A length of its own (4), then one that would wrap back to the start.
    var bytes: [16]u8 = @splat(0);
    std.mem.writeInt(u32, bytes[0..4], 4, .little);
    std.mem.writeInt(u32, bytes[8..12], ~@as(u32, 0) - 11, .little);
    try std.testing.expectEqual(@as(usize, 8), lastFrameStart(&bytes));
}

test "the process a caller's program is read from is held, and seen to have gone" {
    // Ours, which is there: what /proc says of it is its own.
    const own: linux.fd_t = @intCast(sys.check(linux.pidfd_open(linux.getpid(), 0)) catch return error.SkipZigTest);
    defer sys.close(own);
    try std.testing.expect(Peer.stillThere(own));

    // One of its own that ends. Held from before it did, so there is a
    // handle on it either way; once it has been reaped its number is free
    // for another program, and the handle says so.
    const rc = linux.fork();
    try std.testing.expectEqual(.SUCCESS, linux.errno(rc));
    const pid: linux.pid_t = @intCast(rc);
    if (pid == 0) linux.exit(0);
    const child: linux.fd_t = @intCast(try sys.check(linux.pidfd_open(pid, 0)));
    defer sys.close(child);
    var status: i32 = 0;
    while (linux.errno(linux.wait4(pid, &status, 0, null)) == .INTR) {}
    try std.testing.expect(!Peer.stillThere(child));
}

test "a service and its clients: calls answered out of order, errors, events" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-ipc-test-{d}", .{linux.getpid()}, 0);
    var server = try Server.listen(testing.allocator, path, "test", 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    var client = try Client.connect(testing.allocator, path, "test");
    defer client.deinit();

    const Args = struct { n: u32 };
    var fds: [1 + Server.max_clients]linux.pollfd = undefined;
    const step = struct {
        fn f(s: *Server, f_: []linux.pollfd) void {
            const n = s.pollFds(f_);
            _ = linux.poll(f_.ptr, n, 100);
            s.ready(f_[0..n]);
        }
    }.f;
    step(&server, &fds);
    const first = try client.call("double", Args{ .n = 2 });
    const second = try client.call("double", Args{ .n = 20 });
    const third = try client.call("nonsense", {});
    try client.oneway("log", @as([]const u8, "hi"));
    _ = try client.subscribe("count");
    step(&server, &fds);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // The doubles kept to answer later (a frame lasts until the next is
    // taken: what it says is read as it is taken).
    var doubles: [2]struct { call: Server.Call, n: u32 } = undefined;
    var got: usize = 0;
    var pid: linux.pid_t = 0;
    while (server.next()) |c| {
        pid = c.peer.pid;
        if (std.mem.eql(u8, c.frame.name, "double")) {
            doubles[got] = .{ .call = c, .n = (try c.frame.as(Args, arena.allocator())).n };
            got += 1;
        }
        if (std.mem.eql(u8, c.frame.name, "nonsense")) server.fail(c, "unknown_method", "no such method");
        if (std.mem.eql(u8, c.frame.name, "log")) try testing.expectEqual(Kind.oneway, c.frame.kind);
    }
    // (The subscription is the server's own.)
    try testing.expectEqual(@as(usize, 2), got);
    try testing.expectEqual(@as(u32, 20), doubles[1].n);
    // Answered in the other order.
    server.reply(doubles[1].call, doubles[1].n * 2);
    server.reply(doubles[0].call, doubles[0].n * 2);
    try testing.expectEqual(second, doubles[1].call.frame.id);
    server.publish("count", @as(u8, 5));
    server.publish("other", @as(u8, 9));
    // The peer is this process.
    try testing.expectEqual(linux.getpid(), pid);

    var pfd = [_]linux.pollfd{.{ .fd = client.fd, .events = linux.POLL.IN, .revents = 0 }};
    _ = linux.poll(&pfd, 1, 100);
    try client.ready();
    var seen: [6]struct { kind: Kind, id: u32 } = undefined;
    var n: usize = 0;
    var event_value: ?u8 = null;
    while (try client.next()) |f| {
        seen[n] = .{ .kind = f.kind, .id = f.id };
        n += 1;
        if (f.kind == .event) event_value = try f.as(u8, arena.allocator());
        if (f.kind == .@"error") try testing.expectEqualStrings("unknown_method", (try f.as(Error, arena.allocator())).code);
    }
    try testing.expect(client.greeted);
    // The error, the subscription's reply, then 40 before 4, and the event.
    try testing.expectEqual(@as(usize, 5), n);
    try testing.expectEqual(Kind.@"error", seen[0].kind);
    try testing.expectEqual(third, seen[0].id);
    try testing.expectEqual(second, seen[2].id);
    try testing.expectEqual(first, seen[3].id);
    try testing.expectEqual(@as(?u8, 5), event_value);
}

test "descriptors sent with frames: each its frame's, and closed if not read" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-ipc-fd-test-{d}", .{linux.getpid()}, 0);
    var server = try Server.listen(testing.allocator, path, "test", 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    var client = try Client.connect(testing.allocator, path, "test");
    defer client.deinit();
    var fds: [1 + Server.max_clients]linux.pollfd = undefined;
    const n = server.pollFds(&fds);
    _ = linux.poll(&fds, n, 100);
    server.ready(fds[0..n]);
    _ = try client.subscribe("pipes");
    _ = linux.poll(&fds, server.pollFds(&fds), 100);
    server.ready(fds[0..n]);
    try testing.expect(server.next() == null);

    // Two pipes: the first's write end ignored by the client, the
    // second's used.
    const Pipe = struct { fd: Fd, label: []const u8 };
    var a: [2]linux.fd_t = undefined;
    var b: [2]linux.fd_t = undefined;
    _ = try sys.check(linux.pipe2(&a, .{ .CLOEXEC = true, .NONBLOCK = true }));
    _ = try sys.check(linux.pipe2(&b, .{ .CLOEXEC = true, .NONBLOCK = true }));
    defer for ([_]linux.fd_t{ a[0], b[0] }) |fd| sys.close(fd);
    server.publish("pipes", Pipe{ .fd = .{ .fd = a[1] }, .label = "a" });
    server.publish("pipes", @as(u8, 7));
    server.publish("pipes", Pipe{ .fd = .{ .fd = b[1] }, .label = "b" });
    sys.close(a[1]);
    sys.close(b[1]);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var got: ?linux.fd_t = null;
    var events: usize = 0;
    while (got == null) {
        var pfd = [_]linux.pollfd{.{ .fd = client.fd, .events = linux.POLL.IN, .revents = 0 }};
        try testing.expect(linux.poll(&pfd, 1, 1000) == 1);
        try client.ready();
        while (try client.next()) |f| {
            if (f.kind != .event) continue;
            events += 1;
            if (events == 2) try testing.expectEqual(@as(usize, 0), f.fds.len);
            if (events != 3) continue;
            try testing.expectEqual(@as(usize, 1), f.fds.len);
            const p = try f.as(Pipe, arena.allocator());
            try testing.expectEqualStrings("b", p.label);
            got = p.fd.fd;
            // Read once only.
            try testing.expectError(error.Invalid, f.as(Pipe, arena.allocator()));
        }
    }
    _ = linux.write(got.?, "hi", 2);
    sys.close(got.?);
    var buf: [4]u8 = undefined;
    try testing.expectEqual(@as(usize, 2), linux.read(b[0], &buf, buf.len));
    try testing.expectEqualStrings("hi", buf[0..2]);
    // The first, not read from its frame, was closed: its pipe has ended.
    try testing.expectEqual(@as(usize, 0), linux.read(a[0], &buf, buf.len));
}
