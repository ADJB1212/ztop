const std = @import("std");
const ztop = @import("ztop");
const config = @import("ztop").config;
const render = @import("ztop").render;
const tui = @import("ztop").tui;

fn testTui(frame_buf: []u8) tui.Tui {
    return .{
        .original_termios = std.mem.zeroes(std.posix.termios),
        .io = std.testing.io,
        .in = std.Io.File.stdin(),
        .out = std.Io.File.stdout(),
        .features = .{ .synchronized_output = false },
        .cursor_visible = false,
        .cursor_style = .steady_block,
        .frame_active = true,
        .nerd_fonts = false,
        .current_style = null,
        .frame_buf = frame_buf,
        .frame_len = 0,
        .allocator = std.testing.allocator,
        .cursor_buf = undefined,
        .style_buf = undefined,
        .print_buf = undefined,
    };
}

fn stripStyles(text: []const u8, buf: []u8) []const u8 {
    var i: usize = 0;
    var len: usize = 0;
    while (i < text.len) {
        if (text[i] == '\x1b' and i + 1 < text.len and text[i + 1] == '[') {
            i += 2;
            while (i < text.len and !(text[i] >= 0x40 and text[i] <= 0x7e)) : (i += 1) {}
            if (i < text.len) i += 1;
        } else {
            buf[len] = text[i];
            len += 1;
            i += 1;
        }
    }
    return buf[0..len];
}

test "connection endpoints bracket IPv6 and preserve ports when shortened" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("[2001:db8::1]:443", render.connections.formatEndpoint(&buf, "2001:db8::1", 443, 64));
    try std.testing.expectEqualStrings("127.0.0.1:8080", render.connections.formatEndpoint(&buf, "127.0.0.1", 8080, 64));
    const shortened = render.connections.formatEndpoint(&buf, "fe80:17::8bd:4c0e:39b6:5e94", 65535, 24);
    try std.testing.expectEqual(@as(usize, 24), shortened.len);
    try std.testing.expect(std.mem.indexOf(u8, shortened, "...") != null);
    try std.testing.expect(std.mem.endsWith(u8, shortened, "]:65535"));
    try std.testing.expectEqualStrings("::", render.connections.formatEndpoint(&buf, "::", 0, 64));
}

test "connection headers and long IPv6 rows fit narrow and wide terminals" {
    var conn: ztop.sysinfo.common.NetConnection = .{ .protocol = .tcp6, .state = .established, .pid = 1234567 };
    const local = "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff";
    @memcpy(conn.local_addr[0..local.len], local);
    @memcpy(conn.remote_addr[0..local.len], local);
    conn.local_port = 65535;
    conn.remote_port = 65535;
    const name = "long-process-name-éééééééééé";
    @memcpy(conn.process_name[0..name.len], name);
    conn.process_name_len = name.len;
    const theme = config.themePreset(.default);
    for (0..241) |width| {
        const layout = render.connections.Layout.init(width);
        var header_len: usize = 0;
        for ([_]?ztop.sysinfo.common.NetConnection{ null, conn }, 0..) |value, row| {
            var frame_buf: [4096]u8 = undefined;
            var app_tui = testTui(&frame_buf);
            try render.connections.renderRow(&app_tui, theme, layout, value, row == 1);
            var plain_buf: [4096]u8 = undefined;
            const plain = stripStyles(frame_buf[0..app_tui.frame_len], &plain_buf);
            const len = try std.unicode.utf8CountCodepoints(plain);
            try std.testing.expect(len <= width);
            if (row == 0) header_len = len else try std.testing.expectEqual(header_len, len);
            try std.testing.expect(std.mem.indexOfScalar(u8, plain, '\n') == null);
        }
    }
}

test "SIMD graph levels agree with scalar quantization across vector tails" {
    const metrics = [_]?f32{ null, 0, -1, 0.001, 12.5, 33.3, 50, 99.999, 100, 101, 6.25, 75, 25 };
    const rates = [_]?u64{ null, 0, 1, 7, 8, 9, 15, 16, 17, 1024, std.math.maxInt(u64), 3, 100 };
    var levels: [metrics.len]u32 = undefined;
    for ([_]u16{ 0, 1, 2, 4, 255, 65535 }) |rows| {
        for (0..metrics.len + 1) |len| {
            render.historyGraphLevels(metrics[0..len], rows, levels[0..len]);
            for (metrics[0..len], levels[0..len]) |sample, level| {
                const value = sample orelse 0;
                const total: u32 = @as(u32, rows) * 8;
                const clamped = @max(0.0, @min(value, 100.0));
                const expected: u32 = if (rows == 0 or value <= 0) 0 else @max(1, @min(total, @as(u32, @intFromFloat(@ceil((clamped / 100.0) * @as(f32, @floatFromInt(total)))))));
                try std.testing.expectEqual(expected, level);
            }
            for ([_]u64{ 0, 1, 16, 1024, std.math.maxInt(u64) }) |maximum| {
                render.rateGraphLevels(rates[0..len], maximum, rows, levels[0..len]);
                for (rates[0..len], levels[0..len]) |sample, level| {
                    const value = sample orelse 0;
                    const total: u32 = @as(u32, rows) * 8;
                    const normalized = @as(f32, @floatFromInt(value)) / @as(f32, @floatFromInt(@max(maximum, 1)));
                    const scaled = @min(@as(f32, @floatFromInt(total)), @ceil(normalized * @as(f32, @floatFromInt(total))));
                    const expected: u32 = if (rows == 0 or value == 0 or maximum == 0) 0 else @max(1, @as(u32, @intFromFloat(scaled)));
                    try std.testing.expectEqual(expected, level);
                }
            }
        }
    }
}

test "ASCII clipping fast path preserves UTF8 and invalid input behavior" {
    try std.testing.expectEqualStrings("abcdefghijklmnopq", render.clipUtf8("abcdefghijklmnopqrstuvwxyz", 17));
    try std.testing.expectEqualStrings("abc", render.clipUtf8("abc", 50));
    try std.testing.expectEqualStrings("", render.clipUtf8("abc", 0));
    try std.testing.expectEqualStrings("abcé", render.clipUtf8("abcédef", 4));
    try std.testing.expectEqualStrings("abc", render.clipUtf8("abcédef", 3));
    try std.testing.expectEqualStrings("ab\xffc", render.clipUtf8("ab\xffcdef", 4));
}

test "frames buffer output with and without terminal synchronization" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    for ([_]bool{ false, true }) |synchronized| {
        const out = try tmp.dir.createFile(std.testing.io, "frame", .{});
        defer out.close(std.testing.io);
        var buf: [128]u8 = undefined;
        var app_tui = testTui(&buf);
        app_tui.out = out;
        app_tui.frame_active = false;
        app_tui.features.synchronized_output = synchronized;

        try app_tui.beginFrame();
        try app_tui.beginFrame();
        try app_tui.bufWrite("hello");
        try app_tui.bufWrite(" world");
        var actual: [128]u8 = undefined;
        try std.testing.expectEqualStrings("", try tmp.dir.readFile(std.testing.io, "frame", &actual));
        try app_tui.endFrame();
        try app_tui.endFrame();
        try std.testing.expectEqualStrings(
            if (synchronized) "\x1b[?2026hhello world\x1b[?2026l" else "hello world",
            try tmp.dir.readFile(std.testing.io, "frame", &actual),
        );
        try std.testing.expectEqual(false, app_tui.frame_active);
        try std.testing.expectEqual(@as(usize, 0), app_tui.frame_len);
    }
}

test "synchronized frames preserve markers across buffer flushes" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const out = try tmp.dir.createFile(std.testing.io, "frame", .{});
    defer out.close(std.testing.io);
    var buf: [12]u8 = undefined;
    var app_tui = testTui(&buf);
    app_tui.out = out;
    app_tui.frame_active = false;
    app_tui.features.synchronized_output = true;
    try app_tui.beginFrame();
    try app_tui.bufWrite("abc");
    try app_tui.bufWrite("longer than the frame buffer");
    try app_tui.bufWrite("xyz");
    try app_tui.endFrame();
    var actual: [128]u8 = undefined;
    try std.testing.expectEqualStrings("\x1b[?2026habclonger than the frame bufferxyz\x1b[?2026l", try tmp.dir.readFile(std.testing.io, "frame", &actual));
}

test "repeated UTF-8 glyphs and padding preserve style transitions" {
    var buf: [1024]u8 = undefined;
    var app_tui = testTui(&buf);
    const style: tui.Tui.Style = .{ .fg = .cyan };

    try app_tui.writeRepeated(style, "─", 3);
    try app_tui.writeRepeated(style, "█", 2);
    try app_tui.writeSpaces(4);
    try app_tui.writeRepeated(.{ .fg = .red }, ".", 2);

    try std.testing.expectEqualStrings("\x1b[0;36m───██    \x1b[0;31m..", buf[0..app_tui.frame_len]);
    try std.testing.expectEqual(tui.Tui.Style{ .fg = .red }, app_tui.current_style.?);
}

test "empty repeated runs leave output and style unchanged" {
    var buf: [128]u8 = undefined;
    var app_tui = testTui(&buf);

    try app_tui.writeRepeated(.{ .fg = .red }, "─", 0);
    try app_tui.writeRepeated(.{ .fg = .red }, "", 10);
    try app_tui.writeSpaces(0);

    try std.testing.expectEqual(@as(usize, 0), app_tui.frame_len);
    try std.testing.expectEqual(@as(?tui.Tui.Style, null), app_tui.current_style);
}

test "repeated glyphs and spaces handle multiple chunks" {
    var buf: [4096]u8 = undefined;
    var app_tui = testTui(&buf);

    try app_tui.writeRepeated(.{}, "─", 513);
    try app_tui.writeSpaces(257);

    try std.testing.expectEqual(@as(usize, 4 + 513 * 3 + 257), app_tui.frame_len);
    try std.testing.expectEqualStrings("\x1b[0m", buf[0..4]);
    for (0..513) |i| {
        try std.testing.expectEqualStrings("─", buf[4 + i * 3 ..][0..3]);
    }
    for (buf[4 + 513 * 3 .. app_tui.frame_len]) |byte| {
        try std.testing.expectEqual(@as(u8, ' '), byte);
    }
}

test "box borders support widths larger than the repeat buffer" {
    var buf: [8192]u8 = undefined;
    var app_tui = testTui(&buf);

    try app_tui.drawBoxStyled(1, 1, 600, 2, "", .{}, .{});

    const prefix = "\x1b[0m\x1b[1;1H╭";
    const middle = "╮\x1b[2;1H╰";
    const suffix = "╯\x1b[0m";
    const border_len = 598 * 3;
    const bottom_start = prefix.len + border_len + middle.len;
    try std.testing.expectEqual(prefix.len + border_len * 2 + middle.len + suffix.len, app_tui.frame_len);
    try std.testing.expectEqualStrings(prefix, buf[0..prefix.len]);
    try std.testing.expectEqualStrings(middle, buf[prefix.len + border_len .. bottom_start]);
    try std.testing.expectEqualStrings(suffix, buf[bottom_start + border_len .. app_tui.frame_len]);
    for (0..598) |i| {
        try std.testing.expectEqualStrings("─", buf[prefix.len + i * 3 ..][0..3]);
        try std.testing.expectEqualStrings("─", buf[bottom_start + i * 3 ..][0..3]);
    }
}

fn expectCursorBeforeText(output: []const u8, cursor: []const u8, text: []const u8) !void {
    const cursor_index = std.mem.indexOf(u8, output, cursor) orelse return error.MissingCursor;
    const text_index = std.mem.indexOfPos(u8, output, cursor_index, text) orelse return error.MissingText;
    try std.testing.expect(text_index > cursor_index);
}

test "process row cache skips unchanged visible content and preserves style" {
    var buf: [8192]u8 = undefined;
    var app_tui = testTui(&buf);
    var cache = render.ProcessTableCache.init(std.testing.allocator);
    defer cache.deinit();
    const region: render.ProcessTableCache.Region = .{ .x = 3, .y = 10, .width = 76, .height = 2 };
    const theme = config.themePreset(.default);
    const layout = render.planProcessTableLayout(config.ProcessColumns.defaultsMain(), region.width);
    var proc: ztop.sysinfo.ProcStats = .{ .pid = 42, .name_len = 4, .cpu_percent = 1.01 };
    @memcpy(proc.name_buf[0..4], "test");

    try cache.clearFrame(&app_tui, 80, 24, region);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, null);
    try expectCursorBeforeText(buf[0..app_tui.frame_len], "\x1b[10;3H", "test");

    try cache.clearFrame(&app_tui, 80, 24, region);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..app_tui.frame_len], "\x1b[2J") == null);
    app_tui.frame_len = 0;
    app_tui.current_style = .{ .fg = .magenta };
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, null);
    try std.testing.expectEqual(@as(usize, 0), app_tui.frame_len);
    proc.ppid = 100;
    proc.cpu_percent = 1.02;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, null);
    try std.testing.expectEqual(@as(usize, 0), app_tui.frame_len);
    try std.testing.expectEqual(tui.Tui.Style{ .fg = .magenta }, app_tui.current_style.?);

    proc.cpu_percent = 2;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, null);
    try expectCursorBeforeText(buf[0..app_tui.frame_len], "\x1b[10;3H", "2.0% CPU");
}

test "process row cache updates selection and clears removed rows once" {
    var buf: [8192]u8 = undefined;
    var app_tui = testTui(&buf);
    var cache = render.ProcessTableCache.init(std.testing.allocator);
    defer cache.deinit();
    const region: render.ProcessTableCache.Region = .{ .x = 3, .y = 10, .width = 76, .height = 3 };
    const theme = config.themePreset(.default);
    const layout = render.planProcessTableLayout(config.ProcessColumns.defaultsMain(), region.width);
    const first: ztop.sysinfo.ProcStats = .{ .pid = 42 };
    const second: ztop.sysinfo.ProcStats = .{ .pid = 43 };

    try cache.clearFrame(&app_tui, 80, 24, region);
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &first, true, "", 0, 8, null);
    try cache.renderRow(&app_tui, 3, 11, &theme, &layout, &second, false, "", 0, 8, null);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &first, false, "", 0, 8, null);
    try cache.renderRow(&app_tui, 3, 11, &theme, &layout, &second, true, "", 0, 8, null);
    try expectCursorBeforeText(buf[0..app_tui.frame_len], "\x1b[10;3H", "42");
    try expectCursorBeforeText(buf[0..app_tui.frame_len], "\x1b[11;3H", "43");

    app_tui.frame_len = 0;
    try cache.finishRows(&app_tui, 1);
    try std.testing.expect(std.mem.startsWith(u8, buf[0..app_tui.frame_len], "\x1b[11;3H"));
    try std.testing.expect(std.mem.indexOf(u8, buf[0..app_tui.frame_len], "43") == null);
    app_tui.frame_len = 0;
    try cache.finishRows(&app_tui, 1);
    try std.testing.expectEqual(@as(usize, 0), app_tui.frame_len);
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &second, false, "", 0, 8, null);
    try expectCursorBeforeText(buf[0..app_tui.frame_len], "\x1b[10;3H", "43");
}

test "process row cache tracks energy dependencies when other columns are hidden" {
    var buf: [8192]u8 = undefined;
    var app_tui = testTui(&buf);
    var cache = render.ProcessTableCache.init(std.testing.allocator);
    defer cache.deinit();
    const region: render.ProcessTableCache.Region = .{ .x = 3, .y = 10, .width = 76, .height = 1 };
    const theme = config.themePreset(.default);
    var layout: render.ProcessTableLayout = .{ .count = 1, .name_width = 67, .name_column_index = 1 };
    layout.columns[0] = .energy;
    layout.column_widths[0] = 9;
    var proc: ztop.sysinfo.ProcStats = .{ .pid = 42, .cpu_percent = 100 };
    try cache.clearFrame(&app_tui, 80, 24, region);
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, null);
    app_tui.frame_len = 0;
    proc.cpu_percent = 200;
    proc.pid = 43;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 16, null);
    try std.testing.expectEqual(@as(usize, 0), app_tui.frame_len);

    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, 20);
    try std.testing.expect(app_tui.frame_len > 0);
    app_tui.frame_len = 0;
    proc.cpu_percent = 100;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, 20);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..app_tui.frame_len], "1.75W") != null);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 16, 20);
    try std.testing.expect(app_tui.frame_len > 0);
}

test "process row cache includes tree prefixes theme columns and power" {
    var buf: [8192]u8 = undefined;
    var app_tui = testTui(&buf);
    var cache = render.ProcessTableCache.init(std.testing.allocator);
    defer cache.deinit();
    const region: render.ProcessTableCache.Region = .{ .x = 3, .y = 10, .width = 76, .height = 2 };
    var theme = config.themePreset(.default);
    var columns = config.ProcessColumns.defaultsMain();
    var layout = render.planProcessTableLayout(columns, region.width);
    const proc: ztop.sysinfo.ProcStats = .{ .pid = 42, .cpu_percent = 100 };
    try cache.clearFrame(&app_tui, 80, 24, region);
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, 20);

    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "|- ", 3, 8, 20);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..app_tui.frame_len], "|- ") != null);
    app_tui.frame_len = 0;
    theme.text = .magenta;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "|- ", 3, 8, 20);
    try std.testing.expect(app_tui.frame_len > 0);

    columns.energy = true;
    layout = render.planProcessTableLayout(columns, region.width);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "|- ", 3, 8, 20);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..app_tui.frame_len], "1.75W") != null);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "|- ", 3, 8, 40);
    try std.testing.expect(std.mem.indexOf(u8, buf[0..app_tui.frame_len], "3.50W") != null);
}

test "process row cache invalidates after overlays and geometry changes" {
    var buf: [8192]u8 = undefined;
    var app_tui = testTui(&buf);
    var cache = render.ProcessTableCache.init(std.testing.allocator);
    defer cache.deinit();
    var region: render.ProcessTableCache.Region = .{ .x = 3, .y = 10, .width = 76, .height = 2 };
    const theme = config.themePreset(.default);
    const layout = render.planProcessTableLayout(config.ProcessColumns.defaultsMain(), region.width);
    const proc: ztop.sysinfo.ProcStats = .{ .pid = 42 };
    try cache.clearFrame(&app_tui, 80, 24, region);
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, null);

    try cache.clearFrame(&app_tui, 80, 24, null);
    try cache.clearFrame(&app_tui, 80, 24, region);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 10, &theme, &layout, &proc, false, "", 0, 8, null);
    try std.testing.expect(app_tui.frame_len > 0);

    region.y = 11;
    try cache.clearFrame(&app_tui, 80, 24, region);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 11, &theme, &layout, &proc, false, "", 0, 8, null);
    try expectCursorBeforeText(buf[0..app_tui.frame_len], "\x1b[11;3H", "42");
    try cache.clearFrame(&app_tui, 80, 25, region);
    app_tui.frame_len = 0;
    try cache.renderRow(&app_tui, 3, 11, &theme, &layout, &proc, false, "", 0, 8, null);
    try std.testing.expect(app_tui.frame_len > 0);
}

test "launch path shortens only a leading home directory before clipping" {
    var frame: [512]u8 = undefined;
    var plain: [512]u8 = undefined;
    var app_tui = testTui(&frame);
    const theme = config.themePreset(.default);
    var layout: render.ProcessTableLayout = .{ .count = 1, .home_dir = "/Users/amy" };
    layout.columns[0] = .launch_path;
    layout.column_widths[0] = 16;
    for ([_][]const u8{
        "/Users/amy/bin/tool -v", "/Users/amy", "/Users/amy2/bin", "cmd /Users/amy", "",
    }, [_][]const u8{
        "~/bin/tool -v   ", "~               ", "/Users/amy2/bin ", "cmd /Users/amy  ", "-               ",
    }) |command, expected| {
        var proc: ztop.sysinfo.ProcStats = .{ .pid = 1, .launch_cmd_len = @intCast(command.len) };
        @memcpy(proc.launch_cmd_buf[0..command.len], command);
        app_tui.frame_len = 0;
        try render.renderProcessRow(&app_tui, &theme, &layout, &proc, false, "", 0, 8, null);
        try std.testing.expectEqualStrings(expected, stripStyles(frame[0..app_tui.frame_len], &plain));
    }
}

test "process memory column uses the displayed system total in raw mode" {
    var frame: [512]u8 = undefined;
    var plain: [512]u8 = undefined;
    var app_tui = testTui(&frame);
    const theme = config.themePreset(.default);
    var layout: render.ProcessTableLayout = .{ .count = 1 };
    layout.columns[0] = .mem;
    layout.column_widths[0] = render.processColumnWidth(.mem);
    const proc: ztop.sysinfo.ProcStats = .{ .pid = 1, .mem_percent = 12.5 };
    for ([_]?u64{ null, 4 << 30, 16 << 30, 0 }, [_][]const u8{
        " 12.5% MEM", "   512.0MB", "     2.0GB", "         -",
    }) |total, expected| {
        app_tui.frame_len = 0;
        layout.memory_total = total;
        try render.renderProcessRow(&app_tui, &theme, &layout, &proc, false, "", 0, 8, null);
        try std.testing.expectEqualStrings(expected, stripStyles(frame[0..app_tui.frame_len], &plain));
    }
}

test "planProcessTableLayout keeps enabled columns when width allows" {
    var columns = config.ProcessColumns.defaultsMain();
    columns.ppid = true;

    const layout = render.planProcessTableLayout(columns, 48);

    try std.testing.expectEqual(@as(usize, 5), layout.count);
    try std.testing.expectEqual(@as(usize, 8), layout.name_width);
    try std.testing.expectEqual(@as(usize, 0), layout.dropped_count);
    try std.testing.expectEqual(@as(usize, 2), layout.name_column_index);
    try std.testing.expectEqual(config.ProcessColumn.pid, layout.columns[0]);
    try std.testing.expectEqual(config.ProcessColumn.ppid, layout.columns[1]);
    try std.testing.expectEqual(config.ProcessColumn.cpu, layout.columns[2]);
    try std.testing.expectEqual(config.ProcessColumn.mem, layout.columns[3]);
    try std.testing.expectEqual(config.ProcessColumn.threads, layout.columns[4]);
    try std.testing.expectEqual(render.processColumnWidth(.cpu), layout.column_widths[2]);
}

test "planProcessTableLayout drops trailing columns to preserve name width" {
    const layout = render.planProcessTableLayout(config.ProcessColumns.all(), 40);

    try std.testing.expectEqual(@as(usize, 2), layout.count);
    try std.testing.expectEqual(@as(usize, 28), layout.name_width);
    try std.testing.expectEqual(@as(usize, 9), layout.dropped_count);
    try std.testing.expect(layout.name_width >= render.min_process_name_width);
    try std.testing.expectEqual(config.ProcessColumn.pid, layout.columns[0]);
    try std.testing.expectEqual(config.ProcessColumn.ppid, layout.columns[1]);
}

test "planProcessTableLayout gives launch_path extra width from leftover space" {
    var columns = config.ProcessColumns.none();
    columns.pid = true;
    columns.launch_path = true;
    columns.cpu = true;

    const layout = render.planProcessTableLayout(columns, 80);

    // fixed_width = pid(6) + launch_path(24) + cpu(10) = 40, remaining = 40
    // remaining > default_process_name_width(20), so name gets 20 and launch_path gets the rest.
    try std.testing.expectEqual(@as(usize, 20), layout.name_width);
    try std.testing.expectEqual(@as(usize, 20), layout.launch_path_extra);
    try std.testing.expectEqual(@as(usize, 44), layout.column_widths[1]);
}

test "process disk rates use fixed-width aligned units" {
    var bytes_buf: [32]u8 = undefined;
    var kib_buf: [32]u8 = undefined;
    var mib_buf: [32]u8 = undefined;

    const bytes = render.formatProcessRate(&bytes_buf, 'R', 0);
    const kib = render.formatProcessRate(&kib_buf, 'R', 1024);
    const mib = render.formatProcessRate(&mib_buf, 'W', 2 * 1024 * 1024);

    try std.testing.expectEqualStrings(" R    0.0 B/s", bytes);
    try std.testing.expectEqualStrings(" R    1.0KB/s", kib);
    try std.testing.expectEqualStrings(" W    2.0MB/s", mib);
    try std.testing.expectEqual(render.processColumnWidth(.disk_read), bytes.len);
    try std.testing.expectEqual(render.processColumnWidth(.disk_read), kib.len);
    try std.testing.expectEqual(render.processColumnWidth(.disk_write), mib.len);
}

test "diskUsagePercent reports used out of total capacity" {
    try std.testing.expectEqual(@as(f32, 0), ztop.sysinfo.common.diskUsagePercent(.{}));
    try std.testing.expectEqual(@as(f32, 25), ztop.sysinfo.common.diskUsagePercent(.{
        .capacity_used_bytes = 256,
        .capacity_total_bytes = 1024,
    }));
}

test "planProcessTableLayout handles zero available width" {
    const layout = render.planProcessTableLayout(config.ProcessColumns.all(), 0);

    try std.testing.expectEqual(@as(usize, 0), layout.count);
    try std.testing.expectEqual(@as(usize, 0), layout.name_width);
    try std.testing.expectEqual(config.process_column_order.len, layout.dropped_count);
}

test "planProcessTableLayout with no fixed columns gives all width to name" {
    const layout = render.planProcessTableLayout(config.ProcessColumns.none(), 17);

    try std.testing.expectEqual(@as(usize, 0), layout.count);
    try std.testing.expectEqual(@as(usize, 17), layout.name_width);
    try std.testing.expectEqual(@as(usize, 0), layout.dropped_count);
}

test "formatProcessRate returns empty when destination is too small" {
    var tiny: [4]u8 = undefined;
    try std.testing.expectEqualStrings("", render.formatProcessRate(&tiny, 'R', std.math.maxInt(u64)));
}

test "renderDualRateBox shows SSD health below disk usage with a spacer before live rates" {
    var read_history: ztop.history.RateHistory = .{};
    var write_history: ztop.history.RateHistory = .{};
    read_history.append(512);
    write_history.append(256);

    var frame_buf: [32 * 1024]u8 = undefined;
    var app_tui = testTui(&frame_buf);

    try render.renderDualRateBox(
        &app_tui,
        config.themePreset(.default),
        1,
        1,
        80,
        12,
        "Disk I/O",
        .bright_blue,
        .{
            .label = "READ",
            .short_label = "R ",
            .rate_bytes_ps = 512,
            .history = &read_history,
            .color = .bright_blue,
        },
        .{
            .label = "WRITE",
            .short_label = "W ",
            .rate_bytes_ps = 256,
            .history = &write_history,
            .color = .bright_cyan,
        },
        &.{.{ .text = "SSD Health: 97%", .style = .{} }},
        .{
            .label = "USED",
            .short_label = "U ",
            .used_bytes = 256 * 1024 * 1024 * 1024,
            .total_bytes = 1024 * 1024 * 1024 * 1024,
            .color = .bright_blue,
        },
        false,
    );

    const output = app_tui.frame_buf[0..app_tui.frame_len];
    try expectCursorBeforeText(output, "\x1b[2;3H", "USED ");
    try expectCursorBeforeText(output, "\x1b[3;3H", "SSD Health: 97%");
    try expectCursorBeforeText(output, "\x1b[5;3H", "READ ");
    try expectCursorBeforeText(output, "\x1b[6;3H", "WRITE ");
    try std.testing.expect(std.mem.indexOf(u8, output, "U ") == null);
}
