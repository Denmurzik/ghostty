//! Hidden Win32 system caret for accessibility and input tools.
//!
//! Exposes the terminal cursor position via `CreateCaret` / `SetCaretPos` /
//! `DestroyCaret` without calling `ShowCaret`, so `GetGUIThreadInfo` and
//! `OBJID_CARET` track the cursor in real time without GDI drawing over the
//! D3D11 swap chain. All Win32 caret calls run strictly on the UI thread and
//! only while the surface window holds keyboard focus.
const std = @import("std");
const win32 = @import("win32");
const apprt = @import("../../apprt.zig");
const Surface = @import("Surface.zig");

/// Width of the hidden system caret in physical pixels.
pub const caret_width: i32 = 2;

/// Per-surface caret tracking state (UI thread only).
pub const State = struct {
    created: bool = false,
    last_x: i32 = std.math.minInt(i32),
    last_y: i32 = std.math.minInt(i32),
    last_h: i32 = 0,
};

pub const CaretGeometry = struct {
    x: i32,
    y: i32,
    height: i32,
};

/// Convert core's unscaled `IMEPos` (where `pos.y` is the cell bottom) into
/// physical client-pixel caret coordinates (where `y` is the cell top).
pub fn caretRectFromImePoint(pos: apprt.IMEPos, scale_x: f64, scale_y: f64) CaretGeometry {
    const top = scaled(pos.y - pos.height, scale_y);
    const bottom = scaled(pos.y, scale_y);
    return .{
        .x = scaled(pos.x, scale_x),
        .y = top,
        .height = @max(1, bottom - top),
    };
}

fn scaled(v: f64, scale: f64) i32 {
    return @intFromFloat(@round(v * scale));
}

/// Synchronize the hidden Win32 caret with the core terminal cursor.
/// Must be called on the UI thread only.
pub fn sync(surface: *Surface) void {
    if (!surface.initialized or surface.hwnd_destroyed) return;
    if (win32.user32.GetFocus() != surface.hwnd) return;

    const pos = surface.core_surface.imePoint();
    const scale = surface.content_scale;
    const geom = caretRectFromImePoint(pos, scale.x, scale.y);

    const state = &surface.caret_state;
    if (!state.created or state.last_h != geom.height) {
        // Never call ShowCaret: CreateCaret alone registers the caret for
        // GetGUIThreadInfo / OBJID_CARET while keeping GDI painting hidden.
        if (win32.user32.CreateCaret(surface.hwnd, null, caret_width, geom.height) == 0) return;
        state.created = true;
        state.last_h = geom.height;
        _ = win32.user32.SetCaretPos(geom.x, geom.y);
        state.last_x = geom.x;
        state.last_y = geom.y;
    } else if (geom.x != state.last_x or geom.y != state.last_y) {
        _ = win32.user32.SetCaretPos(geom.x, geom.y);
        state.last_x = geom.x;
        state.last_y = geom.y;
    }
}

/// Destroy the Win32 caret if this surface currently owns it.
/// Must be called on the UI thread only.
pub fn destroy(surface: *Surface) void {
    const state = &surface.caret_state;
    if (!state.created) return;
    _ = win32.user32.DestroyCaret();
    state.* = .{};
}

test "win32 caret: 1x scale uses cell top Y rather than cell bottom" {
    const pos: apprt.IMEPos = .{ .x = 44, .y = 38, .width = 0, .height = 18 };
    const geom = caretRectFromImePoint(pos, 1.0, 1.0);
    try std.testing.expectEqual(@as(i32, 44), geom.x);
    try std.testing.expectEqual(@as(i32, 20), geom.y);
    try std.testing.expectEqual(@as(i32, 18), geom.height);
}

test "win32 caret: HiDPI 1.5x and 2x scaling" {
    const pos: apprt.IMEPos = .{ .x = 10, .y = 20, .width = 8, .height = 16 };

    const g15 = caretRectFromImePoint(pos, 1.5, 1.5);
    try std.testing.expectEqual(@as(i32, 15), g15.x);
    try std.testing.expectEqual(@as(i32, 6), g15.y);
    try std.testing.expectEqual(@as(i32, 24), g15.height);

    const g20 = caretRectFromImePoint(pos, 2.0, 2.0);
    try std.testing.expectEqual(@as(i32, 20), g20.x);
    try std.testing.expectEqual(@as(i32, 8), g20.y);
    try std.testing.expectEqual(@as(i32, 32), g20.height);
}

test "win32 caret: zero or tiny cell height clamps to at least 1 pixel" {
    const zero_h: apprt.IMEPos = .{ .x = 12, .y = 16, .width = 0, .height = 0 };
    const g0 = caretRectFromImePoint(zero_h, 1.0, 1.0);
    try std.testing.expectEqual(@as(i32, 12), g0.x);
    try std.testing.expectEqual(@as(i32, 16), g0.y);
    try std.testing.expectEqual(@as(i32, 1), g0.height);

    const tiny_h: apprt.IMEPos = .{ .x = 5, .y = 10, .width = 0, .height = 0.1 };
    const g_tiny = caretRectFromImePoint(tiny_h, 1.0, 1.0);
    try std.testing.expectEqual(@as(i32, 1), g_tiny.height);
}
