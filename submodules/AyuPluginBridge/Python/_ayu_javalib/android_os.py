"""``android.os`` value classes implemented in Python.

``Build`` does not describe an Android device, because there is none:

- ``VERSION.SDK_INT``/``RELEASE``/``CODENAME`` name the Android API level this bridge
  emulates: the ``targetSdkVersion`` of the Android application whose plugin SDK it
  ports (API 36, Android 16). A plugin's ``SDK_INT >= N`` test therefore selects the
  modern API path, and an API the bridge lacks still fails as ``UnsupportedAPI``.
- ``MANUFACTURER``/``BRAND`` are ``Apple`` and ``MODEL``/``DEVICE``/``PRODUCT`` are the
  hardware identifier the operating system reports (for example ``iPhone15,2``).
- ``SUPPORTED_ABIS`` and its 32/64-bit variants are empty: no Android ABI can be loaded.
- Every other field is ``Build.UNKNOWN``, Android's own value for an unavailable property.

``Vibrator`` and ``VibrationEffect`` play through the host's haptics (``haptics.*``, "Haptics" in
``protocol.md``). The effects and their checks are Android's and live here; the host only plays
timed steps of a strength. ``hasVibrator`` answers what the device can do. Deviations: a waveform
repeats only from its beginning (``repeat`` 0) or not at all, ``DEFAULT_AMPLITUDE`` is full strength,
audio and vibration attributes are accepted and route nothing, and compositions, primitives,
``VibratorManager`` and ``CombinedVibration`` are not defined, so their use stays a blocker.
"""
from __future__ import annotations

import os
import sys
import threading
import time

from . import java_lang as _l
from .java_lang import IllegalArgumentException, NullPointerException, Object

EMULATED_SDK_INT = 36
EMULATED_RELEASE = "16"


def _hardware_model():
    if sys.platform == "ios":
        try:
            import platform
            model = platform.ios_ver().model
            if model:
                return model
        except (AttributeError, OSError):
            pass
    try:
        return os.uname().machine or "unknown"
    except (AttributeError, OSError):
        return "unknown"


class _Version(Object):
    SDK_INT = EMULATED_SDK_INT
    SDK = str(EMULATED_SDK_INT)
    RELEASE = EMULATED_RELEASE
    RELEASE_OR_CODENAME = EMULATED_RELEASE
    RELEASE_OR_PREVIEW_DISPLAY = EMULATED_RELEASE
    CODENAME = "REL"
    INCREMENTAL = "unknown"
    BASE_OS = ""
    SECURITY_PATCH = ""
    PREVIEW_SDK_INT = 0
    MEDIA_PERFORMANCE_CLASS = 0

    def __init__(self):
        raise _l.unsupported("android.os.Build.VERSION cannot be constructed")


class _VersionCodes(Object):
    CUR_DEVELOPMENT = 10000

    def __init__(self):
        raise _l.unsupported("android.os.Build.VERSION_CODES cannot be constructed")


for _level, _name in enumerate((
        "BASE", "BASE_1_1", "CUPCAKE", "DONUT", "ECLAIR", "ECLAIR_0_1", "ECLAIR_MR1", "FROYO", "GINGERBREAD",
        "GINGERBREAD_MR1", "HONEYCOMB", "HONEYCOMB_MR1", "HONEYCOMB_MR2", "ICE_CREAM_SANDWICH",
        "ICE_CREAM_SANDWICH_MR1", "JELLY_BEAN", "JELLY_BEAN_MR1", "JELLY_BEAN_MR2", "KITKAT", "KITKAT_WATCH",
        "LOLLIPOP", "LOLLIPOP_MR1", "M", "N", "N_MR1", "O", "O_MR1", "P", "Q", "R", "S", "S_V2", "TIRAMISU",
        "UPSIDE_DOWN_CAKE", "VANILLA_ICE_CREAM", "BAKLAVA"), start=1):
    setattr(_VersionCodes, _name, _level)


class Build(Object):
    UNKNOWN = "unknown"
    MANUFACTURER = "Apple"
    BRAND = "Apple"
    MODEL = _hardware_model()
    DEVICE = MODEL
    PRODUCT = MODEL
    BOARD = HARDWARE = BOOTLOADER = RADIO = SERIAL = UNKNOWN
    ID = DISPLAY = FINGERPRINT = HOST = USER = TAGS = TYPE = UNKNOWN
    SOC_MANUFACTURER = SOC_MODEL = SKU = ODM_SKU = UNKNOWN
    CPU_ABI = CPU_ABI2 = UNKNOWN
    SUPPORTED_ABIS = SUPPORTED_32_BIT_ABIS = SUPPORTED_64_BIT_ABIS = ()
    TIME = 0
    VERSION = _Version
    VERSION_CODES = _VersionCodes

    def __init__(self):
        raise _l.unsupported("android.os.Build cannot be constructed")

    @staticmethod
    def getRadioVersion():
        return None


class SystemClock(Object):
    """Monotonic readings of the host process clock; Android's boot-time origin is not promised."""
    __ayu_overrides_host__ = True  # the Swift adapter is a subset; the host neither takes nor returns one

    def __init__(self):
        raise _l.unsupported("android.os.SystemClock cannot be constructed")

    @staticmethod
    def uptimeMillis():
        return time.monotonic_ns() // 1_000_000

    @staticmethod
    def elapsedRealtime():
        return time.monotonic_ns() // 1_000_000

    @staticmethod
    def elapsedRealtimeNanos():
        return time.monotonic_ns()

    @staticmethod
    def currentThreadTimeMillis():
        return time.thread_time_ns() // 1_000_000


class BaseBundle(Object):
    """String-keyed value map.

    As on Android a typed getter answers its default when the key is missing or was
    stored by a different typed setter (``putInt`` then ``getLong`` gives 0).
    """

    def __init__(self, source=None):
        self._values, self._kinds = {}, {}
        if isinstance(source, BaseBundle):
            self.putAll(source)
        elif source is not None and not _l.is_int(source):
            raise TypeError("Bundle takes no argument, a capacity or another Bundle")

    def size(self):
        return len(self._values)

    def isEmpty(self):
        return not self._values

    def clear(self):
        self._values.clear()
        self._kinds.clear()

    def containsKey(self, key):
        return key in self._values

    def get(self, key):
        return self._values.get(key)

    def remove(self, key):
        self._values.pop(key, None)
        self._kinds.pop(key, None)

    def keySet(self):
        from . import java_util
        return java_util.HashSet(self._values)

    def putAll(self, other):
        self._values.update(other._values)
        self._kinds.update(other._kinds)

    def _store(self, kind, key, value):
        if key is not None and not isinstance(key, str):
            raise TypeError("Bundle keys are strings")
        self._values[key] = value
        self._kinds[key] = kind

    def _load(self, kind, key, default):
        return self._values[key] if self._kinds.get(key) == kind and self._values[key] is not None else default

    def getBundle(self, key):
        return self._load("Bundle", key, None)

    def putBundle(self, key, value):
        if value is not None and not isinstance(value, BaseBundle):
            raise TypeError("putBundle requires a Bundle")
        self._store("Bundle", key, value)

    def __len__(self):
        return len(self._values)

    def __contains__(self, key):
        return key in self._values

    def __eq__(self, other):
        return isinstance(other, BaseBundle) and self._values == other._values

    __hash__ = None

    def toString(self):
        return "Bundle[" + _l.jstr(self._values) + "]"

    def to_bridge(self):
        return dict(self._values)


def _scalar(name, kinds, default, convert):
    def put(self, key, value):
        if isinstance(value, bool) != (bool in kinds) or not isinstance(value, kinds):
            if value is not None or default is not None:
                raise TypeError(f"put{name} requires {' or '.join(kind.__name__ for kind in kinds)}")
        self._store(name, key, convert(value) if convert and value is not None else value)

    def get(self, key, fallback=default):
        return self._load(name, key, fallback)

    setattr(BaseBundle, "put" + name, put)
    setattr(BaseBundle, "get" + name, get)


def _integer(bits):
    def convert(value):
        if not -(1 << (bits - 1)) <= value < 1 << (bits - 1):
            raise OverflowError(f"Value is outside the Java {bits}-bit range")
        return int(value)
    return convert


def _char(value):
    if len(value) != 1 or value > "\uffff":
        raise ValueError("putChar requires one UTF-16 code unit")
    return value


_scalar("Boolean", (bool,), False, None)
_scalar("Byte", (int,), 0, _integer(8))
_scalar("Short", (int,), 0, _integer(16))
_scalar("Int", (int,), 0, _integer(32))
_scalar("Long", (int,), 0, _integer(64))
_scalar("Float", (int, float), 0.0, _l.to_float32)
_scalar("Double", (int, float), 0.0, float)
_scalar("Char", (str,), "\0", _char)
_scalar("String", (str,), None, None)


def _reference(name):
    def put(self, key, value):
        self._store(name, key, value)

    def get(self, key, *ignored):
        return self._load(name, key, None)

    setattr(BaseBundle, "put" + name, put)
    setattr(BaseBundle, "get" + name, get)


for _kind in ("CharSequence", "IntArray", "LongArray", "StringArray", "BooleanArray", "DoubleArray", "FloatArray",
              "ByteArray", "CharSequenceArray", "StringArrayList", "IntegerArrayList", "ParcelableArrayList",
              "Parcelable", "Serializable"):
    _reference(_kind)


class Bundle(BaseBundle):
    __ayu_overrides_host__ = True  # the Swift adapter is a subset; the host neither takes nor returns one
    EMPTY = None

    def clone(self):
        return Bundle(self)

    def deepCopy(self):
        result = Bundle(self)
        for key, value in self._values.items():
            if isinstance(value, BaseBundle):
                result._values[key] = value.deepCopy() if isinstance(value, Bundle) else type(value)(value)
            elif isinstance(value, (list, bytearray)):
                result._values[key] = type(value)(value)
        return result


Bundle.EMPTY = Bundle()


class PersistableBundle(BaseBundle):
    pass


class StatFs(Object):
    """File-system space of the volume holding a path, read with ``statvfs``."""

    def __init__(self, path):
        if path is None:
            raise NullPointerException()
        self._path = os.fspath(path)
        self.restat(self._path)

    def restat(self, path):
        try:
            self._stats = os.statvfs(os.fspath(path))
        except (OSError, AttributeError) as error:
            raise _l.IllegalArgumentException(f"Invalid path: {os.fspath(path)}") from error
        self._path = os.fspath(path)

    def getBlockSizeLong(self):
        return self._stats.f_frsize

    def getBlockCountLong(self):
        return self._stats.f_blocks

    def getFreeBlocksLong(self):
        return self._stats.f_bfree

    def getAvailableBlocksLong(self):
        return self._stats.f_bavail

    def getBlockSize(self):
        return _l.i32(self._stats.f_frsize)

    def getBlockCount(self):
        return _l.i32(self._stats.f_blocks)

    def getFreeBlocks(self):
        return _l.i32(self._stats.f_bfree)

    def getAvailableBlocks(self):
        return _l.i32(self._stats.f_bavail)

    def getTotalBytes(self):
        return self._stats.f_frsize * self._stats.f_blocks

    def getFreeBytes(self):
        return self._stats.f_frsize * self._stats.f_bfree

    def getAvailableBytes(self):
        return self._stats.f_frsize * self._stats.f_bavail


class FileUtils(Object):
    def __init__(self):
        raise _l.unsupported("android.os.FileUtils cannot be constructed")

    @staticmethod
    def copy(source, target, *args):
        from . import java_io
        if args or not isinstance(source, java_io.InputStream) or not isinstance(target, java_io.OutputStream):
            raise _l.unsupported("FileUtils.copy supports Python-local (InputStream, OutputStream) only")
        return source.transferTo(target)

    @staticmethod
    def closeQuietly(closeable):
        if closeable is not None:
            try:
                closeable.close()
            except Exception:
                pass


_SHARED_STORAGE = "external_storage"
_STANDARD_DIRECTORIES = ("Music", "Podcasts", "Ringtones", "Alarms", "Notifications", "Pictures", "Movies", "Download",
                         "DCIM", "Documents", "Screenshots", "Audiobooks", "Recordings")


def _shared_storage(*parts, create=True):
    import file_utils
    place = file_utils._directory if create else file_utils._location
    return place("Library", "Application Support", file_utils._STORAGE_NAME, _SHARED_STORAGE, *parts)


def ensure_standard_directories():
    """The shared storage with the public directories a device ships; ``ayu_bridge`` exports its root as ``EXTERNAL_STORAGE``."""
    for name in _STANDARD_DIRECTORIES:
        _shared_storage(name)


def _on_external_storage(path):
    """Whether ``path`` lies in the shared storage or in the application's external files/cache directory."""
    import file_utils
    from . import java_io
    if not isinstance(path, java_io.File):
        raise TypeError("Environment takes a java.io.File")
    target = os.path.normpath(path.getAbsolutePath())
    roots = [file_utils._location("Library", base, file_utils._STORAGE_NAME, name)
             for base, name in (("Application Support", _SHARED_STORAGE), ("Application Support", "external"),
                                ("Caches", "external"))]
    return any(target == root or target.startswith(root + os.sep) for root in roots)


def _volume(args, name):
    """Checks the optional ``File`` of the storage-volume queries, which Android refuses outside a volume."""
    if len(args) > 1:
        raise TypeError(f"Environment.{name} takes no argument or a File")
    if args and not _on_external_storage(args[0]):
        raise _l.IllegalArgumentException(f"Failed to find storage device at {args[0]}")


class Environment(Object):
    """Android's shared storage, kept inside the application container.

    iOS has no storage shared between applications. ``getExternalStorageDirectory()`` is a
    directory of the bridge's own persistent storage (next to the one ``Context.getExternalFilesDir``
    returns) and the standard public directories exist in it, as on a device. Files written
    there stay until the application is removed; no other application sees them. The storage
    is built in, always mounted and fully accessible to the application, so the "all files
    access" query answers ``True``.
    """
    DIRECTORY_MUSIC, DIRECTORY_PODCASTS, DIRECTORY_RINGTONES, DIRECTORY_ALARMS = "Music", "Podcasts", "Ringtones", "Alarms"
    DIRECTORY_NOTIFICATIONS, DIRECTORY_PICTURES, DIRECTORY_MOVIES = "Notifications", "Pictures", "Movies"
    DIRECTORY_DOWNLOADS, DIRECTORY_DCIM, DIRECTORY_DOCUMENTS = "Download", "DCIM", "Documents"
    DIRECTORY_SCREENSHOTS, DIRECTORY_AUDIOBOOKS, DIRECTORY_RECORDINGS = "Screenshots", "Audiobooks", "Recordings"
    MEDIA_UNKNOWN, MEDIA_REMOVED, MEDIA_UNMOUNTED, MEDIA_CHECKING = "unknown", "removed", "unmounted", "checking"
    MEDIA_NOFS, MEDIA_MOUNTED, MEDIA_MOUNTED_READ_ONLY, MEDIA_SHARED = "nofs", "mounted", "mounted_ro", "shared"
    MEDIA_BAD_REMOVAL, MEDIA_UNMOUNTABLE, MEDIA_EJECTING = "bad_removal", "unmountable", "ejecting"

    @staticmethod
    def getExternalStorageDirectory():
        from . import java_io
        return java_io.File(_shared_storage())

    @staticmethod
    def getExternalStoragePublicDirectory(kind):
        from . import java_io
        if kind is None:
            raise NullPointerException("type")
        if not isinstance(kind, str) or not kind or kind.startswith("/") or ".." in kind.split("/") or "\0" in kind:
            raise _l.unsupported("Environment.getExternalStoragePublicDirectory takes a relative directory name")
        parts = [part for part in kind.split("/") if part]
        # A device ships the standard directories; any other one is the caller's to create, as on Android.
        return java_io.File(_shared_storage(*parts, create=len(parts) == 1 and parts[0] in _STANDARD_DIRECTORIES))

    @staticmethod
    def getDataDirectory():
        """Android's user data directory: here the application container, on the device's data volume."""
        import file_utils
        from . import java_io
        from ayu_bridge import runtime
        runtime.require()
        return java_io.File(file_utils._container())

    @staticmethod
    def getExternalStorageState(*args):
        if len(args) > 1:
            raise TypeError("Environment.getExternalStorageState takes no argument or a File")
        if args and not _on_external_storage(args[0]):
            return Environment.MEDIA_UNKNOWN
        return Environment.MEDIA_MOUNTED

    @staticmethod
    def isExternalStorageRemovable(*args):
        _volume(args, "isExternalStorageRemovable")
        return False

    @staticmethod
    def isExternalStorageEmulated(*args):
        _volume(args, "isExternalStorageEmulated")
        return True

    @staticmethod
    def isExternalStorageManager(*args):
        _volume(args, "isExternalStorageManager")
        return True

    @staticmethod
    def isExternalStorageLegacy(*args):
        _volume(args, "isExternalStorageLegacy")
        return False


class _Policy(Object):
    """A StrictMode policy that detects nothing, the only kind this bridge can build."""

    def toString(self):
        return f"[{type(self).__name__}; mask=0]"

    __repr__ = toString


class _PolicyBuilder(Object):
    _policy = _Policy

    def __init__(self, *args):
        if len(args) > 1 or (args and not isinstance(args[0], self._policy)):
            raise TypeError(f"{self._policy.__name__}.Builder takes no argument or a {self._policy.__name__}")

    def build(self):
        return self._policy()


class _ThreadPolicy(_Policy):
    pass


class _ThreadPolicyBuilder(_PolicyBuilder):
    _policy = _ThreadPolicy

    def permitAll(self):
        return self

    permitDiskReads = permitDiskWrites = permitNetwork = permitCustomSlowCalls = permitAll
    permitResourceMismatches = permitUnbufferedIo = permitExplicitGc = permitAll


class _VmPolicy(_Policy):
    pass


class _VmPolicyBuilder(_PolicyBuilder):
    _policy = _VmPolicy

    def permitNonSdkApiUsage(self):
        return self

    permitUnsafeIntentLaunch = permitNonSdkApiUsage


_ThreadPolicy.Builder, _VmPolicy.Builder = _ThreadPolicyBuilder, _VmPolicyBuilder
_ThreadPolicy.LAX, _VmPolicy.LAX = _ThreadPolicy(), _VmPolicy()


class StrictMode(Object):
    """Policies that detect nothing.

    StrictMode reports violations Android itself detects (disk access on the main thread,
    ``file://`` exposure and so on). Nothing detects them here, so the ``detect*`` and
    ``penalty*`` builder methods are absent and a policy is always the permissive one;
    installing it changes nothing a plugin can observe, exactly as on Android.
    """
    ThreadPolicy, VmPolicy = _ThreadPolicy, _VmPolicy
    _threads = threading.local()
    _vm = _VmPolicy.LAX

    def __init__(self):
        raise _l.unsupported("android.os.StrictMode cannot be constructed")

    @staticmethod
    def getThreadPolicy():
        return getattr(StrictMode._threads, "policy", _ThreadPolicy.LAX)

    @staticmethod
    def setThreadPolicy(policy):
        if policy is None:
            raise NullPointerException("policy")
        if not isinstance(policy, _ThreadPolicy):
            raise TypeError("StrictMode.setThreadPolicy takes a StrictMode.ThreadPolicy")
        StrictMode._threads.policy = policy

    @staticmethod
    def getVmPolicy():
        return StrictMode._vm

    @staticmethod
    def setVmPolicy(policy):
        if policy is None:
            raise NullPointerException("policy")
        if not isinstance(policy, _VmPolicy):
            raise TypeError("StrictMode.setVmPolicy takes a StrictMode.VmPolicy")
        StrictMode._vm = policy

    @staticmethod
    def allowThreadDiskReads():
        return StrictMode.getThreadPolicy()

    @staticmethod
    def allowThreadDiskWrites():
        return StrictMode.getThreadPolicy()


HAPTIC_OPERATIONS = ("haptics.capabilities", "haptics.vibrate", "haptics.effect", "haptics.cancel")
_MAX_HAPTIC_STEPS, _MAX_HAPTIC_STEP_MS = 128, 30000


def _haptic_values(values, what):
    """A Java ``long[]`` or ``int[]`` argument as a list of Python ints."""
    if values is None:
        raise NullPointerException(what + " is null")
    if type(values).__name__ in ("RemoteObject", "JavaClass"):
        raise _l.unsupported("A host array cannot be read by a Python-local class")
    if isinstance(values, (str, bytes, bytearray)) or not hasattr(values, "__iter__"):
        raise TypeError(what + " must be an array of numbers")
    items = list(values)
    if not all(_l.is_int(item) for item in items):
        raise TypeError(what + " must be an array of numbers")
    return [int(item) for item in items]


def _haptic_int(value, what):
    if not _l.is_int(value):
        raise TypeError(what + " must be a number")
    return int(value)


class VibrationEffect(Object):
    """A vibration: timed steps of a strength, or one of Android's predefined effects."""
    __ayu_requires__ = HAPTIC_OPERATIONS

    DEFAULT_AMPLITUDE, MAX_AMPLITUDE = -1, 255
    EFFECT_CLICK, EFFECT_DOUBLE_CLICK, EFFECT_TICK, EFFECT_HEAVY_CLICK = 0, 1, 2, 5

    def __init__(self):
        raise _l.unsupported("VibrationEffect is abstract; use its create methods")

    @staticmethod
    def _made(timings, amplitudes, repeat, effect=None):
        made = Object.__new__(VibrationEffect)
        made._timings, made._amplitudes, made._repeat, made._effect = timings, amplitudes, repeat, effect
        return made

    @staticmethod
    def createOneShot(milliseconds, amplitude):
        milliseconds, amplitude = _haptic_int(milliseconds, "milliseconds"), _haptic_int(amplitude, "amplitude")
        if amplitude < -1 or amplitude == 0 or amplitude > 255:
            raise IllegalArgumentException(
                f"amplitude must either be DEFAULT_AMPLITUDE, or between 1 and 255 inclusive (amplitude={amplitude})")
        if milliseconds <= 0:
            raise IllegalArgumentException(f"timing must be positive (timing={milliseconds})")
        return VibrationEffect._made([milliseconds], [amplitude], -1)

    @staticmethod
    def createWaveform(timings, *more):
        """``createWaveform(long[] timings, int repeat)`` (off, on, off, ...) and ``(long[] timings, int[] amplitudes, int repeat)``."""
        if len(more) not in (1, 2):
            raise TypeError("createWaveform(timings[, amplitudes], repeat)")
        timings, repeat = _haptic_values(timings, "timings"), _haptic_int(more[-1], "repeat")
        if len(more) == 2:
            amplitudes = _haptic_values(more[0], "amplitudes")
        else:
            amplitudes = [0 if index % 2 == 0 else VibrationEffect.DEFAULT_AMPLITUDE for index in range(len(timings))]
        if len(timings) != len(amplitudes):
            raise IllegalArgumentException(
                f"timing and amplitude arrays must be of equal length (timings.length={len(timings)}, amplitudes.length={len(amplitudes)})")
        if not any(timings):
            raise IllegalArgumentException("at least one timing must be non-zero")
        if any(timing < 0 for timing in timings):
            raise IllegalArgumentException("timings must all be >= 0")
        if any(amplitude < -1 or amplitude > 255 for amplitude in amplitudes):
            raise IllegalArgumentException("amplitudes must all be DEFAULT_AMPLITUDE or between 0 and 255")
        if repeat < -1 or repeat >= len(timings):
            raise IllegalArgumentException(
                f"repeat index must be within the bounds of the timings array (timings.length={len(timings)}, index={repeat})")
        return VibrationEffect._made(timings, amplitudes, repeat)

    @staticmethod
    def createPredefined(effectId):
        effectId = _haptic_int(effectId, "effectId")
        if effectId not in (VibrationEffect.EFFECT_CLICK, VibrationEffect.EFFECT_DOUBLE_CLICK, VibrationEffect.EFFECT_TICK,
                            VibrationEffect.EFFECT_HEAVY_CLICK):
            raise IllegalArgumentException(f"Unknown prebaked effect type (value={effectId})")
        return VibrationEffect._made(None, None, -1, effectId)

    def _play(self):
        from ayu_bridge import runtime
        if self._effect is not None:
            runtime.call("haptics.effect", {"effect": self._effect})
            return
        if self._repeat > 0:
            raise _l.unsupported("A vibration repeats only from its beginning on iOS")
        timings, amplitudes = [], []
        for timing, amplitude in zip(self._timings, self._amplitudes):
            # The host plays steps of at most half a minute; a longer one is the same strength in pieces.
            while timing > _MAX_HAPTIC_STEP_MS:
                timings.append(_MAX_HAPTIC_STEP_MS)
                amplitudes.append(amplitude)
                timing -= _MAX_HAPTIC_STEP_MS
            timings.append(timing)
            amplitudes.append(amplitude)
        if len(timings) > _MAX_HAPTIC_STEPS:
            raise _l.unsupported(f"A vibration has at most {_MAX_HAPTIC_STEPS} steps of half a minute on iOS")
        # Android leaves the default strength to the device; AOSP's own default is the full one.
        runtime.call("haptics.vibrate", {"timings": timings, "repeat": self._repeat,
                                         "amplitudes": [255 if amplitude < 0 else amplitude for amplitude in amplitudes]})


class Vibrator(Object):
    """The vibrator ``Context.getSystemService("vibrator")`` answers."""
    __ayu_requires__ = HAPTIC_OPERATIONS

    def __init__(self):
        raise _l.unsupported("Vibrator is abstract; ask Context.getSystemService for it")

    @staticmethod
    def _ayu_service():
        """The one vibrator of the current plugin generation."""
        import _ayu_operations
        if not _ayu_operations.declared(*HAPTIC_OPERATIONS):
            raise _l.unsupported("The host plays no haptics")
        store = _l.scoped_store("vibrator")
        if "service" not in store:
            store["service"] = Object.__new__(Vibrator)
        return store["service"]

    def _capability(self, name):
        from ayu_bridge import ProtocolError, runtime
        result = runtime.call("haptics.capabilities", {})
        if not isinstance(result, dict) or set(result) != {"vibrator", "amplitude"} or any(type(value) is not bool for value in result.values()):
            raise ProtocolError("Host returned invalid haptic capabilities")
        return result[name]

    def hasVibrator(self):
        return self._capability("vibrator")

    def hasAmplitudeControl(self):
        return self._capability("amplitude")

    def vibrate(self, *arguments):
        """``vibrate(long)``, ``vibrate(long[], int)`` and ``vibrate(VibrationEffect)``, each also with attributes, which route nothing."""
        if len(arguments) > 1 and type(arguments[-1]).__name__ in ("AudioAttributes", "VibrationAttributes"):
            arguments = arguments[:-1]
        if len(arguments) == 1 and isinstance(arguments[0], VibrationEffect):
            arguments[0]._play()
            return
        if len(arguments) == 1 and arguments[0] is None:
            raise NullPointerException("effect is null")
        try:
            if len(arguments) == 1 and _l.is_int(arguments[0]):
                effect = VibrationEffect.createOneShot(arguments[0], VibrationEffect.DEFAULT_AMPLITUDE)
            elif len(arguments) == 2:
                pattern, repeat = _haptic_values(arguments[0], "pattern"), _haptic_int(arguments[1], "repeat")
                if repeat < -1 or repeat >= len(pattern):
                    raise _l.ArrayIndexOutOfBoundsException()
                effect = VibrationEffect.createWaveform(pattern, repeat)
            else:
                raise TypeError("vibrate(milliseconds), vibrate(pattern, repeat) or vibrate(effect)")
        except IllegalArgumentException:
            # Android logs an effect it cannot build from these two forms and vibrates nothing.
            return
        effect._play()

    def cancel(self):
        from ayu_bridge import runtime
        runtime.call("haptics.cancel", {})


# --- wake locks -------------------------------------------------------------------------------

POWER_OPERATIONS = ("window.keep_screen_on",)


def _unbox(value):
    from . import unbox
    return unbox(value)
_MAX_TIMER_MS = 86_400_000


class _Lock(Object):
    """Android's counted lock (``PowerManager.WakeLock``, ``WifiManager.WifiLock``): the counting is theirs."""
    _KIND = ""

    def __init__(self, *args):
        raise _l.unsupported(f"{self._KIND} is made by its system service")

    @classmethod
    def _make(cls, tag):
        lock = Object.__new__(cls)
        lock._tag, lock._counted, lock._count, lock._external, lock._held, lock._epoch = tag, True, 0, 0, False, 0
        lock._timers = []
        return lock

    def _forget_timers(self):
        """Android's ``removeCallbacks(mReleaser)``."""
        self._epoch += 1
        timers, self._timers = self._timers, []
        for timer in timers:
            try:
                timer.cancel()
            except Exception:
                pass

    def _hold(self, on):
        pass

    def setReferenceCounted(self, value):
        self._counted = bool(value)

    def acquire(self, *timeout):
        if len(timeout) > 1:
            raise TypeError("acquire takes at most a timeout")
        milliseconds = _unbox(timeout[0]) if timeout else None
        if timeout and not _l.is_int(milliseconds):
            raise TypeError("The timeout is a long")
        self._count += 1
        self._external += 1
        if not self._counted or self._count == 1:
            self._forget_timers()
            if not self._held:
                self._hold(True)
                self._held = True
        if timeout:
            self._release_after(max(milliseconds, 0), self._epoch)

    def _release_after(self, milliseconds, epoch):
        from ayu_bridge import runtime
        step = min(milliseconds, _MAX_TIMER_MS)

        def fire():
            if self._epoch != epoch:
                return
            if milliseconds > step:
                self._release_after(milliseconds - step, epoch)
            else:
                self._release(True)

        self._timers.append(runtime.schedule(fire, queue="main", delay=step))

    def release(self, flags=0):
        self._release(False)

    def _release(self, timed_out):
        self._count -= 1
        if not timed_out:
            self._external -= 1
        if not self._counted or self._count == 0:
            self._forget_timers()
            if self._held:
                self._held = False
                self._hold(False)
        if self._counted and self._external < 0:
            raise _l.RuntimeException(f"{self._KIND} under-locked {self._tag}")

    def isHeld(self):
        return self._held

    def toString(self):
        return f"{self._KIND}{{held={str(self._held).lower()}, refCount={self._count}}}"


class WakeLock(_Lock):
    """``PowerManager.WakeLock``. While one is held the host keeps the idle timer off, so the screen stays on
    and the application keeps running; iOS has no way to run it with the screen off or in the background."""
    _KIND = "WakeLock"
    __ayu_requires__ = POWER_OPERATIONS

    def _hold(self, on):
        from .android_window import keep_screen
        keep_screen(("wake", id(self)), on)


class PowerManager(Object):
    """The service ``Context.getSystemService("power")`` answers: wake locks, and a screen that is on while code runs."""
    __ayu_requires__ = POWER_OPERATIONS
    PARTIAL_WAKE_LOCK, SCREEN_DIM_WAKE_LOCK, SCREEN_BRIGHT_WAKE_LOCK, FULL_WAKE_LOCK = 1, 6, 10, 26
    ACQUIRE_CAUSES_WAKEUP, ON_AFTER_RELEASE = 0x10000000, 0x20000000
    RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY = 1
    WakeLock = WakeLock

    def __init__(self):
        raise _l.unsupported("PowerManager is a system service; ask Context.getSystemService for it")

    @staticmethod
    def _ayu_service():
        import _ayu_operations
        for operation in POWER_OPERATIONS:
            _ayu_operations.require(operation, "Context.getSystemService(power)")
        store = _l.scoped_store("power")
        if "service" not in store:
            store["service"] = Object.__new__(PowerManager)
        return store["service"]

    def newWakeLock(self, levelAndFlags, tag):
        level = _unbox(levelAndFlags)
        if not _l.is_int(level) or level & 0xFFFF not in (1, 6, 10, 26):
            raise IllegalArgumentException("Must specify a valid wake lock level.")
        if tag is None:
            raise IllegalArgumentException("The tag must not be null.")
        return WakeLock._make(str(tag))

    def isInteractive(self):
        return True

    def isScreenOn(self):
        return True


class WifiLock(_Lock):
    """``WifiManager.WifiLock``: state only. iOS keeps Wi-Fi associated for as long as the application runs."""
    _KIND = "WifiLock"


class WifiManager(Object):
    """The Wi-Fi service as far as its locks go."""
    WIFI_MODE_FULL, WIFI_MODE_SCAN_ONLY, WIFI_MODE_FULL_HIGH_PERF, WIFI_MODE_FULL_LOW_LATENCY = 1, 2, 3, 4
    WifiLock = WifiLock

    def __init__(self):
        raise _l.unsupported("WifiManager is a system service; ask Context.getSystemService for it")

    @staticmethod
    def _ayu_service():
        from ayu_bridge import runtime
        runtime.require()
        store = _l.scoped_store("wifi")
        if "service" not in store:
            store["service"] = Object.__new__(WifiManager)
        return store["service"]

    def createWifiLock(self, *args):
        if len(args) not in (1, 2) or args[-1] is None:
            raise IllegalArgumentException("createWifiLock([lockType,] tag)")
        if len(args) == 2 and _unbox(args[0]) not in (1, 2, 3, 4):
            raise IllegalArgumentException("lockType=" + str(args[0]))
        return WifiLock._make(str(args[-1]))


CLASSES = _l.register({
    "android.os.PowerManager": PowerManager,
    "android.os.PowerManager$WakeLock": WakeLock,
    "android.net.wifi.WifiManager": WifiManager,
    "android.net.wifi.WifiManager$WifiLock": WifiLock,
    "android.os.Vibrator": Vibrator,
    "android.os.VibrationEffect": VibrationEffect,
    "android.os.Build": Build,
    "android.os.Build$VERSION": _Version,
    "android.os.Build$VERSION_CODES": _VersionCodes,
    "android.os.SystemClock": SystemClock,
    "android.os.BaseBundle": BaseBundle,
    "android.os.Bundle": Bundle,
    "android.os.PersistableBundle": PersistableBundle,
    "android.os.StatFs": StatFs,
    "android.os.FileUtils": FileUtils,
    "android.os.Environment": Environment,
    "android.os.StrictMode": StrictMode,
    "android.os.StrictMode$ThreadPolicy": _ThreadPolicy,
    "android.os.StrictMode$ThreadPolicy$Builder": _ThreadPolicyBuilder,
    "android.os.StrictMode$VmPolicy": _VmPolicy,
    "android.os.StrictMode$VmPolicy$Builder": _VmPolicyBuilder,
})
