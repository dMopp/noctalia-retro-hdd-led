# Retro HDD LED

The HDD light from the front of old PC cases, in your bar: a small LED that
blinks while your disks read or write. Use one LED for all disks or one per
disk, each either shared for reading and writing or split into a read and a
write LED. Hover it to see the current rate per disk.

## Plugin

| Field | Value |
| --- | --- |
| ID | `dmopp/retro-hdd-led` |
| Entries | Bar widget: `led` |

## Usage

Add the bar widget `dmopp/retro-hdd-led:led` in **Settings → Bar**, or in your
configuration:

```toml
[widget.hdd_led]
type = "dmopp/retro-hdd-led:led"
```

Then put `hdd_led` into one of the bar's `start`, `center` or `end` lists.

An LED lights for one poll interval whenever its disks read or write, and dims
again when they are idle. Hovering the widget shows the read and write rate of
each watched disk, averaged over the last second.

## Settings

All settings belong to the widget instance.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `mode` | `select` | `combined` | `combined`: one shared LED for reading and writing. `split`: a read LED and a write LED. |
| `per_disk` | `bool` | `false` | One LED (or read/write pair) for every watched disk instead of one for all of them, in the order of `disks`, or sorted by name. |
| `color` | `color` | `error` | LED color in `combined` mode. A palette role or a `#RRGGBB` value. |
| `read_color` | `color` | `primary` | Read LED color in `split` mode. |
| `write_color` | `color` | `error` | Write LED color in `split` mode. |
| `size` | `int` | `8` | LED diameter in pixels (4-24). |
| `off_brightness` | `int` | `20` | Brightness of an idle LED in percent. `0` hides it until there is activity; its space stays reserved. |
| `glow` | `bool` | `true` | Soft edge on a lit LED. |
| `disks` | `string_list` | `[]` | Device names as listed in `/proc/diskstats`, for example `nvme0n1`, `sda` or a partition such as `sda1`. Empty watches every physical disk. |
| `poll_ms` | `int` | `100` | How often activity is checked, in milliseconds (30-1000, advanced). Lower values catch shorter bursts. |

## Notes

- The widget reads `/proc/diskstats` once per poll interval and lists
  `/sys/block` every 10 seconds to pick up hot-plugged drives. It writes no
  files, starts no processes and makes no network requests.
- "Physical disk" means a block device with a backing device
  (`/sys/block/<name>/device`). Partitions, loop, zram and device-mapper
  devices are skipped by default, so the same I/O is not counted twice. Name
  them in `disks` to watch them anyway.
- The kernel only updates the counters when a request completes, so very short
  bursts between two polls show as one blink.
