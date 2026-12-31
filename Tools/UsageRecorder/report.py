#!/usr/bin/env python3
"""How Home App's usage log did (P3): changes that came as HomeKit notifications against ones only
a re-read found, by kind of device. Prints kinds, counts and times, never IDs or names."""
import argparse
from collections import Counter, defaultdict
from datetime import datetime, timedelta
import json
from pathlib import Path
import sys

FOLDER = Path.home() / "Library/Application Support/Home App/Usage"
# How each re-read went and the home hub's state (P3g): only `print_checks` counts these.
CHECKS = {"reread", "hub"}
# Many devices are quiet at once when at least this many, and one in this many of those asked, didn't answer.
MANY, ONE_IN = 10, 5
# Re-reads further apart than this aren't consecutive: they're 5 minutes apart, and each can take 2.
APART = timedelta(minutes=10)


def load(folder, since=None):
    events = []
    for path in sorted(folder.glob("events-*.jsonl")):
        for line in path.read_text(errors="replace").splitlines():
            try:
                event = json.loads(line)
                event["at"] = parse(event["at"])
            except (ValueError, KeyError, TypeError):
                continue  # A line cut short by a crash.
            if since is None or event["at"] >= since:
                events.append(event)
    return sorted(events, key=lambda event: event["at"])


def parse(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def compare(events):
    """Per (kind of device, Home app open/closed/mixed): how each change was noticed."""
    rows = defaultdict(Counter)
    for event in events:
        if event["kind"] == "average":
            row = rows[event["device"], "any"]
            for how in ("notified", "found", "either", "rereadOnly"):
                row[how] += event.get(how, 0)
        elif event["kind"] == "change":
            row = rows[event["device"], event.get("homeApp", "any")]
            if event["how"] == "notification":
                row["either" if event.get("duringReread") else "notified"] += 1
            elif event["how"] == "app":
                row["thisApp"] += 1
            elif event.get("notifications") == "on":
                row["found"] += 1
            else:
                # HomeKit wasn't set to report it, so finding it isn't a missed notification.
                row["rereadOnly"] += 1
        elif event["kind"] == "confirmed":
            # Its notification came just after the re-read, so it wasn't missed.
            row = rows[event["device"], event.get("homeApp", "any")]
            if row["found"] > 0:
                row["found"] -= 1
                row["either"] += 1
    return rows


def not_recorded(events):
    """Seconds the whole home wasn't recorded, and how many devices had a gap of their own."""
    seconds, devices = 0, set()
    for event in events:
        if event["kind"] != "gap":
            continue
        if event.get("accessory"):
            devices.add(event["accessory"])
        elif event.get("to"):
            seconds += (parse(event["to"]) - parse(event["from"])).total_seconds()
    return seconds, len(devices)


def rereads(events):
    """Per day: re-reads, those with failures, the fewest and most devices that didn't answer, and the
    most that weren't asked."""
    days = {}
    for event in events:
        if event["kind"] != "reread":
            continue
        day = days.setdefault(event["at"].astimezone().date(), {"rounds": 0, "failures": 0, "fewest": event, "most": event, "skipped": 0})
        day["rounds"] += 1
        # A device that answered can still have had a read fail.
        day["failures"] += bool(event["failed"] or event["errors"] or event["timedOut"])
        day["fewest"] = min(day["fewest"], event, key=lambda one: one["failed"])
        day["most"] = max(day["most"], event, key=lambda one: one["failed"])
        day["skipped"] = max(day["skipped"], event["skipped"])
    return days


def dropouts(events):
    """Stretches of consecutive re-reads where many devices didn't answer: the first and last one's time,
    and the worst one. Devices that weren't asked don't count as failures."""
    ranges, before = [], None
    for event in events:
        if event["kind"] != "reread":
            continue
        if event["failed"] >= MANY and event["failed"] * ONE_IN >= event["asked"]:
            # `before` is the re-read before this one, when it was part of a stretch.
            if before and event["at"] - before <= APART:
                ranges[-1]["end"] = event["at"]
                ranges[-1]["worst"] = max(ranges[-1]["worst"], event, key=lambda one: one["failed"])
            else:
                ranges.append({"start": event["at"], "end": event["at"], "worst": event})
            before = event["at"]
        else:
            before = None
    return ranges


def read_errors(events):
    """How many single reads failed with each error, and how many were never answered."""
    errors, timed_out = Counter(), 0
    for event in events:
        if event["kind"] == "reread":
            errors.update(event["errors"])
            timed_out += event["timedOut"]
    return errors, timed_out


def hub_changes(events):
    """The hub's first known state, then each change. The line from when recording starts shows one made
    while it was off, and isn't a change when the state is the same."""
    changes = []
    for event in events:
        if event.get("hub") and (not changes or changes[-1][1] != event["hub"]):
            changes.append((event["at"], event["hub"]))
    return changes


def print_checks(events, out=sys.stdout):
    """How the re-reads went and what the home hub did (P3g, E4)."""
    if not any(event["kind"] in CHECKS for event in events):
        return
    print("\nRe-reads, every 5 minutes", file=out)
    for date, day in rereads(events).items():
        line = f"{date:%b %-d}: {day['rounds']} re-reads, {day['failures']} with failures"
        most, fewest = day["most"], day["fewest"]
        if most["failed"]:
            line += (f"; {fewest['failed']} to {most['failed']} of {most['asked']} devices didn't answer, "
                     f"most at {most['at'].astimezone():%H:%M}")
        if day["skipped"]:
            line += f"; up to {day['skipped']} not asked, being read already"
        print(line, file=out)
    local = "%b %-d %H:%M"
    for stretch in dropouts(events):
        worst = stretch["worst"]
        line = (f"Many devices quiet, {stretch['start'].astimezone():{local}} to {stretch['end'].astimezone():{local}}: "
                f"up to {worst['failed']} of {worst['asked']}")
        print(line + (f", and {worst['skipped']} not asked" if worst["skipped"] else ""), file=out)
    errors, timed_out = read_errors(events)
    counts = [f"{name}: {count}" for name, count in errors.most_common()] + ([f"never answered: {timed_out}"] if timed_out else [])
    print("Failed reads: " + (", ".join(counts) or "none"), file=out)
    for index, (at, state) in enumerate(hub_changes(events)):
        name = {"notAvailable": "not available"}.get(state, state)
        print(f"Home hub {'became' if index else 'was'} {name}, {at.astimezone():%b %-d %H:%M:%S}", file=out)


def print_report(events, out=sys.stdout):
    everything, events = events, [event for event in events if event["kind"] not in CHECKS]
    print_devices(events, out)
    print_checks(everything, out)


def print_devices(events, out=sys.stdout):
    if not events:
        print("No events.", file=out)
        return
    local = "%b %-d %H:%M"
    seconds, devices = not_recorded(events)
    kinds = Counter(event["kind"] for event in events)
    print(f"{events[0]['at'].astimezone():{local}} to {events[-1]['at'].astimezone():{local}}", file=out)
    print("Lines: " + ", ".join(f"{kind} {count}" for kind, count in sorted(kinds.items())), file=out)
    print(f"Not recorded: {seconds / 60:.0f} min for the home; {devices} devices didn't respond at some point\n", file=out)
    print(f"{'Device':<18}{'Home app':<10}{'Notified':>9}{'Found by re-read':>18}{'Either':>8}{'Re-read only':>14}{'This app':>10}{'Notified %':>12}", file=out)
    for (device, home), row in sorted(compare(events).items()):
        known = row["notified"] + row["found"]
        share = f"{100 * row['notified'] / known:.0f}%" if known else "-"
        print(f"{device:<18}{home:<10}{row['notified']:>9}{row['found']:>18}{row['either']:>8}{row['rereadOnly']:>14}{row['thisApp']:>10}{share:>12}", file=out)
    print("\nEither: a notification within moments of a re-read. Re-read only: values HomeKit doesn't report by itself. "
          "This app: changes made in Home App on this Mac. Notified % is of the first two columns.", file=out)


def print_changes(events, out=sys.stdout):
    """Each change with its time, to check against switches flipped at noted times (R4)."""
    for event in events:
        if event["kind"] != "change":
            continue
        after = f" (after {parse(event['after']).astimezone():%H:%M:%S})" if event.get("after") else ""
        print(f"{event['at'].astimezone():%b %-d %H:%M:%S}  {event['device']:<18}{event['what']:<18}"
              f"{event['old']:g} -> {event['new']:g}  {event['how']}{after}", file=out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--folder", type=Path, default=FOLDER)
    parser.add_argument("--hours", type=float, help="only the last HOURS")
    parser.add_argument("--changes", action="store_true", help="list each change with its time")
    options = parser.parse_args()
    since = datetime.now().astimezone() - timedelta(hours=options.hours) if options.hours else None
    events = load(options.folder, since)
    (print_changes if options.changes else print_report)(events)


if __name__ == "__main__":
    main()
