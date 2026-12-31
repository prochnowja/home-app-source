"""The Home App family's playback feed: what's playing, and its controls."""
import asyncio
import base64
from contextlib import suppress
import ctypes
import ctypes.util
from datetime import datetime, timezone
import fcntl
import hashlib
from getpass import getpass
import hmac
from http import HTTPStatus
import ipaddress
import json
import logging
import math
import os
from pathlib import Path
import re
import secrets
import ssl
import subprocess
import sys
import tempfile
import time
import unicodedata

import ifaddr
import pyatv
from pyatv.const import DeviceModel, DeviceState, FeatureName, FeatureState, PowerState, Protocol
from pyatv.storage.file_storage import FileStorage
from websockets.asyncio.server import broadcast, serve
from websockets.exceptions import ConnectionClosed
from zeroconf import IPVersion, ServiceInfo
from zeroconf.asyncio import AsyncZeroconf


SUPPORT = Path.home() / "Library/Application Support/HomeApp Media Bridge"
SERVICE = "_homeapp-media._tcp.local."
PRIVATE_NETWORKS = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")))
MEDIA_FIELDS = ("mediaKind", "appName", "title", "secondLine", "position", "length", "live", "volume", "artwork",
                "controls")

# 21b - Closer to Apple Home: the playback commands, by the name the feed uses. Each is offered, and
# accepted, only while the device reports the feature.
COMMANDS = {
    "play": FeatureName.Play, "pause": FeatureName.Pause, "stop": FeatureName.Stop,
    "skipBackward": FeatureName.SkipBackward, "skipForward": FeatureName.SkipForward,
    "previous": FeatureName.Previous, "next": FeatureName.Next,
}
SKIP_SECONDS = 10.0
COMMAND_TIMEOUT = 6
ARTWORK_TIMEOUT = 15
ARTWORK_SIZE = 800
ARTWORK_MAX_SOURCE = 20 * 1024 * 1024
# In base64 this stays under the 256 KB a client may have waiting (`Feed.broadcast`).
ARTWORK_MAX_BYTES = 160 * 1024

# 20 - HomePod Climate: the "HomePod Climate" shortcut reads each HomePod's temperature and humidity.
CLIMATE_SHORTCUT = "HomePod Climate"
CLIMATE_INTERVAL = 5 * 60
CLIMATE_TIMEOUT = 30
CLIMATE_MAX_AGE = 15 * 60
CLIMATE_MAX_ROOMS = 16
CLIMATE_MAX_NAME = 256
CLIMATE_MAX_OUTPUT = 64 * 1024
TEMPERATURE_RANGE = (-20.0, 60.0)
HUMIDITY_RANGE = (0.0, 100.0)


# P3 - Usage Recording: when each TV or HomePod played, and in which app on a TV.
USAGE_HEARTBEAT = 5 * 60


def atomic_write(path, content):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        temporary = Path(file.name)
        try:
            file.write(content.encode("utf-8"))
            file.flush()
            os.fsync(file.fileno())
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def prepare_identity(directory):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    directory.chmod(0o700)
    token = directory / "feed-key"
    identity = directory / "identity.pem"
    with (directory / ".identity-lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not token.exists():
            atomic_write(token, secrets.token_urlsafe(32))
        if not identity.exists():
            with tempfile.TemporaryDirectory(dir=directory) as scratch:
                cert = Path(scratch) / "cert.pem"
                key = Path(scratch) / "key.pem"
                subprocess.run(
                    ["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                     "-days", "3650", "-sha256", "-subj", "/CN=Home App Media Bridge",
                     "-keyout", str(key), "-out", str(cert)], check=True,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                )
                atomic_write(identity, cert.read_text() + key.read_text())
        identity.chmod(0o600)
        token.chmod(0o600)
        return identity, token.read_text().strip()


def setup_code(identity, token):
    certificate = identity.read_text().split("-----END CERTIFICATE-----", 1)[0] + "-----END CERTIFICATE-----"
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(certificate)).hexdigest()
    return f"v1.{fingerprint}.{token}"


def copy_setup_code(directory):
    identity, token = prepare_identity(directory)
    subprocess.run(["/usr/bin/pbcopy"], input=setup_code(identity, token).encode(), check=True)


def lan_interfaces():
    for adapter in ifaddr.get_adapters():
        if not adapter.nice_name.startswith("en"):
            continue
        for ip in adapter.ips:
            if ip.is_IPv4:
                interface = ipaddress.IPv4Interface(f"{ip.ip}/{ip.network_prefix}")
                if any(interface.network.subnet_of(network) for network in PRIVATE_NETWORKS):
                    yield interface


def on_lan(address, interfaces):
    return any(address in interface.network for interface in interfaces)


def hardware(model, raw_model=None):
    if model in (DeviceModel.HomePod, DeviceModel.HomePodGen2):
        return "homePod"
    if model == DeviceModel.HomePodMini:
        return "homePodMini"
    if model.name.startswith("AppleTV") or model.name.startswith("Gen"):
        return "appleTV"
    if model == DeviceModel.Unknown and raw_model and raw_model.casefold().startswith("appletv"):
        return "appleTV"
    return "airPlay"


def hardware_address(identifier):
    """An identifier that's a hardware address, written one way: AirPlay spells it with colons and
    RAOP without, so a scan that misses one of them gives the same speaker another spelling."""
    digits = identifier.replace(":", "").upper() if isinstance(identifier, str) else ""
    if not re.fullmatch("[0-9A-F]{12}", digits):
        return None
    return ":".join(digits[index:index + 2] for index in range(0, 12, 2))


def text(value):
    value = value.strip() if isinstance(value, str) else ""
    return value[:1024] or None


def seconds(value):
    return value if isinstance(value, (float, int)) and math.isfinite(value) and value >= 0 else None


class UsageLog:
    """When each device played, paused or stopped, and an Apple TV's app, one JSON line per change in
    a file per day. Only the fields named here are written: never a title, artist, series, media
    kind or position, and never a device or room name."""

    def __init__(self, directory, clock=time.time):
        self.directory = directory
        self.clock = clock
        self.last = {}

    def write(self, line, log="media"):
        now = self.clock()
        line = {"at": datetime.fromtimestamp(now, timezone.utc).isoformat(timespec="milliseconds"), **line}
        # A full disk mustn't stop the feed.
        try:
            self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
            self.directory.chmod(0o700)
            day = datetime.fromtimestamp(now).strftime("%Y-%m-%d")
            file = os.open(self.directory / f"{log}-{day}.jsonl", os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            try:
                os.write(file, (json.dumps(line, sort_keys=True) + "\n").encode())
            finally:
                os.close(file)
        except OSError:
            return False
        return True

    def record(self, device):
        state = device.get("state")
        if not device.get("reachable"):
            state = "notRecorded"
        # App names are for Apple TVs only; anything else logs just its state.
        is_tv = device.get("hardware") == "appleTV"
        app = device.get("appName") if is_tv and state in ("playing", "paused") else None
        if self.last.get(device["id"]) == (state, app):
            return
        if self.write({"kind": "change", "device": device["id"], "state": state, "app": app}):
            self.last[device["id"]] = (state, app)

    def record_climate(self, readings):
        """The HomePod readings one shortcut run gave, in a file of their own (`climate-<day>.jsonl`):
        Home App imports `media-` files and would count these lines as unreadable. `rooms` is empty
        when the run gave none, so a gap can be told from a room that stopped answering."""
        rooms = [{"room": climate_room_key(room), **reading} for room, reading in readings.items()]
        self.write({"kind": "climate", "rooms": sorted(rooms, key=lambda room: room["room"])}, log="climate")

    async def watch(self, interval=USAGE_HEARTBEAT, sleep=asyncio.sleep):
        # Time between the last line and the next start wasn't recorded.
        self.write({"kind": "start"})
        while True:
            await sleep(interval)
            self.write({"kind": "heartbeat"})


class ImageShrinker:
    """macOS's ImageIO, for artwork: any format it reads (a TV sends HEIC, a HomePod a 3 MB JPEG) to a
    small JPEG, in memory only. `sips` would need the picture on disk."""

    UTF8, INT, DOUBLE = 0x08000100, 9, 13

    def __init__(self):
        self.cf = ctypes.CDLL(ctypes.util.find_library("CoreFoundation"))
        self.io = ctypes.CDLL(ctypes.util.find_library("ImageIO"))
        self.cg = ctypes.CDLL(ctypes.util.find_library("CoreGraphics"))
        ref, size, uint = ctypes.c_void_p, ctypes.c_long, ctypes.c_uint32
        for library, name, result, arguments in (
            (self.cf, "CFDataCreate", ref, (ref, ctypes.c_char_p, size)),
            (self.cf, "CFDataCreateMutable", ref, (ref, size)),
            (self.cf, "CFDataGetLength", size, (ref,)),
            (self.cf, "CFDataGetBytePtr", ref, (ref,)),
            (self.cf, "CFStringCreateWithCString", ref, (ref, ctypes.c_char_p, uint)),
            (self.cf, "CFNumberCreate", ref, (ref, size, ref)),
            (self.cf, "CFDictionaryCreate", ref, (ref, ref, ref, size, ref, ref)),
            (self.cf, "CFRelease", None, (ref,)),
            (self.io, "CGImageSourceCreateWithData", ref, (ref, ref)),
            (self.io, "CGImageSourceCreateThumbnailAtIndex", ref, (ref, ctypes.c_size_t, ref)),
            (self.io, "CGImageDestinationCreateWithData", ref, (ref, ref, ctypes.c_size_t, ref)),
            (self.io, "CGImageDestinationAddImage", None, (ref, ref, ref)),
            (self.io, "CGImageDestinationFinalize", ctypes.c_bool, (ref,)),
        ):
            function = getattr(library, name)
            function.restype, function.argtypes = result, arguments
        self.true = ref.in_dll(self.cf, "kCFBooleanTrue")
        self.key_callbacks = ctypes.addressof(ctypes.c_char.in_dll(self.cf, "kCFTypeDictionaryKeyCallBacks"))
        self.value_callbacks = ctypes.addressof(ctypes.c_char.in_dll(self.cf, "kCFTypeDictionaryValueCallBacks"))

    def jpeg(self, data, size=ARTWORK_SIZE, limit=ARTWORK_MAX_BYTES):
        """A JPEG at most `size` pixels on its longer side and `limit` bytes, or None."""
        if not data or len(data) > ARTWORK_MAX_SOURCE:
            return None
        for pixels, quality in ((size, 0.75), (size, 0.5), (size // 2, 0.6), (size // 4, 0.5)):
            shrunk = self.encode(data, pixels, quality)
            if shrunk is None:
                return None
            if len(shrunk) <= limit:
                return shrunk
        return None

    def encode(self, data, pixels, quality):
        held = []

        def keep(reference):
            if not reference:
                raise ValueError("ImageIO refused the picture")
            held.append(reference)
            return reference

        def string(name):
            return keep(self.cf.CFStringCreateWithCString(None, name.encode(), self.UTF8))

        def dictionary(items):
            keys = (ctypes.c_void_p * len(items))(*(string(key) for key in items))
            values = (ctypes.c_void_p * len(items))(*items.values())
            return keep(self.cf.CFDictionaryCreate(None, keys, values, len(items),
                                                   self.key_callbacks, self.value_callbacks))

        try:
            maximum, level = ctypes.c_int(pixels), ctypes.c_double(quality)
            source = keep(self.io.CGImageSourceCreateWithData(keep(self.cf.CFDataCreate(None, data, len(data))), None))
            image = keep(self.io.CGImageSourceCreateThumbnailAtIndex(source, 0, dictionary({
                "kCGImageSourceCreateThumbnailFromImageAlways": self.true.value,
                "kCGImageSourceCreateThumbnailWithTransform": self.true.value,
                "kCGImageSourceThumbnailMaxPixelSize":
                    keep(self.cf.CFNumberCreate(None, self.INT, ctypes.addressof(maximum))),
            })))
            output = keep(self.cf.CFDataCreateMutable(None, 0))
            destination = keep(self.io.CGImageDestinationCreateWithData(output, string("public.jpeg"), 1, None))
            self.io.CGImageDestinationAddImage(destination, image, dictionary({
                "kCGImageDestinationLossyCompressionQuality":
                    keep(self.cf.CFNumberCreate(None, self.DOUBLE, ctypes.addressof(level))),
            }))
            if not self.io.CGImageDestinationFinalize(destination):
                return None
            return ctypes.string_at(self.cf.CFDataGetBytePtr(output), self.cf.CFDataGetLength(output))
        except ValueError:
            return None
        finally:
            for reference in reversed(held):
                self.cf.CFRelease(reference)


class Feed:
    def __init__(self, directory, usage=None):
        self.usage = usage
        self.placement_path = directory / "placements.json"
        self.placements = json.loads(self.placement_path.read_text()) if self.placement_path.exists() else {}
        self.devices = {}
        self.identifiers = {}
        self.discovered_at = {}
        self.clients = set()
        self.controllers = {}
        self.tasks = set()
        # 20: the latest HomePod readings, as sent in `climate` messages and the snapshot.
        self.climate = []

    def spawn(self, coroutine):
        # Keep a reference so a running command isn't garbage collected.
        task = asyncio.create_task(coroutine)
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    def update(self, id_, fields):
        if self.identifiers.get(id_, id_) != id_:
            return
        old = self.devices.get(id_, {})
        new = {**old, **fields, "id": id_, "roomName": self.placements.get(id_)}
        if all(old.get(key) == value for key, value in new.items()):
            return
        if "state" in fields or "readAt" not in new:
            new["readAt"] = time.time()
        self.devices[id_] = new
        if self.usage is not None:
            self.usage.record(new)
        self.broadcast({"type": "device", "device": new})

    def broadcast(self, message):
        encoded = json.dumps(message, allow_nan=False)
        for websocket in tuple(self.clients):
            if websocket.transport.get_write_buffer_size() > 256 * 1024:
                self.clients.discard(websocket)
                asyncio.create_task(websocket.close(code=1013))
                continue
            broadcast((websocket,), encoded)

    def save_placements(self, placements):
        atomic_write(self.placement_path, json.dumps(placements, ensure_ascii=True))
        self.placements = placements

    def identify_apple_tv(self, config):
        # pyatv's primary identifier changes with the protocols it discovers. Only join
        # records when a protocol identifier or the advertised hardware address links them.
        aliases = {config.identifier, *config.all_identifiers}
        mac = config.device_info.mac
        if mac:
            aliases.update((mac, mac.upper(), mac.lower()))
        return self.identify(config.identifier, aliases, mac)

    def identify_speaker(self, config):
        # Only its own address in another spelling: the two HomePods of a pair stay apart, and so do
        # devices that share a name.
        address = hardware_address(config.identifier)
        known = {*self.identifiers, *self.devices, *self.placements}
        aliases = {config.identifier, *(id_ for id_ in known if address and hardware_address(id_) == address)}
        return self.identify(config.identifier, aliases, address)

    def identify(self, identifier, aliases, mac):
        candidates = {self.identifiers.get(alias, alias) for alias in aliases}
        live = candidates.union(aliases).intersection(self.devices)
        placed = candidates.union(aliases).intersection(self.placements)
        if live:
            id_ = min(live, key=lambda candidate: (candidate not in placed, candidate))
        elif placed:
            id_ = mac if mac in placed else min(placed)
        else:
            id_ = mac or identifier

        obsolete = live - {id_}
        for alias, previous in self.identifiers.items():
            if previous in candidates:
                self.identifiers[alias] = id_
        for alias in aliases.union(candidates, {id_}):
            self.identifiers[alias] = id_

        rooms = {self.placements[alias] for alias in placed}
        if len(rooms) == 1 and placed != {id_}:
            placements = {key: value for key, value in self.placements.items() if key not in placed}
            placements[id_] = rooms.pop()
            with suppress(OSError):
                self.save_placements(placements)
        return id_, obsolete

    def inventory(self, config):
        info = config.device_info
        kind = hardware(info.model, info.raw_model)
        known = self.devices.get(self.identifiers.get(config.identifier))
        if known and known["hardware"] == "appleTV":
            kind = "appleTV"
        id_, obsolete = self.identify_apple_tv(config) if kind == "appleTV" else self.identify_speaker(config)
        self.discovered_at[id_] = time.monotonic()
        fields = {"name": text(config.name) or "AirPlay Device", "hardware": kind}
        if id_ not in self.devices:
            fields.update(reachable=False, state="idle", power=None, **dict.fromkeys(MEDIA_FIELDS))
        self.update(id_, fields)
        if obsolete:
            for duplicate in obsolete:
                del self.devices[duplicate]
                self.discovered_at.pop(duplicate, None)
            self.broadcast(self.snapshot())
        return id_, obsolete

    def snapshot(self):
        return {"type": "snapshot", "devices": list(self.devices.values()), "climate": self.climate}

    async def client(self, websocket):
        self.clients.add(websocket)
        try:
            await websocket.send(json.dumps(self.snapshot()))
            async for message in websocket:
                try:
                    request = json.loads(message)
                except (UnicodeError, ValueError):
                    continue
                if isinstance(request, dict) and request.get("type") == "power":
                    self.request_power(websocket, request)
                    continue
                if isinstance(request, dict) and request.get("type") in ("command", "volume", "artwork"):
                    self.request_playback(websocket, request)
                    continue
                if not isinstance(request, dict) or request.get("type") != "placement":
                    continue
                id_ = request.get("id")
                room = request.get("roomName")
                if not isinstance(id_, str):
                    continue
                if id_ not in self.devices:
                    await websocket.send(json.dumps({"type": "placementError", "id": id_}))
                    continue
                if ("roomName" not in request or (room is not None and (
                        not isinstance(room, str) or not room.strip() or len(room) > 256))):
                    await websocket.send(json.dumps({"type": "placementError", "id": id_}))
                    continue
                placements = dict(self.placements)
                if room is None:
                    placements.pop(id_, None)
                else:
                    placements[id_] = room
                try:
                    self.save_placements(placements)
                except OSError:
                    await websocket.send(json.dumps({"type": "placementError", "id": id_}))
                    continue
                if self.devices[id_].get("roomName") == room:
                    await websocket.send(json.dumps({"type": "device", "device": self.devices[id_]}))
                else:
                    self.update(id_, {})
        except ConnectionClosed:
            pass
        finally:
            self.clients.discard(websocket)

    def request_power(self, websocket, request):
        """Turn a paired Apple TV on or off. The result reaches every client as a device update;
        only the requester hears about a failure."""
        id_, on = request.get("id"), request.get("on")
        controller = self.controllers.get(id_) if isinstance(id_, str) else None
        if not isinstance(on, bool) or controller is None or self.devices.get(id_, {}).get("power") is None:
            self.spawn(self.power_error(websocket, id_))
            return

        async def run():
            if not await controller.set_power(on):
                await self.power_error(websocket, id_)

        self.spawn(run())

    def request_playback(self, websocket, request):
        """A playback command, a volume or a picture (21b), for what the device offers now. State and
        volume reach every client as a device update; a failure and a picture go to the requester only."""
        kind, id_ = request["type"], request.get("id")
        controller = self.controllers.get(id_) if isinstance(id_, str) else None
        if kind == "artwork":
            self.spawn(self.send_artwork(websocket, id_, controller))
            return
        name = request.get("command") if kind == "command" else "volume"
        action = None
        if controller is not None:
            if kind == "volume":
                level = request.get("level")
                # A bool is an int in Python, and a huge int is too big for `isfinite`.
                if type(level) is int or isinstance(level, float) and math.isfinite(level):
                    action = controller.set_volume(min(100, max(0, level)))
            elif isinstance(name, str) and name in COMMANDS:
                action = controller.command(name)

        async def run():
            if action is None or not await action:
                await self.reply(websocket, {
                    "type": "commandError", "id": id_ if isinstance(id_, str) else None,
                    "command": name if name in ("volume", *COMMANDS) else None,
                })

        self.spawn(run())

    async def send_artwork(self, websocket, id_, controller):
        key, picture = await controller.picture() if controller is not None else (None, None)
        await self.reply(websocket, {
            "type": "artwork", "id": id_ if isinstance(id_, str) else None, "artwork": key,
            "data": base64.b64encode(picture).decode() if picture else None,
        })

    @staticmethod
    async def reply(websocket, message):
        with suppress(ConnectionClosed):
            await websocket.send(json.dumps(message))

    @staticmethod
    async def power_error(websocket, id_):
        with suppress(ConnectionClosed):
            await websocket.send(json.dumps({"type": "powerError", "id": id_ if isinstance(id_, str) else None}))


async def run_shortcut(name=CLIMATE_SHORTCUT, timeout=CLIMATE_TIMEOUT):
    """The shortcut's stdout, or None if it fails, hangs or isn't there. `--output-type` with
    `--output-path` hangs, so the output is read from stdout."""
    try:
        process = await asyncio.create_subprocess_exec(
            "/usr/bin/shortcuts", "run", name, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
    except OSError:
        return None
    try:
        output, _ = await asyncio.wait_for(process.communicate(), timeout=timeout)
    except (asyncio.TimeoutError, asyncio.CancelledError) as error:
        with suppress(ProcessLookupError):
            process.kill()
        with suppress(Exception):
            await process.wait()
        if isinstance(error, asyncio.CancelledError):
            raise
        return None
    return output if process.returncode == 0 else None


def climate_number(value, units):
    """A finite number, or a string with one of `units` after it ("21.3°C", "50%"). Returns the
    number and its unit (None for a bare number)."""
    if isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        try:
            number = float(value)
        except OverflowError:
            return None
        return (number, None) if math.isfinite(number) else None
    if not isinstance(value, str):
        return None
    match = re.fullmatch(r"\s*(-?\d+(?:[.,]\d+)?)\s*(°\s*[CF]|[CF]|%)?\s*", value, re.IGNORECASE)
    if not match:
        return None
    unit = match.group(2)
    unit = re.sub(r"[\s°]", "", unit).upper() if unit else None
    if unit is not None and unit not in units:
        return None
    return float(match.group(1).replace(",", ".")), unit


def climate_temperature(value):
    parsed = climate_number(value, ("C", "F"))
    if parsed is None:
        return None
    number, unit = parsed
    celsius = (number - 32) * 5 / 9 if unit == "F" else number
    low, high = TEMPERATURE_RANGE
    return round(celsius, 2) if low <= celsius <= high else None


def climate_humidity(value):
    parsed = climate_number(value, ("%",))
    if parsed is None:
        return None
    number, _ = parsed
    low, high = HUMIDITY_RANGE
    return round(number, 2) if low <= number <= high else None


def parse_climate(output):
    """The shortcut's JSON, keyed by Home room name, as {room: {"temperature", "humidity"}} for
    the rooms with a valid reading, or None when the whole output can't be trusted (not JSON, not
    an object, too many rooms, or a room named twice)."""
    if isinstance(output, bytes):
        if len(output) > CLIMATE_MAX_OUTPUT:
            return None
        try:
            output = output.decode("utf-8")
        except UnicodeError:
            return None
    if not isinstance(output, str) or len(output) > CLIMATE_MAX_OUTPUT:
        return None
    try:
        raw = json.loads(output)
    except ValueError:
        return None
    if not isinstance(raw, dict) or len(raw) > CLIMATE_MAX_ROOMS:
        return None
    readings, seen = {}, set()
    for key, value in raw.items():
        room = key.strip()
        if room in seen:
            return None
        seen.add(room)
        if not room or len(room) > CLIMATE_MAX_NAME or not isinstance(value, dict):
            continue
        # The shortcut's keys can carry stray spaces ("humidity ").
        fields = {str(name).strip().casefold(): field for name, field in value.items()}
        temperature = climate_temperature(fields.get("temp", fields.get("temperature")))
        humidity = climate_humidity(fields.get("humidity"))
        if temperature is None and humidity is None:
            continue
        readings[room] = {"temperature": temperature, "humidity": humidity}
    return readings


def climate_room_key(name):
    """A room's key in the usage log, the same as Home App's `UsageID.room` (UsageBlock.swift), so the
    app can match it and no name is written."""
    normalized = " ".join(unicodedata.normalize("NFKC", name).lower().split())
    digest = hashlib.sha256(f"room|{normalized}".encode()).digest()[:8]
    return base64.urlsafe_b64encode(digest).decode().rstrip("=")


class Climate:
    """The latest HomePod reading per room, in memory, and each run in the usage log. A run that fails keeps nothing new;
    a room the shortcut can't read right now keeps its last reading until it's 15 minutes old."""

    def __init__(self, feed, run=run_shortcut, clock=time.time):
        self.feed = feed
        self.run = run
        self.clock = clock
        self.readings = {}

    def entries(self):
        return [{"roomName": room, **reading} for room, reading in sorted(self.readings.items())]

    async def poll(self):
        try:
            output = await self.run()
        except Exception:
            output = None
        parsed = parse_climate(output) if output is not None else None
        if parsed is None:
            logging.getLogger(__name__).warning("HomePod Climate run failed")
            return False
        if self.feed.usage is not None:
            self.feed.usage.record_climate(parsed)
        now = self.clock()
        kept = {room: reading for room, reading in self.readings.items()
                if room not in parsed and now - reading["readAt"] <= CLIMATE_MAX_AGE}
        kept.update({room: {**reading, "readAt": now} for room, reading in parsed.items()})
        if not kept and not self.readings:
            return True
        self.readings = kept
        self.feed.climate = self.entries()
        self.feed.broadcast({"type": "climate", "climate": self.feed.climate})
        return True

    async def watch(self, interval=CLIMATE_INTERVAL, sleep=asyncio.sleep):
        while True:
            # Climate runs beside now playing; nothing here may stop the bridge.
            with suppress(Exception):
                await self.poll()
            await sleep(interval)


class Playback:
    def __init__(self, feed, config, device_id):
        self.feed = feed
        self.config = config
        self.device_id = device_id
        self.finished = asyncio.Event()
        self.atv = None
        self.revision = 0
        self.power_lock = asyncio.Lock()
        self.volume_lock = asyncio.Lock()
        self.wanted_volume = None
        # pyatv says 0 until the device reports its volume, so 0 counts only after another level.
        self.volume_seen = False
        self.artwork_lock = asyncio.Lock()
        self.shrunk = (None, None)

    def connection_lost(self, _error):
        self.finished.set()

    def connection_closed(self):
        self.finished.set()

    def playstatus_error(self, _updater, _error):
        self.finished.set()

    def playstatus_update(self, _updater, value):
        self.revision += 1
        try:
            app = self.atv.metadata.app
            app_name = text(app.name) if app is not None else None
        except Exception:
            app_name = None
        # Seeking is a skip in progress, or playback at another speed: still playing.
        state = {DeviceState.Playing: "playing", DeviceState.Seeking: "playing",
                 DeviceState.Paused: "paused"}.get(value.device_state, "idle")
        self.feed.update(self.device_id, {
            "reachable": True, "state": state, "mediaKind": value.media_type.name.lower(),
            "appName": app_name if state != "idle" else None, "title": text(value.title) if state != "idle" else None,
            "secondLine": (text(value.artist) or text(value.series_name)) if state != "idle" else None,
            "position": seconds(value.position) if state != "idle" else None,
            "length": seconds(value.total_time) if state != "idle" else None,
            "live": self.live() if state != "idle" else None,
            "artwork": self.artwork_key() if state != "idle" else None,
            "controls": self.controls(), "volume": self.volume(),
        })

    # MARK: 21b - playback, volume and artwork

    def offers(self, feature):
        try:
            return bool(self.atv.features.in_state(FeatureState.Available, feature))
        except Exception:
            return False

    def controls(self):
        return [name for name, feature in COMMANDS.items() if self.offers(feature)]

    def live(self):
        """The stream's own live flag, which pyatv 0.18.0 has but doesn't pass on."""
        try:
            return bool(self.atv.metadata.get(Protocol.MRP).psm.playing.metadata.isAlwaysLive)
        except Exception:
            return False

    def volume(self):
        """0-100, or None when the device can't report and set its volume."""
        try:
            # Over RAOP alone (another maker's AirPlay speaker) pyatv claims volume without knowing it.
            if (self.atv.audio.main_protocol not in (Protocol.MRP, Protocol.Companion)
                    or not self.offers(FeatureName.Volume) or not self.offers(FeatureName.SetVolume)):
                return None
            level = self.atv.audio.volume
        except Exception:
            return None
        self.volume_seen = self.volume_seen or level > 0
        return round(level) if self.volume_seen else None

    def volume_update(self, _old_level, _new_level):
        self.feed.update(self.device_id, {"volume": self.volume()})

    def volume_device_update(self, _device, _old_level, _new_level):
        pass

    def outputdevices_update(self, _old_devices, _new_devices):
        pass

    def artwork_key(self):
        """Changes with the picture, so an open popover knows to ask again. Says nothing about it."""
        if not self.offers(FeatureName.Artwork):
            return None
        try:
            identifier = self.atv.metadata.artwork_id
        except Exception:
            return None
        return hashlib.sha256(str(identifier).encode()).hexdigest()[:16] if identifier else None

    async def command(self, name):
        if not self.offers(COMMANDS[name]):
            return False
        remote = self.atv.remote_control
        try:
            if name == "skipForward":
                command = remote.skip_forward(SKIP_SECONDS)
            elif name == "skipBackward":
                command = remote.skip_backward(SKIP_SECONDS)
            else:
                command = getattr(remote, name)()
            await asyncio.wait_for(command, timeout=COMMAND_TIMEOUT)
        except Exception:
            return False
        return True

    async def set_volume(self, level):
        # One change at a time per device; a newer level replaces any still waiting.
        self.wanted_volume = level
        async with self.volume_lock:
            if self.wanted_volume != level:
                return True
            if self.volume() is None:
                return False
            try:
                await asyncio.wait_for(self.atv.audio.set_volume(float(level)), timeout=COMMAND_TIMEOUT)
                done = True
            except asyncio.TimeoutError:
                # The device may round to its own steps, or was already there and says nothing.
                current = self.volume()
                done = current is not None and abs(current - level) <= 5
            except Exception:
                done = False
            self.feed.update(self.device_id, {"volume": self.volume()})
            return done

    async def picture(self):
        """What's playing's picture, small, with its key; kept in memory until the next one."""
        async with self.artwork_lock:
            key = self.artwork_key()
            if key is None:
                self.shrunk = (None, None)
            elif self.shrunk[0] != key:
                shrunk = None
                try:
                    artwork = await asyncio.wait_for(
                        self.atv.metadata.artwork(width=ARTWORK_SIZE, height=None), timeout=ARTWORK_TIMEOUT)
                    if artwork is not None:
                        shrunk = await asyncio.get_running_loop().run_in_executor(
                            None, ImageShrinker().jpeg, artwork.bytes)
                except Exception:
                    pass
                # It changed while it loaded: the client asks again for the new key.
                if key != self.artwork_key() or shrunk is None:
                    return key, None
                self.shrunk = (key, shrunk)
            return self.shrunk

    def power(self):
        """"on", "off", or None when this device can't report and change its power (an unpaired
        Apple TV, a HomePod)."""
        atv = self.atv
        if atv is None:
            return None
        try:
            features = atv.features
            if not all(features.in_state(FeatureState.Available, name)
                       for name in (FeatureName.PowerState, FeatureName.TurnOn, FeatureName.TurnOff)):
                return None
            state = atv.power.power_state
        except Exception:
            return None
        return {PowerState.On: "on", PowerState.Off: "off"}.get(state)

    def powerstate_update(self, _old_state, _new_state):
        self.feed.update(self.device_id, {"power": self.power()})

    async def set_power(self, on):
        # One command at a time per TV, whichever family member's device sent it.
        async with self.power_lock:
            return await self.change_power(on)

    async def change_power(self, on):
        atv = self.atv
        if atv is None or self.power() is None:
            return False
        try:
            command = atv.power.turn_on if on else atv.power.turn_off
            # pyatv can't wait for the new state over Companion (NotImplementedError), so send the
            # command and watch the TV's reported power for up to 15 seconds.
            await asyncio.wait_for(command(), timeout=5)
            wanted = "on" if on else "off"
            deadline = time.monotonic() + 15
            while self.power() != wanted and time.monotonic() < deadline:
                await asyncio.sleep(0.25)
        except Exception:
            self.feed.update(self.device_id, {"power": self.power()})
            return False
        self.feed.update(self.device_id, {"power": self.power()})
        return self.feed.devices.get(self.device_id, {}).get("power") == ("on" if on else "off")

    async def connect(self, storage):
        # pyatv owns the setup session until it returns a device. Let setup unwind on its own
        # timeouts so cancelling a monitor cannot abandon a partially opened connection.
        attempt = asyncio.create_task(pyatv.connect(self.config, asyncio.get_running_loop(), storage=storage))
        try:
            self.atv = await asyncio.shield(attempt)
        except asyncio.CancelledError:
            with suppress(Exception):
                self.atv = await attempt
            raise

    async def run(self, storage):
        retry = 1
        while on_lan(self.config.address, lan_interfaces()):
            self.finished.clear()
            try:
                await self.connect(storage)
                self.atv.listener = self
                self.atv.push_updater.listener = self
                with suppress(pyatv.exceptions.NotSupportedError):
                    self.atv.push_updater.start()
                with suppress(Exception):
                    self.atv.power.listener = self
                with suppress(Exception):
                    self.atv.audio.listener = self
                self.volume_seen = False
                self.feed.controllers[self.device_id] = self
                while not self.finished.is_set() and on_lan(self.config.address, lan_interfaces()):
                    revision = self.revision
                    try:
                        response = await asyncio.wait_for(self.atv.metadata.playing(), timeout=8)
                    except pyatv.exceptions.NotSupportedError:
                        last_discovery = self.feed.discovered_at.get(self.device_id, -math.inf)
                        recently_seen = time.monotonic() - last_discovery < 65
                        self.feed.update(self.device_id, {"reachable": recently_seen, "state": "unavailable",
                                         **dict.fromkeys(MEDIA_FIELDS)})
                    else:
                        if self.revision == revision and not self.finished.is_set():
                            self.playstatus_update(None, response)
                    self.feed.update(self.device_id, {"power": self.power(), "volume": self.volume()})
                    retry = 1
                    with suppress(asyncio.TimeoutError):
                        await asyncio.wait_for(self.finished.wait(), timeout=10)
            except Exception:
                pass
            finally:
                if self.feed.controllers.get(self.device_id) is self:
                    del self.feed.controllers[self.device_id]
                self.feed.update(self.device_id, {"reachable": False, "state": "idle", "power": None,
                                 **dict.fromkeys(MEDIA_FIELDS)})
                if self.atv is not None:
                    pending = self.atv.close()
                    self.atv = None
                    self.shrunk = (None, None)
                    if pending:
                        await asyncio.wait(pending, timeout=3)
            await asyncio.sleep(retry)
            retry = min(retry * 2, 30)


async def watch_devices(feed):
    monitors = {}
    try:
        while True:
            interfaces = tuple(lan_interfaces())
            disconnected = []
            for id_, (config, signature, task) in tuple(monitors.items()):
                if not on_lan(config.address, interfaces):
                    task.cancel()
                    disconnected.append(task)
                    del monitors[id_]
            if disconnected:
                await asyncio.gather(*disconnected, return_exceptions=True)
            if not interfaces:
                await asyncio.sleep(5)
                continue

            storage = FileStorage.default_storage(asyncio.get_running_loop())
            try:
                await storage.load()
                configs = await pyatv.scan(asyncio.get_running_loop(), timeout=4, storage=storage)
                interfaces = tuple(lan_interfaces())
                scheduled = set()
                for config in configs:
                    if not config.identifier or not config.ready or not on_lan(config.address, interfaces):
                        continue
                    id_, obsolete = feed.inventory(config)
                    for duplicate in obsolete:
                        if duplicate in monitors:
                            _, _, task = monitors.pop(duplicate)
                            task.cancel()
                            await asyncio.gather(task, return_exceptions=True)
                    if id_ in scheduled:
                        continue
                    scheduled.add(id_)
                    signature = {(item.protocol, item.port, item.credentials) for item in config.services}
                    if id_ in monitors:
                        previous, previous_signature, previous_task = monitors[id_]
                        if (previous.address == config.address and signature.issubset(previous_signature)
                                and not previous_task.done()):
                            continue
                        previous_task.cancel()
                        await asyncio.gather(previous_task, return_exceptions=True)
                    task = asyncio.create_task(Playback(feed, config, id_).run(storage))
                    monitors[id_] = (config, signature, task)
            except Exception:
                pass
            await asyncio.sleep(20)
    finally:
        tasks = [task for _, _, task in monitors.values()]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


def bridge_server(feed, interfaces, context, token, port=8731):
    def authorize(connection, request):
        peer = ipaddress.ip_address(connection.remote_address[0])
        auth = request.headers.get_all("Authorization")
        if (request.path != "/" or len(auth) != 1 or not auth[0].isascii()
                or not hmac.compare_digest(auth[0], f"Bearer {token}")
                or not on_lan(peer, interfaces)):
            return connection.respond(HTTPStatus.UNAUTHORIZED, "Unauthorized\n")
        return None

    listeners = [str(interface.ip) for interface in interfaces]
    return serve(feed.client, listeners, port, ssl=context, process_request=authorize,
                 ping_interval=10, ping_timeout=10, max_size=8192)


async def run_server(feed, interfaces, context, token):
    listeners = [str(interface.ip) for interface in interfaces]
    async with bridge_server(feed, interfaces, context, token):
        zeroconf = AsyncZeroconf(interfaces=listeners, ip_version=IPVersion.V4Only)
        suffix = hashlib.sha256(token.encode()).hexdigest()[:12]
        record = ServiceInfo(SERVICE, f"Home App Media {suffix}.{SERVICE}", port=8731,
                             addresses=[interface.ip.packed for interface in interfaces],
                             server=f"homeapp-media-{suffix}.local.")
        try:
            await zeroconf.async_register_service(record)
            while tuple(lan_interfaces()) == interfaces:
                await asyncio.sleep(5)
        finally:
            await zeroconf.async_close()


async def pair_tv():
    if not sys.stdin.isatty():
        raise ValueError("An interactive terminal is required for pairing")
    loop = asyncio.get_running_loop()
    storage = FileStorage.default_storage(loop)
    await storage.load()
    interfaces = tuple(lan_interfaces())
    devices = [
        config for config in await pyatv.scan(loop, timeout=5, storage=storage)
        if hardware(config.device_info.model, config.device_info.raw_model) == "appleTV"
        and on_lan(config.address, interfaces)
    ]
    if not devices:
        print("No Apple TVs found.")
        return
    for index, device in enumerate(devices, 1):
        print(f"{index}. {text(device.name) or 'Apple TV'}")
    choice = int(input("Apple TV number: "))
    if not 1 <= choice <= len(devices):
        raise ValueError("Invalid Apple TV number")
    config = devices[choice - 1]
    for protocol in (Protocol.AirPlay, Protocol.Companion):
        service = config.get_service(protocol)
        if service is None or service.credentials:
            continue
        pairing = await pyatv.pair(config, protocol, loop, storage=storage, name="Home App Media Bridge")
        try:
            await pairing.begin()
            pairing.pin(int(getpass(f"{protocol.name} PIN from the TV: ")))
            await pairing.finish()
            if not pairing.has_paired:
                raise ValueError("Pairing did not succeed")
            await storage.save()
        finally:
            await pairing.close()
    credentials = Path.home() / ".pyatv.conf"
    if credentials.exists():
        credentials.chmod(0o600)
    print("Pairing finished.")


async def main():
    identity, token = prepare_identity(SUPPORT)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(identity)
    usage = UsageLog(SUPPORT / "Usage")
    feed = Feed(SUPPORT, usage)
    heartbeat = asyncio.create_task(usage.watch())
    watchers = asyncio.create_task(watch_devices(feed))
    climate = asyncio.create_task(Climate(feed).watch())
    try:
        while True:
            interfaces = tuple(lan_interfaces())
            if interfaces:
                await run_server(feed, interfaces, context, token)
            else:
                await asyncio.sleep(5)
    finally:
        watchers.cancel()
        climate.cancel()
        heartbeat.cancel()
        await asyncio.gather(watchers, climate, heartbeat, return_exceptions=True)


if __name__ == "__main__":
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    try:
        if sys.argv[1:] == ["--copy-setup-code"]:
            copy_setup_code(SUPPORT)
        elif sys.argv[1:] == ["--pair"]:
            asyncio.run(pair_tv())
        elif not sys.argv[1:]:
            asyncio.run(main())
        else:
            sys.exit("Usage: media_bridge.py [--pair | --copy-setup-code]")
    except (Exception, KeyboardInterrupt):
        print("Media bridge stopped.", file=sys.stderr)
        sys.exit(1)
