//! The keyboard shortcuts, shown while Super is held down (a moment, on
//! its own): a card in the middle of the screen, over everything, gone
//! once Super is let go (or another key is pressed).

const std = @import("std");
const kete = @import("kete");
const locale = @import("locale");
const kete_panel = @import("kete_panel.zig");

/// How long Super is held, on its own, before they show.
pub const hold_ns = 700 * std.time.ns_per_ms;

const card_width = 560;
const row_height = 44;

const Shortcut = struct {
    /// The keys, pressed together.
    keys: []const []const u8,
    what: []const u8,
};

const count = 6;

fn shortcuts() [count]Shortcut {
    return .{
        .{ .keys = &.{"Super"}, .what = locale.text("Tap to see all the windows") },
        .{ .keys = &.{ "Super", "1 … 9, 0" }, .what = locale.text("Open the app at that place in the dock") },
        .{ .keys = &.{ "Super", "S" }, .what = locale.text("Open Settings") },
        .{ .keys = &.{ "Super", "R" }, .what = locale.text("Turn the screen reader on or off") },
        .{ .keys = &.{ "Super", "I" }, .what = locale.text("Show how fast the computer is going") },
        .{ .keys = &.{"PrtSc"}, .what = locale.text("Save a screenshot") },
    };
}

/// The card: its title, then a row for each shortcut (its keys, and what
/// they do).
const View = struct {
    pub fn build(_: *const View, cx: *kete.BuildContext) kete.Widget {
        const t = cx.theme();
        const all = shortcuts();
        var rows: [all.len + 1]kete.Widget = undefined;
        rows[0] = cx.make(kete.Padding{ .padding = .{ .bottom = 8 }, .child = cx.make(kete.Text{
            .text = locale.text("Keyboard shortcuts"),
            .style = .{ .size = 22, .color = t.on_surface },
            .wrap = false,
        }) });
        for (all, rows[1..]) |s, *row| {
            var caps: std.ArrayList(kete.Widget) = .empty;
            for (s.keys, 0..) |k, i| {
                if (i > 0) caps.append(cx.arena, cx.make(kete.Text{ .text = "+", .style = .{ .color = t.on_surface_variant } })) catch {};
                caps.append(cx.arena, cx.make(kete.RoundedBox{
                    .color = t.surface_container_highest,
                    .border_width = 1,
                    .border_color = t.outline_variant,
                    .radius = .all(6),
                    .child = cx.make(kete.Padding{ .padding = .symmetric(10, 4), .child = cx.make(kete.Text{
                        .text = k,
                        .style = .{ .color = t.on_surface },
                        .wrap = false,
                    }) }),
                })) catch {};
            }
            row.* = cx.make(kete.SizedBox{ .height = row_height, .child = cx.make(kete.Row{
                .spacing = 16,
                .cross_axis_alignment = .center,
                .children = &.{
                    cx.make(kete.SizedBox{ .width = 170, .child = cx.make(kete.Row{
                        .fill = false,
                        .spacing = 6,
                        .cross_axis_alignment = .center,
                        .children = caps.items,
                    }) }),
                    cx.make(kete.Expanded{ .child = cx.make(kete.Text{ .text = s.what, .style = .{ .color = t.on_surface } }) }),
                },
            }) });
        }
        return cx.make(kete.RoundedBox{
            .color = t.surface_container,
            .border_width = 1,
            .border_color = t.outline_variant,
            .radius = .all(24),
            .child = cx.make(kete.Padding{ .padding = .all(24), .child = cx.make(kete.Column{
                .fill = false,
                .cross_axis_alignment = .stretch,
                .children = &rows,
            }) }),
        });
    }
};

/// The card as the shell has it: its panel, and whether it shows.
pub const Card = struct {
    panel: *kete_panel.Panel,
    shown: bool = false,

    pub const width = card_width;
    pub const height = 24 * 2 + 40 + count * row_height;

    /// Its picture.
    pub fn draw(c: *Card, now_ns: u64) kete_panel.Picture {
        c.panel.followTheme();
        return c.panel.draw(width, height, now_ns, View{});
    }
};
