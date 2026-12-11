//! The network manager: the one process that configures the network, wired
//! and Wi-Fi, without holding up boot.
//!
//! Init forks it early. It runs
//! as the Dazzle user and keeps only the capabilities this needs:
//! changing interfaces, routes and Wi-Fi (CAP_NET_ADMIN), packet sockets and
//! tying sockets to an interface (CAP_NET_RAW, for EAPOL and DHCP) and the
//! DHCP client port (CAP_NET_BIND_SERVICE).
//!
//! Ethernet: it looks for a wired adapter (a USB one can be plugged in at
//! any time), brings it up and gives it an address: by DHCP (the client
//! runs in a child process, see `ipv4.runDhcp`, and waits for the link and
//! renews the lease itself), or a static one chosen in the settings app.
//! Wi-Fi: see wifi.zig.
//!
//! It listens on /os/sockets/network (see `sys.network` for the
//! protocol) and answers only the setup app, the settings app, and the
//! shell (for the dock's status icon): the program the connecting process
//! runs must be /os/shell/dazzle-setup, /os/shell/dazzle-settings, or
//! /os/shell/dazzle-shell. Every app runs as the same user, so the
//! socket's permissions alone could not tell them apart. Network settings
//! and saved Wi-Fi credentials are persisted in `/data/system/network` and
//! restored across reboots.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const ipv4 = @import("ipv4.zig");
const wifi = @import("wifi.zig");

const proto = sys.network;
const print = sys.print;

/// How often to look for a wired adapter, and whether it is still there.
const look_ns = 2 * std.time.ns_per_s;

pub fn start() ?linux.pid_t {
    const rc = linux.fork();
    switch (linux.errno(rc)) {
        .SUCCESS => if (rc != 0) return @intCast(rc),
        else => |e| {
            print(sys.log_error ++ "dazzle: network: fork failed ({s})\n", .{@tagName(e)});
            return null;
        },
    }
    // And setting the clock, from the network's time (netconf.zig), plus
    // reading and writing /data/system/network.
    sys.dropPrivilegesKeeping(&.{ .net_admin, .net_raw, .net_bind_service, .sys_time, .dac_override, .chown }) catch |err| {
        print(sys.log_warning ++ "dazzle: network: cannot drop privileges ({s})\n", .{@errorName(err)});
        linux.exit(1);
    };
    sys.ignoreBrokenPipes();
    run() catch |err| print("dazzle: network: {s}\n", .{@errorName(err)});
    linux.exit(1);
}

/// A wired adapter, and how it gets its address.
const Slot = struct {
    ifc: ipv4.Interface,
    addressing: proto.Addressing = .dhcp,
    dhcp_pid: ?linux.pid_t = null,

    /// Gives the adapter its address as chosen.
    fn apply(s: *Slot, named: bool) void {
        const i = &s.ifc;
        _ = ipv4.bringUp(i.name());
        switch (s.addressing) {
            .static => |st| ipv4.setStatic(i.name(), st.address, st.prefix, st.gateway) catch |err| {
                print(sys.log_warning ++ "dazzle: network: cannot set {s}'s address ({s})\n", .{ i.name(), @errorName(err) });
            },
            .dhcp => if (named) {
                const rc = linux.fork();
                if (linux.errno(rc) != .SUCCESS) return print(sys.log_warning ++ "dazzle: network: cannot start DHCP on {s}\n", .{i.name()});
                if (rc == 0) ipv4.runDhcp(i.name());
                s.dhcp_pid = @intCast(rc);
            },
        }
    }

    fn stopDhcp(s: *Slot) void {
        const pid = s.dhcp_pid orelse return;
        _ = linux.kill(pid, .TERM);
        var status: u32 = 0;
        _ = linux.wait4(pid, @ptrCast(&status), 0, null);
        s.dhcp_pid = null;
    }
};

/// The wired adapters, and how each gets its address.
const Ethernet = struct {
    slots: [proto.max_adapters]?Slot = @splat(null),
    default_addressing: proto.Addressing = .dhcp,
    hostname: sys.system.Hostname = .{},
    looked_ns: u64 = 0,
    said_waiting: bool = false,

    /// Whether DHCP may start: once the computer has been named (setup
    /// names it on the first start, so the router learns its name), or at
    /// once if the kernel's command line has the log server or remote
    /// control on (for trying a board whose screen does not work yet:
    /// they need the network from the start). Named later, DHCP starts
    /// again with the name.
    fn dhcpAllowed(e: *const Ethernet) bool {
        return e.hostname.len > 0 or sys.system.logServerForced() or sys.remote.forced() != null;
    }

    /// Finds wired adapters, or notices any that have gone. DHCP starts
    /// as `dhcpAllowed` says.
    fn look(e: *Ethernet, now: u64, cfg: *const proto.Config) void {
        if (ipv4.hostname()) |h| if (!std.mem.eql(u8, e.hostname.slice(), h.slice())) {
            e.hostname = h;
            for (&e.slots) |*slot| if (slot.*) |*s| if (s.addressing == .dhcp) {
                s.stopDhcp();
                s.apply(true);
            };
        };
        if (now -| e.looked_ns < look_ns) return;
        e.looked_ns = now;
        for (&e.slots) |*slot| if (slot.*) |*s| {
            if (!s.ifc.exists()) {
                print("dazzle: network: {s} removed\n", .{s.ifc.name()});
                s.stopDhcp();
                slot.* = null;
            }
        };
        var found: [proto.max_adapters]ipv4.Interface = undefined;
        const n = ipv4.findEthernetInterfaces(&found);
        if (n == 0) {
            if (!e.said_waiting) print("dazzle: network: waiting for an Ethernet adapter\n", .{});
            e.said_waiting = true;
            return;
        }
        e.said_waiting = false;
        for (found[0..n]) |i| {
            const known = for (e.slots) |slot| {
                if (slot) |s| if (std.mem.eql(u8, s.ifc.name(), i.name())) break true;
            } else false;
            if (known) continue;
            for (&e.slots) |*slot| if (slot.* == null) {
                print("dazzle: network: found {s} ({x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2})\n", .{
                    i.name(), i.mac[0], i.mac[1], i.mac[2], i.mac[3], i.mac[4], i.mac[5],
                });
                slot.* = .{ .ifc = i, .addressing = cfg.ethernetAddressingFor(i.name()) };
                slot.*.?.apply(e.dhcpAllowed());
                break;
            };
        }
    }

    /// Chooses how `req.adapter()` (or the first wired adapter) gets its address.
    fn set(e: *Ethernet, req: proto.EthernetRequest) void {
        const name = req.adapter();
        var matched = false;
        for (&e.slots) |*slot| if (slot.*) |*s| {
            if (name.len == 0 or std.mem.eql(u8, s.ifc.name(), name)) {
                s.addressing = req.addressing;
                // From a static address, or to a new one: the old goes first
                // (DHCP may give another).
                s.stopDhcp();
                ipv4.removeAddress(s.ifc.name());
                s.apply(e.dhcpAllowed());
                matched = true;
                if (name.len == 0) break;
            }
        };
        if (!matched) e.default_addressing = req.addressing;
    }

    fn fill(e: *const Ethernet, r: *proto.Report) void {
        r.ethernet = .{ .addressing = e.default_addressing };
        r.ethernet_len = 0;
        for (e.slots) |slot| if (slot) |*s| {
            var a: proto.Adapter = .{ .mac = s.ifc.mac, .up = s.ifc.carrier() };
            if (a.up) a.speed = s.ifc.speed();
            a.setName(s.ifc.name());
            r.addEthernet(.{
                .adapter = a,
                .addressing = s.addressing,
                // With the cable out, DHCP keeps the address for when it
                // is back, but it is not in use: none is reported.
                .address = if (a.up) ipv4.interfaceAddress(s.ifc.name()) else null,
            });
        };
    }
};

fn loadConfig() proto.Config {
    var buf: [4096]u8 = undefined;
    const text = sys.readFile(proto.settings_file, &buf) orelse return .{};
    return proto.Config.parse(text);
}

fn saveConfig(cfg: *const proto.Config) bool {
    if (linux.errno(linux.access(sys.system.config_dir, linux.F_OK)) != .SUCCESS) return false;
    var buf: [4096]u8 = undefined;
    const data = cfg.write(&buf);
    const fd = sys.open(proto.settings_file, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }) catch |err| {
        print(sys.log_warning ++ "dazzle: network: cannot write {s}: {s}\n", .{ proto.settings_file, @errorName(err) });
        return false;
    };
    defer sys.close(fd);
    _ = linux.write(fd, data.ptr, data.len);
    _ = linux.fsync(fd);
    // Mode first, before handing ownership to root.
    _ = linux.fchmod(fd, 0o600);
    _ = linux.fchown(fd, 0, 0);
    return true;
}

fn networkReady() bool {
    var buf: [64]u8 = undefined;
    const text = sys.readFile("/etc/resolv.conf", &buf) orelse return false;
    return std.mem.trim(u8, text, " \t\n").len > 0;
}

fn run() !void {
    // Loopback first: some programs talk to themselves over it.
    ipv4.setStatic("lo", .{ 127, 0, 0, 1 }, 8, null) catch {};
    // Let unprivileged apps open SOCK_DGRAM IPPROTO_ICMP sockets for ping.
    if (sys.open("/proc/sys/net/ipv4/ping_group_range", .{ .ACCMODE = .WRONLY, .TRUNC = true, .CLOEXEC = true })) |fd| {
        const range = "0 2147483647\n";
        _ = linux.write(fd, range.ptr, range.len);
        sys.close(fd);
    } else |_| {}

    var server: sys.ipc.Server = try .listen(std.heap.page_allocator, proto.socket_path, proto.service, 0o600);
    defer server.deinit();
    const rtnl: ?linux.fd_t = blk: {
        const fd: linux.fd_t = @intCast(sys.check(linux.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, linux.NETLINK.ROUTE)) catch break :blk null);
        // RTMGRP_LINK (1) | RTMGRP_IPV4_IFADDR (0x10) | RTMGRP_IPV4_ROUTE (0x40)
        var addr: linux.sockaddr.nl = .{ .pid = 0, .groups = 0x51 };
        _ = sys.check(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.nl))) catch {
            sys.close(fd);
            break :blk null;
        };
        break :blk fd;
    };
    var config = loadConfig();
    var config_dirty = false;
    var ethernet: Ethernet = .{ .default_addressing = config.ethernet_default };
    var w: wifi.Manager = .{};
    w.loadConfig(&config, sys.nowNs());
    // What each topic last published was, and whom it told.
    var status: Topic = .{ .name = "status", .private = true };
    var online: Topic = .{ .name = "connected", .private = false };
    while (true) {
        const now = sys.nowNs();
        if (config_dirty) config_dirty = !saveConfig(&config);
        ethernet.look(now, &config);
        w.look(now);

        var fds: [4 + 1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
        fds[0] = .{ .fd = w.eventFd(), .events = linux.POLL.IN, .revents = 0 };
        fds[1] = .{ .fd = w.eapolFd(), .events = linux.POLL.IN, .revents = 0 };
        fds[2] = .{ .fd = w.dhcpFd(), .events = linux.POLL.IN, .revents = 0 };
        fds[3] = .{ .fd = rtnl orelse -1, .events = linux.POLL.IN, .revents = 0 };
        const n_server = server.pollFds(fds[4..]);
        _ = linux.poll(&fds, 4 + n_server, 1000);
        const t = sys.nowNs();

        if (fds[3].revents != 0) if (rtnl) |rfd| {
            var nl_buf: [1024]u8 = undefined;
            while (linux.errno(linux.recvfrom(rfd, &nl_buf, nl_buf.len, 0, null, null)) == .SUCCESS) {}
            ethernet.looked_ns = 0;
            ethernet.look(t, &config);
        };
        w.events(t);
        w.eapol();
        w.dhcp();
        w.tick(t);
        server.ready(fds[4..][0..n_server]);
        while (server.next()) |call| {
            if (!isAllowedProgram(call.peer.program())) {
                print("dazzle: network: refused {s} (pid {d})\n", .{ call.peer.program(), call.peer.pid });
                server.fail(call, "denied", "");
                continue;
            }
            var scratch: [64]u8 = undefined;
            var fba: std.heap.FixedBufferAllocator = .init(&scratch);
            const req = request(call.frame, fba.allocator()) orelse {
                server.fail(call, "bad_arguments", call.frame.name);
                continue;
            };
            ethernet.look(t, &config);
            switch (req) {
                .status => {},
                .ethernet => |er| ethernet.set(er),
                .wifi => |wr| w.handle(wr, t),
            }
            if (config.apply(req)) config_dirty = !saveConfig(&config);
            server.reply(call, report(&ethernet, &w));
        }
        const r = report(&ethernet, &w);
        status.publish(&server, r);
        online.publish(&server, r.connected());
    }
}

/// How the network is now.
fn report(ethernet: *Ethernet, w: *wifi.Manager) proto.Report {
    var r: proto.Report = .{ .ready = networkReady() };
    ethernet.fill(&r);
    w.fill(&r);
    return r;
}

/// A topic subscribers are told: its value each time it changes, and as it
/// is when they subscribe. A private one is told only the programs the
/// manager answers (anyone may subscribe, but hears nothing).
const Topic = struct {
    name: []const u8,
    private: bool,
    /// The value last published, encoded (to see when it changes).
    last: std.ArrayList(u8) = .empty,
    /// The client each slot last told (a new one is told it).
    told: [sys.ipc.Server.max_clients]?u32 = @splat(null),

    fn publish(t: *Topic, server: *sys.ipc.Server, value: anytype) void {
        const gpa = std.heap.page_allocator;
        var now: std.ArrayList(u8) = .empty;
        defer now.deinit(gpa);
        sys.ipc.encode(&now, gpa, value) catch return;
        const changed = !std.mem.eql(u8, now.items, t.last.items);
        if (changed) {
            t.last.clearRetainingCapacity();
            t.last.appendSlice(gpa, now.items) catch {};
        }
        for (&t.told, 0..) |*told, i| {
            if (!server.subscribed(i, t.name) or !t.mayHear(server, i)) continue;
            if (!changed and told.* == server.serial(i)) continue;
            server.eventTo(i, t.name, value);
            told.* = server.serial(i);
        }
    }

    fn mayHear(t: *const Topic, server: *const sys.ipc.Server, client: usize) bool {
        if (!t.private) return true;
        const p = server.peer(client) orelse return false;
        return isAllowedProgram(p.program());
    }
};

/// The request a call makes, if it is one (and a right one).
fn request(frame: sys.ipc.Frame, arena: std.mem.Allocator) ?proto.Request {
    const tag = std.meta.stringToEnum(std.meta.Tag(proto.Request), frame.name) orelse return null;
    const req = switch (tag) {
        inline else => |t| @unionInit(proto.Request, @tagName(t), frame.as(@FieldType(proto.Request, @tagName(t)), arena) catch return null),
    };
    return if (req.valid()) req else null;
}

pub fn isAllowedProgram(exe: []const u8) bool {
    return std.mem.eql(u8, exe, proto.allowed_program) or std.mem.eql(u8, exe, proto.setup_program) or std.mem.eql(u8, exe, proto.shell_program);
}

test "only the setup, settings and shell programs are answered" {
    try std.testing.expect(isAllowedProgram("/os/shell/dazzle-settings"));
    try std.testing.expect(isAllowedProgram("/os/shell/dazzle-setup"));
    try std.testing.expect(isAllowedProgram("/os/shell/dazzle-shell"));
    try std.testing.expect(!isAllowedProgram("/apps/dazzle-demo/dazzle-demo"));
    try std.testing.expect(!isAllowedProgram("/os/shell/dazzle-settings (deleted)"));
    try std.testing.expect(!isAllowedProgram("/tmp/dazzle-settings"));
}

test "calls are requests, if they are right ones" {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(std.testing.allocator);
    const req = proto.connectRequest("Home", "correct horse");
    try sys.ipc.encode(&bytes, std.testing.allocator, req.wifi);
    var scratch: [64]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
    const frame: sys.ipc.Frame = .{ .kind = .call, .id = 1, .name = "wifi", .payload = bytes.items };
    try std.testing.expectEqualDeep(req, request(frame, fba.allocator()).?);
    try std.testing.expect(request(.{ .kind = .call, .id = 1, .name = "status", .payload = "" }, fba.allocator()).? == .status);
    try std.testing.expect(request(.{ .kind = .call, .id = 1, .name = "subscribe", .payload = "" }, fba.allocator()) == null);
    try std.testing.expect(request(.{ .kind = .call, .id = 1, .name = "wifi", .payload = bytes.items[0..5] }, fba.allocator()) == null);
}

test "anyone hears whether the network is connected, but only the programs answered its status" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-network-test-{d}", .{linux.getpid()}, 0);
    var server: sys.ipc.Server = try .listen(std.testing.allocator, path, proto.service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    // This (test) program is not one the manager answers.
    var online: proto.Connected = .{};
    defer online.deinit();
    var status: proto.Subscription = .{};
    defer status.deinit();
    try std.testing.expect(online.connectTo(path) != null);
    try std.testing.expect(status.connectTo(path) != null);
    var online_topic: Topic = .{ .name = "connected", .private = false };
    defer online_topic.last.deinit(std.heap.page_allocator);
    var status_topic: Topic = .{ .name = "status", .private = true };
    defer status_topic.last.deinit(std.heap.page_allocator);
    var fds: [1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
    const step = struct {
        fn f(s: *sys.ipc.Server, f_: []linux.pollfd) void {
            const n = s.pollFds(f_);
            _ = linux.poll(f_.ptr, n, 100);
            s.ready(f_[0..n]);
            while (s.next()) |_| {}
        }
    }.f;
    step(&server, &fds);
    step(&server, &fds);
    var r: proto.Report = .{ .ready = true };
    r.addEthernet(.{ .address = .{ 192, 168, 1, 9 } });
    status_topic.publish(&server, r);
    online_topic.publish(&server, r.connected());
    var pfd = [_]linux.pollfd{.{ .fd = online.fd.?, .events = linux.POLL.IN, .revents = 0 }};
    _ = linux.poll(&pfd, 1, 100);
    try std.testing.expectEqual(@as(?bool, true), online.pollFrom(path));
    try std.testing.expect(status.pollFrom(path) == null);
    // Disconnected: told again.
    online_topic.publish(&server, false);
    _ = linux.poll(&pfd, 1, 100);
    try std.testing.expectEqual(@as(?bool, false), online.pollFrom(path));
}

test {
    _ = ipv4;
    _ = wifi;
}
