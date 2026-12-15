//! The Bluetooth page: the devices paired (connected or not; each can be
//! forgotten), and adding another: those
//! found while looking, each to pair with, and, as a keyboard pairs, the
//! number to type on it.

const std = @import("std");
const kete = @import("kete");
const locale = @import("locale");
const sys = @import("sys");
const view = @import("view.zig");

const bt = sys.bluetooth;
const Settings = view.Settings;
const Actions = view.Actions;
const Builder = view.Builder;

pub const label = "Bluetooth";
pub const icon: kete.IconName = .bluetooth;

pub const State = struct {};

pub fn build(self: *const Settings, b: Builder, state: *State) kete.Widget {
    _ = state;
    const cx = b.cx;
    const a = cx.arena;
    var rows: std.ArrayList(kete.Widget) = .empty;
    const r = self.bluetooth orelse {
        rows.append(a, b.item(locale.text("Status"), locale.text("Unknown"))) catch {};
        return b.page(rows.items);
    };
    if (!r.available) {
        rows.append(a, b.item(locale.text("Status"), locale.text("No Bluetooth adapter"))) catch {};
        return b.page(rows.items);
    }
    // Turned off (by the system: Settings has no switch for it).
    if (!r.powered) {
        rows.append(a, b.item(locale.text("Status"), locale.text("Off"))) catch {};
        return b.page(rows.items);
    }

    if (pairingBanner(self, b, r)) |w| rows.append(a, w) catch {};

    // Those paired, in a card (a row saying there are none, if none).
    rows.append(a, heading(b, locale.text("Devices"))) catch {};
    var paired: std.ArrayList(kete.Widget) = .empty;
    for (r.slice(), r.battery[0..r.len], r.power[0..r.len]) |*d, battery, power| if (d.paired) {
        const forget = cx.make(kete.OutlinedButton{
            .label = locale.text("Forget"),
            .on_press = if (self.actions) |acts| .of(act(cx, acts, d.address), Act.forget) else null,
        });
        paired.append(a, cx.make(kete.ListItem{
            .headline = nameOf(d),
            .supporting_text = if (!d.connected) locale.text("Not connected") else if (power == .charging) locale.text("Connected, charging") else locale.text("Connected"),
            .leading_icon = kindIcon(d.kind),
            .trailing = if (d.connected and battery != null) cx.make(kete.Row{
                .cross_axis_alignment = .center,
                .spacing = 16,
                .children = cx.arena.dupe(kete.Widget, &.{ batteryLevel(b, battery.?, power), forget }) catch &.{},
            }) else forget,
        })) catch {};
    };
    if (paired.items.len == 0) paired.append(a, cx.make(kete.ListItem{
        .headline = locale.text("No devices connected"),
        .leading_icon = .bluetooth,
    })) catch {};
    rows.append(a, cx.make(kete.Card{
        .variant = .outlined,
        .padding = .all(4),
        .child = cx.make(kete.Column{ .fill = false, .cross_axis_alignment = .stretch, .children = paired.items }),
    })) catch {};

    // Adding another: those found, while looking.
    if (r.scanning) {
        rows.append(a, cx.make(kete.Row{ .spacing = 12, .cross_axis_alignment = .center, .children = cx.arena.dupe(kete.Widget, &.{
            cx.make(kete.Spinner{ .size = 20 }),
            cx.make(kete.Expanded{ .child = b.value(locale.text("Turn on your device and make it ready to pair")) }),
            cx.make(kete.TextButton{ .label = locale.text("Stop"), .on_press = if (self.actions) |acts| .of(act(cx, acts, .{}), Act.stopLooking) else null }),
        }) catch &.{} })) catch {};
        const busy = r.pairing.state == .pairing or r.pairing.state == .typing;
        for (r.slice()) |*d| if (!d.paired) {
            rows.append(a, cx.make(kete.ListItem{
                .headline = nameOf(d),
                .leading_icon = kindIcon(d.kind),
                .trailing = cx.make(kete.FilledButton{
                    .label = locale.text("Pair"),
                    .on_press = if (self.actions != null and !busy) .of(act(cx, self.actions.?, d.address), Act.pair) else null,
                }),
            })) catch {};
        };
    } else {
        rows.append(a, cx.make(kete.Align{ .alignment = .center_left, .height_factor = 1, .child = cx.make(kete.OutlinedButton{
            .label = locale.text("Add device"),
            .icon = .add,
            .on_press = if (self.actions) |acts| .of(act(cx, acts, .{}), Act.look) else null,
        }) })) catch {};
    }
    return b.page(rows.items);
}

/// How pairing goes, above the list: under way, the number to type, or
/// that it failed (once done, the device is in the list).
fn pairingBanner(self: *const Settings, b: Builder, r: *const bt.Report) ?kete.Widget {
    const cx = b.cx;
    const t = cx.theme();
    const p = r.pairing;
    if (p.state == .none or p.state == .done) return null;
    const name = if (p.name_len > 0) p.name() else if (r.find(p.address)) |d| nameOf(d) else locale.text("Unnamed device");
    // The passkey, with its leading zeros (or a PIN, as long as it is).
    var digits_buf: [16]u8 = undefined;
    const n = @min(p.digits, digits_buf.len);
    var v = p.passkey;
    for (0..n) |i| {
        digits_buf[n - 1 - i] = '0' + @as(u8, @intCast(v % 10));
        v /= 10;
    }
    const digits = digits_buf[0..n];
    const text = switch (p.state) {
        .none, .done => unreachable,
        .pairing, .connecting => locale.bufPrint(cx.arena.alloc(u8, 160) catch return null, "Pairing with {s}…", .{name}),
        .typing => locale.bufPrint(cx.arena.alloc(u8, 200) catch return null, "Type {s} on the keyboard, then press Enter", .{digits}),
        .failed => locale.bufPrint(cx.arena.alloc(u8, 160) catch return null, "Could not pair with {s}", .{name}),
    };
    const busy = p.state == .pairing or p.state == .typing or p.state == .connecting;
    var children: std.ArrayList(kete.Widget) = .empty;
    if (busy) children.append(cx.arena, cx.make(kete.Spinner{ .size = 20 })) catch {};
    children.append(cx.arena, cx.make(kete.Expanded{ .child = cx.make(kete.Column{ .spacing = 6, .cross_axis_alignment = .stretch, .children = cx.arena.dupe(kete.Widget, &.{
        b.value(text),
        // The number, big, to read across the room.
        if (p.state == .typing) cx.make(kete.Text{ .text = cx.arena.dupe(u8, digits) catch "", .style = .{ .size = 40, .color = t.primary } }) else cx.make(kete.SizedBox.empty),
    }) catch &.{} }) })) catch {};
    if (p.state == .pairing or p.state == .typing) children.append(cx.arena, cx.make(kete.TextButton{
        .label = locale.text("Cancel"),
        .on_press = if (self.actions) |acts| .of(act(cx, acts, .{}), Act.cancel) else null,
    })) catch {};
    return cx.make(kete.RoundedBox{ .color = t.surface_container_highest, .child = cx.make(kete.Padding{ .padding = .all(16), .child = cx.make(kete.Row{
        .spacing = 12,
        .cross_axis_alignment = .center,
        .children = children.items,
    }) }) });
}

fn heading(b: Builder, text: []const u8) kete.Widget {
    const cx = b.cx;
    return cx.make(kete.Padding{ .padding = .{ .top = 12 }, .child = cx.make(kete.Text{ .text = text, .style = .{ .size = 16, .color = cx.theme().primary } }) });
}

fn nameOf(d: *const bt.Device) []const u8 {
    return if (d.name_len > 0) d.name() else locale.text("Unnamed device");
}

/// How full a device's battery is (and whether charging): an icon, and
/// the percentage.
fn batteryLevel(b: Builder, percent: u8, power: bt.Power) kete.Widget {
    const cx = b.cx;
    const t = cx.theme();
    const charging = power == .charging or power == .full;
    const low = percent <= 10 and !charging;
    const level_icon: kete.IconName = if (charging) .battery_charging_full else if (low) .battery_alert else switch (@as(u16, percent) * 6 / 100) {
        0 => .battery_1_bar,
        1 => .battery_2_bar,
        2 => .battery_3_bar,
        3 => .battery_4_bar,
        4 => .battery_5_bar,
        5 => .battery_6_bar,
        else => .battery_full,
    };
    return cx.make(kete.Row{
        .cross_axis_alignment = .center,
        .spacing = 4,
        .children = cx.arena.dupe(kete.Widget, &.{
            cx.make(kete.Icon{ .icon = level_icon, .size = 20, .color = if (low) t.@"error" else t.on_surface_variant }),
            cx.make(kete.Text{ .text = cx.fmt("{d}%", .{percent}), .style = .{ .size = 16, .color = t.on_surface_variant }, .wrap = false }),
        }) catch &.{},
    });
}

fn kindIcon(k: bt.DeviceKind) kete.IconName {
    return switch (k) {
        .keyboard => .keyboard,
        .mouse => .mouse,
        .input => .sports_esports,
        .audio => .headphones,
        .midi => .piano,
        .other => .bluetooth,
    };
}

/// What a button asks of the Bluetooth manager.
const Act = struct {
    actions: *Actions,
    address: bt.Address,

    fn look(x: *Act) void {
        x.actions.bluetooth = .{ .scan = true };
    }

    fn stopLooking(x: *Act) void {
        x.actions.bluetooth = .{ .scan = false };
    }

    fn pair(x: *Act) void {
        x.actions.bluetooth = .{ .pair = x.address };
    }

    fn forget(x: *Act) void {
        x.actions.bluetooth = .{ .forget = x.address };
    }

    fn cancel(x: *Act) void {
        x.actions.bluetooth = .cancel;
    }
};

fn act(cx: *kete.BuildContext, actions: *Actions, address: bt.Address) *Act {
    const x = cx.arena.create(Act) catch unreachable;
    x.* = .{ .actions = actions, .address = address };
    return x;
}

const testing = std.testing;
const font = kete.font;

test "the Bluetooth page: those paired, those found to pair with, and the number to type on a keyboard" {
    const f = try font.Font.init(@embedFile("FiraSans-Regular.ttf"));
    const u = try kete.ui.WindowUi.create(testing.allocator, testing.io, &f);
    defer u.destroy();
    const d = view.sample();
    var r: bt.Report = .{ .available = true, .powered = true, .scanning = true, .len = 2 };
    r.devices[0] = .{ .address = bt.Address.parse("00:00:00:00:00:01", .bredr).?, .kind = .mouse, .paired = true, .connected = true };
    r.devices[0].setName("Desk Mouse");
    r.devices[1] = .{ .address = bt.Address.parse("00:00:00:00:00:02", .le_random).?, .kind = .keyboard };
    r.devices[1].setName("Travel Keyboard");
    var actions: Actions = .{};
    var n: u64 = 0;
    const Draw = struct {
        fn draw(uu: *kete.ui.WindowUi, dd: anytype, rr: *const bt.Report, acts: *Actions, frame: *u64) void {
            frame.* += 1;
            uu.frame(1920, 960, frame.*, Settings{ .commit = "x", .actions = acts, .system = &dd.sys, .usage = dd.usage, .network = &dd.net, .bluetooth = rr });
        }
    }.draw;
    Draw(u, d, &r, &actions, &n);
    u.root.?.state(Settings.State).page = .bluetooth;
    Draw(u, d, &r, &actions, &n);
    try testing.expect(view.findText(u.root.?, "Desk Mouse") != null);
    try testing.expect(view.findText(u.root.?, "Connected") != null);
    try testing.expect(view.findText(u.root.?, "Travel Keyboard") != null);
    try testing.expect(!view.overflows(u.root.?));

    // How full its battery is, beside it (only while it is connected).
    try testing.expect(view.findText(u.root.?, "80%") == null);
    r.battery[0] = 80;
    Draw(u, d, &r, &actions, &n);
    try testing.expect(view.findText(u.root.?, "80%") != null);
    try testing.expect(view.findIcon(u.root.?, .battery_5_bar) != null);
    try testing.expect(!view.overflows(u.root.?));
    // Charging.
    r.power[0] = .charging;
    Draw(u, d, &r, &actions, &n);
    try testing.expect(view.findText(u.root.?, "Connected, charging") != null);
    try testing.expect(view.findIcon(u.root.?, .battery_charging_full) != null);
    r.power[0] = .unknown;
    r.devices[0].connected = false;
    Draw(u, d, &r, &actions, &n);
    try testing.expect(view.findText(u.root.?, "80%") == null);
    r.devices[0].connected = true;
    Draw(u, d, &r, &actions, &n);

    // Pair, with the keyboard found.
    view.click(u, view.findText(u.root.?, "Pair").?);
    try testing.expect(actions.bluetooth.? == .pair);
    try testing.expect(actions.bluetooth.?.pair.eql(r.devices[1].address));
    actions = .{};

    // It asks for a number: shown, leading zeros and all.
    r.pairing = .{ .address = r.devices[1].address, .state = .typing, .passkey = 42, .digits = 6 };
    Draw(u, d, &r, &actions, &n);
    try testing.expect(view.findText(u.root.?, "Type 000042 on the keyboard, then press Enter") != null);
    try testing.expect(view.findText(u.root.?, "000042") != null);

    // Forget the mouse.
    view.click(u, view.findText(u.root.?, "Forget").?);
    try testing.expect(actions.bluetooth.? == .forget);
    try testing.expect(actions.bluetooth.?.forget.eql(r.devices[0].address));
}

test "without an adapter, the Bluetooth page says so" {
    const f = try font.Font.init(@embedFile("FiraSans-Regular.ttf"));
    const u = try kete.ui.WindowUi.create(testing.allocator, testing.io, &f);
    defer u.destroy();
    const d = view.sample();
    const r: bt.Report = .{};
    const settings: Settings = .{ .commit = "x", .system = &d.sys, .usage = .{}, .network = &d.net, .bluetooth = &r };
    u.frame(1920, 960, 0, settings);
    u.root.?.state(Settings.State).page = .bluetooth;
    u.frame(1920, 960, 1, settings);
    try testing.expect(view.findText(u.root.?, "No Bluetooth adapter") != null);
}

test "with nothing paired, the Bluetooth page says so, and offers to add a device" {
    const f = try font.Font.init(@embedFile("FiraSans-Regular.ttf"));
    const u = try kete.ui.WindowUi.create(testing.allocator, testing.io, &f);
    defer u.destroy();
    const d = view.sample();
    const r: bt.Report = .{ .available = true, .powered = true };
    var actions: Actions = .{};
    const settings: Settings = .{ .commit = "x", .actions = &actions, .system = &d.sys, .usage = .{}, .network = &d.net, .bluetooth = &r };
    u.frame(1920, 960, 0, settings);
    u.root.?.state(Settings.State).page = .bluetooth;
    u.frame(1920, 960, 1, settings);
    try testing.expect(view.findText(u.root.?, "Devices") != null);
    try testing.expect(view.findText(u.root.?, "No devices connected") != null);
    try testing.expect(view.findType(u.root.?, kete.SwitchRow) == null);
    view.click(u, view.findText(u.root.?, "Add device").?);
    try testing.expect(actions.bluetooth.? == .scan);
}
