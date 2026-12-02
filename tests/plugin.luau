--!nonstrict
-- Tests with a stubbed noctalia table, run through tests/run.sh.

local failed = 0
local function check(name, got, want)
	if got ~= want then
		failed += 1
		print("FAIL " .. name .. ": got " .. tostring(got) .. ", want " .. tostring(want))
	end
end

local function line(name, read, written)
	-- major minor name, then 17 counters; field 6 = sectors read, 10 = written.
	return string.format("259 0 %s 10 0 %d 5 20 0 %d 7 0 30 12 0 0 0 0 0 0", name, read, written)
end

local function stats(...)
	local rows = {}
	for _, row in ipairs({ ... }) do
		rows[#rows + 1] = line(row[1], row[2], row[3])
	end
	return table.concat(rows, "\n") .. "\n"
end

-- sysfs files the widget reads synchronously (disk IDs).
local sysfs = {}
local toggled = {}
local clipboard = nil
local settingsOpened = 0
local shellSettings = {}

-- diskstats ---------------------------------------------------------------

local diskstats = require("./lib/diskstats.luau")

do
	local parsed = diskstats.parse(stats({ "nvme0n1", 100, 200 }, { "nvme0n1p1", 90, 180 }) .. "garbage line\n")
	check("parse read", parsed.nvme0n1.read, 100)
	check("parse written", parsed.nvme0n1.written, 200)
	check("parse partition", parsed.nvme0n1p1.read, 90)
	check("parse ignores short lines", parsed.garbage, nil)
	-- Real kernel format with the leading padding.
	local real = diskstats.parse(" 259       0 nvme1n1 514635 618 89965407 186095 1210365 68665 209602792 2979050 0 54638 3167037 2035 0 98045608 1840 20 51\n")
	check("parse real read", real.nvme1n1.read, 89965407)
	check("parse real written", real.nvme1n1.written, 209602792)

	-- Only the named disks: same counters, partitions and missing disks left out.
	local text = " 259       0 nvme1n1 514635 618 89965407 186095 1210365 68665 209602792 2979050 0 54638 3167037 2035 0 98045608 1840 20 51\n"
		.. " 259       1 nvme1n1p1 10 0 7 1 20 0 9 3 0 1 4 0 0 0 0 0 0\n"
		.. stats({ "sda1", 5, 6 }, { "sda", 70, 80 })
		.. "  7       0 loop0 1 2\n"
	local some = diskstats.parse(text, { "sda", "nvme1n1p1", "sdz", "loop0" })
	check("parse names read", some.sda.read, 70)
	check("parse names written", some.sda.written, 80)
	check("parse names partition", some.nvme1n1p1.written, 9)
	check("parse names missing", some.sdz, nil)
	check("parse names short line", some.loop0, nil)
	check("parse names leaves others out", some.nvme1n1, nil)
	local full = diskstats.parse(text)
	for _, name in ipairs({ "nvme1n1", "nvme1n1p1", "sda", "sda1" }) do
		local one = diskstats.parse(text, { name })[name]
		check("parse names matches full " .. name, one.read .. "/" .. one.written, full[name].read .. "/" .. full[name].written)
	end
	check("parse names empty text", next(diskstats.parse(nil, { "sda" })), nil)
end

do
	local names = diskstats.select({}, { "sdb", "nvme0n1", "sda" })
	check("select default sorted", table.concat(names, ","), "nvme0n1,sda,sdb")
	names = diskstats.select({ " sda1 ", "", "sda1", "nvme0n1" }, { "sdb" })
	check("select configured", table.concat(names, ","), "sda1,nvme0n1")
	check("select none", #diskstats.select(nil, nil), 0)
	-- Order: listed disks first, the rest sorted, missing names skipped.
	names = diskstats.select({}, { "sdb", "nvme0n1", "sda", "nvme1n1" }, { " sdb ", "sdz", "nvme1n1", "sdb" })
	check("select ordered", table.concat(names, ","), "sdb,nvme1n1,nvme0n1,sda")
	-- A configured disk list wins over the order.
	names = diskstats.select({ "sda" }, { "sdb", "sda" }, { "sdb" })
	check("select configured ignores order", table.concat(names, ","), "sda")
	names = diskstats.select({}, { "sdb", "sda" }, {})
	check("select empty order", table.concat(names, ","), "sda,sdb")
end


-- scan and preferredId, with stubbed sysfs access.
do
	local api = {
		listDir = function() return { "sdb", "loop0", "nvme0n1" } end,
		fileExists = function(p) return p == "/sys/block/sdb/device" or p == "/sys/block/nvme0n1/device" end,
		readFile = function(p)
			if p == "/sys/block/nvme0n1/device/serial" then return "SER1\n" end
			if p == "/sys/block/sdb/device/wwid" then return "naa.5000\n" end
			return nil
		end,
	}
	local found, ids = diskstats.scan(api)
	check("scan physical only", table.concat(found, ","), "nvme0n1,sdb")
	check("scan ids", ids.nvme0n1.serial, "SER1")
	local value, kind = diskstats.preferredId("nvme0n1", ids.nvme0n1)
	check("preferred serial", value .. ":" .. kind, "SER1:serial")
	value, kind = diskstats.preferredId("sdb", ids.sdb)
	check("preferred wwid", value .. ":" .. kind, "naa.5000:wwid")
	value, kind = diskstats.preferredId("sdc", nil)
	check("preferred name", value .. ":" .. kind, "sdc:name")
end

-- Stable IDs: entries may name a disk by serial, WWID or model, so the kernel
-- swapping nvme0n1 and nvme1n1 across reboots does not change the order.
do
	local files = {
		["/sys/block/nvme0n1/device/serial"] = "S0TESTSERIAL01      \n",
		["/sys/block/nvme0n1/wwid"] = "eui.00000000000000a1\n",
		["/sys/block/nvme0n1/device/model"] = "SAMSUNG MZVL22T0HBLB-00B00   \n",
		["/sys/block/sda/device/wwid"] = "naa.5000c500a1b2c3d4\n",
		["/sys/block/sda/device/serial"] = "   \n",
	}
	local read = function(p) return files[p] end
	local ids = diskstats.readIds(read, "/sys/block/nvme0n1")
	check("ids serial trimmed", ids.serial, "S0TESTSERIAL01")
	check("ids nvme wwid", ids.wwid, "eui.00000000000000a1")
	check("ids model trimmed", ids.model, "SAMSUNG MZVL22T0HBLB-00B00")
	local sata = diskstats.readIds(read, "/sys/block/sda")
	check("ids sata wwid", sata.wwid, "naa.5000c500a1b2c3d4")
	check("ids blank serial", sata.serial, nil)

	-- Boot 1: Samsung is nvme0n1. Boot 2: it is nvme1n1.
	local boot1 = { nvme0n1 = { serial = "SAMSUNG1" }, nvme1n1 = { serial = "CRUCIAL1", wwid = "uuid.0a1b" } }
	local boot2 = { nvme1n1 = { serial = "SAMSUNG1" }, nvme0n1 = { serial = "CRUCIAL1", wwid = "uuid.0a1b" } }
	local physical = { "nvme0n1", "nvme1n1" }
	check("order by serial boot 1", table.concat(diskstats.select({}, physical, { "CRUCIAL1" }, boot1), ","), "nvme1n1,nvme0n1")
	check("order by serial boot 2", table.concat(diskstats.select({}, physical, { "CRUCIAL1" }, boot2), ","), "nvme0n1,nvme1n1")
	check("order by wwid", table.concat(diskstats.select({}, physical, { "uuid.0a1b" }, boot2), ","), "nvme0n1,nvme1n1")
	check("order by wwid without prefix", table.concat(diskstats.select({}, physical, { "0A1B" }, boot2), ","), "nvme0n1,nvme1n1")
	-- Without an order the rest sorts by serial, so it is the same on every boot.
	check("default by serial boot 1", table.concat(diskstats.select({}, physical, {}, boot1), ","), "nvme1n1,nvme0n1")
	check("default by serial boot 2", table.concat(diskstats.select({}, physical, {}, boot2), ","), "nvme0n1,nvme1n1")
	check("disks by serial", table.concat(diskstats.select({ "SAMSUNG1", "sda1" }, physical, {}, boot2), ","), "nvme1n1,sda1")
	check("disks duplicate via id", table.concat(diskstats.select({ "SAMSUNG1", "nvme1n1" }, physical, {}, boot2), ","), "nvme1n1")
	check("kernel name still wins", diskstats.resolve("nvme0n1", physical, { nvme1n1 = { model = "nvme0n1" } }), "nvme0n1")
	check("lookup by serial", diskstats.lookup({ SAMSUNG1 = "#FF0000" }, "nvme1n1", boot2.nvme1n1), "#FF0000")
	check("lookup by name first", diskstats.lookup({ nvme1n1 = "#00FF00", SAMSUNG1 = "#FF0000" }, "nvme1n1", boot2.nvme1n1), "#00FF00")
	check("lookup none", diskstats.lookup({ X = "#FF0000" }, "nvme1n1", boot2.nvme1n1), nil)
end

do
	local a = diskstats.parse(stats({ "sda", 100, 200 }, { "sdb", 5, 5 }))
	local b = diskstats.parse(stats({ "sda", 100, 208 }, { "sdb", 9, 5 }))
	local r, w = diskstats.activity(a, b, { "sda" })
	check("activity write only", r, false)
	check("activity write", w, true)
	r, w = diskstats.activity(a, b, { "sda", "sdb" })
	check("activity both read", r, true)
	r, w = diskstats.activity(a, b, { "sdc" })
	check("activity missing disk", r or w, false)
	-- A counter reset (disk re-plugged) is not activity.
	local reset = diskstats.parse(stats({ "sda", 0, 0 }))
	r, w = diskstats.activity(a, reset, { "sda" })
	check("activity reset", r or w, false)
	-- A disk that only appears in the new sample does not flash.
	local added = diskstats.parse(stats({ "sda", 100, 200 }, { "sdc", 50, 50 }))
	r, w = diskstats.activity(a, added, { "sdc" })
	check("activity new disk", r or w, false)

	local rates = diskstats.rates(a, b, { "sda", "sdb", "sdc" }, 2000)
	check("rates written", rates.sda.written, 8 * 512 / 2)
	check("rates read", rates.sdb.read, 4 * 512 / 2)
	check("rates missing", rates.sdc, nil)
	check("rates zero window", next(diskstats.rates(a, b, { "sda" }, 0)), nil)
end

-- format ------------------------------------------------------------------

local format = require("./lib/format.luau")

check("rate bytes", format.rate(512), "512 B/s")
check("rate kB", format.rate(1500), "1.5 kB/s")
check("rate MB", format.rate(12300000), "12.3 MB/s")
check("rate GB", format.rate(2.5e9), "2.5 GB/s")
check("rate negative", format.rate(-5), "0 B/s")
check("dim role", format.dim("error", 0.2), "error/0.20")
check("dim role with alpha", format.dim("primary/0.8", 0.25), "primary/0.25")
check("dim hex", format.dim("#FFB000", 0.2), "#FFB00033")
check("dim hex with alpha", format.dim("#FFB000CC", 1), "#FFB000ff")
check("dim zero", format.dim("error", 0), "error/0.00")

-- colors ------------------------------------------------------------------

local colors = require("./lib/colors.luau")

local palette = { primary = "#4080C0", on_surface = "#E0E0E0", tertiary = "#102030" }
local function lookup(role)
	return palette[role]
end

check("resolve role", colors.resolve("primary", lookup), "#4080C0")
check("resolve role alpha", colors.resolve("primary/0.5", lookup), "#4080C0")
check("resolve hex", colors.resolve("#ff8800cc", lookup), "#FF8800")
check("resolve unknown", colors.resolve("nope", lookup), nil)
check("mix", colors.mix("#000000", "#FFFFFF", 0.5), "#808080")
check("variant of primary", colors.variant("primary", lookup), "#88ABCE")
check("variant unknown keeps spec", colors.variant("nope", lookup), "nope")
do
	local r, w = colors.parseDiskEntry(" primary , #FF8800 ")
	check("entry read", r, "primary")
	check("entry write", w, "#FF8800")
	r, w = colors.parseDiskEntry("tertiary")
	check("entry read only", r, "tertiary")
	check("entry no write", w, nil)
	r, w = colors.parseDiskEntry(",#FF8800")
	check("entry write only read", r, nil)
	check("entry write only", w, "#FF8800")
	r, w = colors.parseDiskEntry(nil)
	check("entry none", r or w, nil)

	-- Everything empty: primary and its variant.
	r, w = colors.forDisk(nil, "", "", lookup)
	check("auto read", r, "primary")
	check("auto write", w, "#88ABCE")
	-- Global read color only: write follows it.
	r, w = colors.forDisk(nil, "#000000", nil, lookup)
	check("global read", r, "#000000")
	check("global read variant", w, "#656565")
	-- Both global colors.
	r, w = colors.forDisk(nil, "tertiary", "#FF0000", lookup)
	check("global write", w, "#FF0000")
	-- A disk with its own read color gets its own variant, not the global write.
	r, w = colors.forDisk("#000000", "tertiary", "#FF0000", lookup)
	check("disk read", r, "#000000")
	check("disk read variant", w, "#656565")
	-- Disk write only: read stays global.
	r, w = colors.forDisk(",#00FF00", "tertiary", "#FF0000", lookup)
	check("disk write only read", r, "tertiary")
	check("disk write only write", w, "#00FF00")
end

-- widget ------------------------------------------------------------------

local settings = {}
local clockMs = 0
local files = {
	["/sys/block/nvme0n1/device"] = true,
	["/sys/block/sda/device"] = true,
}
local dirs = { ["/sys/block"] = { "loop0", "nvme0n1", "sda", "zram0" } }
local diskstatsText = stats({ "nvme0n1", 100, 200 }, { "sda", 10, 10 }, { "loop0", 1, 1 })
local readFails = nil
local reads = {}
local rendered = nil
local tooltip = nil
local interval = nil
local vertical = false

noctalia = {
	getConfig = function(key)
		return settings[key]
	end,
	tr = function(key, subst)
		if subst ~= nil and subst.rate ~= nil then
			return key .. ":" .. subst.rate
		end
		if subst ~= nil and subst.value ~= nil then
			return key .. ":" .. subst.value
		end
		return key
	end,
	nowMs = function()
		return clockMs
	end,
	setUpdateInterval = function(ms)
		interval = ms
	end,
	listDir = function(path)
		return dirs[path]
	end,
	fileExists = function(path)
		return files[path] == true
	end,
	togglePanel = function(id)
		toggled[#toggled + 1] = id
		return true
	end,
	copyToClipboard = function(text, mime)
		clipboard = { text = text, mime = mime }
		return true
	end,
	openSettings = function()
		settingsOpened += 1
	end,
	getSetting = function(path)
		return shellSettings[path]
	end,
	readFile = function(path)
		if path == "/proc/diskstats" then
			table.insert(reads, path)
			if readFails then
				return nil, readFails
			end
			return diskstatsText
		end
		return sysfs[path]
	end,
	getColor = lookup,
}

ui = {
	box = function(props)
		return { kind = "box", props = props }
	end,
	row = function(props, children)
		return { kind = "row", props = props, children = children }
	end,
	column = function(props, children)
		return { kind = "column", props = props, children = children }
	end,
}

barWidget = {
	render = function(tree)
		rendered = tree
	end,
	setTooltip = function(rows)
		tooltip = rows
	end,
	isVertical = function()
		return vertical
	end,
}

-- One poll: update() reads the current diskstatsText.
local function tick(ms)
	clockMs += ms
	update()
end

local function ledFills()
	local fills = {}
	-- Per-disk groups nest their LEDs one level deeper; groups are split by "|".
	for _, child in ipairs(rendered.children) do
		if child.kind == "box" then
			fills[#fills + 1] = child.props.fill
		else
			local inner = {}
			for _, grandchild in ipairs(child.children) do
				inner[#inner + 1] = grandchild.props.fill
			end
			fills[#fills + 1] = table.concat(inner, "+")
		end
	end
	return table.concat(fills, ",")
end

require("./widget.luau")

check("widget interval default", interval, 100)
check("widget first read at start", #reads, 1)
check("widget reads diskstats", reads[1], "/proc/diskstats")
check("widget renders off", ledFills(), "primary/0.20")
check("widget row on horizontal bar", rendered.kind, "row")

-- First sample: nothing to compare with yet.
tick(100)
check("widget first sample off", ledFills(), "primary/0.20")
check("widget no glow while off", rendered.children[1].props.softness, nil)
check("widget one read per poll", #reads, 2)

-- sda writes: the combined LED lights.
diskstatsText = stats({ "nvme0n1", 100, 200 }, { "sda", 10, 18 }, { "loop0", 1, 1 })
tick(100)
check("widget lit on write", ledFills(), "primary")
check("widget glow", rendered.children[1].props.softness, 1)
check("widget size", rendered.children[1].props.width, 8)

-- Idle again.
tick(100)
check("widget off when idle", ledFills(), "primary/0.20")

-- loop devices are not watched by default.
diskstatsText = stats({ "nvme0n1", 100, 200 }, { "sda", 10, 18 }, { "loop0", 50, 50 })
tick(100)
check("widget ignores loop", ledFills(), "primary/0.20")

-- Tooltip after a full rate window: one block per physical disk.
-- The window started with the read at load (t=0), so 600 more ms close it at 1 s.
diskstatsText = stats({ "nvme0n1", 2100, 200 }, { "sda", 10, 18 }, { "loop0", 50, 50 })
tick(600)
check("widget tooltip rows", #tooltip, 4)
check("widget tooltip first disk", tooltip[1].key, "nvme0n1")
check("widget tooltip read rate", tooltip[1].value, "tooltip.read:1.0 MB/s")
check("widget tooltip write rate", tooltip[2].value, "tooltip.write:0 B/s")
check("widget tooltip second disk", tooltip[3].key, "sda")

-- Split mode: two LEDs with their own colors.
settings.mode = "split"
onConfigChanged()
check("widget split two leds", #rendered.children, 2)
diskstatsText = stats({ "nvme0n1", 2200, 200 }, { "sda", 10, 18 }, { "loop0", 50, 50 })
tick(100)
check("widget split read lit", ledFills(), "primary,#88ABCE33")
diskstatsText = stats({ "nvme0n1", 2200, 300 }, { "sda", 11, 18 }, { "loop0", 50, 50 })
tick(100)
check("widget split both lit", ledFills(), "primary,#88ABCE")

-- Configured disks, a missing one, idle brightness 0 and a custom hex color.
settings.mode = nil
settings.disks = { "sda", "sdz" }
settings.off_brightness = 0
settings.read_color = "#FFB000"
settings.glow = false
settings.poll_ms = 5
onConfigChanged()
check("widget interval clamped", interval, 30)
tick(100)
check("widget hex off", ledFills(), "#FFB00000")
check("widget tooltip missing disk", tooltip[2].value, "tooltip.not_found")
check("widget tooltip waits for rates", tooltip[1].value, "…")
diskstatsText = stats({ "nvme0n1", 9999, 9999 }, { "sda", 11, 18 }, { "loop0", 50, 50 })
tick(100)
check("widget only configured disks", ledFills(), "#FFB00000")
diskstatsText = stats({ "nvme0n1", 9999, 9999 }, { "sda", 12, 18 }, { "loop0", 50, 50 })
tick(100)
check("widget configured disk lit", ledFills(), "#FFB000")
check("widget glow off", rendered.children[1].props.softness, nil)

-- Vertical bar.
vertical = true
onConfigChanged()
check("widget column on side bar", rendered.kind, "column")

-- A failed read turns the LED off and says why.
readFails = "permission denied"
tick(100)
check("widget off on error", ledFills(), "#FFB00000")
check("widget error tooltip", tooltip[1].value, "permission denied")
readFails = nil
tick(100)
check("widget recovers", tooltip[1].value ~= "permission denied", true)

-- One LED per disk, in the order of the configured list.
vertical = false
settings.disks = nil
settings.read_color = nil
settings.off_brightness = nil
settings.per_disk = true
onConfigChanged()
diskstatsText = stats({ "nvme0n1", 1, 1 }, { "sda", 1, 1 })
tick(100)
check("per disk one led each", ledFills(), "primary/0.20,primary/0.20")
diskstatsText = stats({ "nvme0n1", 1, 1 }, { "sda", 1, 9 })
tick(100)
check("per disk only sda lit", ledFills(), "primary/0.20,primary")
diskstatsText = stats({ "nvme0n1", 5, 1 }, { "sda", 1, 9 })
tick(100)
check("per disk only nvme lit", ledFills(), "primary,primary/0.20")

-- Per disk with read and write LEDs: one group of two per disk.
settings.mode = "split"
onConfigChanged()
check("per disk split groups", #rendered.children, 2)
check("per disk split gap", rendered.props.gap, 7)
diskstatsText = stats({ "nvme0n1", 6, 3 }, { "sda", 2, 9 })
tick(100)
check("per disk split states", ledFills(), "primary+#88ABCE,primary+#88ABCE33")

-- Colors per disk: sda gets its own pair, nvme0n1 stays automatic.
settings.disk_colors = { sda = "#FF0000,#00FF00" }
onConfigChanged()
check("per disk colors", ledFills(), "primary+#88ABCE,#FF0000+#00FF0033")
-- A theme change redraws the derived colors on the next sample.
palette.primary = "#000000"
tick(100)
check("per disk colors after theme change", ledFills(), "primary/0.20+#65656533,#FF000033+#00FF0033")
palette.primary = "#4080C0"
settings.disk_colors = nil

-- A hot-plugged disk gets its own LED after the next rescan.
files["/sys/block/sdb/device"] = true
dirs["/sys/block"] = { "loop0", "nvme0n1", "sda", "sdb", "zram0" }
diskstatsText = stats({ "nvme0n1", 6, 3 }, { "sda", 2, 9 }, { "sdb", 1, 1 })
tick(10000)
check("per disk hotplug", #rendered.children, 3)
settings.mode = nil
settings.per_disk = nil
files["/sys/block/sdb/device"] = nil

-- No physical disks at all.
settings.disks = nil
dirs["/sys/block"] = { "loop0" }
onConfigChanged()
tick(100)
check("widget no disks tooltip", tooltip[1].value, "tooltip.no_disks")

-- Disk order with one LED per disk: sda first, and a drive plugged in later
-- still gets its LED, after the ordered ones.
dirs["/sys/block"] = { "nvme0n1", "sda" }
settings.per_disk = true
settings.disk_order = { "sda" }
diskstatsText = stats({ "nvme0n1", 1, 1 }, { "sda", 1, 1 })
onConfigChanged()
tick(100)
diskstatsText = stats({ "nvme0n1", 1, 1 }, { "sda", 2, 1 })
tick(100)
check("order sda first", ledFills(), "primary,primary/0.20")
files["/sys/block/sdc/device"] = true
dirs["/sys/block"] = { "nvme0n1", "sda", "sdc" }
diskstatsText = stats({ "nvme0n1", 1, 1 }, { "sda", 2, 1 }, { "sdc", 1, 1 })
tick(10000)
check("order hot-plugged disk appended", #rendered.children, 3)
diskstatsText = stats({ "nvme0n1", 1, 1 }, { "sda", 2, 1 }, { "sdc", 3, 1 })
tick(100)
check("order hot-plugged disk last", ledFills(), "primary/0.20,primary/0.20,primary")
check("order tooltip", tooltip[1].key .. "," .. tooltip[2].key .. "," .. tooltip[3].key, "sda,nvme0n1,sdc")
files["/sys/block/sdc/device"] = nil
settings.per_disk = nil
settings.disk_order = nil

-- Automatic write color off: the configured write color applies, and only then.
dirs["/sys/block"] = { "nvme0n1", "sda" }
settings.mode = "split"
settings.write_color = "#00FF00"
onConfigChanged()
tick(100)
check("write color ignored while automatic", ledFills(), "primary/0.20,#88ABCE33")
settings.auto_write_color = false
onConfigChanged()
check("write color when not automatic", ledFills(), "primary/0.20,#00FF0033")
settings.auto_write_color = nil
settings.write_color = nil
settings.mode = nil


-- Order and colors by serial in the widget: the IDs come from sysfs.
dirs["/sys/block"] = { "nvme0n1", "sda" }
sysfs["/sys/block/nvme0n1/device/serial"] = "ZZZ\n"
sysfs["/sys/block/sda/device/serial"] = "AAA\n"
settings.per_disk = true
settings.disk_colors = { ZZZ = "#FF0000,#00FF00" }
diskstatsText = stats({ "nvme0n1", 1, 1 }, { "sda", 1, 1 })
onConfigChanged()
tick(100)
check("widget sorts by serial", ledFills(), "primary/0.20,#FF000033")
settings.disk_order = { "ZZZ" }
onConfigChanged()
tick(100)
check("widget order by serial", ledFills(), "#FF000033,primary/0.20")
settings.per_disk = nil
settings.disk_colors = nil
settings.disk_order = nil
sysfs = {}


-- A click on the LED opens the disks panel.
onClick()
check("click toggles panel", toggled[1], "dmopp/retro-hdd-led:disks")

-- panel -------------------------------------------------------------------

local panelTree = nil
local panelClosed = false
panel = {
	render = function(tree)
		panelTree = tree
	end,
	close = function()
		panelClosed = true
	end,
}
ui.label = function(props)
	return { kind = "label", props = props }
end
ui.button = function(props)
	return { kind = "button", props = props }
end
ui.scroll = function(props, children)
	return { kind = "scroll", props = props, children = children }
end

dirs["/sys/block"] = { "nvme0n1", "sda", "loop0" }
sysfs["/sys/block/nvme0n1/device/serial"] = "ZZZ\n"
sysfs["/sys/block/nvme0n1/device/model"] = "Samsung\n"
sysfs["/sys/block/sda/device/serial"] = "AAA\n"
require("./panel.luau")
onOpen(nil)
local body = panelTree.children
check("panel header close button", body[1].children[2].props.glyph, "close")
local list = body[3]
check("panel one row per disk", #list.children, 2)
-- Sorted by serial like the LEDs: sda (AAA) first.
local firstText = list.children[1].children[1].children
check("panel first disk by serial", firstText[1].props.text, "sda")
check("panel no duplicate name without model", firstText[2].props.text, "panel.serial:AAA")
local second = list.children[2]
check("panel model as title", second.children[1].children[1].props.text, "Samsung")
check("panel kernel name line", second.children[1].children[2].props.text, "panel.name:nvme0n1")
check("panel serial line", second.children[1].children[3].props.text, "panel.serial:ZZZ")
local button = second.children[2]
check("panel copy label", button.props.text, "panel.copy")
check("panel copy tooltip", button.props.tooltip, "panel.copy_tooltip.serial")
button.props.onClick()
check("panel copies serial", clipboard.text, "ZZZ")
check("panel copies plain text", clipboard.mime, "text/plain")
check("panel marks copied", panelTree.children[3].children[2].children[2].props.text, "panel.copied")
check("panel other row unmarked", panelTree.children[3].children[1].children[2].props.text, "panel.copy")
check("panel has no settings button", panelTree.children[4], nil)
panelTree.children[1].children[2].props.onClick()
check("panel close", panelClosed, true)
-- Reopening clears the mark; the close button follows the shell setting.
shellSettings["shell.show_close_buttons"] = false
onOpen(nil)
check("panel reopen clears mark", panelTree.children[3].children[2].children[2].props.text, "panel.copy")
check("panel no close button", #panelTree.children[1].children, 1)
-- No disks.
dirs["/sys/block"] = { "loop0" }
onOpen(nil)
check("panel no disks", panelTree.children[3].children[1].props.text, "panel.no_disks")
sysfs = {}

if failed > 0 then
	print(failed .. " test(s) failed")
	error("tests failed")
end
print("all tests passed")
