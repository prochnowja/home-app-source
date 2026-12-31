# Home App Media Bridge

The bridge watches paired Apple TVs and HomePods on the Mac’s local network. The Debug build of Home App can show the feed under **Rooms › ••• › Settings › Media from Mac**.

## Set up on the Mac mini

1. In a terminal on the Mac mini, run `bash Tools/MediaBridge/install.sh` from the project folder. Use a current Python from python.org or Homebrew. If needed, set `MEDIA_BRIDGE_PYTHON` to the full path of that interpreter before running the installer. The installer creates a private venv and starts a LaunchAgent for the signed-in user.
2. Pair each Apple TV once. Run the following in Terminal, choose the device, and enter the PINs shown on the TV. HomePods are discovered without pairing.

   ```sh
   bridge_dir="$HOME/Library/Application Support/HomeApp Media Bridge"
   "$bridge_dir/venv/bin/python" -B "$bridge_dir/media_bridge.py" --pair
   ```

3. Copy the setup code on the Mac with the command below. Paste it into **Enter Setup Code** once per iPhone or iPad. The local network prompt is required for Bonjour discovery.

   ```sh
   bridge_dir="$HOME/Library/Application Support/HomeApp Media Bridge"
   "$bridge_dir/venv/bin/python" -B "$bridge_dir/media_bridge.py" --copy-setup-code
   ```

4. Assign each device a room in **Media from Mac**. The Mac shares those assignments with your other devices. Room names must be unique in the active HomeKit home.

The Mac advertises `_homeapp-media._tcp` and accepts encrypted WebSockets from directly attached private Ethernet or Wi-Fi subnets on TCP port 8731. The setup code authenticates the device and identifies the Mac’s certificate. Pairing credentials stay in `~/.pyatv.conf`. The Mac persists the feed key, certificate, and device-to-room assignments in its private Application Support folder. The LaunchAgent discards process output.

## Usage log

The bridge logs when each Apple TV and HomePod starts, pauses or stops playing, and which app an Apple TV is using, to `Usage/media-<day>.jsonl` in its Application Support folder, which only the Mac's user can read. Each line has the time, the device's ID, its state (`playing`, `paused`, `idle`, `unavailable`, or `notRecorded` when it can't be reached) and, for an Apple TV only, the app. A HomePod's or other speaker's `app` is always empty. **Titles, artists, series, positions and names are never written** (`UsageLogTests` checks this); what's playing otherwise stays in memory, as before. A `heartbeat` line every 5 minutes and a `start` line at each start show when the bridge wasn't running. Nothing is sent anywhere, and the files never go in the repo.

## Playback, volume and artwork

An open Apple TV or HomePod popover can play, pause, stop, skip 10 seconds, change track and set the volume. Each device's row in the feed lists the `controls` it offers right now, whether the stream is `live`, its `volume` (left out until the device reports one) and an `artwork` key that changes with the picture. The bridge checks every request against what the device offers and keeps the volume between 0 and 100. Only the device that asked hears about a failure.

Artwork is sent only to a client that asks, which the app does while a popover is open. The Mac shrinks it to at most 800 pixels and 160 KB and keeps it in memory. It's never logged or written to disk. Some apps give the picture as a web address, and then the Mac fetches it from there. Everything else stays on the home network.

## HomePod temperature and humidity

HomeKit doesn't give HomePod mini and HomePod (2nd generation) temperature and humidity to other apps, but Shortcuts can read them on the Mac. Every 5 minutes the bridge runs the shortcut **HomePod Climate** with `shortcuts run "HomePod Climate"` and reads its output from stdout. A run that takes over 30 seconds is stopped. The latest reading per room is kept in memory and sent over the same encrypted feed, as `climate` messages and in the snapshot. There's no new port or key.

Each run that works is also saved for F20 (room temperatures), one line in `Usage/climate-<day>.jsonl` beside the media log, which only the Mac's user can read: the time, and each room's temperature in °C and humidity under a hash of its name (`UsageID.room` in Home App), never the name. `rooms` is empty when no HomePod could be read, and a failed run has no line. Home App doesn't read this file yet; it's a separate one because the app's import counts lines it doesn't know in `media-` files as unreadable. Without the shortcut, or when a run fails, the bridge sends nothing new and now playing carries on as before.

Make the shortcut on the Mac mini, signed in as the user the LaunchAgent runs for:

Or start from [this shared shortcut](https://www.icloud.com/shortcuts/f0168fde00164af59c75127b847ceb88), name it **HomePod Climate**, and replace its HomePods and rooms with your own.

1. For each room with a HomePod, add **Get the state of** with that HomePod's **Current Temperature**, and another for its **Current Humidity**. Each room's values must come from its own **Get the state of** actions.
2. Add a **Dictionary** keyed by the room's exact name in the Home app. For each room, the value is a dictionary with `temp` (the temperature, in °C) and `humidity` (in %).
3. End with **Stop and output** that dictionary.

The output looks like this, with made-up rooms:

```json
{"Room A": {"temp": 19.7, "humidity": 50}, "Room B": ""}
```

- A room the shortcut can't read right now has the value `""`, and the app shows nothing for it.
- Keys are trimmed and lowercased, so a stray space (`"humidity "`) is fine; `temperature` works for `temp`. A value with a unit, such as `"21.3°C"`, `"70°F"` or `"50%"`, is read too.
- Temperatures outside −20 to 60 °C, humidity outside 0 to 100 %, and room names that are empty or over 256 characters are left out. More than 16 rooms, or the same room twice, discards the whole run.
- **Nothing may show a result.** No **Show Result**, **Show Notification** or alert anywhere in the shortcut: a run that shows something waits for a click and times out.
- HomePods in a home theater with an Apple TV report no temperature. They read only while they're unpaired from the Apple TV; otherwise their room's value is empty.
- Check it from Terminal with `shortcuts run "HomePod Climate"`: it should print the JSON within a second, without a prompt. Don't use `--output-type` with `--output-path`, which hangs.

In the Debug build, the HomePod reading fills in when no responding room sensor reports that value. Temperature and humidity fall back independently, and the readings popover names the source "HomePod (via Mac)". Readings expire after 15 minutes without an update. Room names must match the Home app exactly and be unique. Update the shortcut after renaming a room.

## Verify

- With the app connected, play and pause on an Apple TV. Its waves and the title in the popover should follow what the TV reports. Check the room's HomePods and try a HomePod in a room without a TV.
- For the restart check, use `launchctl print "gui/$(id -u)/HomeApp.MediaBridge"` to find the running bridge PID. Terminate that process. The PID should change after the LaunchAgent restarts it, and the app should reconnect.
- Run the local fixture tests from this folder with `python -B -m unittest -v test_media_bridge` using the bridge venv. The tests use fictional devices and listen only on loopback.
