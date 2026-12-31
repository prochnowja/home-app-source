# Usage recording on the Mac mini (P3)

Home App, built for the Mac with Mac Catalyst, logs when the home's devices change.

1. Run `bash Tools/UsageRecorder/install.sh`. It builds and signs Home App, puts it in `~/Applications`, and opens it at login and again whenever it stops while recording is on. A LaunchAgent does this because `SMAppService.mainApp` opens an app at login but doesn't restart it after a crash.
2. Allow Home access when macOS asks.
3. Turn on **Record Usage on This Mac** in Rooms › ••• › Settings (Setup role, Mac only, off by default). **Keep the window open.** It can be behind other windows, and the Mac can be locked, but when it's minimized HomeKit stops answering and nothing is recorded (measured 2026-12-22). Quitting the app opens it again while the switch is on; turn the switch off first to keep it closed. The Mac mustn't sleep: time asleep is logged as a gap.

On the Mac the app never changes the home by itself, with one exception: an automation paused in the Mac app turns back on when its pause ends, as on iPhone and iPad. During the trial, use the iPhone or iPad to control devices.

To stop for good, turn the switch off, then run `launchctl bootout "gui/$(id -u)/<bundle ID>.Recorder"` and delete that LaunchAgent and the app.

## The log

One JSON line per event in `~/Library/Application Support/Home App/Usage/events-<day>.jsonl`, readable only by the Mac's user, never in the repo. IDs only, no names. Times are UTC; the file's day is local.

| `kind` | Meaning |
|---|---|
| `change` | A value changed. `how` is `notification`; `reread` when only the 5-minute re-read found it, so it happened between `after` and `at`; or `app` when Home App on this Mac made it. |
| `confirmed` | HomeKit's notification for a change a re-read had found within the last 10 seconds, so the report doesn't count it as missed. |
| `baseline` | The first value after a start or a gap. |
| `average` | A temperature, humidity, light level or PM2.5 averaged over 5 minutes (`from` to `to`): the plain mean of the values that arrived. |
| `gap` | Not recorded: one device (`accessory`), or the whole home. A device's gap has a line when it starts and another, with the same `from`, when it ends. |
| `heartbeat` | The recorder was running. |
| `scene` | The scene the room showed (`scene`, its name hashed, or empty for none) once it settled after a light or air device came on at `after`. No line when it couldn't be told. Without a `service` it's a run of the scene itself (F23a) at `after`: `what` is `ran` for HomeKit's own time, or `likely` when only everything the scene sets coming to match at once says so (F3e: any scene that sets at least two values, but not an automation's own "… Actions", nor one an automation runs from a sensor or a start HomeKit doesn't give, unless it's a bedtime or morning scene). |
| `reread` | How a 5-minute re-read went, once every device has answered or run out of time (2 minutes). Devices: `asked`, `answered` (any of its values) and `failed` (none). Single reads: `errors`, how many HomeKit refused by error (`"HMErrorDomain 4"`), and `timedOut`, how many it never answered. A device whose values are all being read already, for another reason, isn't asked again. It's in `skipped` (0 when there are none) and not in the other three, as nobody knows yet whether it answers. A re-read cut short, when recording stops, has no line. `hub` is the home hub's state then. |
| `hub` | The home hub's state (`connected`, `disconnected` or `notAvailable`): once when recording starts, then each change, when HomeKit said so or, at the latest, when a re-read found it. |

The last two (P3g) are only for the report. The import, Settings and `check_import.py` skip them and leave them out of their number of lines, and they aren't synced.

After a crash, a device's gap can be left without its second line; the home's own gap takes over from there.

## What the Usage pages read

When recording starts and every 5 minutes, Home App reads the new lines of this log, and of the media bridge's (`~/Library/Application Support/HomeApp Media Bridge/Usage/media-<day>.jsonl`), into its own store (`UsageStore`). Lines from before Round 2 come in the same way, the first time it runs. It never changes a log file. What it stores, and syncs to your private iCloud, has hashed IDs and no names:

| Record | Holds |
|---|---|
| `block-<n>` | Six hours of the whole home: each device's spans and 5-minute averages, and the hashed scene its room showed when a light or air device came on, and when each scene ran, likely runs apart (F23a). Kept 182 days, so Home Usage can compare 90 full days with the 90 before. |
| `day-<date>` | A finished day's totals for each device. Kept. |
| `directory` | This Mac's ID for each device, beside the hash of its room, name and type that matches it on another device. |
| `heartbeat` | When each log was last known to be recording. Since P3g also how many devices the last re-read asked and the home hub's state, and, while many devices are quiet, how many and since when. |
| `bedtimes` | Each room's bedtime scene, by hashed names, and when it was chosen (F23a). The only record an iPad or iPhone sends too. |
| `automations` | When each automation was added or changed, which parts changed and its hours if they did: this Mac's hashed ID and the hash of its name that matches it on another device (F31). Kept 182 days. What each automation says is kept on this Mac only, as hashes to compare with. |

A light's color, child locks and mutes stay in the log only.

**Check the import** with `python3 Tools/UsageRecorder/check_import.py`. It compares the log with the store and prints counts only. Both columns should match, with 0 averages missing and 0 blocks missing. Settings on the Mac shows how far it has read and how many lines it couldn't. Don't remove the log until this passes and the Usage pages on an iPad or iPhone show the same days.

## The report

`python3 Tools/UsageRecorder/report.py` compares notifications with re-reads by kind of device, with Apple's Home app open and closed. `--hours 24` limits it, and `--changes` lists each change with its time.

It ends with how the re-reads went (P3g): for each day, how many had failures and how many devices didn't answer at the fewest and the most, and the most that weren't asked. Then a line for each time many devices were quiet: consecutive re-reads (10 minutes apart at most) in which at least 10 devices, and a fifth of those asked, didn't answer, from the first one's time to the last's, with the worst count. It can have begun up to one re-read, about 5 minutes, before. Devices that weren't asked are given beside it, never counted as quiet. Then the failed reads by error, and the home hub's state with the time of each change. Compare a dropout's start with the hub's changes. The codes are HomeKit's own, `HMError.Code` in Apple's documentation. A "disconnected" or "not available" in the first moments after the app opens may only be HomeKit still loading.

Tests: `python3 -B -m unittest test_report` in this folder (both scripts).
