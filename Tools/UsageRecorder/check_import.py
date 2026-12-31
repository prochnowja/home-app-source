"""Checks that Home App's usage import holds what the log does (P3 - Usage Recording, V1a).

Reads the log files and Home App's store, both read-only, and prints counts only: never a name, an
ID or a time of day. Run it on the Mac that records, before the log is ever removed.
"""
import argparse
import base64
import hashlib
import json
import lzma
import sqlite3
import sys
from collections import Counter
from datetime import datetime
from pathlib import Path

SUPPORT = Path.home() / "Library/Application Support"
BLOCK = 6 * 3600
SLOT = 300
# As `UsageWhat.isKept`: these stay in the log only.
LEFT_OUT = {"hue", "saturation", "colorTemperature", "adaptiveLighting", "childLock", "mute"}
# As `UsageEvent.Kind.isCheck`: how each re-read went and the home hub's state, which the import skips.
CHECKS = {"reread", "hub"}


def short(uuid):
    """As `UsageID.home`."""
    digest = hashlib.sha256(("home|" + uuid.upper()).encode()).digest()[:8]
    return base64.urlsafe_b64encode(digest).decode().rstrip("=")


def second(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def read_log(folder):
    """Changes by block and kind of value, the 5-minute averages, lines, those that can't be read, and
    those the import skips, which aren't in the number of lines."""
    changes, averages, lines, unreadable, skipped = Counter(), set(), 0, 0, 0
    for path in sorted(folder.glob("events-*.jsonl")):
        for line in path.read_bytes().splitlines():
            lines += 1
            try:
                event = json.loads(line)
            except ValueError:
                unreadable += 1
                continue
            if event.get("kind") in CHECKS:
                lines -= 1
                skipped += 1
                continue
            what = event.get("what")
            if what in LEFT_OUT or event.get("device") == "other" or event.get("new") is None:
                continue
            if event["kind"] == "change":
                changes[int(second(event["at"]) // BLOCK), what] += 1
            elif event["kind"] == "average":
                averages.add((short(event["service"]), what, int(second(event["from"]) // SLOT)))
    return changes, averages, lines, unreadable, skipped


def read_store(path):
    """The same, from the blocks the app keeps, with how many there are and their size."""
    store = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    rows = store.execute("SELECT ZNAME, ZPAYLOAD FROM ZUSAGERECORD WHERE length(ZPAYLOAD) > 0").fetchall()
    store.close()
    changes, averages, blocks = Counter(), set(), set()
    for name, payload in rows:
        if not name.startswith("block-"):
            continue
        block = json.loads(lzma.decompress(payload))
        blocks.add(block["i"])
        for values in block["p"].values():
            for what, numbers in values.items():
                if what != "playing":
                    changes[block["i"], what] += sum(code & 1 for code in numbers[2::3])
        for device, values in block["a"].items():
            for what, slots in values.items():
                averages |= {(device, what, block["i"] * BLOCK // SLOT + slot) for slot, value in enumerate(slots) if value is not None}
    return changes, averages, blocks, len(rows), sum(len(payload) for _, payload in rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", type=Path, default=SUPPORT / "Home App/Usage")
    parser.add_argument("--store", type=Path, default=SUPPORT / "Home App/HomeApp.store")
    options = parser.parse_args()

    logged, logged_averages, lines, unreadable, skipped = read_log(options.log)
    try:
        kept, kept_averages, blocks, records, size = read_store(options.store)
    except sqlite3.Error as error:
        sys.exit(f"Home App's store has no usage to read: {error}")
    print(f"log: {lines} lines, {unreadable} unreadable (and {skipped} about re-reads and the hub, skipped)")
    print(f"store: {records} records, {size} bytes, {len(blocks)} blocks of 6 hours")
    if not blocks:
        sys.exit("Nothing is imported yet.")
    # The newest block is still being written, and may be a few minutes behind.
    done = blocks - {max(blocks)}
    print(f"{'changes':<20}{'log':>8}{'store':>8}")
    for what in sorted({what for _, what in logged}):
        there = sum(count for (block, kind), count in logged.items() if kind == what and block in done)
        here = sum(count for (block, kind), count in kept.items() if kind == what and block in done)
        print(f"{what:<20}{there:>8}{here:>8}{'' if there == here else f'  {here - there:+}'}")
    there = {key for key in logged_averages if key[2] * SLOT // BLOCK in done}
    here = {key for key in kept_averages if key[2] * SLOT // BLOCK in done}
    print(f"{'5-minute averages':<20}{len(there):>8}{len(here):>8}  {len(there - here)} missing, {len(here - there)} extra")
    missing = {block for block, _ in logged} - blocks
    print(f"blocks in the log but not in the store: {len(missing)}")
    print("Both columns should match. A change can be missing only when its device turned out not to have been answering then.")


if __name__ == "__main__":
    main()
