import asyncio
import base64
import ipaddress
import json
import logging
import os
from pathlib import Path
import ssl
import struct
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, Mock, patch

from pyatv.const import DeviceModel, DeviceState, FeatureName, MediaType, PowerState, Protocol
from pyatv.interface import Playing
from websockets.asyncio.client import connect
from websockets.exceptions import InvalidStatus

import media_bridge
from media_bridge import (
    ARTWORK_MAX_BYTES, CLIMATE_INTERVAL, Climate, Feed, ImageShrinker, Playback, UsageLog, bridge_server, climate_room_key, hardware, parse_climate, prepare_identity,
    run_shortcut, setup_code,
)


class MediaBridgeTests(unittest.IsolatedAsyncioTestCase):
    async def test_feed_requires_key_and_shares_placement(self):
        previous_umask = os.umask(0o077)
        self.addCleanup(os.umask, previous_umask)
        with tempfile.TemporaryDirectory() as scratch:
            directory = Path(scratch)
            identity, token = prepare_identity(directory)
            self.assertEqual(prepare_identity(directory), (identity, token))
            self.assertRegex(setup_code(identity, token), r"^v1\.[a-f0-9]{64}\.[a-zA-Z0-9_-]{43}$")
            self.assertEqual(identity.stat().st_mode & 0o777, 0o600)
            self.assertEqual((directory / "feed-key").stat().st_mode & 0o777, 0o600)
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.load_cert_chain(identity)
            client_tls = ssl.create_default_context(cafile=str(identity))
            client_tls.check_hostname = False
            feed = Feed(directory)
            feed.update("fixture", {
                "name": "Apple TV", "hardware": "appleTV", "state": "idle", "reachable": True,
            })
            local = ipaddress.IPv4Interface("127.0.0.1/8")
            async with bridge_server(feed, (local,), tls, token, port=0) as server:
                address = server.sockets[0].getsockname()
                url = f"wss://127.0.0.1:{address[1]}/"
                with self.assertRaises(InvalidStatus) as rejected:
                    async with connect(url, ssl=client_tls):
                        self.fail("Connection accepted without a key")
                self.assertEqual(rejected.exception.response.status_code, 401)
                headers = {"Authorization": f"Bearer {token}"}
                async with connect(url, ssl=client_tls, additional_headers=headers) as first:
                    async with connect(url, ssl=client_tls, additional_headers=headers) as second:
                        snapshot = json.loads(await first.recv())
                        self.assertEqual(snapshot["type"], "snapshot")
                        self.assertEqual(json.loads(await second.recv())["devices"][0]["id"], "fixture")
                        read_at = snapshot["devices"][0]["readAt"]
                        await first.send('{"type":"placement","id":"fixture","roomName":"Den"}')
                        for client in (first, second):
                            update = json.loads(await client.recv())
                            self.assertEqual(update["device"]["roomName"], "Den")
                            self.assertEqual(update["device"]["readAt"], read_at)
                        feed.update("fixture", {"state": "playing", "title": "Sample Show"})
                        for client in (first, second):
                            self.assertEqual(json.loads(await client.recv())["device"]["state"], "playing")
                        saved = json.loads((directory / "placements.json").read_text())
                        self.assertEqual(saved, {"fixture": "Den"})
                        self.assertEqual(Feed(directory).placements, saved)
                        await first.send('{"type":"placement","id":"fixture","roomName":null}')
                        self.assertIsNone(json.loads(await second.recv())["device"]["roomName"])
                        self.assertEqual(Feed(directory).placements, {})

    async def test_cancel_during_connection_still_closes_the_device(self):
        with tempfile.TemporaryDirectory() as scratch:
            feed = Feed(Path(scratch))
            config = SimpleNamespace(identifier="fixture", address=ipaddress.IPv4Address("192.168.2.9"))
            interface = ipaddress.IPv4Interface("192.168.2.1/24")
            started, complete = asyncio.Event(), asyncio.Event()
            player = Mock()
            player.close.return_value = set()

            async def connect_fixture(*args, **kwargs):
                started.set()
                await complete.wait()
                return player

            with patch("media_bridge.lan_interfaces", return_value=(interface,)), patch(
                "media_bridge.pyatv.connect", side_effect=connect_fixture
            ):
                monitor = asyncio.create_task(Playback(feed, config, "fixture").run(None))
                await started.wait()
                monitor.cancel()
                await asyncio.sleep(0)
                player.close.assert_not_called()
                complete.set()
                with self.assertRaises(asyncio.CancelledError):
                    await monitor

            player.close.assert_called_once_with()
            self.assertFalse(feed.devices["fixture"]["reachable"])

    def test_push_update_exposes_only_brief_fields(self):
        with tempfile.TemporaryDirectory() as scratch:
            feed = Feed(Path(scratch))
            playback = Playback(feed, SimpleNamespace(identifier="fixture"), "fixture")
            playback.atv = SimpleNamespace(metadata=SimpleNamespace(app=SimpleNamespace(name="TV")))
            playback.playstatus_update(None, Playing(
                media_type=MediaType.Video, device_state=DeviceState.Playing, title="Sample Show",
                series_name="Sample Series", position=5, total_time=20, genre="Fiction",
            ))
            row = feed.devices["fixture"]
            self.assertEqual(set(row), {
                "id", "reachable", "state", "mediaKind", "appName", "title", "secondLine",
                "position", "length", "live", "volume", "artwork", "controls", "readAt", "roomName",
            })
            # This fixture offers nothing, so no control, volume or picture is claimed.
            self.assertEqual((row["controls"], row["live"], row["volume"], row["artwork"]), ([], False, None, None))
            self.assertEqual(row["title"], "Sample Show")
            self.assertEqual(row["secondLine"], "Sample Series")
            self.assertEqual(row["state"], "playing")

    def test_hardware_uses_model(self):
        self.assertEqual(hardware(DeviceModel.AppleTV4KGen3), "appleTV")
        self.assertEqual(hardware(DeviceModel.HomePodGen2), "homePod")
        self.assertEqual(hardware(DeviceModel.HomePodMini), "homePodMini")
        self.assertEqual(hardware(DeviceModel.Unknown), "airPlay")
        self.assertEqual(hardware(DeviceModel.Unknown, "AppleTV18,1"), "appleTV")
        self.assertEqual(hardware(DeviceModel.Unknown, "AudioAccessory9,1"), "airPlay")

    def test_apple_tv_protocol_identifier_changes_preserve_room(self):
        with tempfile.TemporaryDirectory() as scratch:
            directory = Path(scratch)
            feed = Feed(directory)
            feed.save_placements({"protocol-id": "Den", "02:00:00:00:00:01": "Den", "other": "Office"})
            config = self.apple_tv("protocol-id", "02:00:00:00:00:01")
            id_, _ = feed.inventory(config)
            self.assertEqual(feed.devices[id_]["roomName"], "Den")
            config.identifier = "new-protocol-id"
            config.all_identifiers = [config.identifier]
            self.assertEqual(feed.inventory(config)[0], id_)
            self.assertEqual(len(feed.devices), 1)
            self.assertEqual(Feed(directory).placements, {id_: "Den", "other": "Office"})

    def test_same_names_stay_separate_until_a_device_identifier_links_them(self):
        with tempfile.TemporaryDirectory() as scratch:
            feed = Feed(Path(scratch))
            hardware_id = "02:00:00:00:00:01"
            first = self.apple_tv("protocol-id")
            second = self.apple_tv(hardware_id)
            feed.inventory(first)
            feed.inventory(second)
            self.assertEqual(len(feed.devices), 2)
            first.device_info.mac = hardware_id
            with patch.object(feed, "broadcast") as publish:
                id_, obsolete = feed.inventory(first)
            self.assertEqual(len(obsolete), 1)
            self.assertEqual(list(feed.devices), [id_])
            self.assertEqual(publish.call_args.args[0]["type"], "snapshot")
            feed.update(obsolete.pop(), {"reachable": False})
            self.assertEqual(list(feed.devices), [id_])

    def test_conflicting_rooms_keep_the_hardware_room_and_both_saved_entries(self):
        with tempfile.TemporaryDirectory() as scratch:
            directory = Path(scratch)
            feed = Feed(directory)
            hardware_id = "02:00:00:00:00:01"
            saved = {hardware_id: "Den", "020000000001": "Office"}
            feed.save_placements(saved)
            config = self.apple_tv(hardware_id, hardware_id)
            config.all_identifiers = [hardware_id, "020000000001"]
            id_, _ = feed.inventory(config)
            self.assertEqual(id_, hardware_id)
            self.assertEqual(list(feed.devices), [hardware_id])
            self.assertEqual(feed.devices[id_]["roomName"], "Den")
            self.assertEqual(Feed(directory).placements, saved)

    def test_power_reads_only_when_the_tv_can_change_it(self):
        with tempfile.TemporaryDirectory() as scratch:
            playback = Playback(Feed(Path(scratch)), SimpleNamespace(identifier="tv"), "tv")
            self.assertIsNone(playback.power())
            playback.atv = self.fake_tv(PowerState.Off)
            self.assertEqual(playback.power(), "off")
            playback.atv.power.state = PowerState.On
            self.assertEqual(playback.power(), "on")
            playback.atv = self.fake_tv(PowerState.On, available=False)
            self.assertIsNone(playback.power())

    async def test_power_command_reaches_the_tv_and_reports_failure_to_the_requester(self):
        with tempfile.TemporaryDirectory() as scratch:
            feed = Feed(Path(scratch))
            playback = Playback(feed, SimpleNamespace(identifier="tv"), "tv")
            playback.atv = self.fake_tv(PowerState.Off)
            feed.controllers["tv"] = playback
            feed.update("tv", {"name": "Sample Apple TV", "hardware": "appleTV", "power": "off"})
            requester = Mock()
            requester.send = AsyncMock()
            feed.request_power(requester, {"type": "power", "id": "tv", "on": True})
            await asyncio.gather(*feed.tasks)
            self.assertEqual(playback.atv.power.calls, ["on"])
            self.assertEqual(feed.devices["tv"]["power"], "on")
            requester.send.assert_not_called()

            playback.atv.power.fails = True
            feed.request_power(requester, {"type": "power", "id": "tv", "on": False})
            await asyncio.gather(*feed.tasks)
            self.assertEqual(feed.devices["tv"]["power"], "on")
            self.assertEqual(json.loads(requester.send.call_args.args[0]), {"type": "powerError", "id": "tv"})

            for request in ({"type": "power", "id": "speaker", "on": True}, {"type": "power", "id": "tv", "on": "yes"}):
                requester.send.reset_mock()
                feed.request_power(requester, request)
                await asyncio.gather(*feed.tasks)
                self.assertEqual(json.loads(requester.send.call_args.args[0])["type"], "powerError")

    @staticmethod
    def fake_tv(state, available=True):
        class Power:
            def __init__(self):
                self.state, self.calls, self.fails = state, [], False

            @property
            def power_state(self):
                return self.state

            # Like pyatv over Companion: waiting for the new state isn't supported.
            async def turn_on(self, await_new_state=False):
                if await_new_state:
                    raise NotImplementedError("not supported by Companion yet")
                await self.change("on", PowerState.On)

            async def turn_off(self, await_new_state=False):
                if await_new_state:
                    raise NotImplementedError("not supported by Companion yet")
                await self.change("off", PowerState.Off)

            async def change(self, name, new_state):
                self.calls.append(name)
                if self.fails:
                    raise OSError("no response")
                self.state = new_state

        features = SimpleNamespace(in_state=lambda wanted, *names: available)
        return SimpleNamespace(power=Power(), features=features)

    @staticmethod
    def apple_tv(identifier, mac=None):
        return SimpleNamespace(
            name="Sample Apple TV", identifier=identifier, all_identifiers=[identifier],
            device_info=SimpleNamespace(model=DeviceModel.AppleTV4KGen3, raw_model=None, mac=mac),
        )


class SpeakerIdentityTests(unittest.TestCase):
    """AirPlay and RAOP spell one speaker's address differently, and a scan can miss either."""

    COLONS, PLAIN = "02:00:00:00:00:0A", "02000000000A"

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.directory = Path(scratch.name)

    @staticmethod
    def speaker(identifier, name="Sample HomePod", model=DeviceModel.HomePodGen2):
        return SimpleNamespace(name=name, identifier=identifier, all_identifiers=[identifier],
                               device_info=SimpleNamespace(model=model, raw_model=None, mac=None))

    def test_either_spelling_first_is_one_device(self):
        for spellings in ((self.COLONS, self.PLAIN), (self.PLAIN, self.COLONS), (self.PLAIN.lower(), self.COLONS.lower())):
            for model in (DeviceModel.HomePodGen2, DeviceModel.HomePodMini, DeviceModel.Unknown):
                feed = Feed(self.directory)
                for spelling in spellings * 2:
                    self.assertEqual(feed.inventory(self.speaker(spelling, model=model)), (self.COLONS, set()))
                self.assertEqual(list(feed.devices), [self.COLONS])
                self.assertEqual(feed.devices[self.COLONS]["hardware"], hardware(model))

    def test_a_room_saved_under_either_spelling_stays(self):
        for saved in (self.COLONS, self.PLAIN):
            for found in (self.COLONS, self.PLAIN):
                feed = Feed(self.directory)
                feed.save_placements({saved: "Den", "other": "Office"})
                id_, _ = feed.inventory(self.speaker(found))
                self.assertEqual(feed.devices[id_]["roomName"], "Den")
                feed.inventory(self.speaker(self.PLAIN if found == self.COLONS else self.COLONS))
                self.assertEqual([device["roomName"] for device in feed.devices.values()], ["Den"])
                self.assertEqual(Feed(self.directory).placements, {id_: "Den", "other": "Office"})

    def test_two_rooms_keep_the_hardware_room_and_both_saved_entries(self):
        saved = {self.PLAIN: "Office", self.COLONS: "Den"}
        feed = Feed(self.directory)
        feed.save_placements(saved)
        for spelling in (self.PLAIN, self.COLONS):
            self.assertEqual(feed.inventory(self.speaker(spelling))[0], self.COLONS)
        self.assertEqual([device["roomName"] for device in feed.devices.values()], ["Den"])
        self.assertEqual(Feed(self.directory).placements, saved)

    def test_a_stereo_pair_and_a_shared_name_stay_apart(self):
        feed = Feed(self.directory)
        for identifier in (self.COLONS, "02:00:00:00:00:0B", "02000000000B", self.PLAIN, "sample-speaker"):
            config = self.speaker(identifier)
            # Even where the pair lists each other.
            config.all_identifiers = [self.COLONS, "02:00:00:00:00:0B"]
            feed.inventory(config)
        self.assertEqual(sorted(feed.devices), [self.COLONS, "02:00:00:00:00:0B", "sample-speaker"])

    def test_an_apple_tv_is_still_known_by_any_of_its_identifiers(self):
        feed = Feed(self.directory)
        feed.inventory(MediaBridgeTests.apple_tv("protocol-id", self.COLONS))
        # A scan that doesn't say the model.
        self.assertEqual(feed.inventory(self.speaker("protocol-id", model=DeviceModel.Unknown))[0], self.COLONS)
        self.assertEqual(feed.devices[self.COLONS]["hardware"], "appleTV")

    def test_usage_has_one_line_per_change(self):
        feed = Feed(self.directory, UsageLog(self.directory / "Usage"))
        for spelling in (self.COLONS, self.PLAIN, self.COLONS):
            id_, _ = feed.inventory(self.speaker(spelling))
            feed.update(id_, {"reachable": True, "state": "playing"})
        lines = [json.loads(line) for path in (self.directory / "Usage").glob("*.jsonl") for line in path.read_text().splitlines()]
        self.assertEqual([(line["device"], line["state"]) for line in lines], [(self.COLONS, "notRecorded"), (self.COLONS, "playing")])


class UsageLogTests(unittest.IsolatedAsyncioTestCase):
    """P3: app name and playing state reach the file; what was watched never does."""

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.directory = Path(scratch.name) / "Usage"
        self.now = 1_800_000_000.0
        self.usage = UsageLog(self.directory, clock=lambda: self.now)
        self.feed = Feed(Path(scratch.name), self.usage)
        self.playback = Playback(self.feed, SimpleNamespace(identifier="fixture"), "fixture")
        self.feed.devices["fixture"] = {"id": "fixture", "hardware": "appleTV"}

    def play(self, state, app="Sample App", **fields):
        self.playback.atv = SimpleNamespace(metadata=SimpleNamespace(app=SimpleNamespace(name=app)))
        self.playback.playstatus_update(None, Playing(media_type=MediaType.Video, device_state=state, **fields))

    def content(self):
        return "".join(path.read_text() for path in sorted(self.directory.glob("*.jsonl")))

    def lines(self):
        return [json.loads(line) for line in self.content().splitlines()]

    def test_titles_artists_and_positions_never_reach_the_file(self):
        self.feed.placements = {"fixture": "SECRET-room"}
        self.feed.update("fixture", {"name": "SECRET-name", "hardware": "appleTV", "reachable": True, "state": "idle"})
        for state in (DeviceState.Playing, DeviceState.Paused, DeviceState.Playing, DeviceState.Idle):
            self.play(state, title="SECRET-title", artist="SECRET-artist", album="SECRET-album",
                      series_name="SECRET-series", genre="SECRET-genre", position=4321, total_time=98765)
        self.assertEqual(self.feed.devices["fixture"]["name"], "SECRET-name")
        content = self.content()
        for private in ("SECRET", "4321", "98765", "video"):
            self.assertNotIn(private, content)
        for line in self.lines():
            self.assertEqual(set(line), {"at", "kind", "device", "state", "app"})

    def test_a_line_per_change_of_state_or_app(self):
        self.play(DeviceState.Playing, title="One", position=1)
        self.play(DeviceState.Playing, title="Two", position=2)
        self.play(DeviceState.Playing, app="Other App")
        self.play(DeviceState.Paused, app="Other App")
        self.play(DeviceState.Idle, app="Other App")
        self.feed.update("fixture", {"reachable": False, "state": "idle"})
        self.assertEqual([(line["state"], line["app"]) for line in self.lines()], [
            ("playing", "Sample App"), ("playing", "Other App"), ("paused", "Other App"),
            ("idle", None), ("notRecorded", None),
        ])

    def test_only_an_apple_tvs_app_is_written(self):
        for hardware_kind in ("homePod", "homePodMini", "airPlay", None):
            self.feed.devices["fixture"] = {"id": "fixture", "hardware": hardware_kind}
            self.usage.last = {}
            self.play(DeviceState.Playing, app="SECRET-app")
            self.play(DeviceState.Playing, app="SECRET-other")
            self.play(DeviceState.Paused, app="SECRET-app")
        self.assertNotIn("SECRET", self.content())
        # Changing app isn't a change of its own on a speaker.
        self.assertEqual([(line["state"], line["app"]) for line in self.lines()], [("playing", None), ("paused", None)] * 4)

    def test_only_the_user_can_read_the_log(self):
        previous = os.umask(0)
        self.addCleanup(os.umask, previous)
        self.play(DeviceState.Playing)
        self.assertEqual(self.directory.stat().st_mode & 0o777, 0o700)
        for path in self.directory.iterdir():
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)

    def test_a_failed_write_keeps_the_feed_going_and_is_tried_again(self):
        self.directory.write_text("in the way")
        self.play(DeviceState.Playing)
        self.assertEqual(self.feed.devices["fixture"]["state"], "playing")
        self.directory.unlink()
        self.play(DeviceState.Playing, title="Another")
        self.assertEqual([line["state"] for line in self.lines()], ["playing"])

    async def test_starts_and_heartbeats_show_when_it_ran(self):
        async def sleep(_interval):
            self.now += 300
            if self.now > 1_800_000_600:
                raise asyncio.CancelledError

        with self.assertRaises(asyncio.CancelledError):
            await self.usage.watch(sleep=sleep)
        self.assertEqual([line["kind"] for line in self.lines()], ["start", "heartbeat", "heartbeat"])


class ClimateTests(unittest.IsolatedAsyncioTestCase):
    """20 - HomePod Climate, with made-up rooms and a fake shortcut runner."""

    # The shortcut's real shape: keyed by room, "" for a room it can't read, stray key spaces.
    REAL = b'{"Room A":"","Garden Room":{"temp":19.7,"humidity ":50}}\n'

    def setUp(self):
        # The bridge logs only that a run failed; keep the test output quiet.
        logging.disable(logging.WARNING)
        self.addCleanup(logging.disable, logging.NOTSET)
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.directory = Path(scratch.name)
        self.feed = Feed(self.directory)
        self.sent = []
        self.feed.broadcast = self.sent.append
        self.now = 1_000_000.0
        self.output = self.REAL

    async def fake_run(self):
        if isinstance(self.output, Exception):
            raise self.output
        return self.output

    def climate(self):
        return Climate(self.feed, run=self.fake_run, clock=lambda: self.now)

    def logged(self):
        return [json.loads(line) for path in sorted((self.directory / "Usage").glob("climate-*.jsonl"))
                for line in path.read_text().splitlines()]

    # F20: the readings are saved, without a room's name, away from the log Home App imports.
    async def test_each_run_is_saved_without_names(self):
        self.now = 1_800_000_000.0
        self.feed.usage = UsageLog(self.directory / "Usage", clock=lambda: self.now)
        climate = self.climate()
        self.assertTrue(await climate.poll())
        self.now += 300
        self.output = b'{"Garden Room":{"temp":19.8,"humidity":""},"Room A":{"temp":21}}'
        self.assertTrue(await climate.poll())
        garden, other = climate_room_key("Garden Room"), climate_room_key("Room A")
        first, second = self.logged()
        self.assertEqual(first, {"at": "2027-01-15T08:00:00.000+00:00", "kind": "climate",
                                 "rooms": [{"room": garden, "temperature": 19.7, "humidity": 50.0}]})
        self.assertEqual({room["room"]: (room["temperature"], room["humidity"]) for room in second["rooms"]},
                         {garden: (19.8, None), other: (21.0, None)})
        files = list((self.directory / "Usage").iterdir())
        self.assertTrue(all(path.name.startswith("climate-") for path in files))
        self.assertTrue(all(path.stat().st_mode & 0o777 == 0o600 for path in files))
        self.assertNotIn("Garden", "".join(path.read_text() for path in files))

    async def test_a_kept_reading_is_not_saved_again_and_a_failed_run_saves_nothing(self):
        self.feed.usage = UsageLog(self.directory / "Usage", clock=lambda: self.now)
        climate = self.climate()
        await climate.poll()
        self.output = b'{"Garden Room":""}'
        self.assertTrue(await climate.poll())
        self.assertEqual(len(climate.entries()), 1)
        self.output = None
        self.assertFalse(await climate.poll())
        self.assertEqual([len(line["rooms"]) for line in self.logged()], [1, 0])

    async def test_a_log_that_cannot_be_written_does_not_stop_the_readings(self):
        blocked = self.directory / "blocked"
        blocked.write_text("")
        self.feed.usage = UsageLog(blocked / "Usage", clock=lambda: self.now)
        climate = self.climate()
        self.assertTrue(await climate.poll())
        self.assertEqual(len(self.sent), 1)
        self.assertEqual(len(climate.entries()), 1)

    # The same as Home App's `UsageID.room`; MediaBridgeClimateTests has the same value.
    def test_room_keys_match_home_app(self):
        self.assertEqual(climate_room_key("Garden Room"), "VvHLDftSAD0")
        self.assertEqual(climate_room_key("  garden   ROOM "), climate_room_key("Garden Room"))
        self.assertEqual(climate_room_key("Cafe\u0301"), climate_room_key("Caf\u00e9"))

    # A1
    def test_parses_the_real_shape_and_unit_strings(self):
        self.assertEqual(parse_climate(self.REAL), {"Garden Room": {"temperature": 19.7, "humidity": 50.0}})
        parsed = parse_climate(json.dumps({
            " Study ": {"Temperature ": "21.3°C", "HUMIDITY": "45 %"},
            "Loft": {"temp": "70°F"},
            "Porch": {"temp": "18,5 °C", "humidity": 40},
            "Den": {"temp": "warm", "humidity": None},
            "Hall": "",
            "Attic": "21.3°C",
        }))
        self.assertEqual(parsed, {
            "Study": {"temperature": 21.3, "humidity": 45.0},
            "Loft": {"temperature": 21.11, "humidity": None},
            "Porch": {"temperature": 18.5, "humidity": 40.0},
        })
        for bad in (b"", b"not json", b"[]", b'"text"', b"\xff\xfe", b"null"):
            self.assertIsNone(parse_climate(bad), bad)
        self.assertEqual(parse_climate(b"{}"), {})
        # The same room twice (after trimming) can't be trusted.
        self.assertIsNone(parse_climate(b'{"Den":{"temp":20},"Den ":{"temp":22}}'))

    # A2
    def test_rejects_out_of_range_values_too_many_rooms_and_long_names(self):
        parsed = parse_climate(json.dumps({
            "Hot": {"temp": 60.5, "humidity": 50}, "Cold": {"temp": -20.5},
            "Wet": {"temp": 20, "humidity": 100.5}, "Dry": {"humidity": -1},
            "Edge": {"temp": -20, "humidity": 0}, "Top": {"temp": 60, "humidity": 100},
            "Flag": {"temp": True, "humidity": False}, "Unit": {"temp": "50%", "humidity": "20°C"},
            "Boiling": {"temp": "212°F"},
        }) .replace('"Boiling"', '"Huge": {"temp": 1' + '0' * 400 + '}, "Boiling"'))
        self.assertEqual(parsed, {
            "Hot": {"temperature": None, "humidity": 50.0},
            "Wet": {"temperature": 20.0, "humidity": None},
            "Edge": {"temperature": -20.0, "humidity": 0.0},
            "Top": {"temperature": 60.0, "humidity": 100.0},
        })
        self.assertEqual(parse_climate(b'{"Den":{"temp":NaN,"humidity":Infinity}}'), {})
        sixteen = {f"Room {index}": {"temp": 20} for index in range(16)}
        self.assertEqual(len(parse_climate(json.dumps(sixteen))), 16)
        self.assertIsNone(parse_climate(json.dumps({**sixteen, "Room 16": ""})))
        self.assertEqual(set(parse_climate(json.dumps({"R" * 256: {"temp": 20}, "R" * 257: {"temp": 20}}))),
                         {"R" * 256})
        self.assertIsNone(parse_climate(b" " * (64 * 1024 + 1)))

    # A1, A3
    async def test_keeps_the_latest_reading_per_room_in_memory_and_sends_it(self):
        climate = self.climate()
        self.assertTrue(await climate.poll())
        first = [{"roomName": "Garden Room", "temperature": 19.7, "humidity": 50.0, "readAt": self.now}]
        self.assertEqual(self.sent, [{"type": "climate", "climate": first}])
        self.assertEqual(self.feed.climate, first)
        self.assertEqual(self.feed.snapshot()["climate"], first)

        # A newer run replaces the room's reading; a room it can't read keeps its last one.
        self.now += CLIMATE_INTERVAL
        self.output = b'{"Garden Room":{"temp":20.1,"humidity":48},"Study":"","Loft":{"temp":18}}'
        await climate.poll()
        self.assertEqual(self.feed.climate, [
            {"roomName": "Garden Room", "temperature": 20.1, "humidity": 48.0, "readAt": self.now},
            {"roomName": "Loft", "temperature": 18.0, "humidity": None, "readAt": self.now},
        ])
        loft_read = self.now
        self.now += CLIMATE_INTERVAL
        self.output = b'{"Garden Room":{"temp":20.4,"humidity":47},"Loft":""}'
        await climate.poll()
        self.assertEqual(self.feed.climate[1], {"roomName": "Loft", "temperature": 18.0, "humidity": None,
                                                "readAt": loft_read})
        # ... until it's more than 15 minutes old.
        self.now = loft_read + 15 * 60 + 1
        await climate.poll()
        self.assertEqual([entry["roomName"] for entry in self.feed.climate], ["Garden Room"])
        self.assertEqual(self.sent[-1], {"type": "climate", "climate": self.feed.climate})
        # Nothing on disk.
        self.assertEqual(list(self.directory.iterdir()), [])

    # A1
    async def test_a_failed_run_keeps_nothing_new_and_leaves_now_playing_alone(self):
        self.feed.update("tv", {"name": "Sample Apple TV", "hardware": "appleTV", "state": "playing"})
        devices = dict(self.feed.devices)
        climate = self.climate()
        await climate.poll()
        kept = list(self.feed.climate)
        self.sent.clear()
        for failure in (None, b"Error: shortcut not found", b"[1, 2]", OSError("no shortcuts"),
                        json.dumps({f"Room {index}": "" for index in range(17)}).encode()):
            self.now += CLIMATE_INTERVAL
            self.output = failure
            self.assertFalse(await climate.poll(), failure)
        self.assertEqual(self.feed.climate, kept)
        self.assertEqual(self.sent, [])
        self.assertEqual(self.feed.devices, devices)

    async def test_no_shortcut_sends_no_climate_messages(self):
        self.output = None
        await self.climate().poll()
        self.output = b"{}"
        await self.climate().poll()
        self.assertEqual(self.sent, [])
        self.assertEqual(self.feed.snapshot()["climate"], [])

    # A1: every five minutes, carrying on after a failure.
    async def test_runs_every_five_minutes(self):
        climate = self.climate()
        outputs = iter([self.REAL, RuntimeError("broken"), self.REAL])
        runs, waits = [], []

        async def run():
            runs.append(self.now)
            output = next(outputs)
            if isinstance(output, Exception):
                raise output
            return output

        async def sleep(seconds):
            waits.append(seconds)
            if len(waits) == 3:
                raise asyncio.CancelledError

        climate.run = run
        with self.assertRaises(asyncio.CancelledError):
            await climate.watch(sleep=sleep)
        self.assertEqual(len(runs), 3)
        self.assertEqual(waits, [300, 300, 300])
        self.assertEqual(CLIMATE_INTERVAL, 300)

    # A1: the shortcut runs from stdout with a timeout, and a hang is killed.
    async def test_shortcut_runner_times_out_and_reads_stdout(self):
        calls = []

        class Process:
            def __init__(self, output, code=0, hangs=False):
                self.output, self.returncode, self.hangs, self.killed = output, code, hangs, False

            async def communicate(self):
                if self.hangs:
                    await asyncio.Event().wait()
                return self.output, None

            def kill(self):
                self.killed = True

            async def wait(self):
                return -9

        def fake_exec(process):
            async def start(*args, **kwargs):
                calls.append(args)
                return process
            return start

        with patch("media_bridge.asyncio.create_subprocess_exec", side_effect=fake_exec(Process(self.REAL))):
            self.assertEqual(await run_shortcut(), self.REAL)
        self.assertEqual(calls[0], ("/usr/bin/shortcuts", "run", "HomePod Climate"))
        with patch("media_bridge.asyncio.create_subprocess_exec", side_effect=fake_exec(Process(b"", code=1))):
            self.assertIsNone(await run_shortcut())
        hung = Process(b"", hangs=True)
        with patch("media_bridge.asyncio.create_subprocess_exec", side_effect=fake_exec(hung)):
            self.assertIsNone(await run_shortcut(timeout=0.05))
        self.assertTrue(hung.killed)
        self.assertEqual(media_bridge.CLIMATE_TIMEOUT, 30)

    # A3: connected clients get the readings in the snapshot and as `climate` messages, on the
    # existing feed.
    async def test_clients_get_climate_in_the_snapshot_and_as_messages(self):
        previous_umask = os.umask(0o077)
        self.addCleanup(os.umask, previous_umask)
        with tempfile.TemporaryDirectory() as scratch:
            directory = Path(scratch)
            identity, token = prepare_identity(directory)
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.load_cert_chain(identity)
            client_tls = ssl.create_default_context(cafile=str(identity))
            client_tls.check_hostname = False
            feed = Feed(directory)
            climate = Climate(feed, run=self.fake_run, clock=lambda: self.now)
            await climate.poll()
            local = ipaddress.IPv4Interface("127.0.0.1/8")
            async with bridge_server(feed, (local,), tls, token, port=0) as server:
                url = f"wss://127.0.0.1:{server.sockets[0].getsockname()[1]}/"
                headers = {"Authorization": f"Bearer {token}"}
                async with connect(url, ssl=client_tls, additional_headers=headers) as client:
                    snapshot = json.loads(await client.recv())
                    self.assertEqual(snapshot["climate"][0]["roomName"], "Garden Room")
                    self.now += CLIMATE_INTERVAL
                    self.output = b'{"Garden Room":{"temp":22,"humidity":41}}'
                    await climate.poll()
                    message = json.loads(await client.recv())
                    self.assertEqual(message, {"type": "climate", "climate": [
                        {"roomName": "Garden Room", "temperature": 22.0, "humidity": 41.0, "readAt": self.now},
                    ]})


def bmp(width, height, noise=False):
    """A made-up uncompressed picture."""
    row = (width * 3 + 3) // 4 * 4
    pixels = os.urandom(row * height) if noise else b"\x40\x80\xc0" * (row // 3) + b"\0" * (row % 3)
    body = pixels if noise else pixels * height
    return (b"BM" + struct.pack("<IHHI", 54 + len(body), 0, 0, 54)
            + struct.pack("<IiiHHIIiiII", 40, width, height, 1, 24, 0, len(body), 2835, 2835, 0, 0) + body)


def jpeg_size(data):
    index = 2
    while index < len(data):
        marker, length = data[index + 1], struct.unpack(">H", data[index + 2:index + 4])[0]
        if marker in (0xC0, 0xC1, 0xC2):
            height, width = struct.unpack(">HH", data[index + 5:index + 9])
            return width, height
        index += 2 + length


class FakePlayer:
    """A made-up device as pyatv presents one. Records what it's told; no real device is involved."""

    def __init__(self, *offered, volume=40.0, protocol=Protocol.MRP, live=False):
        self.offered, self.calls, self.fails = set(offered), [], False
        self.level, self.artwork_id, self.picture, self.fetches = volume, "picture-1", bmp(1600, 900), 0
        self.silent = False
        self.features = SimpleNamespace(in_state=lambda _state, *names: all(name in self.offered for name in names))
        player = SimpleNamespace(psm=SimpleNamespace(playing=SimpleNamespace(
            metadata=SimpleNamespace(isAlwaysLive=live))))
        fake = self

        class Metadata:
            app = SimpleNamespace(name="TV")
            artwork_id = property(lambda _: fake.artwork_id)

            def get(self, _protocol):
                return player

            async def artwork(self, width, height):
                fake.fetches += 1
                return SimpleNamespace(bytes=fake.picture) if fake.picture else None

        class Audio:
            main_protocol = protocol
            volume = property(lambda _: fake.level)

            async def set_volume(self, level):
                await fake.record(("volume", level))
                if fake.silent:
                    raise asyncio.TimeoutError
                fake.level = level

        class Remote:
            def __getattr__(self, name):
                return lambda *arguments: fake.record((name, *arguments))

        self.metadata, self.audio, self.remote_control = Metadata(), Audio(), Remote()

    async def record(self, call):
        await asyncio.sleep(0)
        self.calls.append(call)
        if self.fails:
            raise OSError("no response")


class PlayerTests(unittest.IsolatedAsyncioTestCase):
    """21b B4, with made-up devices and pictures."""

    VIDEO = (FeatureName.Play, FeatureName.Pause, FeatureName.SkipForward, FeatureName.SkipBackward,
             FeatureName.Volume, FeatureName.SetVolume, FeatureName.Artwork)

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.directory = Path(scratch.name)
        self.feed = Feed(self.directory)
        self.broadcasts = []
        self.feed.broadcast = self.broadcasts.append

    def play(self, player, id_="tv", state=DeviceState.Playing):
        playback = Playback(self.feed, SimpleNamespace(identifier=id_), id_)
        playback.atv = player
        self.feed.controllers[id_] = playback
        playback.playstatus_update(None, Playing(media_type=MediaType.Video, device_state=state, title="Sample Show"))
        return playback

    async def ask(self, **request):
        requester = Mock()
        requester.send = AsyncMock()
        self.feed.request_playback(requester, request)
        while self.feed.tasks:
            await asyncio.gather(*self.feed.tasks)
        return [json.loads(call.args[0]) for call in requester.send.call_args_list]

    def test_the_feed_says_what_the_device_offers(self):
        playback = self.play(FakePlayer(*self.VIDEO, live=True))
        row = self.feed.devices["tv"]
        self.assertEqual(row["controls"], ["play", "pause", "skipBackward", "skipForward"])
        self.assertEqual((row["live"], row["volume"]), (True, 40))
        self.assertRegex(row["artwork"], r"^[0-9a-f]{16}$")
        self.assertNotIn("picture-1", json.dumps(row))
        # Skipping still reads as playing, so the player doesn't close under a finger.
        self.play(playback.atv, state=DeviceState.Seeking)
        self.assertEqual(self.feed.devices["tv"]["state"], "playing")
        self.play(playback.atv, state=DeviceState.Idle)
        row = self.feed.devices["tv"]
        self.assertEqual((row["state"], row["live"], row["artwork"]), ("idle", None, None))

    def test_volume_is_left_out_until_the_device_reports_one(self):
        player = FakePlayer(*self.VIDEO, volume=0.0)
        playback = self.play(player)
        self.assertIsNone(self.feed.devices["tv"]["volume"])
        player.level = 31.6
        playback.volume_update(0.0, 31.6)
        self.assertEqual(self.feed.devices["tv"]["volume"], 32)
        player.level = 0.0
        playback.volume_update(31.6, 0.0)
        self.assertEqual(self.feed.devices["tv"]["volume"], 0)
        self.assertIsNone(self.play(FakePlayer(*self.VIDEO, protocol=Protocol.RAOP)).volume())
        self.assertIsNone(self.play(FakePlayer(FeatureName.Volume)).volume())

    async def test_commands_reach_only_the_device_named(self):
        tv, speaker = FakePlayer(*self.VIDEO), FakePlayer(FeatureName.Stop, FeatureName.Next, FeatureName.Previous)
        self.play(tv)
        self.play(speaker, "speaker")
        for command in ("play", "pause", "skipForward", "skipBackward"):
            self.assertEqual(await self.ask(type="command", id="tv", command=command), [])
        self.assertEqual(tv.calls, [("play",), ("pause",), ("skip_forward", 10.0), ("skip_backward", 10.0)])
        for command in ("stop", "next", "previous"):
            self.assertEqual(await self.ask(type="command", id="speaker", command=command), [])
        self.assertEqual(speaker.calls, [("stop",), ("next",), ("previous",)])

    async def test_refuses_malformed_and_unavailable_commands(self):
        player = FakePlayer(FeatureName.Pause, FeatureName.Volume, FeatureName.SetVolume)
        self.play(player)
        for id_, command in (("tv", "play"), ("tv", "turn_off"), ("tv", "__class__"), ("tv", None), ("tv", ["pause"]),
                             ("other", "pause"), (7, "pause"), (None, "pause"), ({}, "pause")):
            replies = await self.ask(type="command", id=id_, command=command)
            self.assertEqual([reply["type"] for reply in replies], ["commandError"], (id_, command))
        for level in ("40", None, True, float("nan"), float("inf"), [40]):
            replies = await self.ask(type="volume", id="tv", level=level)
            self.assertEqual(replies, [{"type": "commandError", "id": "tv", "command": "volume"}], level)
        self.assertEqual(player.calls, [])
        player.fails = True
        self.assertEqual(await self.ask(type="command", id="tv", command="pause"),
                         [{"type": "commandError", "id": "tv", "command": "pause"}])
        player.offered.clear()
        self.assertEqual(len(await self.ask(type="volume", id="tv", level=40)), 1)

    async def test_volume_stays_in_range_and_the_newest_level_wins(self):
        player = FakePlayer(*self.VIDEO)
        self.play(player)
        for level, sent in ((-20, 0.0), (250, 100.0), (10 ** 400, 100.0), (55.5, 55.5)):
            self.assertEqual(await self.ask(type="volume", id="tv", level=level), [])
            self.assertEqual(player.calls[-1], ("volume", sent))
        player.calls.clear()
        requester = Mock()
        requester.send = AsyncMock()
        for level in (10, 20, 30, 35):
            self.feed.request_playback(requester, {"type": "volume", "id": "tv", "level": level})
        while self.feed.tasks:
            await asyncio.gather(*self.feed.tasks)
        self.assertEqual(player.calls[-1], ("volume", 35.0))
        self.assertLess(len(player.calls), 4)
        self.assertEqual(self.feed.devices["tv"]["volume"], 35)
        requester.send.assert_not_called()
        # No answer from the device: fine when it's there already, a failure when it isn't.
        player.silent = True
        self.assertEqual(await self.ask(type="volume", id="tv", level=36), [])
        self.assertEqual(len(await self.ask(type="volume", id="tv", level=80)), 1)

    async def test_artwork_goes_only_to_who_asks_and_never_to_disk(self):
        player = FakePlayer(*self.VIDEO)
        playback = self.play(player)
        self.assertEqual(player.fetches, 0)
        reply, = await self.ask(type="artwork", id="tv")
        self.assertEqual((reply["type"], reply["id"], reply["artwork"]),
                         ("artwork", "tv", self.feed.devices["tv"]["artwork"]))
        self.assertEqual(jpeg_size(base64.b64decode(reply["data"])), (800, 450))
        await self.ask(type="artwork", id="tv")
        self.assertEqual(player.fetches, 1)
        first = self.feed.devices["tv"]["artwork"]
        player.artwork_id = "picture-2"
        playback.playstatus_update(None, Playing(device_state=DeviceState.Playing, title="Next Show"))
        self.assertNotEqual(self.feed.devices["tv"]["artwork"], first)
        self.assertEqual(player.fetches, 1)
        player.picture = None
        reply, = await self.ask(type="artwork", id="tv")
        self.assertIsNone(reply["data"])
        player.offered.discard(FeatureName.Artwork)
        for id_ in ("tv", "other", None):
            reply, = await self.ask(type="artwork", id=id_)
            self.assertEqual((reply["artwork"], reply["data"]), (None, None))
        self.assertTrue(all(message["type"] == "device" and "data" not in message for message in self.broadcasts))
        self.assertEqual(list(self.directory.iterdir()), [])

    async def test_requests_over_the_feed_answer_only_the_sender(self):
        previous_umask = os.umask(0o077)
        self.addCleanup(os.umask, previous_umask)
        identity, token = prepare_identity(self.directory)
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(identity)
        client_tls = ssl.create_default_context(cafile=str(identity))
        client_tls.check_hostname = False
        del self.feed.broadcast  # the real one
        player = FakePlayer(*self.VIDEO)
        playback = self.play(player)
        local = ipaddress.IPv4Interface("127.0.0.1/8")
        async with bridge_server(self.feed, (local,), tls, token, port=0) as server:
            url = f"wss://127.0.0.1:{server.sockets[0].getsockname()[1]}/"
            options = {"ssl": client_tls, "additional_headers": {"Authorization": f"Bearer {token}"}}
            async with connect(url, **options) as asker, connect(url, **options) as other:
                self.assertEqual(json.loads(await asker.recv())["devices"][0]["volume"], 40)
                await other.recv()
                await asker.send('{"type":"artwork","id":"tv"}')
                self.assertEqual(json.loads(await asker.recv())["type"], "artwork")
                await asker.send('{"type":"command","id":"tv","command":"stop"}')
                self.assertEqual(json.loads(await asker.recv())["type"], "commandError")
                await asker.send('{"type":"command","id":"tv","command":"pause"}')
                await asker.send('{"type":"volume","id":"tv","level":55}')
                for client in (asker, other):
                    message = json.loads(await asyncio.wait_for(client.recv(), 5))
                    self.assertEqual((message["type"], message["device"]["volume"]), ("device", 55))
                self.assertEqual(player.calls, [("pause",), ("volume", 55.0)])
        self.assertIs(self.feed.controllers["tv"], playback)

    def test_pictures_shrink_to_a_small_jpeg(self):
        shrinker = ImageShrinker()
        self.assertEqual(jpeg_size(shrinker.jpeg(bmp(300, 300))), (300, 300))
        self.assertEqual(jpeg_size(shrinker.jpeg(bmp(500, 2000))), (200, 800))
        noisy = shrinker.jpeg(bmp(1500, 1500, noise=True))
        self.assertLessEqual(len(noisy), ARTWORK_MAX_BYTES)
        self.assertEqual(noisy[:2], b"\xff\xd8")
        for bad in (b"", b"not a picture", None, bmp(300, 300)[:20]):
            self.assertIsNone(shrinker.jpeg(bad))


if __name__ == "__main__":
    unittest.main()
