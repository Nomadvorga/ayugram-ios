"""macOS-only, isolated simulator onboarding smoke; never logs in or drives account UI."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
import zipfile


def version(value):
    parts = [int(part) for part in value.split(".")]
    return tuple((parts + [0, 0, 0])[:3])


def select_device(runtimes, devices, minimum):
    """Choose an available compatible iOS runtime and an ordinary iPhone type."""
    for runtime in sorted(runtimes, key=lambda item: version(item["version"]), reverse=True):
        if not runtime.get("isAvailable") or ".iOS-" not in runtime["identifier"]:
            continue
        runtime_version = version(runtime["version"])
        if runtime_version < version(minimum):
            continue
        encoded = (runtime_version[0] << 16) | (runtime_version[1] << 8) | runtime_version[2]
        supported = runtime.get("supportedDeviceTypes")
        supported_ids = {item["identifier"] if isinstance(item, dict) else item for item in supported or []}
        candidates = [
            device for device in devices
            if device["name"].startswith("iPhone")
            and "Duo" not in device["name"]
            and (not supported_ids or device["identifier"] in supported_ids)
            and device.get("minRuntimeVersion", 0) <= encoded
            and encoded <= device.get("maxRuntimeVersion", 0xFFFFFFFF)
        ]
        if candidates:
            # Prefer the newest ordinary iPhone generation, not a lexical-name winner
            # such as the much older "iPhone SE". Prefer the base model within a
            # generation; newer runtimes can omit it, in which case a Pro/Plus remains valid.
            def device_preference(item):
                name = item["name"]
                match = re.match(r"^iPhone (\d+)(?:\s|$)", name)
                if match:
                    generation = int(match.group(1))
                    suffix = name[match.end():].strip()
                    # When the base model is unavailable, prefer the smaller Pro model
                    # over Pro Max. The latter can be much slower to boot in hosted CI.
                    model_rank = {"": 4, "Pro": 3, "Pro Max": 2, "Plus": 1, "Air": 0}.get(suffix, 0)
                    return generation, model_rank, name
                return 0, 0, name

            candidates.sort(key=device_preference, reverse=True)
            return runtime, candidates[0]
    raise RuntimeError(f"No available iOS runtime / iPhone pair supports minimum iOS {minimum}")


def feature_catalog():
    catalog = Path(__file__).resolve().parents[1] / 'submodules/AyuPluginBridge/Integration/AyuFeatureCatalog.swift'
    entries = re.findall(r'^\s*feature\("([\w-]+)", .*?, .*?, "([0-9a-f]{64})"', catalog.read_text(encoding='utf-8'), re.M)
    if len(entries) < 359 or len({digest for _, digest in entries}) != len(entries):
        raise RuntimeError('Incomplete or duplicate feature pins')
    return set(entries)


# One sorted id:sha256:fields line per adapter, including those without a page.
FEATURE_FIELDS_SHA256 = '0792c728417a25527b2272efdc0332f4ae6c4093c787aea5d744d879e90b76ae'


def verify_features(rows, fields_digest=FEATURE_FIELDS_SHA256):
    expected = feature_catalog()
    if len(rows) != len(expected) or {(r.get('id'), r.get('sha256')) for r in rows} != expected:
        raise RuntimeError('Missing or duplicate feature probe, check import.json')
    failed = [r['id'] for r in rows if r.get('result') not in ('lifecycle', 'settings')]
    if failed:
        raise RuntimeError('Native adapter probe failed for ' + ', '.join(failed))
    if sum(r['result'] == 'settings' for r in rows) < 233:
        raise RuntimeError('Missing native settings coverage')
    lines = []
    for row in rows:
        fields = row.get('fields')
        if not isinstance(fields, str) or bool(fields) != (row['result'] == 'settings'):
            raise RuntimeError(f"Missing or unexpected settings fields for {row['id']}")
        lines.append(f"{row['id']}:{row['sha256']}:{fields}")
    if hashlib.sha256('\n'.join(sorted(lines)).encode()).hexdigest() != fields_digest:
        raise RuntimeError('Native settings fields changed, check featureProbes in import.json')


def special_catalog():
    base = Path(__file__).resolve().parents[1] / 'submodules/AyuPluginBridge/Integration'
    native = (base / 'AyuNativePluginAdapter.swift').read_text(encoding='utf-8')
    snow = (base / 'AyuAtmosphericPluginAdapter.swift').read_text(encoding='utf-8')
    pins = re.findall(r'AyuNativePluginDescriptor\(id: "([\w-]+)",[^\n]*\s+sha256: "([0-9a-f]{64})"', native)
    pins.extend(('atmospheric_snow', digest) for digest in re.findall(r'let sourceSHA256 = "([0-9a-f]{64})"', snow))
    if len(pins) != 6 or len(set(dict(pins).values())) != 6:
        raise RuntimeError('Missing specialized adapter pins')
    return set(pins)


def verify_local_scan(scan):
    expected = dict(rows=20000, batches=313, ordered=1, released=1, cancelled=1, background=1)
    if not isinstance(scan, dict) or any(type(scan.get(k)) is not int or scan[k] != v for k, v in expected.items()):
        raise RuntimeError('Local search lost rows, ran on main or retained its worker')
    if any(type(scan.get(k)) is not int or scan[k] <= 0 for k in ('elapsedMs', 'ticks', 'maxGapUs')):
        raise RuntimeError('Missing main queue timing during local search')


def verify_qr_sheets(report):
    rows = report.get('qrSheets') if isinstance(report, dict) and report.get('phase') == 'done' else None
    expected = [(dark, details) for dark in (False, True) for details in (True, False)]
    if (not isinstance(rows, list) or len(rows) != len(expected)
            or any(not isinstance(row, dict) for row in rows)
            or [(row.get('dark'), row.get('details')) for row in rows] != expected):
        raise RuntimeError('Missing QR sheet appearance or content scenario')
    for row in rows:
        if any(type(row.get(key)) is not bool for key in ('dark', 'details')):
            raise RuntimeError('Invalid QR sheet scenario flags')
        if type(row.get('pixels')) is not int or row['pixels'] < 512:
            raise RuntimeError('Missing QR sheet raster')
        duration = row.get('presentation_duration')
        if (type(duration) not in (int, float) or not math.isfinite(duration)
                or abs(duration - 0.35) >= 0.001):
            raise RuntimeError('QR sheet presentation must use its 350 ms transition')
        for key in ('card', 'code'):
            rect = row.get(key)
            if (not isinstance(rect, list) or len(rect) != 4
                    or any(type(value) not in (int, float) or not math.isfinite(value) for value in rect)
                    or min(rect[2:]) <= 0):
                raise RuntimeError('Invalid QR sheet bounds')
        card, code = row['card'], row['code']
        if (any(abs(value - 220) > 0.5 for value in code[2:])
                or abs(code[0] + code[2] / 2 - card[0] - card[2] / 2) > 0.5
                or code[1] < card[1] or code[1] + code[3] > card[1] + card[3]):
            raise RuntimeError('Clipped, resized or off-centre QR code')
        times = [row.get(key) for key in ('opened_at', 'settled_at', 'close_at', 'closed_at')]
        if (any(type(value) not in (int, float) or not math.isfinite(value) for value in times)
                or times != sorted(times) or times[0] >= times[-1]):
            raise RuntimeError('Invalid QR sheet recording markers')


def verify_behavior(report, expected):
    special = report.get('specialAdapters', [])
    if (len(special) != 6 or {(r.get('id'), r.get('sha256')) for r in special} != special_catalog()
            or any(r.get('result') != 'passed' for r in special)):
        raise RuntimeError('Specialized adapter scenario failed, see import.json')
    groups = report.get('behavior', {})
    if set(groups) != set(expected):
        raise RuntimeError('Missing or unexpected behavior groups')
    catalog = feature_catalog() | special_catalog()
    results = []
    for group, pins in expected.items():
        checks = groups[group]
        if not pins or not isinstance(checks, dict) or set(checks) != set(pins):
            raise RuntimeError(f'Unexpected behavior coverage for {group}')
        for name, digest in pins.items():
            if checks[name] is not True:
                raise RuntimeError(f'Failed behavior for {group}/{name}')
            if digest is None and group == 'history' and name in report.get('ids', []) and name not in report.get('blocked', []):
                results.append(dict(group='history (local only)', id=name, sha256=None, result='passed'))
                continue
            if (name, digest) not in catalog:
                raise RuntimeError(f'Failed behavior or changed pin for {group}/{name}')
            results.append(dict(group=group, id=name, sha256=digest, result='passed'))
    return results + [dict(row, group='special') for row in special]


def verify_load(samples):
    if [(s.get('active'), s.get('verified')) for s in samples] != [(n, n) for n in (10, 50, 100, 192)]:
        raise RuntimeError('Active plugin count or isolated settings check failed')
    for sample in samples:
        if any(type(sample.get(key)) is not int or sample[key] < 0 for key in ('addMs', 'readMs')):
            raise RuntimeError('Missing load timings')


def verify_composer(checks):
    failed = [key for key in ('shortcuts', 'link', 'code', 'quote', 'bold', 'disabled', 'remap', 'barcode', 'preview') if checks.get(key) is not True]
    if failed:
        raise RuntimeError('Composer checks failed: ' + ', '.join(failed))


# Checked-in corpus, run 200. Four duplicate IDs, PremiumDialogCards stored as premium_dialog_cards.
PLUGIN_INVENTORY = {
    'ids': (502, '02a2df411e7f8ce69d72f2de1d89a141105de015a31023da2c7605147ae47bd3'),
    'native': (358, 'a9eb7fc1fa2fd57495c3e96bd1371458c8a6b4fc44a6d6f7d2b2642fba0c4ed0'),
    'blocked': (11, '1b3af51598a384838930daf95222922a66fb7ec80b35dfbc8602fd7cd0ed4c97'),
}


def verify_inventory(report, expected=PLUGIN_INVENTORY):
    for key, (count, digest) in expected.items():
        values = report.get(key)
        if (not isinstance(values, list) or len(values) != count
                or not all(isinstance(value, str) and '\n' not in value for value in values)
                or hashlib.sha256('\n'.join(sorted(values)).encode()).hexdigest() != digest):
            raise RuntimeError(f'Unexpected plugin inventory for {key}')


def verify_manager(report):
    counts = report.get('managerCards')
    if (not isinstance(counts, list) or len(counts) != 4 or any(type(n) is not int or n <= 0 for n in counts)
            or counts[0] != counts[-1] or report.get('scrolled') is not True or report.get('returned') is not True):
        raise RuntimeError('Manager cards or scroll endpoints failed verification')


def verify_chat_headers(rows):
    if not isinstance(rows, list) or len(rows) != 4:
        raise RuntimeError('Missing chat header previews')
    cases = set()
    for row in rows:
        width, dark = row.get('width'), row.get('dark')
        if type(width) not in (float, int) or not 320 <= width <= 1024 or type(dark) is not bool:
            raise RuntimeError('Invalid chat header preview')
        cases.add((width, dark))
        for phase, count in [('before', 2), ('selection', 1), ('after', 2)]:
            label = f'Chat header {width} dark={dark} {phase}'
            state = row.get(phase, {})
            if state.get('settled') is not True:
                raise RuntimeError(f'{label}: animation did not settle')
            frames, hits = state.get('frames', []), state.get('hits', [])
            if (len(frames) != count + 2 or len(hits) != count * 3 or not all(hit is True for hit in hits)
                    or state.get('removed') is not True or state.get('truncated') is not True):
                raise RuntimeError(f'{label}: missing views, stale buttons, failed hits or title truncation')
            edge = 0
            for index, frame in enumerate(frames):
                if len(frame) != 4 or not all(type(v) in (int, float) and math.isfinite(v) for v in frame):
                    raise RuntimeError(f'{label}: invalid frame')
                x, y, w, h = frame
                if x < edge or y < 0 or x + w > width or y + h > 64 or min(w, h) < 44:
                    raise RuntimeError(f'{label}: overlapping, clipped or undersized frame {index} {frame}')
                edge = x + w
            image = state.get('avatar')
            if phase == 'selection':
                if image != []:
                    raise RuntimeError(f'{label}: avatar in selection mode')
            else:
                diameter = (40 if dark else 10) if width == 320 else (30 if dark else 38)
                x, y, w, h = frames[2]
                expected = [x + (w - diameter) / 2, y + (h - diameter) / 2, diameter, diameter]
                if (not isinstance(image, list) or len(image) != 4 or any(
                        type(v) not in (int, float) or not math.isfinite(v) or abs(v - target) > 0.5
                        for v, target in zip(image, expected))):
                    raise RuntimeError(f'{label}: wrong avatar diameter or center')
        for before, after in zip(row['before']['frames'], row['after']['frames']):
            if any(abs(a - b) > 0.5 for a, b in zip(before, after)):
                raise RuntimeError(f'Chat header {width} shifted after selection')
    widths = {width for width, _ in cases}
    if len(cases) != 4 or len(widths) != 2 or 320 not in widths:
        raise RuntimeError('Expected narrow and full-width chat headers in both themes')


def verify_action_menus(checks):
    required = ('chatRows', 'profileRows', 'chatTap', 'profileHold', 'foreignRow', 'dismissed', 'changedChat', 'unloaded')
    failed = [key for key in required if not isinstance(checks, dict) or checks.get(key) is not True]
    if failed:
        raise RuntimeError('Action menu checks failed: ' + ', '.join(failed))


def verify_picker_peek(checks):
    required = [f'{mode}.{stage}' for mode in ('automatic', 'manual') for stage in (
        'previousReleased', 'gridHit', 'fullWindow', 'previewHit', 'removed', 'restoredGridHit', 'checkmarkUnchanged')]
    required += ['manual.persistsAfterRelease', 'released']
    failed = [key for key in required if not isinstance(checks, dict) or checks.get(key) is not True]
    if failed:
        raise RuntimeError('Attachment preview checks failed: ' + ', '.join(failed))


def verify_plugin_reports(first, second):
    verify_inventory(first)
    batch = first.get('batch', {})
    verify_composer(first.get('composer', {}))
    verify_action_menus(first.get('actionMenus'))
    verify_load(first.get('loadSamples', []))
    verify_features(first.get('featureProbes', []))
    if (first.get('phase') != 'done' or second.get('phase') != 'done'
            or batch.get('requested') != 506 or batch.get('succeeded') != 502 or batch.get('skipped') != 4
            or batch.get('failed') != 0 or batch.get('cancelled') != 0
            or first.get('active') != 0 or second.get('active') != 0
            or any(k not in first or first[k] != second.get(k) for k in ('ids', 'native', 'blocked'))
            or first.get('registeredAfterDisable') is not False or first.get('legacyAfterDisable') is not False
            or not all(first.get(k) is True for k in ('registered', 'modify', 'cancel', 'unload', 'settingsRestart', 'dynamicSwitch'))):
        raise RuntimeError('Plugin verification failed, see import.json, restore.json and batch journal')


class Smoke:
    def __init__(self, args):
        self.args = args
        self.output = args.output.resolve()
        self.output.mkdir(parents=True, exist_ok=False)
        self.transcript = (self.output / "commands.log").open("w", encoding="utf-8")
        self.device = None
        self.recording = None
        self.stream = None
        self.handles = []
        self.pid = None
        self.executable = None
        self.started = time.time()
        self.report = {"status": "failed", "scope": "fresh install / onboarding launch only",
                       "commit": os.environ.get("GITHUB_SHA"),
                       "interactive_mcp": False, "authenticated_settings_and_chats": "not tested"}

    def run(self, *command, timeout=60, check=True):
        self.transcript.write(f"\n$ {shlex.join(str(part) for part in command)}\n")
        self.transcript.flush()
        result = subprocess.run([str(part) for part in command], text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        self.transcript.write(result.stdout + f"\n[exit {result.returncode}]\n")
        self.transcript.flush()
        if check and result.returncode:
            raise RuntimeError(f"Command failed ({result.returncode}): {shlex.join(str(p) for p in command)}")
        return result.stdout

    def simctl(self, *command, **kwargs):
        return self.run("xcrun", "simctl", *command, **kwargs)

    def start_process(self, filename, *command):
        handle = (self.output / filename).open("w", encoding="utf-8")
        self.handles.append(handle)
        self.transcript.write(f"\n$ {shlex.join(command)} [background: {filename}]\n")
        self.transcript.flush()
        return subprocess.Popen(command, stdout=handle, stderr=subprocess.STDOUT)

    def stop_process(self, process, interrupt=False):
        if process is None:
            return None
        if process.poll() is None:
            process.send_signal(signal.SIGINT if interrupt else signal.SIGTERM)
        try:
            return process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)
            raise RuntimeError("Own capture process failed to stop within 20 seconds")

    def start_recording(self, name, timeout=120):
        # Hosted Simulator capture can take over 30 seconds to attach even after the app is running.
        self.recording = self.start_process(
            name + ".log", "xcrun", "simctl", "io", self.device, "recordVideo",
            "--codec=h264", "--force", str(self.output / (name + ".mp4")))
        deadline = time.monotonic() + timeout
        while True:
            if self.recording.poll() is not None:
                raise RuntimeError(name + " recording exited before capture was ready")
            if "Recording started" in (self.output / (name + ".log")).read_text():
                return
            if time.monotonic() >= deadline:
                raise RuntimeError(name + f" recording did not start within {timeout} seconds")
            time.sleep(0.2)

    def verify_alive(self):
        # Simulator app PIDs are host PIDs. Check identity as well as liveness / zombie state.
        process = self.run("ps", "-p", str(self.pid), "-o", "pid=,stat=,comm=").strip()
        fields = process.split(None, 2)
        if len(fields) != 3 or int(fields[0]) != self.pid or "Z" in fields[1]:
            raise RuntimeError(f"Launched foreground process is no longer alive: {process}")
        if Path(fields[2]).name != self.executable:
            raise RuntimeError(f"Launched PID now identifies a different executable: {process}")

    def collect_crashes(self):
        if not self.device:
            return []
        destination = self.output / "crashes"
        destination.mkdir(exist_ok=True)
        roots = [Path.home() / "Library/Developer/CoreSimulator/Devices" / self.device / "data/Library/Logs/CrashReporter",
                 Path.home() / "Library/Logs/DiagnosticReports"]
        found = []
        for index, root in enumerate(roots):
            if not root.exists():
                continue
            for source in root.rglob("*"):
                if not source.is_file() or source.suffix not in (".ips", ".crash"):
                    continue
                if source.stat().st_mtime < self.started:
                    continue
                text = source.read_text(encoding="utf-8", errors="replace")
                # Host reports are shared: only take the exact launched PID's app report.
                own_pid = self.pid and re.search(rf'(?:"pid"\s*:\s*{self.pid}\b|Process:.*\[{self.pid}\])', text)
                own_name = self.executable and (self.executable in source.name or self.executable in text)
                if own_name and (index == 0 or own_pid):
                    target = destination / f"{index}-{source.name}"
                    shutil.copyfile(source, target)
                    found.append(target.name)
        return found

    def execute(self):
        if sys.platform != "darwin" or platform.machine() != "arm64":
            raise RuntimeError("Requires a native arm64 macOS runner with Xcode / iOS Simulator")
        ipa = self.args.ipa.absolute()
        # Explicitly restrict source to fresh published build outputs, never archive-root/bazel-out traversal.
        if "archive-root" in str(ipa) or not (
            ipa.parent == Path("build/artifacts").absolute()
            or ipa.parent == Path("bazel-bin/Telegram").absolute()
        ):
            raise RuntimeError("IPA must be directly in build/artifacts or bazel-bin/Telegram")
        build_started = float(self.args.build_start_file.read_text())
        if not ipa.is_file() or ipa.stat().st_mtime < build_started:
            raise RuntimeError("IPA is absent or older than this build's start marker")
        digest = hashlib.sha256()
        with ipa.open("rb") as archive:
            for chunk in iter(lambda: archive.read(1024 * 1024), b""):
                digest.update(chunk)
        self.report.update(ipa=str(ipa), ipa_sha256=digest.hexdigest(), build_started=build_started)
        self.run("xcodebuild", "-version")
        runtimes = json.loads(self.simctl("list", "runtimes", "--json"))
        devices = json.loads(self.simctl("list", "devicetypes", "--json"))
        (self.output / "runtimes.json").write_text(json.dumps(runtimes, indent=2))
        (self.output / "device-types.json").write_text(json.dumps(devices, indent=2))
        with tempfile.TemporaryDirectory(prefix="extera-simulator-") as temporary:
            stage = Path(temporary)
            with zipfile.ZipFile(ipa) as archive:
                for name in archive.namelist():
                    if name.startswith("/") or ".." in Path(name).parts:
                        raise RuntimeError("Unsafe path in IPA")
            self.run("ditto", "-xk", ipa, stage)
            apps = list((stage / "Payload").glob("*.app"))
            if len(apps) != 1:
                raise RuntimeError("Expected exactly one top-level .app in IPA")
            app = apps[0]
            with (app / "Info.plist").open("rb") as handle:
                info = plistlib.load(handle)
            bundle = info["CFBundleIdentifier"]
            self.executable = info["CFBundleExecutable"]
            if Path(self.executable).name != self.executable:
                raise RuntimeError("Invalid CFBundleExecutable")
            binary = app / self.executable
            archs = self.run("xcrun", "lipo", "-archs", binary).split()
            if "arm64" not in archs:
                raise RuntimeError("App does not contain arm64")
            macho = self.run("xcrun", "vtool", "-arch", "arm64", "-show-build", binary)
            (self.output / "macho-build-version.txt").write_text(macho)
            if not re.search(r"platform\s+(?:IOSSIMULATOR|7)\b", macho):
                raise RuntimeError("Mach-O arm64 platform is not IOSSIMULATOR (7)")
            if "iPhoneSimulator" not in info.get("CFBundleSupportedPlatforms", []):
                raise RuntimeError("App plist does not declare iPhoneSimulator")
            runtime, device_type = select_device(runtimes["runtimes"], devices["devicetypes"],
                                                 info.get("MinimumOSVersion", "0"))
            name = f"AyuGram-CI-{uuid.uuid4().hex[:12]}"
            # Retain the exact ID returned by our create; cleanup never enumerates/removes other devices.
            self.device = self.simctl("create", name, device_type["identifier"], runtime["identifier"]).strip()
            if not re.fullmatch(r"[0-9A-Fa-f-]{36}", self.device):
                self.device = None
                raise RuntimeError("simctl create returned an invalid device ID")
            self.report.update(device_udid=self.device, device_name=name, runtime=runtime,
                               device_type=device_type, bundle_id=bundle)
            self.simctl("boot", self.device)
            self.simctl("bootstatus", self.device, "-b", timeout=240)
            self.simctl("install", self.device, app, timeout=720)
            # On a cold hosted Mac, container lookup can take over a minute even after install succeeds.
            self.simctl("get_app_container", self.device, bundle, "app", timeout=240)
            self.stream = self.start_process(
                "simulator.log", "xcrun", "simctl", "spawn", self.device, "log", "stream",
                "--style", "compact", "--level", "info", "--predicate",
                f'process == "{self.executable}" OR process == "SpringBoard" OR process == "runningboardd"')
            self.start_recording("onboarding")
            time.sleep(1)  # Short SpringBoard lead-in before a foreground launch.
            # SpringBoard may still be indexing on the first launch after migration.
            launched = self.simctl("launch", self.device, bundle, timeout=240)
            match = re.search(rf"{re.escape(bundle)}:\s*(\d+)\s*$", launched)
            if not match:
                raise RuntimeError("simctl launch did not return an app PID")
            self.pid = int(match[1])
            self.report.update(pid=self.pid, launch_mode="foreground (simctl launch without --background)")
            for _ in range(8):
                time.sleep(1)
                self.verify_alive()
            self.simctl("io", self.device, "screenshot", self.output / "onboarding.png")
            code = self.stop_process(self.recording, interrupt=True)
            self.recording = None
            if code != 0 or not (self.output / "onboarding.mp4").stat().st_size:
                raise RuntimeError(f"Native video capture failed (exit {code})")
            self.verify_alive()
            if self.stream.poll() is not None:
                raise RuntimeError("Simulator log stream exited unexpectedly")
            probe = shutil.which("ffprobe")
            if probe:
                timestamps = self.run(probe, "-v", "error", "-select_streams", "v:0", "-show_frames",
                                      "-show_entries", "frame=best_effort_timestamp_time,pts_time,pkt_dts_time",
                                      "-of", "json", self.output / "onboarding.mp4")
                parsed = json.loads(timestamps)
                if not parsed.get("frames"):
                    raise RuntimeError("ffprobe found no video frames")
                (self.output / "frame-timestamps.json").write_text(timestamps)
                self.report["frame_timestamps"] = "ffprobe frame-timestamps.json; variable rate, no FPS inferred"
            else:
                self.report["frame_timestamps"] = "ffprobe unavailable; no timing metrics measured"
            time.sleep(2)  # Allow CrashReporter to finish a report if the app just exited.
            self.verify_alive()
            crashes = self.collect_crashes()
            self.report["crashes"] = crashes
            if crashes:
                raise RuntimeError("Crash reports found for the smoke app")
            if os.environ.get("AYU_PLUGIN_PROBE") == "1":
                self.plugin_probe(bundle)
            self.report["status"] = "passed"

    def wait_for_probe(self, name, result):
        destination = self.output / (name + '.json')
        def snapshot():
            payload = result.read_bytes()
            report = json.loads(payload)
            if not isinstance(report, dict) or not isinstance(report.get('phase'), str) or not report['phase'].strip():
                raise ValueError(f'Missing simulator phase during {name}')
            destination.write_bytes(payload)
            return report

        deadline = time.monotonic() + 900
        try:
            while time.monotonic() < deadline:
                self.verify_alive()
                if result.exists():
                    report = snapshot()
                    if report['phase'] in ('failed', 'done'):
                        print(name, {k: v for k, v in report.items() if k not in ('ids', 'native', 'featureProbes')}, flush=True)
                        return report
                time.sleep(2)
            raise RuntimeError(f'Timeout during {name}')
        except Exception:
            # The app may have atomically saved a newer phase just before exiting.
            try:
                snapshot()
            except (OSError, ValueError):
                pass
            raise

    def plugin_probe(self, bundle):
        self.report["scope"] = "onboarding, synthetic send hook, 192 synthetic owners, disabled corpus import, isolated native adapters, cold restore, QR sheet raster and bounds"
        data = Path(self.simctl("get_app_container", self.device, bundle, "data", timeout=240).strip())
        corpus = data / "Documents/corpus"
        corpus.mkdir(parents=True)
        files = sorted(f for f in Path("plugins").iterdir() if f.suffix.lower() in (".plugin", ".elyx", ".eaf"))
        if len(files) != 506:
            raise RuntimeError(f"Unexpected corpus size {len(files)}")
        for i, path in enumerate(files):
            shutil.copyfile(path, corpus / f"{i:04d}{path.suffix}")
        (self.output / "corpus.json").write_text(json.dumps([p.name for p in files]))
        result = data / "Documents/probe.json"

        def launch(name, *args):
            self.simctl("terminate", self.device, bundle)
            result.unlink(missing_ok=True)
            text = self.simctl("launch", self.device, bundle, "--ayu-plugin-probe", *args)
            self.pid = int(text.strip().split(":")[-1])
            return self.wait_for_probe(name, result)

        def record(name, phase, *args):
            try:
                self.start_recording(name)
                report = launch(phase, *args)
            finally:
                code = self.stop_process(self.recording, interrupt=True)
                self.recording = None
            if code or not (self.output / (name + ".mp4")).stat().st_size:
                raise RuntimeError(name + " recording failed")
            return report

        try:
            first = launch("import")
            second = record("manager", "restore", "--ayu-restore", "--ayu-manager-preview")
            qr = record("qr-sheet", "qr-sheet", "--ayu-qr-preview")
        finally:
            for log in (data / "Library/Application Support/AyuPlugins/BatchLogs").glob("batch-*.jsonl"):
                shutil.copyfile(log, self.output / log.name)
            layout_evidence = data / "Documents/media-folders-layout.json"
            if layout_evidence.is_file():
                shutil.copyfile(layout_evidence, self.output / layout_evidence.name)
        verify_plugin_reports(first, second)
        verify_qr_sheets(qr)
        self.report['qr_sheet_scenarios'] = len(qr['qrSheets'])
        self.report['qr_sheet_visual_review'] = 'pending frame evaluation; see qr-sheet.mp4'
        verify_local_scan(first.get('localScan'))
        scan = self.report['localScan'] = first['localScan']
        verify_manager(second)
        verify_chat_headers(second.get('chatHeaders'))
        if second.get('todoEditor') is not True:
            raise RuntimeError('Task list layout or status change failed')
        if second.get('resultGrid') is not True:
            raise RuntimeError('Result grid, list or large text layout failed')
        if second.get('recordingProgress') is not True:
            raise RuntimeError('Recording progress layout or cancellation failed')
        if second.get('subtitleOverlay') is not True:
            raise RuntimeError('Subtitle layout or clearing failed')
        verify_picker_peek(second.get('pickerPeekChecks'))
        if second.get('pickerPeek') is not True:
            raise RuntimeError('Attachment preview release, dismissal or hit testing failed')
        if second.get('inviteReport') is not True:
            raise RuntimeError('Invitation report layout, hit testing or disable failed')
        if second.get('pillHeader') is not True:
            raise RuntimeError('Chat list widget placement, title restoration or hit testing failed')
        if second.get('mediaFolders') is not True:
            raise RuntimeError('Media folder tabs, collapse, filtering or hit testing failed')
        layout = json.loads((self.output / 'media-folders-layout.json').read_text(encoding='utf-8'))
        if layout.get('status') != 'passed' or not layout.get('samples'):
            raise RuntimeError('Media folder layout evidence is missing or failed')
        expected = json.loads(Path(__file__).with_name('extera_behavior.json').read_text(encoding='utf-8'))
        scenarios = verify_behavior(first, expected)
        self.report['behavior_scenarios'] = len(scenarios)
        self.report['behavior_versions'] = len({row['sha256'] for row in scenarios if row['sha256']})
        pages = [r for r in first['featureProbes'] if r['result'] == 'settings']
        self.report['settings_versions'] = len(pages)
        self.report['settings_fields'] = sum(len(r['fields'].split(',')) for r in pages)
        (self.output / 'behavior.json').write_text(json.dumps(scenarios, sort_keys=True, indent=2))
        if os.environ.get('GITHUB_STEP_SUMMARY'):
            with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as summary:
                print('### Plugin scenarios on iOS Simulator\n', file=summary)
                print(f"Synthetic local search of 20,000 messages took {scan['elapsedMs']} ms. Longest main queue timer gap was {scan['maxGapUs'] / 1000:.2f} ms at an 8 ms interval. Both workers released.\n", file=summary)
                print('Chat header: measured button targets and title bounds before, during and after selection in both themes at two widths.\n', file=summary)
                print(f"Checked {self.report['settings_fields']} native fields across {len(pages)} adapter versions for writes, restoration and stale edits.\n", file=summary)
                print('Each check covers one adapter scenario. Full plugin parity is not assessed.\n', file=summary)
                print('| Group | Plugin | SHA-256 prefix | Scenario |\n|---|---|---|---|', file=summary)
                for row in scenarios:
                    digest = (row['sha256'] or 'unversioned')[:12]
                    print(f"| {row['group']} | `{row['id']}` | `{digest}` | ✅ |", file=summary)

    def finish(self):
        errors = []
        for process, interrupt in ((self.recording, True), (self.stream, False)):
            try:
                self.stop_process(process, interrupt)
            except Exception as error:
                errors.append(str(error))
        if self.device:
            # Logs and crash evidence precede deletion even when install/launch/capture failed.
            try:
                self.report["crashes"] = self.collect_crashes()
                self.simctl("spawn", self.device, "log", "show", "--last", "3m", "--style", "compact",
                            "--predicate", 'process == "SpringBoard" OR process == "runningboardd"',
                            timeout=30)
            except Exception as error:
                self.report.update(status="failed", diagnostic_error=str(error))
            for operation in ("shutdown", "delete"):
                try:
                    # Shutdown can fail if boot never completed; deletion must still be attempted.
                    self.simctl(operation, self.device, timeout=60, check=operation == "delete")
                except Exception as error:
                    errors.append(str(error))
        for handle in self.handles:
            handle.close()
        if self.report.get("crashes"):
            self.report["status"] = "failed"
            self.report.setdefault("error", "Crash reports found for the smoke app")
        if errors:
            self.report.update(status="failed", cleanup_errors=errors)
        (self.output / "result.json").write_text(json.dumps(self.report, indent=2) + "\n")
        self.transcript.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa", type=Path, required=True)
    parser.add_argument("--build-start-file", type=Path, required=True,
                        help="File containing epoch seconds recorded before the successful build")
    parser.add_argument("--output", type=Path, required=True, help="New evidence directory (must not exist)")
    args = parser.parse_args()
    smoke = Smoke(args)
    # Python's finally performs scoped cleanup on normal CI termination as well as failures.
    def terminate(signum, frame):
        raise RuntimeError(f"Interrupted by signal {signum}")
    signal.signal(signal.SIGTERM, terminate)
    signal.signal(signal.SIGINT, terminate)
    try:
        smoke.execute()
    except Exception as error:
        smoke.report.update(status="failed", error=str(error))
        print(f"Simulator smoke failed: {error}", file=sys.stderr)
    finally:
        smoke.finish()
    print(json.dumps(smoke.report, indent=2))
    return 0 if smoke.report["status"] == "passed" else 1


if __name__ == "__main__":
    raise SystemExit(main())
