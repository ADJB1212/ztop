const std = @import("std");

pub const CpuStats = struct {
    usage_percent: f32,
    cores: u32,
    per_core_usage: []const f32 = &.{},
};

pub const CpuEfficiencyClass = enum {
    performance,
    efficiency,
    balanced,
    unknown,
};

pub const CpuLogicalCore = struct {
    logical_id: u16,
    physical_id: u16,
    package_id: u16 = 0,
    numa_node_id: i16 = -1,
    thread_index: u8 = 0,
    threads_per_core: u8 = 1,
    shared_cache_group_id: i16 = -1,
    shared_cache_level: u8 = 0,
    shared_cache_logical_count: u16 = 0,
    efficiency_class: CpuEfficiencyClass = .unknown,
};

pub const CpuTopology = struct {
    logical_cores: []const CpuLogicalCore = &.{},
    physical_rows: []const CpuTopologyRow = &.{},
    lines: []const CpuTopologyLine = &.{},
    physical_cores: u16 = 0,
    package_count: u16 = 1,
    numa_node_count: u16 = 0,
    has_numa: bool = false,
    has_smt: bool = false,
    has_cache_groups: bool = false,
    has_efficiency_classes: bool = false,
};

pub const CpuTopologyRow = struct {
    physical_id: u16,
    package_id: u16,
    numa_node_id: i16,
    shared_cache_group_id: i16,
    shared_cache_level: u8,
    efficiency_class: CpuEfficiencyClass,

    fn efficiencySortKey(class: CpuEfficiencyClass) u8 {
        return switch (class) {
            .performance => 0,
            .balanced => 1,
            .efficiency => 2,
            .unknown => 3,
        };
    }

    fn lessThan(_: void, a: CpuTopologyRow, b: CpuTopologyRow) bool {
        const a_numa = if (a.numa_node_id >= 0) a.numa_node_id else std.math.maxInt(i16);
        const b_numa = if (b.numa_node_id >= 0) b.numa_node_id else std.math.maxInt(i16);
        if (a_numa != b_numa) return a_numa < b_numa;
        if (a.package_id != b.package_id) return a.package_id < b.package_id;
        const a_eff = efficiencySortKey(a.efficiency_class);
        const b_eff = efficiencySortKey(b.efficiency_class);
        if (a_eff != b_eff) return a_eff < b_eff;
        if (a.shared_cache_level != b.shared_cache_level) return a.shared_cache_level < b.shared_cache_level;
        if (a.shared_cache_group_id != b.shared_cache_group_id) return a.shared_cache_group_id < b.shared_cache_group_id;
        return a.physical_id < b.physical_id;
    }

    fn sameSection(a: CpuTopologyRow, b: CpuTopologyRow) bool {
        return a.package_id == b.package_id and
            a.numa_node_id == b.numa_node_id and
            a.shared_cache_group_id == b.shared_cache_group_id and
            a.shared_cache_level == b.shared_cache_level and
            a.efficiency_class == b.efficiency_class;
    }
};

pub const CpuTopologyLine = union(enum) {
    header: CpuTopologyRow,
    row: CpuTopologyRow,
};

pub const CpuTopologyCache = struct {
    rows: [MAX_CORES]CpuTopologyRow = undefined,
    row_count: usize = 0,
    lines: [MAX_CORES * 2]CpuTopologyLine = undefined,
    line_count: usize = 0,

    pub fn build(self: *CpuTopologyCache, logical_cores: []const CpuLogicalCore) void {
        self.row_count = 0;
        self.line_count = 0;
        var seen: [MAX_CORES]bool = @splat(false);
        for (logical_cores) |core| {
            if (core.physical_id >= MAX_CORES or seen[core.physical_id]) continue;
            seen[core.physical_id] = true;
            self.rows[self.row_count] = .{
                .physical_id = core.physical_id,
                .package_id = core.package_id,
                .numa_node_id = core.numa_node_id,
                .shared_cache_group_id = core.shared_cache_group_id,
                .shared_cache_level = core.shared_cache_level,
                .efficiency_class = core.efficiency_class,
            };
            self.row_count += 1;
        }
        std.mem.sort(CpuTopologyRow, self.rows[0..self.row_count], {}, CpuTopologyRow.lessThan);

        for (self.rows[0..self.row_count], 0..) |row, idx| {
            if (idx == 0 or !CpuTopologyRow.sameSection(self.rows[idx - 1], row)) {
                self.lines[self.line_count] = .{ .header = row };
                self.line_count += 1;
            }
            self.lines[self.line_count] = .{ .row = row };
            self.line_count += 1;
        }
    }
};

pub const MemStats = struct {
    total: u64,
    used: u64,
    free: u64,
    cached: u64 = 0,
    buffered: u64 = 0,
    swap_total: u64 = 0,
    swap_used: u64 = 0,
};

pub const DiskStats = struct {
    ssd_health_percent: ?u8 = null,
    ssd_warning: bool = false,
    read_bytes_ps: u64 = 0,
    write_bytes_ps: u64 = 0,
    capacity_used_bytes: u64 = 0,
    capacity_total_bytes: u64 = 0,
};

pub fn diskUsagePercent(disk: DiskStats) f32 {
    if (disk.capacity_total_bytes == 0) return 0;
    return @as(f32, @floatFromInt(disk.capacity_used_bytes)) / @as(f32, @floatFromInt(disk.capacity_total_bytes)) * 100.0;
}

pub const WifiGeneration = enum(u8) {
    unknown,
    legacy,
    wifi4,
    wifi5,
    wifi6,
    wifi6e,
    wifi7,

    pub fn label(self: @This()) ?[]const u8 {
        return switch (self) {
            .unknown => null,
            .legacy => "legacy",
            .wifi4 => "4",
            .wifi5 => "5",
            .wifi6 => "6",
            .wifi6e => "6E",
            .wifi7 => "7",
        };
    }
};

pub const WifiDetails = struct {
    ssid_buf: [64]u8 = std.mem.zeroes([64]u8),
    ssid_len: u8 = 0,
    generation: WifiGeneration = .unknown,

    pub fn ssid(self: *const @This()) []const u8 {
        return self.ssid_buf[0..self.ssid_len];
    }

    pub fn hasInfo(self: *const @This()) bool {
        return self.ssid_len > 0 or self.generation != .unknown;
    }
};

pub const NetStats = struct {
    rx_bytes_ps: u64 = 0,
    tx_bytes_ps: u64 = 0,
    rx_bytes: u64 = 0,
    tx_bytes: u64 = 0,
    wifi: WifiDetails = .{},
};

pub const ThermalStats = struct {
    ssd_temp: ?f32 = null,
    cpu_temp: ?f32 = null,
    gpu_temp: ?f32 = null,
};

pub const GpuVendor = enum {
    apple,
    unknown,
};

pub const GpuBackend = enum {
    iokit,
    unknown,
};

pub const GpuStats = struct {
    index: u8 = 0,
    vendor: GpuVendor = .unknown,
    backend: GpuBackend = .unknown,
    name_buf: [96]u8 = std.mem.zeroes([96]u8),
    name_len: u8 = 0,
    utilization_percent: ?f32 = null,
    temperature_c: ?f32 = null,
    power_draw_w: ?f32 = null,
    power_window_seconds: ?f32 = null,
    memory_used_bytes: ?u64 = null,
    memory_allocated_bytes: ?u64 = null,
    memory_total_bytes: ?u64 = null,
    core_count: ?u32 = null,

    pub fn name(self: *const GpuStats) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

pub const BatteryStatus = enum {
    unknown,
    charging,
    discharging,
    full,
};

pub const BatteryStats = struct {
    charge_percent: ?f32 = null,
    power_draw_w: ?f32 = null,
    power_window_seconds: ?f32 = null,
    status: BatteryStatus = .unknown,
};

pub const ProcState = enum {
    running,
    sleeping,
    disk_sleep,
    stopped,
    tracing_stop,
    zombie,
    dead,
    idle,
    unknown,
};

pub const ProcStats = struct {
    disk_read_ps: u64 = 0,
    disk_write_ps: u64 = 0,
    wakeups_ps: u64 = 0,
    context_switches_ps: u64 = 0,
    pid: u32,
    ppid: u32 = 0,
    threads: u32 = 0,
    cpu_percent: f32 = 0,
    mem_percent: f32 = 0,
    launch_cmd_len: u16 = 0,
    name_len: u8 = 0,
    state: ProcState = .unknown,
    name_buf: [64]u8 = std.mem.zeroes([64]u8),
    launch_cmd_buf: [256]u8 = std.mem.zeroes([256]u8),

    pub fn name(self: *const ProcStats) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    pub fn launchCommand(self: *const ProcStats) []const u8 {
        return self.launch_cmd_buf[0..self.launch_cmd_len];
    }
};

pub const NetConnState = enum {
    established,
    syn_sent,
    syn_recv,
    fin_wait1,
    fin_wait2,
    time_wait,
    closed,
    close_wait,
    last_ack,
    listen,
    closing,
    unknown,
};

pub const NetProtocol = enum {
    tcp,
    udp,
    tcp6,
    udp6,
    unknown,
};

pub const NetConnection = struct {
    protocol: NetProtocol,
    local_addr: [46]u8 = std.mem.zeroes([46]u8),
    local_port: u16 = 0,
    remote_addr: [46]u8 = std.mem.zeroes([46]u8),
    remote_port: u16 = 0,
    state: NetConnState = .unknown,
    pid: u32 = 0,
    process_name: [64]u8 = std.mem.zeroes([64]u8),
    process_name_len: u8 = 0,

    pub fn name(self: *const NetConnection) []const u8 {
        return self.process_name[0..self.process_name_len];
    }
};

pub const ThreadStats = struct {
    tid: u64,
    name_buf: [64]u8 = std.mem.zeroes([64]u8),
    name_len: u8 = 0,
    cpu_percent: f32 = 0,
    state: ProcState = .unknown,

    pub fn name(self: *const ThreadStats) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

pub const ProcCpuEntry = struct {
    pid: u32,
    ppid: u32 = 0,
    open_files: ?u32 = null,
    proc_start_abstime: u64 = 0,
    cpu_total: u64,
    disk_read: u64 = 0,
    disk_write: u64 = 0,
    wakeups: u64 = 0,
    context_switches: u64 = 0,
    name_buf: [64]u8 = std.mem.zeroes([64]u8),
    name_len: u8 = 0,
    launch_cmd_buf: [256]u8 = std.mem.zeroes([256]u8),
    launch_cmd_len: u16 = 0,
    launch_cmd_fetched: bool = false,
};

pub const ThreadCpuEntry = struct {
    tid: u64,
    cpu_total: u64,
};

pub const MAX_CORES = 256;
pub const MAX_PROCS = 2048;
pub const MAX_THREADS = 1024;

pub const SortBy = enum {
    cpu,
    mem,
    pid,
    name,
    disk_read,
    disk_write,
    wakeups,
};

fn wakeupScore(proc: *const ProcStats) f64 {
    return @floatFromInt(proc.wakeups_ps +| (proc.context_switches_ps / 2));
}

pub inline fn kbToBytes(x: usize) usize {
    return x << 10;
}

fn procOrder(sort_by: SortBy, a: *const ProcStats, b: *const ProcStats) std.math.Order {
    return switch (sort_by) {
        .cpu => if (a.cpu_percent > b.cpu_percent) .lt else if (a.cpu_percent < b.cpu_percent) .gt else .eq,
        .mem => if (a.mem_percent > b.mem_percent) .lt else if (a.mem_percent < b.mem_percent) .gt else .eq,
        .pid => std.math.order(a.pid, b.pid),
        .name => std.mem.order(u8, a.name(), b.name()),
        .disk_read => std.math.order(b.disk_read_ps, a.disk_read_ps),
        .disk_write => std.math.order(b.disk_write_ps, a.disk_write_ps),
        .wakeups => blk: {
            const a_score = wakeupScore(a);
            const b_score = wakeupScore(b);
            break :blk if (a_score > b_score) .lt else if (a_score < b_score) .gt else .eq;
        },
    };
}

pub fn sortProcStats(slice: []ProcStats, sort_by: SortBy) void {
    if (slice.len < 2) return;
    var ordered: usize = 1;
    while (ordered < slice.len and procOrder(sort_by, &slice[ordered - 1], &slice[ordered]) != .gt) : (ordered += 1) {}
    if (ordered == slice.len) return;

    if (slice.len <= MAX_PROCS) {
        var indices: [MAX_PROCS]u16 = undefined;
        for (indices[0..slice.len], 0..) |*index, i| index.* = @intCast(i);

        const IndirectContext = struct {
            procs: []const ProcStats,
            sort_by: SortBy,

            pub fn lessThan(self: @This(), a_index: u16, b_index: u16) bool {
                const a = &self.procs[@intCast(a_index)];
                const b = &self.procs[@intCast(b_index)];
                return switch (procOrder(self.sort_by, a, b)) {
                    .lt => true,
                    .gt => false,
                    .eq => a_index < b_index,
                };
            }
        };

        std.mem.sortUnstable(
            u16,
            indices[0..slice.len],
            IndirectContext{ .procs = slice, .sort_by = sort_by },
            IndirectContext.lessThan,
        );

        for (0..slice.len) |cycle_start| {
            if (indices[cycle_start] == cycle_start) continue;

            const displaced = slice[cycle_start];
            var destination = cycle_start;
            while (true) {
                const source_index = indices[destination];
                indices[destination] = @intCast(destination);
                if (source_index == cycle_start) {
                    slice[destination] = displaced;
                    break;
                }
                slice[destination] = slice[@intCast(source_index)];
                destination = @intCast(source_index);
            }
        }
        return;
    }

    const DirectContext = struct {
        sort_by: SortBy,

        pub fn lessThan(self: @This(), a: ProcStats, b: ProcStats) bool {
            return procOrder(self.sort_by, &a, &b) == .lt;
        }
    };
    std.mem.sort(ProcStats, slice, DirectContext{ .sort_by = sort_by }, DirectContext.lessThan);
}

pub fn filterProcStatsByLaunchCommandSubstring(slice: []ProcStats, needle_list: []const u8) []ProcStats {
    if (needleListEmpty(needle_list)) return slice;

    var write_idx: usize = 0;
    for (slice) |*proc| {
        if (matchesAnyLaunchCommandSubstring(proc.launchCommand(), needle_list)) continue;
        slice[write_idx] = proc.*;
        write_idx += 1;
    }

    return slice[0..write_idx];
}

fn needleListEmpty(needle_list: []const u8) bool {
    var needles = std.mem.splitScalar(u8, needle_list, ',');
    while (needles.next()) |needle_raw| {
        if (std.mem.trim(u8, needle_raw, " \t").len > 0) return false;
    }
    return true;
}

fn matchesAnyLaunchCommandSubstring(command: []const u8, needle_list: []const u8) bool {
    var needles = std.mem.splitScalar(u8, needle_list, ',');
    while (needles.next()) |needle_raw| {
        const needle = std.mem.trim(u8, needle_raw, " \t");
        if (needle.len == 0) continue;
        if (std.mem.indexOf(u8, command, needle) != null) return true;
    }
    return false;
}

pub fn sortThreadStats(slice: []ThreadStats) void {
    const Context = struct {
        pub fn lessThan(_: @This(), a: ThreadStats, b: ThreadStats) bool {
            return a.cpu_percent > b.cpu_percent;
        }
    };
    std.mem.sort(ThreadStats, slice, Context{}, Context.lessThan);
}
