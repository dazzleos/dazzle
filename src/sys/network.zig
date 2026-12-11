//! The network manager's protocol. Init runs the manager
//! (src/init/network.zig), the one process that configures the network
//! (Ethernet and Wi-Fi: that needs CAP_NET_ADMIN); it listens on a socket,
//! /os/sockets/network, and answers only the setup app, the settings app,
//! and the shell, checked by the program the connecting process runs. Any
//! program may follow whether the network is connected (`Connected`).
//!
//! The protocol is `sys.ipc`'s, service "network". Each request
//! (`Request`) is a call named after it ("status", "ethernet" or "wifi"),
//! its payload the arguments, answered with the `Report` after it; a client
//! may subscribe to "status", the `Report` each time it changes; any
//! client to "connected", `Report.connected` each time it changes. Requests
//! are made by `scanRequest`, `connectRequest`, `ethernetRequest` and the
//! like:
//!
//!     status
//!     ethernet(EthernetRequest)  how a wired adapter gets its address
//!     wifi(WifiRequest)          scan; the Wi-Fi client's address; connect
//!                                to a network; start a hotspot; disconnect
//!
//! "status" only reports; a Wi-Fi scan also scans for networks if the last
//! scan is old. The report has each wired adapter, how it gets its
//! address, whether a cable is plugged in (and the link's speed) and its
//! address; the Wi-Fi adapters, how the Wi-Fi client gets its address,
//! whether a scan is under way, the networks scanned (strongest first,
//! with any saved passphrase), the state of joining a network, and the
//! hotspot's (and its clients). Persistent settings and saved Wi-Fi
//! credentials are stored in `/data/system/network`. A client the manager
//! does not serve fails "denied"; a request that is not right,
//! "bad_arguments".

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys.zig");

/// The manager's socket.
pub const socket_path = "/os/sockets/network";

/// Where persistent network settings are stored on `/data`.
pub const settings_file = "/data/system/network";

/// The programs the manager answers.
pub const allowed_program = "/os/shell/dazzle-settings";
pub const setup_program = "/os/shell/dazzle-setup";
pub const shell_program = "/os/shell/dazzle-shell";

pub const max_networks = 24;
pub const max_adapters = 4;
pub const max_ssid = 32;

pub const Security = enum {
    open,
    wep,
    wpa,
    wpa2,
    wpa3,
    enterprise,

    pub fn label(s: Security) []const u8 {
        return switch (s) {
            .open => "Open",
            .wep => "WEP",
            .wpa => "WPA",
            .wpa2 => "WPA2",
            .wpa3 => "WPA3",
            .enterprise => "Enterprise",
        };
    }
};

pub const Network = struct {
    ssid_buf: [32]u8 = @splat(0),
    ssid_len: u8 = 0,
    pass_buf: [63]u8 = @splat(0),
    pass_len: u8 = 0,
    /// Hundredths of dBm.
    signal_mbm: i32 = 0,
    freq_mhz: u32 = 0,
    security: Security = .open,

    pub fn ssid(n: *const Network) []const u8 {
        return n.ssid_buf[0..n.ssid_len];
    }

    pub fn setSsid(n: *Network, s: []const u8) void {
        n.ssid_len = @intCast(@min(s.len, n.ssid_buf.len));
        @memcpy(n.ssid_buf[0..n.ssid_len], s[0..n.ssid_len]);
    }

    pub fn passphrase(n: *const Network) []const u8 {
        return n.pass_buf[0..n.pass_len];
    }

    pub fn setPassphrase(n: *Network, p: []const u8) void {
        n.pass_len = @intCast(@min(p.len, n.pass_buf.len));
        @memcpy(n.pass_buf[0..n.pass_len], p[0..n.pass_len]);
    }

    pub fn dbm(n: *const Network) i32 {
        return @divTrunc(n.signal_mbm, 100);
    }

    /// "2.4 GHz", "5 GHz" or "6 GHz".
    pub fn band(n: *const Network) []const u8 {
        return if (n.freq_mhz >= 5925) "6 GHz" else if (n.freq_mhz >= 4900) "5 GHz" else "2.4 GHz";
    }

    /// Signal strength as 0 to 4 bars: -50 dBm or better is full.
    pub fn bars(n: *const Network) u8 {
        const d = n.dbm();
        return if (d >= -55) 4 else if (d >= -67) 3 else if (d >= -75) 2 else if (d >= -85) 1 else 0;
    }
};

pub const ConnectionState = enum {
    idle,
    /// Associating with the access point.
    connecting,
    /// The 4-way handshake.
    authenticating,
    /// Asking DHCP for an address.
    addressing,
    connected,
    failed,

    /// Past the handshake.
    pub fn joined(s: ConnectionState) bool {
        return s == .addressing or s == .connected;
    }

    pub fn label(s: ConnectionState) []const u8 {
        return switch (s) {
            .idle => "Not connected",
            .connecting => "Connecting",
            .authenticating => "Checking the password",
            .addressing => "Getting an address",
            .connected => "Connected",
            .failed => "Could not connect",
        };
    }
};

pub const Failure = enum {
    none,
    not_found,
    unsupported,
    bad_passphrase,
    wrong_password,
    rejected,
    timeout,
    lost,

    pub fn label(f: Failure) []const u8 {
        return switch (f) {
            .none => "",
            .not_found => "the network is out of range",
            .unsupported => "its security is not supported yet (only open, WPA2 and WPA3 networks are)",
            .bad_passphrase => "a password has 8 to 63 characters",
            .wrong_password => "wrong password",
            .rejected => "the network refused",
            .timeout => "no answer",
            .lost => "the connection was lost; trying again",
        };
    }
};

pub const Connection = struct {
    state: ConnectionState = .idle,
    failure: Failure = .none,
    ssid_buf: [32]u8 = @splat(0),
    ssid_len: u8 = 0,
    address: ?[4]u8 = null,
    prefix: u6 = 24,
    addressing: Addressing = .dhcp,
    adapter_buf: [16]u8 = @splat(0),
    adapter_len: u8 = 0,

    pub fn ssid(c: *const Connection) []const u8 {
        return c.ssid_buf[0..c.ssid_len];
    }

    pub fn setSsid(c: *Connection, s: []const u8) void {
        c.ssid_len = @intCast(@min(s.len, c.ssid_buf.len));
        @memcpy(c.ssid_buf[0..c.ssid_len], s[0..c.ssid_len]);
    }

    pub fn adapter(c: *const Connection) []const u8 {
        return c.adapter_buf[0..c.adapter_len];
    }

    pub fn setAdapter(c: *Connection, name: []const u8) void {
        c.adapter_len = @intCast(@min(name.len, c.adapter_buf.len));
        @memcpy(c.adapter_buf[0..c.adapter_len], name[0..c.adapter_len]);
    }
};

pub const HotspotState = enum {
    off,
    active,
    failed,
};

pub const max_hotspot_clients = 8;

pub const HotspotClient = struct {
    mac: [6]u8 = @splat(0),
    address: ?[4]u8 = null,
    name_buf: [32]u8 = @splat(0),
    name_len: u8 = 0,

    pub fn name(c: *const HotspotClient) []const u8 {
        return c.name_buf[0..c.name_len];
    }

    pub fn setName(c: *HotspotClient, s: []const u8) void {
        c.name_len = @intCast(@min(s.len, c.name_buf.len));
        @memcpy(c.name_buf[0..c.name_len], s[0..c.name_len]);
    }
};

pub const HotspotNetwork = struct {
    address: Ip4 = .{ 192, 168, 4, 0 },
    prefix: u6 = 24,
    host_ip: ?Ip4 = null,

    pub const default: HotspotNetwork = .{};

    pub fn parse(cidr: []const u8) ?HotspotNetwork {
        const slash = std.mem.indexOfScalar(u8, cidr, '/') orelse return null;
        const ip = parseIp4(cidr[0..slash]) orelse return null;
        const prefix = std.fmt.parseInt(u6, cidr[slash + 1 ..], 10) catch return null;
        if (prefix < 8 or prefix > 26) return null;
        const mask = maskBits(prefix);
        const addr_u32 = std.mem.readInt(u32, &ip, .big);
        const host = addr_u32 & ~mask;
        if (host != 0 and host != 1) return null;
        var net_ip: Ip4 = undefined;
        std.mem.writeInt(u32, &net_ip, addr_u32 & mask, .big);
        if (net_ip[0] == 0 or net_ip[0] >= 224) return null;
        return .{ .address = net_ip, .prefix = prefix };
    }

    pub fn parseHost(cidr: []const u8) ?HotspotNetwork {
        const slash = std.mem.indexOfScalar(u8, cidr, '/') orelse return null;
        const ip = parseIp4(cidr[0..slash]) orelse return null;
        const prefix = std.fmt.parseInt(u6, cidr[slash + 1 ..], 10) catch return null;
        if (prefix < 8 or prefix > 26) return null;
        const mask = maskBits(prefix);
        const addr_u32 = std.mem.readInt(u32, &ip, .big);
        const host = addr_u32 & ~mask;
        if (host == 0 or host == ~mask) return null;
        var net_ip: Ip4 = undefined;
        std.mem.writeInt(u32, &net_ip, addr_u32 & mask, .big);
        if (net_ip[0] == 0 or net_ip[0] >= 224) return null;
        return .{
            .address = net_ip,
            .prefix = prefix,
            .host_ip = if (host == 1) null else ip,
        };
    }

    /// Whether it is one `parse` or `parseHost` would make.
    pub fn valid(n: HotspotNetwork) bool {
        if (n.prefix < 8 or n.prefix > 26) return false;
        const a = std.mem.readInt(u32, &n.address, .big);
        if (a & ~maskBits(n.prefix) != 0 or n.address[0] == 0 or n.address[0] >= 224) return false;
        return if (n.host_ip) |hip| n.validHostIp(hip) else true;
    }

    pub fn validHostIp(n: HotspotNetwork, ip: Ip4) bool {
        const mask = maskBits(n.prefix);
        const net_u32 = std.mem.readInt(u32, &n.address, .big) & mask;
        const ip_u32 = std.mem.readInt(u32, &ip, .big);
        if ((ip_u32 & mask) != net_u32) return false;
        const host = ip_u32 & ~mask;
        return host != 0 and host != ~mask;
    }

    pub fn maskBits(prefix: u6) u32 {
        return if (prefix == 0) 0 else @as(u32, std.math.maxInt(u32)) << @intCast(32 - @as(u6, prefix));
    }

    pub fn subnetMask(n: HotspotNetwork) Ip4 {
        var m: Ip4 = undefined;
        std.mem.writeInt(u32, &m, maskBits(n.prefix), .big);
        return m;
    }

    pub fn defaultServerIp(n: HotspotNetwork) Ip4 {
        const net_u32 = std.mem.readInt(u32, &n.address, .big) & maskBits(n.prefix);
        var out: Ip4 = undefined;
        std.mem.writeInt(u32, &out, net_u32 | 1, .big);
        return out;
    }

    pub fn serverIp(n: HotspotNetwork) Ip4 {
        if (n.host_ip) |hip| if (n.validHostIp(hip)) return hip;
        return n.defaultServerIp();
    }

    pub fn format(n: HotspotNetwork, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const a = n.address;
        try w.print("{d}.{d}.{d}.{d}/{d}", .{ a[0], a[1], a[2], a[3], n.prefix });
    }
};

pub const Hotspot = struct {
    state: HotspotState = .off,
    failure: Failure = .none,
    ssid_buf: [32]u8 = @splat(0),
    ssid_len: u8 = 0,
    pass_buf: [63]u8 = @splat(0),
    pass_len: u8 = 0,
    address: ?[4]u8 = null,
    prefix: u6 = 24,
    upstream_buf: [16]u8 = @splat(0),
    upstream_len: u8 = 0,
    adapter_buf: [16]u8 = @splat(0),
    adapter_len: u8 = 0,
    clients: [max_hotspot_clients]HotspotClient = @splat(.{}),
    client_len: usize = 0,

    pub fn upstream(h: *const Hotspot) []const u8 {
        return h.upstream_buf[0..h.upstream_len];
    }

    pub fn setUpstream(h: *Hotspot, name: []const u8) void {
        h.upstream_len = @intCast(@min(name.len, h.upstream_buf.len));
        @memcpy(h.upstream_buf[0..h.upstream_len], name[0..h.upstream_len]);
    }

    pub fn network(h: *const Hotspot) HotspotNetwork {
        const ip = h.address orelse return .{};
        const p: u6 = if (h.prefix >= 8 and h.prefix <= 26) h.prefix else 24;
        const mask = HotspotNetwork.maskBits(p);
        const addr_u32 = std.mem.readInt(u32, &ip, .big);
        var net_ip: Ip4 = undefined;
        std.mem.writeInt(u32, &net_ip, addr_u32 & mask, .big);
        var hn: HotspotNetwork = .{ .address = net_ip, .prefix = p };
        if (!std.mem.eql(u8, &ip, &hn.defaultServerIp())) hn.host_ip = ip;
        return hn;
    }

    pub fn ssid(h: *const Hotspot) []const u8 {
        return h.ssid_buf[0..h.ssid_len];
    }

    pub fn setSsid(h: *Hotspot, s: []const u8) void {
        h.ssid_len = @intCast(@min(s.len, h.ssid_buf.len));
        @memcpy(h.ssid_buf[0..h.ssid_len], s[0..h.ssid_len]);
    }

    pub fn passphrase(h: *const Hotspot) []const u8 {
        return h.pass_buf[0..h.pass_len];
    }

    pub fn setPassphrase(h: *Hotspot, p: []const u8) void {
        h.pass_len = @intCast(@min(p.len, h.pass_buf.len));
        @memcpy(h.pass_buf[0..h.pass_len], p[0..h.pass_len]);
    }

    pub fn adapter(h: *const Hotspot) []const u8 {
        return h.adapter_buf[0..h.adapter_len];
    }

    pub fn setAdapter(h: *Hotspot, name: []const u8) void {
        h.adapter_len = @intCast(@min(name.len, h.adapter_buf.len));
        @memcpy(h.adapter_buf[0..h.adapter_len], name[0..h.adapter_len]);
    }

    pub fn clientSlice(h: *const Hotspot) []const HotspotClient {
        return h.clients[0..h.client_len];
    }

    pub fn addClient(h: *Hotspot, c: HotspotClient) void {
        for (h.clients[0..h.client_len]) |*existing| {
            if (std.mem.eql(u8, &existing.mac, &c.mac)) {
                if (c.address != null) existing.address = c.address;
                if (c.name_len > 0) existing.setName(c.name());
                return;
            }
        }
        if (h.client_len < max_hotspot_clients) {
            h.clients[h.client_len] = c;
            h.client_len += 1;
        }
    }

    pub fn removeClient(h: *Hotspot, mac: [6]u8) void {
        for (h.clients[0..h.client_len], 0..) |*existing, i| {
            if (std.mem.eql(u8, &existing.mac, &mac)) {
                std.mem.copyForwards(HotspotClient, h.clients[i .. h.client_len - 1], h.clients[i + 1 .. h.client_len]);
                h.client_len -= 1;
                return;
            }
        }
    }
};

/// `name` in `buf`, its length in `len` (cut to fit).
fn setName(buf: []u8, len: *u8, name: []const u8) void {
    len.* = @intCast(@min(name.len, buf.len));
    @memcpy(buf[0..len.*], name[0..len.*]);
}

/// A request to scan for Wi-Fi networks (on `adapter` if given).
pub fn scanRequest(adapter: []const u8) Request {
    var r: Request = .{ .wifi = .{ .scan = .{} } };
    setName(&r.wifi.scan.adapter_buf, &r.wifi.scan.adapter_len, adapter);
    return r;
}

/// A request to leave the Wi-Fi network (on `adapter` if given).
pub fn disconnectRequest(adapter: []const u8) Request {
    var r: Request = .{ .wifi = .{ .disconnect = .{} } };
    setName(&r.wifi.disconnect.adapter_buf, &r.wifi.disconnect.adapter_len, adapter);
    return r;
}

/// A request to join a network.
pub fn connectRequest(ssid: []const u8, passphrase: []const u8) Request {
    return connectAdapterRequest("", ssid, passphrase);
}

/// A request to join a network on `adapter` (or the default adapter when empty).
pub fn connectAdapterRequest(adapter: []const u8, ssid: []const u8, passphrase: []const u8) Request {
    return .{ .wifi = .{ .connect = WifiRequest.Connect.of(adapter, ssid, passphrase) } };
}

/// A request to start a Wi-Fi hotspot.
pub fn hotspotRequest(ssid: []const u8, passphrase: []const u8) Request {
    return hotspotAdapterRequest("", ssid, passphrase);
}

/// A request to start a Wi-Fi hotspot on `adapter` (or the default adapter when empty).
pub fn hotspotAdapterRequest(adapter: []const u8, ssid: []const u8, passphrase: []const u8) Request {
    return hotspotNetworkRequest(adapter, ssid, passphrase, .{});
}

/// A request to start a Wi-Fi hotspot with a chosen IPv4 network.
pub fn hotspotNetworkRequest(adapter: []const u8, ssid: []const u8, passphrase: []const u8, network: HotspotNetwork) Request {
    return hotspotFullRequest(adapter, ssid, passphrase, network, "");
}

/// A request to start a Wi-Fi hotspot with a chosen IPv4 network and upstream interface.
pub fn hotspotFullRequest(adapter: []const u8, ssid: []const u8, passphrase: []const u8, network: HotspotNetwork, upstream: []const u8) Request {
    var c = WifiRequest.Connect.of(adapter, ssid, passphrase);
    c.network = network;
    setName(&c.upstream_buf, &c.upstream_len, upstream);
    return .{ .wifi = .{ .hotspot = c } };
}

pub const Ip4 = [4]u8;

/// A fixed address for the wired adapter.
pub const Static = struct {
    address: Ip4,
    prefix: u6,
    gateway: ?Ip4 = null,

    /// Reads "192.168.1.50/24" and a gateway ("192.168.1.1", or "" or "-"
    /// for none). Null if either is not a valid address.
    pub fn parse(cidr: []const u8, gateway: []const u8) ?Static {
        const slash = std.mem.indexOfScalar(u8, cidr, '/') orelse return null;
        const address = parseIp4(cidr[0..slash]) orelse return null;
        const prefix = std.fmt.parseInt(u6, cidr[slash + 1 ..], 10) catch return null;
        if (prefix == 0 or prefix > 32) return null;
        const gw = std.mem.trim(u8, gateway, " ");
        if (gw.len == 0 or std.mem.eql(u8, gw, "-")) return .{ .address = address, .prefix = prefix };
        return .{ .address = address, .prefix = prefix, .gateway = parseIp4(gw) orelse return null };
    }

    pub fn valid(st: Static) bool {
        return st.prefix > 0 and st.prefix <= 32;
    }

    /// "192.168.1.50/24 192.168.1.1" (or "... -" without a gateway).
    pub fn format(st: Static, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const a = st.address;
        try w.print("{d}.{d}.{d}.{d}/{d} ", .{ a[0], a[1], a[2], a[3], st.prefix });
        if (st.gateway) |g| try w.print("{d}.{d}.{d}.{d}", .{ g[0], g[1], g[2], g[3] }) else try w.writeAll("-");
    }
};

pub fn parseIp4(s: []const u8) ?Ip4 {
    var out: Ip4 = undefined;
    var it = std.mem.splitScalar(u8, s, '.');
    for (&out) |*b| b.* = std.fmt.parseInt(u8, it.next() orelse return null, 10) catch return null;
    return if (it.next() == null) out else null;
}

/// How the wired adapter gets its address.
pub const Addressing = union(enum) {
    dhcp,
    static: Static,
};

/// The request choosing how the wired adapter gets its address.
pub fn ethernetRequest(a: Addressing) Request {
    return ethernetAdapterRequest("", a);
}

/// The request choosing how the wired adapter `adapter` gets its address.
pub fn ethernetAdapterRequest(adapter: []const u8, a: Addressing) Request {
    return .{ .ethernet = .of(adapter, a) };
}

/// The request choosing how the Wi-Fi adapter `adapter` gets its address in Client mode.
pub fn wifiAddressRequest(adapter: []const u8, a: Addressing) Request {
    return .{ .wifi = .{ .address = .of(adapter, a) } };
}

pub const EthernetRequest = struct {
    adapter_buf: [16]u8 = @splat(0),
    adapter_len: u8 = 0,
    addressing: Addressing,

    pub fn adapter(r: *const EthernetRequest) []const u8 {
        return r.adapter_buf[0..r.adapter_len];
    }

    pub fn of(name: []const u8, a: Addressing) EthernetRequest {
        var r: EthernetRequest = .{ .addressing = a };
        setName(&r.adapter_buf, &r.adapter_len, name);
        return r;
    }

    fn valid(r: *const EthernetRequest) bool {
        return r.adapter_len <= r.adapter_buf.len and switch (r.addressing) {
            .dhcp => true,
            .static => |st| st.valid(),
        };
    }
};

/// A Wi-Fi request.
pub const WifiRequest = union(enum) {
    scan: struct {
        adapter_buf: [16]u8 = @splat(0),
        adapter_len: u8 = 0,

        pub fn adapter(s: *const @This()) []const u8 {
            return s.adapter_buf[0..s.adapter_len];
        }
    },
    disconnect: struct {
        adapter_buf: [16]u8 = @splat(0),
        adapter_len: u8 = 0,

        pub fn adapter(d: *const @This()) []const u8 {
            return d.adapter_buf[0..d.adapter_len];
        }
    },
    address: EthernetRequest,
    connect: Connect,
    hotspot: Connect,

    pub const Connect = struct {
        adapter_buf: [16]u8 = @splat(0),
        adapter_len: u8 = 0,
        ssid_buf: [32]u8 = @splat(0),
        ssid_len: u8 = 0,
        pass_buf: [63]u8 = @splat(0),
        pass_len: u8 = 0,
        network: HotspotNetwork = .{},
        upstream_buf: [16]u8 = @splat(0),
        upstream_len: u8 = 0,

        pub fn adapter(c: *const @This()) []const u8 {
            return c.adapter_buf[0..c.adapter_len];
        }

        pub fn ssid(c: *const @This()) []const u8 {
            return c.ssid_buf[0..c.ssid_len];
        }

        pub fn passphrase(c: *const @This()) []const u8 {
            return c.pass_buf[0..c.pass_len];
        }

        pub fn upstream(c: *const @This()) []const u8 {
            return c.upstream_buf[0..c.upstream_len];
        }

        pub fn of(adapter_name: []const u8, ssid_text: []const u8, pass: []const u8) Connect {
            var c: Connect = .{};
            setName(&c.adapter_buf, &c.adapter_len, adapter_name);
            setName(&c.ssid_buf, &c.ssid_len, ssid_text);
            setName(&c.pass_buf, &c.pass_len, pass);
            return c;
        }

        fn valid(c: *const Connect) bool {
            return c.adapter_len <= c.adapter_buf.len and c.ssid_len <= c.ssid_buf.len and
                c.pass_len <= c.pass_buf.len and c.upstream_len <= c.upstream_buf.len and c.network.valid();
        }
    };

    fn valid(r: *const WifiRequest) bool {
        return switch (r.*) {
            .scan => |sc| sc.adapter_len <= sc.adapter_buf.len,
            .disconnect => |dc| dc.adapter_len <= dc.adapter_buf.len,
            .address => |*a| a.valid(),
            .connect, .hotspot => |*c| c.valid(),
        };
    }
};

pub const Request = union(enum) {
    status,
    ethernet: EthernetRequest,
    wifi: WifiRequest,

    /// Whether it is one the manager can do (its names fit, its addresses
    /// are addresses): what comes over the socket is checked.
    pub fn valid(r: *const Request) bool {
        return switch (r.*) {
            .status => true,
            .ethernet => |*e| e.valid(),
            .wifi => |*w| w.valid(),
        };
    }

    /// Its line in the settings file (see `fromLine`).
    pub fn line(r: Request, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        switch (r) {
            .status => w.writeAll("status\n") catch {},
            .ethernet => |e| writeAddressing(&w, "ethernet", e.adapter(), e.addressing),
            .wifi => |wr| switch (wr) {
                .scan => |sc| if (sc.adapter_len > 0) w.print("wifi scan {s}\n", .{sc.adapter()}) catch {} else w.writeAll("wifi scan\n") catch {},
                .disconnect => |dc| if (dc.adapter_len > 0) w.print("wifi disconnect {s}\n", .{dc.adapter()}) catch {} else w.writeAll("wifi disconnect\n") catch {},
                .address => |a| writeAddressing(&w, "wifi address", a.adapter(), a.addressing),
                .connect, .hotspot => |c| {
                    w.print("wifi {s} ", .{@tagName(wr)}) catch {};
                    if (c.adapter_len > 0) w.print("{s} ", .{c.adapter()}) catch {};
                    w.print("{x} ", .{c.ssid()}) catch {};
                    if (c.pass_len == 0) w.writeAll("-") catch {} else w.print("{x}", .{c.passphrase()}) catch {};
                    if (wr == .hotspot) {
                        const n = c.network;
                        if (!std.mem.eql(u8, &n.address, &HotspotNetwork.default.address) or n.prefix != HotspotNetwork.default.prefix) w.print(" {f}", .{n}) catch {};
                        if (n.host_ip) |hip| if (!std.mem.eql(u8, &hip, &n.defaultServerIp())) {
                            w.print(" ip={d}.{d}.{d}.{d}", .{ hip[0], hip[1], hip[2], hip[3] }) catch {};
                        };
                        if (c.upstream_len > 0) w.print(" via={s}", .{c.upstream()}) catch {};
                    }
                    w.writeAll("\n") catch {};
                },
            },
        }
        return w.buffered();
    }

    fn writeAddressing(w: *std.Io.Writer, what: []const u8, adapter: []const u8, a: Addressing) void {
        if (adapter.len > 0) w.print("{s} {s} ", .{ what, adapter }) catch {} else w.print("{s} ", .{what}) catch {};
        switch (a) {
            .dhcp => w.writeAll("dhcp\n") catch {},
            .static => |st| w.print("static {f}\n", .{st}) catch {},
        }
    }

    /// A request from its line in the settings file (as the manager's
    /// protocol once had it: SSIDs and passphrases in hex); null if it is
    /// not one.
    pub fn fromLine(text: []const u8) ?Request {
        var f = std.mem.tokenizeAny(u8, text, " \n");
        const kind = f.next() orelse return null;
        if (std.mem.eql(u8, kind, "status")) return .status;
        if (std.mem.eql(u8, kind, "ethernet")) {
            const first = f.next() orelse return null;
            var er: EthernetRequest = .{ .addressing = .dhcp };
            const how = if (std.mem.eql(u8, first, "dhcp") or std.mem.eql(u8, first, "static")) first else blk: {
                if (first.len > er.adapter_buf.len) return null;
                er.adapter_len = @intCast(first.len);
                @memcpy(er.adapter_buf[0..first.len], first);
                break :blk f.next() orelse return null;
            };
            if (std.mem.eql(u8, how, "dhcp")) {
                er.addressing = .dhcp;
                return .{ .ethernet = er };
            }
            if (!std.mem.eql(u8, how, "static")) return null;
            const cidr = f.next() orelse return null;
            er.addressing = .{ .static = Static.parse(cidr, f.next() orelse "-") orelse return null };
            return .{ .ethernet = er };
        }
        if (!std.mem.eql(u8, kind, "wifi")) return null;
        const what = f.next() orelse return null;
        if (std.mem.eql(u8, what, "scan")) {
            var sc: @FieldType(WifiRequest, "scan") = .{};
            if (f.next()) |name| {
                if (name.len > sc.adapter_buf.len) return null;
                sc.adapter_len = @intCast(name.len);
                @memcpy(sc.adapter_buf[0..name.len], name);
            }
            return .{ .wifi = .{ .scan = sc } };
        }
        if (std.mem.eql(u8, what, "disconnect")) {
            var dc: @FieldType(WifiRequest, "disconnect") = .{};
            if (f.next()) |name| {
                if (name.len > dc.adapter_buf.len) return null;
                dc.adapter_len = @intCast(name.len);
                @memcpy(dc.adapter_buf[0..name.len], name);
            }
            return .{ .wifi = .{ .disconnect = dc } };
        }
        if (std.mem.eql(u8, what, "address")) {
            const first = f.next() orelse return null;
            var er: EthernetRequest = .{ .addressing = .dhcp };
            const how = if (std.mem.eql(u8, first, "dhcp") or std.mem.eql(u8, first, "static")) first else blk: {
                if (first.len > er.adapter_buf.len) return null;
                er.adapter_len = @intCast(first.len);
                @memcpy(er.adapter_buf[0..first.len], first);
                break :blk f.next() orelse return null;
            };
            if (std.mem.eql(u8, how, "dhcp")) {
                er.addressing = .dhcp;
                return .{ .wifi = .{ .address = er } };
            }
            if (!std.mem.eql(u8, how, "static")) return null;
            const cidr = f.next() orelse return null;
            er.addressing = .{ .static = Static.parse(cidr, f.next() orelse "-") orelse return null };
            return .{ .wifi = .{ .address = er } };
        }
        const is_connect = std.mem.eql(u8, what, "connect");
        const is_hotspot = std.mem.eql(u8, what, "hotspot");
        if (!is_connect and !is_hotspot) return null;
        var toks: [6][]const u8 = undefined;
        var tok_len: usize = 0;
        while (f.next()) |t| {
            if (tok_len >= toks.len) return null;
            toks[tok_len] = t;
            tok_len += 1;
        }
        var r: WifiRequest.Connect = .{};
        var host_ip_override: ?Ip4 = null;
        var net_cidr: ?[]const u8 = null;
        while (is_hotspot and tok_len > 2) {
            const last = toks[tok_len - 1];
            if (std.mem.startsWith(u8, last, "via=")) {
                const via = last[4..];
                if (via.len > r.upstream_buf.len) return null;
                r.upstream_len = @intCast(via.len);
                @memcpy(r.upstream_buf[0..via.len], via);
                tok_len -= 1;
            } else if (std.mem.startsWith(u8, last, "ip=")) {
                host_ip_override = parseIp4(last[3..]) orelse return null;
                tok_len -= 1;
            } else if (std.mem.indexOfScalar(u8, last, '/') != null) {
                net_cidr = last;
                tok_len -= 1;
            } else break;
        }
        const ssid_hex, const pass_hex = if (tok_len == 3) blk: {
            const tok1 = toks[0];
            if (tok1.len > r.adapter_buf.len) return null;
            r.adapter_len = @intCast(tok1.len);
            @memcpy(r.adapter_buf[0..tok1.len], tok1);
            break :blk .{ toks[1], toks[2] };
        } else if (tok_len == 2) .{ toks[0], toks[1] } else return null;
        if (ssid_hex.len > 64 or ssid_hex.len % 2 != 0) return null;
        r.ssid_len = @intCast((std.fmt.hexToBytes(&r.ssid_buf, ssid_hex) catch return null).len);
        if (!std.mem.eql(u8, pass_hex, "-")) {
            if (pass_hex.len > 126 or pass_hex.len % 2 != 0) return null;
            r.pass_len = @intCast((std.fmt.hexToBytes(&r.pass_buf, pass_hex) catch return null).len);
        }
        if (net_cidr) |cidr| {
            if (!is_hotspot) return null;
            r.network = HotspotNetwork.parse(cidr) orelse return null;
        }
        if (host_ip_override) |hip| {
            if (!is_hotspot or !r.network.validHostIp(hip)) return null;
            r.network.host_ip = hip;
        }
        return if (is_hotspot) .{ .wifi = .{ .hotspot = r } } else .{ .wifi = .{ .connect = r } };
    }
};

pub const Adapter = struct {
    name_buf: [16]u8 = @splat(0),
    name_len: u8 = 0,
    mac: [6]u8 = @splat(0),
    up: bool = false,
    /// A wired adapter's link speed, in Mb/s (0: not known, or not up).
    speed: u32 = 0,

    pub fn name(a: *const Adapter) []const u8 {
        return a.name_buf[0..a.name_len];
    }

    pub fn setName(a: *Adapter, s: []const u8) void {
        a.name_len = @intCast(@min(s.len, a.name_buf.len));
        @memcpy(a.name_buf[0..a.name_len], s[0..a.name_len]);
    }
};

/// A wired adapter, and how it gets its address.
pub const Ethernet = struct {
    adapter: ?Adapter = null,
    addressing: Addressing = .dhcp,
    address: ?Ip4 = null,
};

pub const Report = struct {
    ethernet: Ethernet = .{},
    ethernets: [max_adapters]Ethernet = @splat(.{}),
    ethernet_len: usize = 0,
    /// The Wi-Fi adapter (or the first / active one when there are several).
    adapter: ?Adapter = null,
    adapters: [max_adapters]Adapter = @splat(.{}),
    adapter_len: usize = 0,
    scanning: bool = false,
    connection: Connection = .{},
    hotspot: Hotspot = .{},
    networks: [max_networks]Network = @splat(.{}),
    len: usize = 0,
    /// Whether the network has name servers configured (and the clock set).
    ready: bool = false,
    /// The manager refused the client (as `ask` says; never sent).
    denied: bool = false,

    pub fn slice(r: *const Report) []const Network {
        return r.networks[0..r.len];
    }

    /// Whether the network is connected: an adapter (wired, or the Wi-Fi
    /// client) has an address and there are name servers, so other
    /// machines can be reached by name (the internet's, if the network
    /// reaches it). Apps that need it say so when it is not.
    pub fn connected(r: *const Report) bool {
        if (!r.ready) return false;
        if (r.ethernetConnected()) return true;
        return r.connection.state == .connected and r.connection.address != null;
    }

    /// All Wi-Fi adapters reported: `adapters[0..adapter_len]`, or `adapter`
    /// if `adapters` was not populated directly.
    pub fn wifiAdapters(r: *const Report) []const Adapter {
        if (r.adapter_len > 0) return r.adapters[0..r.adapter_len];
        if (r.adapter) |*a| return a[0..1];
        return &.{};
    }

    /// Adds a Wi-Fi adapter to the report.
    pub fn addAdapter(r: *Report, a: Adapter) void {
        if (r.adapter == null) r.adapter = a;
        if (r.adapter_len < max_adapters) {
            r.adapters[r.adapter_len] = a;
            r.adapter_len += 1;
        }
    }

    /// All Ethernet entries reported: `ethernets[0..ethernet_len]`, or
    /// `ethernet` if `ethernets` was not populated directly.
    pub fn ethernetAdapters(r: *const Report) []const Ethernet {
        if (r.ethernet_len > 0) return r.ethernets[0..r.ethernet_len];
        if (r.ethernet.adapter != null or r.ethernet.addressing != .dhcp or r.ethernet.address != null) return (&r.ethernet)[0..1];
        return &.{};
    }

    /// Whether any wired Ethernet adapter has a carrier (a cable plugged in).
    pub fn ethernetCarrier(r: *const Report) bool {
        for (r.ethernetAdapters()) |*e| {
            if (e.adapter) |a| if (a.up) return true;
        }
        return false;
    }

    /// Whether any wired Ethernet adapter has an IPv4 address.
    pub fn ethernetConnected(r: *const Report) bool {
        for (r.ethernetAdapters()) |*e| {
            if (e.address != null) return true;
        }
        return false;
    }

    /// Adds a wired adapter entry to the report.
    pub fn addEthernet(r: *Report, e: Ethernet) void {
        if (r.ethernet_len == 0) r.ethernet = e;
        if (r.ethernet_len < max_adapters) {
            r.ethernets[r.ethernet_len] = e;
            r.ethernet_len += 1;
        }
    }

    /// How the wired adapter `name` gets its address.
    pub fn addressingFor(r: *const Report, name: []const u8) Addressing {
        for (r.ethernets[0..r.ethernet_len]) |*e| {
            if (e.adapter) |*a| if (std.mem.eql(u8, a.name(), name)) return e.addressing;
        }
        return r.ethernet.addressing;
    }

    /// Adds a network, keeping one entry per SSID (its strongest access
    /// point) and the list sorted by signal, strongest first. Networks
    /// without a name (hidden ones) are left out.
    pub fn add(r: *Report, n: Network) void {
        const name = n.ssid();
        if (name.len == 0 or std.mem.allEqual(u8, name, 0)) return;
        for (r.networks[0..r.len], 0..) |*e, i| if (std.mem.eql(u8, e.ssid(), name)) {
            if (n.signal_mbm <= e.signal_mbm) return;
            _ = remove(r, i);
            break;
        };
        // Where it goes; a full list drops its weakest.
        var at: usize = 0;
        while (at < r.len and r.networks[at].signal_mbm >= n.signal_mbm) at += 1;
        if (at == max_networks) return;
        const end = @min(r.len, max_networks - 1);
        std.mem.copyBackwards(Network, r.networks[at + 1 .. end + 1], r.networks[at..end]);
        r.networks[at] = n;
        r.len = end + 1;
    }

    fn remove(r: *Report, i: usize) Network {
        const n = r.networks[i];
        std.mem.copyForwards(Network, r.networks[i .. r.len - 1], r.networks[i + 1 .. r.len]);
        r.len -= 1;
        return n;
    }

    fn writeEthernet(w: *std.Io.Writer, e: *const Ethernet) void {
        w.print("ethernet {s} ", .{if (e.adapter) |*a| a.name() else "-"}) catch {};
        switch (e.addressing) {
            .dhcp => w.writeAll("dhcp") catch {},
            .static => |st| w.print("static {f}", .{st}) catch {},
        }
        if (e.adapter) |*a| if (a.up) {
            w.writeAll(" up") catch {};
            if (a.speed > 0) w.print(" speed {d}", .{a.speed}) catch {};
        };
        if (e.address) |ip| w.print(" {d}.{d}.{d}.{d}", .{ ip[0], ip[1], ip[2], ip[3] }) catch {};
        w.writeAll("\n") catch {};
    }
};

/// The service's name.
pub const service = "network";

/// Sends the manager `request` and returns its report (`denied` if it was
/// refused); null if it cannot be reached, does not understand, or does
/// not answer in time.
pub fn ask(request: Request) ?Report {
    return askAt(socket_path, request);
}

pub fn askAt(path: []const u8, request: Request) ?Report {
    var mem: [16 * 1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&mem);
    var c = sys.ipc.Client.connect(fba.allocator(), path, service) catch return null;
    defer c.deinit();
    var scratch: [64]u8 = undefined;
    var arena: std.heap.FixedBufferAllocator = .init(&scratch);
    // The manager answers at once (but turning a passphrase into a key
    // takes it a moment); do not hold up the window long if it does not.
    const answer = switch (request) {
        inline else => |args, tag| c.callWait(Report, @tagName(tag), args, arena.allocator(), 3000),
    } catch return null;
    return switch (answer) {
        .ok => |r| r,
        .err => |e| if (std.mem.eql(u8, e.code, "denied")) .{ .denied = true } else null,
    };
}

/// A live connection to the network manager that receives a new `Report`
/// whenever the network changes.
pub const Subscription = sys.ipc.Subscription(Report, socket_path, service, "status");

/// A live connection to the network manager that says whether the network
/// is connected (`Report.connected`), first as it is and then each time
/// that changes. Any program may have one: an app that needs the network
/// polls it with its window's other descriptors, and shows when it is not.
///
///     var online: sys.network.Connected = .{};
///     online.connect();
///     ...
///     if (online.poll()) |c| connected = c;
pub const Connected = sys.ipc.Subscription(bool, socket_path, service, "connected");

const testing = std.testing;

test "connected: an adapter with an address, and name servers" {
    var r: Report = .{};
    try testing.expect(!r.connected());
    r.addEthernet(.{ .address = .{ 10, 0, 0, 2 } });
    try testing.expect(!r.connected());
    r.ready = true;
    try testing.expect(r.connected());
    var w: Report = .{ .ready = true };
    w.connection.state = .addressing;
    try testing.expect(!w.connected());
    w.connection.state = .connected;
    w.connection.address = .{ 10, 0, 0, 3 };
    try testing.expect(w.connected());
}

fn net(name: []const u8, mbm: i32, freq: u32, sec: Security) Network {
    var n: Network = .{ .signal_mbm = mbm, .freq_mhz = freq, .security = sec };
    n.setSsid(name);
    return n;
}

test "networks are listed once each, strongest first, without hidden ones" {
    var r: Report = .{};
    r.add(net("Cafe", -7000, 2412, .open));
    r.add(net("Home", -6100, 2437, .wpa2));
    r.add(net("", -3000, 2462, .wpa2));
    r.add(net("\x00\x00", -3000, 2462, .wpa2));
    // The same network's stronger access point, on 5 GHz.
    r.add(net("Cafe", -4800, 5180, .open));
    r.add(net("Cafe", -9000, 2412, .open));
    try testing.expectEqual(@as(usize, 2), r.len);
    try testing.expectEqualStrings("Cafe", r.slice()[0].ssid());
    try testing.expectEqualStrings("5 GHz", r.slice()[0].band());
    try testing.expectEqualStrings("Home", r.slice()[1].ssid());
    try testing.expectEqual(@as(u8, 4), r.slice()[0].bars());
    try testing.expectEqual(@as(u8, 3), r.slice()[1].bars());

    // A full list keeps the strongest.
    var full: Report = .{};
    for (0..max_networks + 5) |i| {
        var name: [8]u8 = undefined;
        full.add(net(std.fmt.bufPrint(&name, "n{d}", .{i}) catch unreachable, -9000 + @as(i32, @intCast(i)) * 100, 2412, .wpa2));
    }
    try testing.expectEqual(@as(usize, max_networks), full.len);
    try testing.expect(full.slice()[0].signal_mbm > full.slice()[max_networks - 1].signal_mbm);
    try testing.expectEqualStrings("n28", full.slice()[0].ssid());
}

test "requests made, and checked" {
    const c = connectRequest("Home", "correct horse").wifi.connect;
    try testing.expectEqualStrings("", c.adapter());
    try testing.expectEqualStrings("Home", c.ssid());
    try testing.expectEqualStrings("correct horse", c.passphrase());
    try testing.expectEqualStrings("wlan1", connectAdapterRequest("wlan1", "Home", "").wifi.connect.adapter());
    try testing.expectEqualStrings("wlan1", scanRequest("wlan1").wifi.scan.adapter());
    try testing.expectEqualStrings("", disconnectRequest("").wifi.disconnect.adapter());
    const h = hotspotFullRequest("wlan0", "dazzle", "hunter22", HotspotNetwork.parse("10.42.0.0/24").?, "eth0").wifi.hotspot;
    try testing.expectEqualStrings("dazzle", h.ssid());
    try testing.expectEqualStrings("hunter22", h.passphrase());
    try testing.expectEqualStrings("eth0", h.upstream());
    try testing.expectEqual(Ip4{ 10, 42, 0, 0 }, h.network.address);

    const st = Static.parse("192.168.1.50/24", "192.168.1.1").?;
    try testing.expectEqual(Ip4{ 192, 168, 1, 50 }, st.address);
    try testing.expectEqual(@as(u6, 24), st.prefix);
    try testing.expectEqual(Ip4{ 192, 168, 1, 1 }, st.gateway.?);
    try testing.expect(Static.parse("10.0.0.2/8", "").?.gateway == null);
    try testing.expect(Static.parse("10.0.0/8", "") == null);
    try testing.expect(Static.parse("10.0.0.2/33", "") == null);
    try testing.expect(Static.parse("10.0.0.2", "") == null);
    try testing.expect(Static.parse("10.0.0.2/8", "10.0.0.256") == null);
    const eth1 = ethernetAdapterRequest("eth1", .{ .static = st }).ethernet;
    try testing.expectEqualStrings("eth1", eth1.adapter());
    try testing.expectEqual(st, eth1.addressing.static);
    try testing.expect(ethernetRequest(.dhcp).ethernet.addressing == .dhcp);

    // As the settings file keeps them (as the protocol once said them).
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("wifi connect 486f6d65 636f727265637420686f727365\n", connectRequest("Home", "correct horse").line(&buf));
    try testing.expectEqualStrings("wifi hotspot wlan0 64617a7a6c65 68756e7465723232\n", hotspotAdapterRequest("wlan0", "dazzle", "hunter22").line(&buf));
    try testing.expectEqualStrings("wifi hotspot 64617a7a6c65 - 10.42.0.0/24 ip=10.42.0.9 via=eth0\n", hotspotFullRequest("", "dazzle", "", HotspotNetwork.parseHost("10.42.0.9/24").?, "eth0").line(&buf));
    try testing.expectEqualStrings("ethernet static 192.168.1.50/24 192.168.1.1\n", ethernetRequest(.{ .static = st }).line(&buf));
    try testing.expectEqualStrings("ethernet eth1 dhcp\n", ethernetAdapterRequest("eth1", .dhcp).line(&buf));
    try testing.expectEqualStrings("wifi address wlan0 dhcp\n", wifiAddressRequest("wlan0", .dhcp).line(&buf));
    try testing.expectEqualStrings("wifi disconnect wlan1\n", disconnectRequest("wlan1").line(&buf));
    for ([_]Request{ connectAdapterRequest("wlan1", "Café", ""), hotspotFullRequest("", "dazzle", "", HotspotNetwork.parseHost("10.42.0.9/24").?, "eth0"), ethernetAdapterRequest("eth1", .{ .static = st }), scanRequest("wlan1"), disconnectRequest("") }) |r| {
        try testing.expectEqualDeep(r, Request.fromLine(r.line(&buf)).?);
    }
    try testing.expect(Request.fromLine("wifi connect zz -\n") == null);
    try testing.expect(Request.fromLine("reboot\n") == null);

    // What comes over the socket is checked.
    for ([_]Request{ .status, connectRequest("Home", "pw"), scanRequest(""), hotspotRequest("dazzle", ""), ethernetRequest(.{ .static = st }), wifiAddressRequest("wlan0", .dhcp) }) |r|
        try testing.expect(r.valid());
    var bad = connectRequest("Home", "pw");
    bad.wifi.connect.ssid_len = 40;
    try testing.expect(!bad.valid());
    bad = scanRequest("");
    bad.wifi.scan.adapter_len = 17;
    try testing.expect(!bad.valid());
    try testing.expect(!ethernetRequest(.{ .static = .{ .address = .{ 10, 0, 0, 2 }, .prefix = 40 } }).valid());
    try testing.expect(!hotspotNetworkRequest("", "x", "", .{ .address = .{ 10, 42, 0, 5 }, .prefix = 24 }).valid());
    try testing.expect(!hotspotNetworkRequest("", "x", "", .{ .prefix = 63 }).valid());
    try testing.expect(!hotspotNetworkRequest("", "x", "", .{ .host_ip = .{ 10, 0, 0, 1 } }).valid());
    try testing.expect(hotspotNetworkRequest("", "x", "", .{ .host_ip = .{ 192, 168, 4, 9 } }).valid());
}

test "asked and subscribed to, through a manager" {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/tmp/dazzle-network-test-{d}", .{linux.getpid()}, 0);
    var server = try sys.ipc.Server.listen(testing.allocator, path, service, 0o600);
    defer {
        server.deinit();
        _ = linux.unlink(path);
    }
    // As the manager answers: the report, its connection the network
    // asked to join; then published to the subscriber.
    const Manager = struct {
        fn run(s: *sys.ipc.Server) void {
            var r: Report = .{ .scanning = true, .ready = true };
            var a: Adapter = .{ .mac = .{ 0xb8, 0x27, 0xeb, 1, 2, 3 }, .up = true };
            a.setName("wlan0");
            r.addAdapter(a);
            var a2: Adapter = .{ .mac = .{ 0xb8, 0x27, 0xeb, 4, 5, 6 } };
            a2.setName("wlan1");
            r.addAdapter(a2);
            r.add(net("Home", -5400, 2437, .wpa2));
            r.add(net("Café net", -6100, 5180, .wpa3));
            var e: Adapter = .{ .up = true, .speed = 100 };
            e.setName("eth0");
            r.addEthernet(.{ .adapter = e, .addressing = .{ .static = Static.parse("10.0.0.2/8", "-").? }, .address = .{ 10, 0, 0, 2 } });
            r.hotspot = .{ .state = .active, .address = .{ 192, 168, 4, 1 } };
            r.hotspot.setSsid("dazzle");
            var cl: HotspotClient = .{ .mac = .{ 0xa4, 0x5e, 0x60, 0x12, 0x34, 0x56 }, .address = .{ 192, 168, 4, 10 } };
            cl.setName("laptop");
            r.hotspot.addClient(cl);
            var answered: usize = 0;
            var published = false;
            while (answered < 2 or !published) {
                var fds: [1 + sys.ipc.Server.max_clients]linux.pollfd = undefined;
                const n = s.pollFds(&fds);
                _ = linux.poll(&fds, n, 50);
                s.ready(fds[0..n]);
                while (s.next()) |call| {
                    answered += 1;
                    var scratch: [64]u8 = undefined;
                    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
                    if (std.mem.eql(u8, call.frame.name, "wifi")) {
                        const w = call.frame.as(WifiRequest, fba.allocator()) catch unreachable;
                        r.connection = .{ .state = .connecting };
                        r.connection.setSsid(w.connect.ssid());
                        r.connection.setAdapter(w.connect.adapter());
                    }
                    s.reply(call, r);
                }
                for (0..sys.ipc.Server.max_clients) |i| if (!published and s.subscribed(i, "status")) {
                    r.connection.state = .connected;
                    r.connection.address = .{ 192, 168, 1, 50 };
                    s.publish("status", r);
                    published = true;
                };
            }
        }
    };
    const thread = try std.Thread.spawn(.{}, Manager.run, .{&server});
    const back = askAt(path, .status).?;
    try testing.expectEqualStrings("wlan0", back.adapter.?.name());
    try testing.expectEqual(@as(usize, 2), back.wifiAdapters().len);
    try testing.expectEqualStrings("wlan1", back.wifiAdapters()[1].name());
    try testing.expectEqual([6]u8{ 0xb8, 0x27, 0xeb, 1, 2, 3 }, back.adapter.?.mac);
    try testing.expect(back.scanning and back.ready and !back.denied);
    try testing.expectEqual(@as(usize, 2), back.len);
    try testing.expectEqualStrings("Café net", back.slice()[1].ssid());
    try testing.expectEqual(Security.wpa3, back.slice()[1].security);
    try testing.expectEqualStrings("eth0", back.ethernet.adapter.?.name());
    try testing.expect(back.ethernetCarrier() and back.ethernetConnected());
    try testing.expectEqual(@as(u32, 100), back.ethernet.adapter.?.speed);
    try testing.expectEqual(Ip4{ 10, 0, 0, 2 }, back.addressingFor("eth0").static.address);
    try testing.expectEqualStrings("dazzle", back.hotspot.ssid());
    try testing.expectEqualStrings("laptop", back.hotspot.clientSlice()[0].name());
    try testing.expectEqual([4]u8{ 192, 168, 4, 10 }, back.hotspot.clientSlice()[0].address.?);
    const joining = askAt(path, connectAdapterRequest("wlan1", "Home", "correct horse")).?;
    try testing.expectEqual(ConnectionState.connecting, joining.connection.state);
    try testing.expectEqualStrings("Home", joining.connection.ssid());
    try testing.expectEqualStrings("wlan1", joining.connection.adapter());
    var sub: Subscription = .{};
    defer sub.deinit();
    _ = sub.connectTo(path).?;
    const deadline = sys.nowNs() + 2 * std.time.ns_per_s;
    const published = while (sys.nowNs() < deadline) {
        var pfd = [_]linux.pollfd{.{ .fd = sub.fd.?, .events = linux.POLL.IN, .revents = 0 }};
        _ = linux.poll(&pfd, 1, 100);
        if (sub.pollFrom(path)) |got| break got;
    } else null;
    thread.join();
    try testing.expectEqual(ConnectionState.connected, published.?.connection.state);
    try testing.expectEqual([4]u8{ 192, 168, 1, 50 }, published.?.connection.address.?);
    try testing.expect(askAt("/tmp/dazzle-network-test-none", .status) == null);
}

/// Credentials for a known Wi-Fi network.
pub const SavedNetwork = struct {
    ssid_buf: [32]u8 = @splat(0),
    ssid_len: u8 = 0,
    pass_buf: [63]u8 = @splat(0),
    pass_len: u8 = 0,

    pub fn ssid(s: *const SavedNetwork) []const u8 {
        return s.ssid_buf[0..s.ssid_len];
    }

    pub fn passphrase(s: *const SavedNetwork) []const u8 {
        return s.pass_buf[0..s.pass_len];
    }
};

/// Persistent network settings kept in `/data/system/network`.
pub const Config = struct {
    ethernet_default: Addressing = .dhcp,
    ethernets: [max_adapters]EthernetRequest = undefined,
    ethernet_len: usize = 0,
    wifi_addressing: Addressing = .dhcp,
    wifi_address_adapter_buf: [16]u8 = @splat(0),
    wifi_address_adapter_len: u8 = 0,
    wifi_mode: WifiMode = .none,
    saved_networks: [max_networks]SavedNetwork = undefined,
    saved_len: usize = 0,
    saved_access_point: ?WifiRequest.Connect = null,

    pub const WifiMode = union(enum) {
        none,
        client: WifiRequest.Connect,
        access_point: WifiRequest.Connect,
    };

    pub fn wifiAddressAdapter(c: *const Config) []const u8 {
        return c.wifi_address_adapter_buf[0..c.wifi_address_adapter_len];
    }

    pub fn ethernetAddressingFor(c: *const Config, name: []const u8) Addressing {
        for (c.ethernets[0..c.ethernet_len]) |*e| {
            if (std.mem.eql(u8, e.adapter(), name)) return e.addressing;
        }
        return c.ethernet_default;
    }

    pub fn savedPassphrase(c: *const Config, ssid: []const u8) ?[]const u8 {
        for (c.saved_networks[0..c.saved_len]) |*sn| {
            if (std.mem.eql(u8, sn.ssid(), ssid)) return sn.passphrase();
        }
        return null;
    }

    pub fn rememberNetwork(c: *Config, ssid: []const u8, passphrase: []const u8) void {
        if (ssid.len == 0 or ssid.len > 32 or passphrase.len > 63) return;
        var entry: SavedNetwork = .{ .ssid_len = @intCast(ssid.len), .pass_len = @intCast(passphrase.len) };
        @memcpy(entry.ssid_buf[0..ssid.len], ssid);
        @memcpy(entry.pass_buf[0..passphrase.len], passphrase);
        for (c.saved_networks[0..c.saved_len], 0..) |*existing, i| {
            if (std.mem.eql(u8, existing.ssid(), ssid)) {
                if (passphrase.len == 0 and existing.pass_len > 0) {
                    entry.pass_len = existing.pass_len;
                    @memcpy(entry.pass_buf[0..existing.pass_len], existing.passphrase());
                }
                std.mem.copyBackwards(SavedNetwork, c.saved_networks[1 .. i + 1], c.saved_networks[0..i]);
                c.saved_networks[0] = entry;
                return;
            }
        }
        const end = @min(c.saved_len, max_networks - 1);
        std.mem.copyBackwards(SavedNetwork, c.saved_networks[1 .. end + 1], c.saved_networks[0..end]);
        c.saved_networks[0] = entry;
        c.saved_len = end + 1;
    }

    fn appendSavedNetwork(c: *Config, ssid: []const u8, passphrase: []const u8) void {
        if (ssid.len == 0 or ssid.len > 32 or passphrase.len > 63) return;
        for (c.saved_networks[0..c.saved_len]) |*existing| {
            if (std.mem.eql(u8, existing.ssid(), ssid)) {
                if (passphrase.len > 0) {
                    existing.pass_len = @intCast(passphrase.len);
                    @memcpy(existing.pass_buf[0..passphrase.len], passphrase);
                }
                return;
            }
        }
        if (c.saved_len < max_networks) {
            var entry: SavedNetwork = .{ .ssid_len = @intCast(ssid.len), .pass_len = @intCast(passphrase.len) };
            @memcpy(entry.ssid_buf[0..ssid.len], ssid);
            @memcpy(entry.pass_buf[0..passphrase.len], passphrase);
            c.saved_networks[c.saved_len] = entry;
            c.saved_len += 1;
        }
    }

    /// Updates `c` with `req`. Returns whether the persistent configuration changed.
    pub fn apply(c: *Config, req: Request) bool {
        switch (req) {
            .status => return false,
            .ethernet => |er| {
                const name = er.adapter();
                if (name.len == 0) {
                    c.ethernet_default = er.addressing;
                    if (c.ethernet_len > 0) c.ethernets[0].addressing = er.addressing;
                    return true;
                }
                for (c.ethernets[0..c.ethernet_len]) |*e| {
                    if (std.mem.eql(u8, e.adapter(), name)) {
                        e.addressing = er.addressing;
                        if (c.ethernet_len == 1) c.ethernet_default = er.addressing;
                        return true;
                    }
                }
                if (c.ethernet_len < max_adapters) {
                    c.ethernets[c.ethernet_len] = er;
                    c.ethernet_len += 1;
                    if (c.ethernet_len == 1) c.ethernet_default = er.addressing;
                } else {
                    c.ethernet_default = er.addressing;
                }
                return true;
            },
            .wifi => |wr| switch (wr) {
                .scan => return false,
                .disconnect => |d| {
                    const name = d.adapter();
                    const active_adapter = switch (c.wifi_mode) {
                        .none => return false,
                        .client => |*con| con.adapter(),
                        .access_point => |*hs| hs.adapter(),
                    };
                    if (name.len == 0 or active_adapter.len == 0 or std.mem.eql(u8, active_adapter, name)) {
                        c.wifi_mode = .none;
                        return true;
                    }
                    return false;
                },
                .address => |a| {
                    c.wifi_addressing = a.addressing;
                    c.wifi_address_adapter_len = a.adapter_len;
                    @memcpy(c.wifi_address_adapter_buf[0..a.adapter_len], a.adapter());
                    return true;
                },
                .connect => |con| {
                    var full = con;
                    if (full.pass_len == 0) {
                        if (c.savedPassphrase(full.ssid())) |saved_pass| {
                            full.pass_len = @intCast(@min(saved_pass.len, full.pass_buf.len));
                            @memcpy(full.pass_buf[0..full.pass_len], saved_pass[0..full.pass_len]);
                        }
                    }
                    c.rememberNetwork(full.ssid(), full.passphrase());
                    c.wifi_mode = .{ .client = full };
                    return true;
                },
                .hotspot => |hs| {
                    c.saved_access_point = hs;
                    c.wifi_mode = .{ .access_point = hs };
                    return true;
                },
            },
        }
    }

    pub fn write(c: *const Config, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        var line_buf: [256]u8 = undefined;
        if (c.ethernet_len == 0) {
            w.writeAll(ethernetAdapterRequest("", c.ethernet_default).line(&line_buf)) catch {};
        } else {
            if (c.ethernet_default != .dhcp) {
                w.writeAll(ethernetAdapterRequest("", c.ethernet_default).line(&line_buf)) catch {};
            }
            for (c.ethernets[0..c.ethernet_len]) |*e| {
                w.writeAll(ethernetAdapterRequest(e.adapter(), e.addressing).line(&line_buf)) catch {};
            }
        }
        w.writeAll(wifiAddressRequest(c.wifiAddressAdapter(), c.wifi_addressing).line(&line_buf)) catch {};
        for (c.saved_networks[0..c.saved_len]) |*sn| {
            w.print("wifi saved {x} ", .{sn.ssid()}) catch {};
            if (sn.pass_len == 0) w.writeAll("-\n") catch {} else w.print("{x}\n", .{sn.passphrase()}) catch {};
        }
        if (c.saved_access_point) |*ap| if (c.wifi_mode != .access_point) {
            const hs_line = hotspotFullRequest(ap.adapter(), ap.ssid(), ap.passphrase(), ap.network, ap.upstream()).line(&line_buf);
            if (std.mem.startsWith(u8, hs_line, "wifi hotspot ")) {
                w.writeAll("wifi saved_ap ") catch {};
                w.writeAll(hs_line["wifi hotspot ".len..]) catch {};
            }
        };
        switch (c.wifi_mode) {
            .none => {},
            .client => |*con| {
                w.writeAll(connectAdapterRequest(con.adapter(), con.ssid(), con.passphrase()).line(&line_buf)) catch {};
            },
            .access_point => |*hs| {
                w.writeAll(hotspotFullRequest(hs.adapter(), hs.ssid(), hs.passphrase(), hs.network, hs.upstream()).line(&line_buf)) catch {};
            },
        }
        return w.buffered();
    }

    pub fn parse(text: []const u8) Config {
        var c: Config = .{};
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (trimmed.len == 0) continue;
            if (std.mem.startsWith(u8, trimmed, "wifi saved ")) {
                var f = std.mem.tokenizeAny(u8, trimmed["wifi saved ".len..], " \t");
                const ssid_hex = f.next() orelse continue;
                const pass_hex = f.next() orelse continue;
                if (ssid_hex.len == 0 or ssid_hex.len > 64 or ssid_hex.len % 2 != 0) continue;
                var ssid_buf: [32]u8 = undefined;
                const ssid = std.fmt.hexToBytes(&ssid_buf, ssid_hex) catch continue;
                var pass_buf: [63]u8 = undefined;
                const pass: []const u8 = if (std.mem.eql(u8, pass_hex, "-"))
                    ""
                else blk: {
                    if (pass_hex.len > 126 or pass_hex.len % 2 != 0) continue;
                    break :blk std.fmt.hexToBytes(&pass_buf, pass_hex) catch continue;
                };
                c.appendSavedNetwork(ssid, pass);
                continue;
            }
            if (std.mem.startsWith(u8, trimmed, "wifi saved_ap ")) {
                var hs_buf: [256]u8 = undefined;
                const hs_line = std.fmt.bufPrint(&hs_buf, "wifi hotspot {s}", .{trimmed["wifi saved_ap ".len..]}) catch continue;
                if (Request.fromLine(hs_line)) |req| if (req == .wifi and req.wifi == .hotspot) {
                    c.saved_access_point = req.wifi.hotspot;
                };
                continue;
            }
            if (Request.fromLine(trimmed)) |req| {
                _ = c.apply(req);
            }
        }
        return c;
    }
};

test "network Config round-trips Ethernet, Wi-Fi client, saved credentials, and access point settings" {
    var cfg: Config = .{};

    const eth_st = Static.parse("192.168.1.50/24", "192.168.1.1").?;
    try testing.expect(cfg.apply(ethernetAdapterRequest("eth0", .{ .static = eth_st })));

    const wifi_st = Static.parse("10.0.0.42/24", "10.0.0.1").?;
    try testing.expect(cfg.apply(wifiAddressRequest("wlan0", .{ .static = wifi_st })));
    try testing.expect(cfg.apply(connectAdapterRequest("wlan0", "HomeWiFi", "correct horse")));
    try testing.expect(cfg.apply(connectAdapterRequest("wlan0", "OfficeWiFi", "battery staple")));

    var file_buf: [2048]u8 = undefined;
    const saved = cfg.write(&file_buf);
    const loaded = Config.parse(saved);
    try testing.expectEqual(eth_st, loaded.ethernetAddressingFor("eth0").static);
    try testing.expectEqual(wifi_st, loaded.wifi_addressing.static);
    try testing.expectEqualStrings("wlan0", loaded.wifiAddressAdapter());
    try testing.expect(loaded.wifi_mode == .client);
    try testing.expectEqualStrings("wlan0", loaded.wifi_mode.client.adapter());
    try testing.expectEqualStrings("OfficeWiFi", loaded.wifi_mode.client.ssid());
    try testing.expectEqualStrings("battery staple", loaded.wifi_mode.client.passphrase());
    try testing.expectEqual(@as(usize, 2), loaded.saved_len);
    try testing.expectEqualStrings("correct horse", loaded.savedPassphrase("HomeWiFi").?);
    try testing.expectEqualStrings("battery staple", loaded.savedPassphrase("OfficeWiFi").?);

    // Switching to access_point mode preserves both saved client networks and round-trips AP CIDR & upstream:
    var cfg_hs = loaded;
    const hs_net = HotspotNetwork.parseHost("10.42.0.5/24").?;
    try testing.expect(cfg_hs.apply(hotspotFullRequest("wlan0", "DazzleAP", "hunter22", hs_net, "eth0")));
    const saved_hs = cfg_hs.write(&file_buf);
    const loaded_hs = Config.parse(saved_hs);
    try testing.expect(loaded_hs.wifi_mode == .access_point);
    try testing.expectEqualStrings("DazzleAP", loaded_hs.wifi_mode.access_point.ssid());
    try testing.expectEqualStrings("hunter22", loaded_hs.wifi_mode.access_point.passphrase());
    try testing.expectEqualStrings("eth0", loaded_hs.wifi_mode.access_point.upstream());
    try testing.expectEqual(Ip4{ 10, 42, 0, 5 }, loaded_hs.wifi_mode.access_point.network.serverIp());
    try testing.expectEqualStrings("correct horse", loaded_hs.savedPassphrase("HomeWiFi").?);

    // Disconnect clears the active Wi-Fi mode while keeping saved client credentials and AP settings:
    var cfg_disc = loaded_hs;
    try testing.expect(cfg_disc.apply(disconnectRequest("wlan0")));
    const loaded_disc = Config.parse(cfg_disc.write(&file_buf));
    try testing.expect(loaded_disc.wifi_mode == .none);
    try testing.expectEqualStrings("correct horse", loaded_disc.savedPassphrase("HomeWiFi").?);
    try testing.expectEqualStrings("battery staple", loaded_disc.savedPassphrase("OfficeWiFi").?);
    try testing.expectEqualStrings("DazzleAP", loaded_disc.saved_access_point.?.ssid());
    try testing.expectEqualStrings("hunter22", loaded_disc.saved_access_point.?.passphrase());

    // Reconnecting to a saved network without re-sending its passphrase uses the remembered passphrase:
    var cfg_rejoin = loaded_disc;
    try testing.expect(cfg_rejoin.apply(connectAdapterRequest("wlan0", "HomeWiFi", "")));
    try testing.expect(cfg_rejoin.wifi_mode == .client);
    try testing.expectEqualStrings("HomeWiFi", cfg_rejoin.wifi_mode.client.ssid());
    try testing.expectEqualStrings("correct horse", cfg_rejoin.wifi_mode.client.passphrase());
}
