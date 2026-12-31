import io
import json
from pathlib import Path
import tempfile
import unittest

import check_import
import report


def event(kind, at, **fields):
    return {"kind": kind, "at": f"2026-01-05T{at}.000Z", **fields}


def change(at, how, device="light", notifications="on", home="closed", **fields):
    return event("change", at, device=device, what="power", old=0, new=1, how=how, accessory="SECRET-ID",
                 notifications=notifications, homeApp=home, **fields)


class ReportTests(unittest.TestCase):
    def load(self, lines):
        with tempfile.TemporaryDirectory() as scratch:
            text = "\n".join(json.dumps(line) for line in lines) + '\n{"kind": "chan'
            (Path(scratch) / "events-2026-01-05.jsonl").write_text(text)
            return report.load(Path(scratch))

    def test_counts_by_device_and_home_app(self):
        rows = report.compare(self.load([
            change("10:00:00", "notification"), change("10:01:00", "notification"),
            change("10:02:00", "notification", duringReread=True),
            change("10:05:00", "reread", after="2026-01-05T10:00:00.000Z"),
            change("10:06:00", "notification", home="open"),
            change("10:10:00", "reread", notifications="unsupported"),
            change("10:15:00", "reread"), event("confirmed", "10:15:01", device="light", homeApp="closed"),
            change("10:16:00", "app"),
            event("average", "10:10:00", device="temperatureSensor", notified=2, found=1, either=1, rereadOnly=4),
        ]))
        self.assertEqual(dict(rows["light", "closed"]), {"notified": 2, "either": 2, "found": 1, "rereadOnly": 1, "thisApp": 1})
        self.assertEqual(dict(rows["light", "open"]), {"notified": 1})
        self.assertEqual(dict(rows["temperatureSensor", "any"]), {"notified": 2, "found": 1, "either": 1, "rereadOnly": 4})

    def test_gaps_split_the_home_from_single_devices(self):
        events = self.load([
            event("gap", "10:10:00", **{"from": "2026-01-05T10:00:00.000Z", "to": "2026-01-05T10:10:00.000Z"}),
            event("gap", "10:20:00", accessory="a", **{"from": "2026-01-05T10:20:00.000Z"}),
            event("gap", "10:30:00", accessory="a", **{"from": "2026-01-05T10:20:00.000Z", "to": "2026-01-05T10:30:00.000Z"}),
        ])
        self.assertEqual(report.not_recorded(events), (600, 1))

    def test_prints_no_ids(self):
        events = self.load([change("10:00:00", "notification"), change("10:05:00", "reread", after="2026-01-05T10:00:00.000Z")])
        out = io.StringIO()
        report.print_report(events, out)
        report.print_changes(events, out)
        self.assertIn("light", out.getvalue())
        self.assertNotIn("SECRET", out.getvalue())

    def reread(self, at, answered, failed, errors=None, timed_out=0, hub="connected", skipped=0):
        return event("reread", at, asked=answered + failed, answered=answered, failed=failed, skipped=skipped,
                     errors=errors or {}, timedOut=timed_out, hub=hub)

    def test_rereads_and_the_hub_have_their_own_section(self):
        events = self.load([
            self.reread("15:00:00", 10, 0), self.reread("15:05:00", 9, 1, {"HMErrorDomain 4": 3}),
            event("hub", "15:07:12", hub="disconnected"),
            self.reread("15:10:00", 4, 6, {"HMErrorDomain 4": 5, "HMErrorDomain 8": 1}, 12, hub="disconnected"),
            # Answered, but one of its reads failed.
            self.reread("15:15:00", 10, 0, {"HMErrorDomain 8": 1}),
        ])
        (day,) = report.rereads(events).values()
        self.assertEqual((day["rounds"], day["failures"]), (4, 3))
        self.assertEqual((day["fewest"]["failed"], day["most"]["failed"]), (0, 6))
        self.assertEqual(report.read_errors(events), ({"HMErrorDomain 4": 8, "HMErrorDomain 8": 2}, 12))
        # The re-read after a change says the same, and the last one that it's back.
        self.assertEqual([(f"{at:%H:%M:%S}", state) for at, state in report.hub_changes(events)],
                         [("15:00:00", "connected"), ("15:07:12", "disconnected"), ("15:15:00", "connected")])
        out = io.StringIO()
        report.print_report(events, out)
        for text in ("4 re-reads, 3 with failures; 0 to 6 of 10 devices didn't answer", "Failed reads: HMErrorDomain 4: 8, HMErrorDomain 8: 2, never answered: 12\n",
                     "Home hub was connected", "Home hub became disconnected"):
            self.assertIn(text, out.getvalue())

    def test_a_dropout_is_one_line_from_its_first_reread_to_its_last(self):
        events = self.load([
            self.reread("15:00:00", 90, 3), self.reread("15:05:00", 80, 20, skipped=2), self.reread("15:11:40", 60, 38, skipped=1),
            self.reread("15:15:00", 70, 28), self.reread("15:20:00", 95, 3),
            # Again, then the recorder was off for a while during it.
            self.reread("15:25:00", 78, 20), self.reread("16:00:00", 77, 21),
            # A fifth but not ten, ten but not a fifth, and just both.
            self.reread("16:05:00", 1, 9), self.reread("16:10:00", 41, 10), self.reread("16:15:00", 40, 10),
        ])
        self.assertEqual([(f"{one['start']:%H:%M}", f"{one['end']:%H:%M}", one["worst"]["failed"]) for one in report.dropouts(events)],
                         [("15:05", "15:15", 38), ("15:25", "15:25", 20), ("16:00", "16:00", 21), ("16:15", "16:15", 10)])
        out = io.StringIO()
        report.print_checks(events, out)
        self.assertEqual(out.getvalue().count("Many devices quiet"), 4)
        self.assertIn(": up to 38 of 98, and 1 not asked\n", out.getvalue())
        self.assertIn(": up to 20 of 98\n", out.getvalue())

    def test_devices_that_werent_asked_are_shown_but_havent_failed(self):
        events = self.load([self.reread("15:00:00", 50, 0, skipped=40), self.reread("15:05:00", 90, 0)])
        (day,) = report.rereads(events).values()
        self.assertEqual((day["failures"], day["skipped"]), (0, 40))
        self.assertEqual(report.dropouts(events), [])
        out = io.StringIO()
        report.print_checks(events, out)
        self.assertIn("0 with failures; up to 40 not asked, being read already\n", out.getvalue())

    def test_a_restart_shows_what_the_hub_did_meanwhile(self):
        events = self.load([
            event("hub", "15:00:00", hub="disconnected"), self.reread("15:00:20", 1, 9, hub="disconnected"),
            # Recording starts again: still out, then again once it's back, then again with nothing new.
            event("hub", "15:10:00", hub="disconnected"), event("hub", "15:30:00", hub="connected"),
            event("hub", "15:40:00", hub="connected"),
        ])
        self.assertEqual([(f"{at:%H:%M}", state) for at, state in report.hub_changes(events)],
                         [("15:00", "disconnected"), ("15:30", "connected")])

    def test_the_rest_of_the_report_is_the_same_without_them(self):
        lines = [change("10:00:00", "notification"), event("heartbeat", "10:05:00")]
        checks = [self.reread("09:00:00", 9, 1, {"HMErrorDomain 4": 1}), event("hub", "10:09:00", hub="disconnected")]
        plain, both = io.StringIO(), io.StringIO()
        report.print_report(self.load(lines), plain)
        report.print_report(self.load(lines + checks), both)
        self.assertNotIn("Re-reads,", plain.getvalue())
        self.assertTrue(both.getvalue().startswith(plain.getvalue() + "\nRe-reads,"))


class CheckImportTests(unittest.TestCase):
    def read(self, lines):
        with tempfile.TemporaryDirectory() as scratch:
            (Path(scratch) / "events-2026-01-05.jsonl").write_text("\n".join(json.dumps(line) for line in lines) + '\n{"kind": "chan')
            return check_import.read_log(Path(scratch))

    def test_lines_about_rereads_and_the_hub_change_no_other_number(self):
        lines = [change("10:00:00", "notification"), event("heartbeat", "10:05:00")]
        checks = [event("reread", "10:05:09", asked=1, answered=0, failed=1, skipped=0, errors={"HMErrorDomain 4": 1}, timedOut=0, hub="connected"),
                  event("hub", "10:06:00", hub="disconnected")]
        plain, both = self.read(lines), self.read(lines + checks)
        self.assertEqual(both[:4], plain[:4])
        self.assertEqual((plain[2:], both[2:]), ((3, 1, 0), (3, 1, 2)))


if __name__ == "__main__":
    unittest.main()
