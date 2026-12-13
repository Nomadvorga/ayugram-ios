"""``AvatarDrawable`` and the members of ``BackupImageView`` that show a peer.

``AvatarDrawable`` is Python-local and follows Android's ``AvatarDrawable.java``: the colours are the theme's
avatar pair of ``abs(id) % 7`` drawn as a top-to-bottom gradient in a circle, the letters are
``getAvatarSymbols`` in upper case. It is drawn through the image service (``draw(canvas)``), and a view gets it
as a bitmap of 150 pixels a side. The letters are in the system's bold face, centred by cap height (no font
metrics here), where Android uses its own extra-bold face. An avatar type other than ``AVATAR_TYPE_NORMAL``
has that type's colours and no letters: its icon is not drawn. A peer colour (``user.color``) above the seven
base colours is not known here and the id's colour is used.

``BackupImageView`` is the host's image view (it fills its bounds). ``setForUserOrChat`` and ``setImage`` of a
peer's photo show the placeholder drawable at once, as Android does, and ask the host for the small profile
photo (``telegram.peer_photo``): the application's avatar cache answers a file, the image service decodes it and
the view shows it unless it was given something else meanwhile. A peer without a photo keeps the placeholder,
as does a host without the operation. The last 64 photos are kept for the plugin's lifetime; at most 16 are in
flight; unload cancels them. ``setImage`` of a file path shows that file. A photo size or a document goes
through the file loader (``telegram.files.*``): the file is shown when it is whole and ImageIO reads it (JPEG,
PNG, still WebP), decoded near the size the filter names (``"50_50"``); an animated (``.tgs``) or video sticker
is refused. A file that does not arrive in half a minute, or cannot be decoded, leaves the placeholder.

``getImageReceiver()`` answers the part of ``ImageReceiver`` that means something here: ``getBitmap()`` is the
loaded photo or None (a placeholder drawable has no bitmap on Android either), ``setRoundRadius`` is the view's,
``setCurrentAccount`` chooses the account the photo is asked from. ``setAllowLoadingOnAttachedOnly`` and
``setCrossfadeWithOldImage`` are kept and change nothing: a load starts at the call and a photo replaces the
placeholder at once, without Android's fade.
"""
from __future__ import annotations

from . import java_lang as _l
from . import telegram_messenger as _m
from . import returns, with_receiver

TLRPC = _m.TLRPC
VIEW = "org.telegram.ui.Components.BackupImageView"
_NAMES = ("Red", "Orange", "Violet", "Green", "Cyan", "Blue", "Pink")
# The day theme, for a host that serves no theme colour.
_DEFAULTS = {"avatar_text": 0xFFFFFFFF, "avatar_backgroundSaved": 0xFF69BDF9, "avatar_background2Saved": 0xFF409FE1,
             "avatar_backgroundArchivedHidden": 0xFF229AF0,
             "avatar_backgroundRed": 0xFFFF845E, "avatar_backgroundOrange": 0xFFFEBB5B, "avatar_backgroundViolet": 0xFFB694F9,
             "avatar_backgroundGreen": 0xFF9AD164, "avatar_backgroundCyan": 0xFF5BCBE3, "avatar_backgroundBlue": 0xFF5CAFFA,
             "avatar_backgroundPink": 0xFFFF8AAC,
             "avatar_background2Red": 0xFFD45246, "avatar_background2Orange": 0xFFF68136, "avatar_background2Violet": 0xFF6C61DF,
             "avatar_background2Green": 0xFF46BA43, "avatar_background2Cyan": 0xFF359AD4, "avatar_background2Blue": 0xFF408ACF,
             "avatar_background2Pink": 0xFFD95574}
_SIDE = 150
OPERATION = "telegram.peer_photo"
_KEPT, _WATCHED = 64, 256
# A file is looked for every quarter of a second for half a minute; after that the placeholder stays.
_POLL_MS, _POLLS, _LOADS = 250, 120, 8


def _color(name):
    from . import telegram_ui
    themed = telegram_ui._theme_color("key_" + name)
    return themed if themed is not None else _l.i32(_DEFAULTS[name])


def _first(text):
    """``takeFirstCharacter``: the first code point, with the joiners and selectors of an emoji that starts the text."""
    end = 1
    while end < len(text) and (text[end] in "\u200d\ufe0f" or text[end - 1] == "\u200d" or 0x1F3FB <= ord(text[end]) <= 0x1F3FF):
        end += 1
    return text[:end]


def symbols(first_name, last_name, custom=None):
    """``AvatarDrawable.getAvatarSymbols``, statement for statement."""
    if custom is not None:
        return str(custom)
    result = ""
    if first_name:
        result += _first(first_name)
    if last_name:
        result += "\u200c" + _first(last_name[last_name.rfind(" ") + 1:])
    elif first_name:
        for a in range(len(first_name) - 1, -1, -1):
            if first_name[a] == " " and a != len(first_name) - 1 and first_name[a + 1] != " ":
                # Android takes the character at the length of what it has so far, not the one after the space.
                rest = first_name[len(result):]
                result += "\u200c" + (_first(rest) if rest else "")
                break
    return result


class AvatarDrawable(_l.Object):
    AVATAR_TYPE_NORMAL, AVATAR_TYPE_SAVED, AVATAR_TYPE_ARCHIVED, AVATAR_TYPE_SHARES = 0, 1, 2, 3
    AVATAR_TYPE_FILTER_CONTACTS, AVATAR_TYPE_FILTER_NON_CONTACTS, AVATAR_TYPE_FILTER_GROUPS = 4, 5, 6
    AVATAR_TYPE_FILTER_CHANNELS, AVATAR_TYPE_FILTER_BOTS, AVATAR_TYPE_FILTER_MUTED, AVATAR_TYPE_FILTER_READ = 7, 8, 9, 10
    AVATAR_TYPE_FILTER_ARCHIVED, AVATAR_TYPE_REPLIES, AVATAR_TYPE_REGISTER, AVATAR_TYPE_OTHER_CHATS = 11, 12, 13, 14
    AVATAR_TYPE_ANONYMOUS, AVATAR_TYPE_MY_NOTES = 21, 22
    # The colour index each type takes from the seven base pairs, as ``setAvatarType`` does.
    _TYPE_INDEX = {3: 5, 4: 5, 5: 4, 6: 3, 7: 1, 8: 0, 9: 6, 10: 5, 21: 4, 22: 5}

    def __init__(self, *args):
        self._type, self._text, self._size, self._radius, self._scale, self._bitmap = 0, "", 18.0, -1, 1.0, None
        self._bounds = (0, 0, 0, 0)
        self._pair(5)
        if len(args) == 1 and isinstance(args[0], (TLRPC.User, TLRPC.Chat)):
            self.setInfo(args[0])
        elif args:
            raise _l.unsupported("this AvatarDrawable constructor")

    def _pair(self, index):
        self._color, self._color2 = _color("avatar_background" + _NAMES[index]), _color("avatar_background2" + _NAMES[index])
        self._bitmap = None

    @staticmethod
    def getColorIndex(id):
        id = _l.unbox(id)
        # Java's remainder keeps the sign of the dividend; its absolute value is the index.
        return abs(id) % len(_NAMES)

    @staticmethod
    def getColorForId(id):
        return _color("avatar_background" + _NAMES[AvatarDrawable.getColorIndex(id)])

    def setInfo(self, *args):
        args = [_l.unbox(item) for item in args]
        if len(args) == 2 and _l.is_int(args[0]) and not isinstance(args[1], str):
            args = args[1:]
        if len(args) == 1 and not _l.is_int(args[0]):
            peer = args[0]
            if isinstance(peer, TLRPC.User):
                self._info(peer.id, peer.first_name, peer.last_name, None, peer)
            elif isinstance(peer, TLRPC.Chat):
                self._info(peer.id, peer.title, None, None, peer)
            elif peer is not None:
                raise _l.unsupported("AvatarDrawable.setInfo of a " + type(peer).__name__)
        elif len(args) in (1, 3, 4) and _l.is_int(args[0]):
            self._info(args[0], *(list(args[1:]) + [None] * 3)[:3], None)
        else:
            raise _l.unsupported("this AvatarDrawable.setInfo overload")

    def _info(self, id, first_name, last_name, custom, peer):
        index = self.getColorIndex(id)
        chosen = getattr(getattr(peer, "color", None), "color", None)
        if _l.is_int(chosen) and 0 <= chosen < len(_NAMES):
            index = chosen
        self._pair(index)
        self._type = self.AVATAR_TYPE_NORMAL
        if not first_name:
            first_name, last_name = last_name, None
        self._text = symbols(first_name, last_name, custom)

    def setAvatarType(self, value):
        value = _l.unbox(value)
        self._type = value
        if value in (self.AVATAR_TYPE_SAVED, self.AVATAR_TYPE_REPLIES, self.AVATAR_TYPE_OTHER_CHATS):
            self._color, self._color2 = _color("avatar_backgroundSaved"), _color("avatar_background2Saved")
        elif value in (self.AVATAR_TYPE_REGISTER, self.AVATAR_TYPE_ARCHIVED):
            self._color = self._color2 = _color("avatar_backgroundArchivedHidden")
        elif value in self._TYPE_INDEX:
            self._pair(self._TYPE_INDEX[value])
        elif value != self.AVATAR_TYPE_NORMAL:
            raise _l.unsupported(f"AvatarDrawable.setAvatarType({value})")
        self._bitmap = None

    def getAvatarType(self):
        return self._type

    def setColor(self, value, value2=None):
        self._color = _l.i32(_l.unbox(value))
        self._color2 = self._color if value2 is None else _l.i32(_l.unbox(value2))
        self._bitmap = None

    def getColor(self):
        return self._color

    def getColor2(self):
        return self._color2

    def setTextSize(self, size):
        self._size, self._bitmap = float(_l.unbox(size)), None

    def setScaleSize(self, value):
        self._scale = float(_l.unbox(value))

    def setRoundRadius(self, radius):
        self._radius, self._bitmap = int(_l.unbox(radius)), None

    def setBounds(self, *args):
        if len(args) == 1:
            args = (args[0].left, args[0].top, args[0].right, args[0].bottom)
        self._bounds = tuple(int(_l.unbox(item)) for item in args)

    def getIntrinsicWidth(self):
        return 0

    def getIntrinsicHeight(self):
        return 0

    def draw(self, canvas):
        left, top, right, bottom = self._bounds
        if right > left and bottom > top:
            canvas.save()
            canvas.translate(left, top)
            self._paint(canvas, right - left, bottom - top)
            canvas.restore()

    def _paint(self, canvas, size, height):
        runtime = _m._runtime()
        paint_class, shader = runtime.jclass("android.graphics.Paint"), runtime.jclass("android.graphics.Shader")
        background = paint_class(1)
        if self._color != self._color2:
            gradient = runtime.jclass("android.graphics.LinearGradient")
            background.setShader(gradient(0.0, 0.0, 0.0, float(height), self._color, self._color2, shader.TileMode.CLAMP))
        else:
            background.setColor(self._color)
        if self._radius == 0:
            canvas.drawRect(0.0, 0.0, float(size), float(size), background)
        elif self._radius > 0:
            canvas.drawRoundRect(0.0, 0.0, float(size), float(size), float(self._radius), float(self._radius), background)
        else:
            canvas.drawCircle(size / 2.0, size / 2.0, size / 2.0, background)
        text = self._text.upper() if self._type == self.AVATAR_TYPE_NORMAL else ""
        if text:
            letters = paint_class(1)
            letters.setColor(_color("avatar_text"))
            letters.setTypeface(runtime.jclass("android.graphics.Typeface").DEFAULT_BOLD)
            # Android lays the text out at ``dp(18)`` and scales it by ``size / dp(50)``: the density cancels out.
            points = self._size * size / 50.0
            letters.setTextSize(float(points))
            width = letters.measureText(text)
            canvas.drawText(text, (size - width) / 2.0, size / 2.0 + points * 0.35, letters)

    def _image(self):
        if self._bitmap is None:
            from . import android_bitmap
            bitmap = android_bitmap.Bitmap.createBitmap(_SIDE, _SIDE, android_bitmap.Bitmap.Config.ARGB_8888)
            self._paint(android_bitmap.Canvas(bitmap), _SIDE, _SIDE)
            self._bitmap = bitmap
        return self._bitmap

    def to_bridge(self):
        return self._image().to_bridge()


def _number(value, what):
    value = _l.unbox(value)
    if not _l.is_int(value) or value < 0:
        raise TypeError(what + " takes a radius")
    return value


@with_receiver
def _set_round_radius(view, *args):
    """``setRoundRadius(r)`` / ``(tl, tr, bl, br)``: the image is clipped to the rounded bounds."""
    if len(args) not in (1, 4):
        raise TypeError("setRoundRadius takes one radius or four")
    radii = [_number(item, "setRoundRadius") for item in args]
    shape = _m._runtime().jclass("android.graphics.drawable.GradientDrawable")()
    shape.setColor(0)
    if len(radii) == 1:
        shape.setCornerRadius(float(radii[0]))
    else:
        top_left, top_right, bottom_left, bottom_right = (float(item) for item in radii)
        shape.setCornerRadii([top_left, top_left, top_right, top_right, bottom_right, bottom_right, bottom_left, bottom_left])
    view.setBackground(shape)
    view.setClipToOutline(True)


def _placeholder(view, drawable):
    if drawable is not None and not hasattr(drawable, "to_bridge"):
        raise _l.unsupported("a " + type(drawable).__name__ + " as the placeholder of a BackupImageView")
    view.setImageDrawable(drawable)


def _state():
    store = _l.scoped_store("peer_photos")
    if not store:
        # kept: photo key -> Bitmap, newest last; waiting: photo key -> views; views: view handle -> what it shows.
        store.update(kept={}, waiting={}, views={}, accounts={}, shown={}, serial=0)
    return store


def _shows(view, state):
    """A new serial for what the view shows from now on: an answer for an older one is not applied."""
    state["serial"] += 1
    views = state["views"]
    views.pop(view._handle, None)
    views[view._handle] = state["serial"]
    while len(views) > _WATCHED:
        stale = next(iter(views))
        del views[stale]
        state["shown"].pop(stale, None)
    state["shown"].pop(view._handle, None)
    return state["serial"]


def _photo(view, kind, peer_id, photo_id):
    """Show the small profile photo of the peer in ``view`` when the host has it."""
    runtime = _m._runtime()
    state = _state()
    serial = _shows(view, state)
    if not photo_id or OPERATION not in runtime.capabilities["operations"]:
        return
    account = state["accounts"].get(view._handle)
    if account is None:
        account = runtime.jclass("org.telegram.messenger.UserConfig").selectedAccount
    key = (account, kind, peer_id, photo_id)
    bitmap = state["kept"].get(key)
    if bitmap is not None:
        state["kept"][key] = state["kept"].pop(key)
        _apply(view, bitmap, state)
        return
    waiting = state["waiting"].setdefault(key, [])
    waiting.append((view, serial))
    if len(waiting) > 1:
        return
    from ayu_bridge import BridgeError
    try:
        runtime.call(OPERATION, {"account": account, "kind": kind, "id": peer_id,
                                 "callback": runtime.callback(lambda path: _arrived(key, path), once=True)})
    except BridgeError:
        # Too many in flight, or no such account: the placeholder stays, as for a photo that never arrives.
        state["waiting"].pop(key, None)


def _apply(view, bitmap, state):
    from ayu_bridge import BridgeError
    try:
        view.setImageBitmap(bitmap)
    except BridgeError:
        return  # the view is gone
    state["shown"][view._handle] = bitmap


def _arrived(key, path):
    from . import android_bitmap
    state = _state()
    waiting = state["waiting"].pop(key, [])
    bitmap = android_bitmap.BitmapFactory.decodeFile(path) if isinstance(path, str) else None
    if bitmap is None:
        return
    kept = state["kept"]
    kept[key] = bitmap
    while len(kept) > _KEPT:
        # A view that shows a dropped photo keeps its own copy of the pixels.
        kept.pop(next(iter(kept))).recycle()
    for view, serial in waiting:
        if state["views"].get(view._handle) == serial:
            _apply(view, bitmap, state)


def _peer_photo(peer):
    photo = getattr(peer, "photo", None)
    return ("user" if isinstance(peer, TLRPC.User) else "chat", peer.id, getattr(photo, "photo_id", 0) or 0)


@with_receiver
def _set_for_user_or_chat(view, *args):
    """``setForUserOrChat(user|chat, AvatarDrawable[, parent])``: the placeholder now, the photo when it is loaded."""
    if len(args) not in (2, 3):
        raise TypeError("setForUserOrChat takes (object, avatarDrawable[, parent])")
    if args[0] is not None and not isinstance(args[0], (TLRPC.User, TLRPC.Chat)):
        raise _l.unsupported("BackupImageView.setForUserOrChat of a " + type(args[0]).__name__)
    _placeholder(view, args[1])
    if args[0] is None:
        _shows(view, _state())
    else:
        _photo(view, *_peer_photo(args[0]))


@with_receiver
def _set_image(view, *args):
    """``setImage(ImageLocation, filter, Drawable, parent)`` and the form with an extension before the drawable."""
    from . import android_bitmap, telegram_images
    if len(args) == 5 and (args[2] is None or isinstance(args[2], str)):
        args = args[:2] + args[3:]
    if len(args) != 4 or not (args[0] is None or isinstance(args[0], telegram_images.ImageLocation)) \
            or isinstance(args[2], (str, telegram_images.ImageLocation)):
        raise _l.unsupported("this BackupImageView.setImage overload")
    location, thumb = args[0], args[2]
    _placeholder(view, thumb)
    state = _state()
    if location is None:
        _shows(view, state)
        return
    peer = location.photoPeer
    if peer is not None:
        user = getattr(peer, "user_id", 0)
        _photo(view, "user" if user else "chat", user or getattr(peer, "channel_id", 0) or getattr(peer, "chat_id", 0), location.photoId)
        return
    if location.path:
        _shows(view, state)
        bitmap = android_bitmap.BitmapFactory.decodeFile(location.path)
        if bitmap is not None:
            _apply(view, bitmap, state)
        return
    _file(view, location, args[1], args[3], state)


def _hint(text):
    """``"50_50"`` and the like: the side the image is shown at, in display units; None without one."""
    parts = str(text or "").split("_")
    try:
        return max(1, int(float(parts[0]))), max(1, int(float(parts[1])))
    except (IndexError, ValueError):
        return None


def _decode(path, hint):
    """The file as a bitmap, sampled down by powers of two while it stays at least three times the hinted side."""
    from . import android_bitmap
    options = android_bitmap.Options()
    if hint is not None:
        options.inJustDecodeBounds = True
        android_bitmap.BitmapFactory.decodeFile(path, options)
        sample = 1
        while options.outWidth // (sample * 2) >= hint[0] * 3 and options.outHeight // (sample * 2) >= hint[1] * 3:
            sample *= 2
        options = android_bitmap.Options()
        options.inSampleSize = sample
    return android_bitmap.BitmapFactory.decodeFile(path, options)


def sticker_by_index(controller, view, name, index, filter_text):
    """Clear the old image now and apply the reply only while this view still wants it."""
    from . import telegram_images, telegram_ui
    state = _state()
    tag = f"sticker_{name}_{index}"
    target = TLRPC.TL_inputStickerSetShortName()
    target.short_name = name
    view.setTag(tag)
    _placeholder(view, None)
    view.setColorFilter(None)
    serial = _shows(view, state)

    def loaded(result):
        if state["views"].get(view._handle) != serial or view.getTag() != tag:
            return
        documents = result.documents if result is not None else None
        if not documents or not 0 <= index < len(documents) or documents[index] is None:
            _placeholder(view, None)
            return
        document = documents[index]
        mime = document.mime_type or ""
        if mime == "application/x-tgsticker" or mime.startswith("video/"):
            hint = _hint(filter_text) or (130, 130)
            thumb = _m.FileLoader.getClosestPhotoSizeWithSize(document.thumbs, max(hint), ignoreStripped=True)
            if thumb is None or not thumb.type:
                raise _l.unsupported("Animated sticker without a still thumbnail")
            location = telegram_images.ImageLocation.getForDocument(thumb, document)
        else:
            location = telegram_images.ImageLocation.getForDocument(document)
        if location is None:
            raise _l.unsupported("Sticker has no usable image location")
        if any(isinstance(attr, TLRPC.TL_documentAttributeCustomEmoji) and attr.text_color for attr in document.attributes):
            view.setColorFilter(telegram_ui._theme_color("key_windowBackgroundWhiteBlackText"))
        _file(view, location, filter_text, document, state, account=controller.currentAccount, tag=tag)

    controller.getStickerSet(target, 0, False, loaded)


def _file(view, location, filter_text, parent, state, *, account=None, tag=None):
    """A photo size or a document through the file loader: shown when the file is whole and the image service reads it."""
    target = location._ayu_file_target()
    mime = (getattr(location.document, "mime_type", None) or "") if location.photoSize is None else ""
    if mime == "application/x-tgsticker" or mime.startswith("video/"):
        raise _l.unsupported("BackupImageView.setImage of an animated or video sticker (" + mime + "): only still images are shown")
    serial = _shows(view, state)
    runtime = _m._runtime()
    if account is None:
        account = state["accounts"].get(view._handle)
    if account is None:
        account = runtime.jclass("org.telegram.messenger.UserConfig").selectedAccount
    job = {"view": view, "serial": serial, "target": target, "parent": parent, "left": _POLLS, "tag": tag,
           "loader": _m.FileLoader.getInstance(account), "hint": _hint(filter_text)}
    if isinstance(target, TLRPC.PhotoSize) and location.documentId and target.type and isinstance(parent, TLRPC.Document) \
            and parent.id == location.documentId and OPERATION in runtime.capabilities["operations"]:
        # A thumbnail of a document is no file the loader can name: the host reads it from the document (the
        # parent object) and answers its path.
        job.update(thumb=str(target.type), document=parent, account=account)
    else:
        path = _ready(job)
        if path is not None:
            _show(job, path, state)
            return
    loads = state.setdefault("loads", {"active": [], "waiting": [], "timer": False})
    del loads["waiting"][:max(0, len(loads["waiting"]) - _WATCHED + 1)]
    loads["waiting"].append(job)
    _pump(state, job)


def _ready(job):
    import os
    path = job["loader"].getPathToAttach(job["target"]).getAbsolutePath()
    return path if path and os.path.isfile(path) else None


def _show(job, path, state):
    if state["views"].get(job["view"]._handle) != job["serial"]:
        return
    if job["tag"] is not None:
        from ayu_bridge import BridgeError
        try:
            if job["view"].getTag() != job["tag"]:
                return
        except BridgeError:
            return  # the view is gone
    bitmap = _decode(path, job["hint"])
    if bitmap is not None:
        _apply(job["view"], bitmap, state)


def _pump(state, asked=None):
    """Starts waiting downloads while fewer than ``_LOADS`` are in flight: a screen of stickers asks for hundreds.

    A refusal of the download ``asked`` for by the running call is that call's; one that waited is logged
    and leaves its placeholder.
    """
    import android_utils
    loads = state["loads"]
    while loads["waiting"] and len(loads["active"]) < _LOADS:
        job = loads["waiting"].pop(0)
        if state["views"].get(job["view"]._handle) != job["serial"]:
            continue
        try:
            if "thumb" in job:
                _read_thumb(job, state)
                loads["active"].append(job)
                continue
            path = None if job is asked else _ready(job)
            if path is not None:
                _show(job, path, state)
                continue
            parent = job["parent"]
            job["loader"].loadFile(*([job["target"]] + ([parent] if isinstance(parent, (_m.MessageObject, _m.tl.TLObject)) else [])
                                     + [_m.FileLoader.PRIORITY_NORMAL, 0]))
        except Exception as error:
            if job is asked:
                raise
            android_utils.log(f"BackupImageView.setImage: the image was not loaded: {error}")
            continue
        loads["active"].append(job)
    if loads["active"] and not loads["timer"]:
        loads["timer"] = True
        _m._runtime().schedule(lambda: _poll(state), queue="main", delay=_POLL_MS)


def _read_thumb(job, state):
    runtime = _m._runtime()

    def arrived(path):
        loads = state["loads"]
        if job not in loads["active"]:
            return
        loads["active"].remove(job)
        if path is not None:
            _show(job, path, state)
        _pump(state)
    job["request"] = runtime.call(OPERATION, {"account": job["account"], "document": job["document"], "thumb": job["thumb"],
                                              "callback": runtime.callback(arrived, once=True)})


def _poll(state):
    from ayu_bridge import BridgeError
    loads = state["loads"]
    loads["timer"] = False
    for job in list(loads["active"]):
        over = state["views"].get(job["view"]._handle) != job["serial"]
        if "thumb" in job:
            # Answered by its callback; given up on when its view shows something else or half a minute passed.
            job["left"] -= 1
            if over or job["left"] <= 0:
                loads["active"].remove(job)
                try:
                    _m._runtime().call(OPERATION, {"cancel": job["request"]})
                except BridgeError:
                    pass
            continue
        if not over:
            try:
                path = _ready(job)
            except Exception:
                path, over = None, True
            if path is not None:
                _show(job, path, state)
            job["left"] -= 1
            over = over or path is not None or job["left"] <= 0
        if over:
            loads["active"].remove(job)
    _pump(state)


class ImageReceiver(_l.Object):
    """What ``BackupImageView.getImageReceiver()`` answers: the members with a meaning on this host."""

    def __init__(self, *args):
        raise _l.unsupported("an ImageReceiver outside a BackupImageView")

    @staticmethod
    def __ayu_constructs__(arguments):
        return False

    @classmethod
    def _of(cls, view):
        receiver = object.__new__(cls)
        receiver._view, receiver._attached_only, receiver._crossfade = view, False, True
        return receiver

    def getBitmap(self):
        return _state()["shown"].get(self._view._handle)

    def setRoundRadius(self, *args):
        self._view.setRoundRadius(*args)

    def setCurrentAccount(self, account):
        account = _l.unbox(account)
        if not _l.is_int(account) or account < 0:
            raise TypeError("setCurrentAccount takes an account index")
        _state()["accounts"][self._view._handle] = account

    def getCurrentAccount(self):
        account = _state()["accounts"].get(self._view._handle)
        return _m._runtime().jclass("org.telegram.messenger.UserConfig").selectedAccount if account is None else account

    def setAllowLoadingOnAttachedOnly(self, value):
        self._attached_only = bool(_l.unbox(value))

    def setCrossfadeWithOldImage(self, value):
        self._crossfade = bool(_l.unbox(value))


@with_receiver
@returns(ImageReceiver)
def _image_receiver(view, *args):
    if args:
        raise TypeError("getImageReceiver takes no arguments")
    return ImageReceiver._of(view)


def _get_photo_size(*arguments):
    """``AndroidUtilities.getPhotoSize([highQuality])``: the side photos are sent at, 1280, or 2560 in high quality."""
    arguments = tuple(map(_l.unbox, arguments))
    if len(arguments) > 1 or arguments and type(arguments[0]) is not bool:
        raise TypeError("getPhotoSize takes ([boolean highQuality])")
    return 2560 if arguments and arguments[0] else 1280


HOST_MEMBERS = {VIEW: {"setRoundRadius": _set_round_radius, "setForUserOrChat": _set_for_user_or_chat, "setImage": _set_image,
                       "getImageReceiver": _image_receiver},
                "org.telegram.messenger.AndroidUtilities": {"getPhotoSize": _get_photo_size}}
CLASSES = _l.register({"org.telegram.ui.Components.AvatarDrawable": AvatarDrawable, "org.telegram.messenger.ImageReceiver": ImageReceiver})
