"""``android.provider.Settings``: the overlay permission.

Android asks the user before an application may draw over other applications. The windows the
window service adds here (``WindowManager.addView``, ``window.overlay.*``) stay inside this
application and need nobody's permission, so ``canDrawOverlays`` answers true wherever the host
adds them, and the class does not exist for a host that does not.

The ``ACTION_*`` constants are plain data: an intent built with one opens an Android settings
screen, has no iOS counterpart and is a preflight blocker (``_ayu_intents.static_actions``)
unless it is built only where ``canDrawOverlays`` answered false. The settings tables
(``Settings.System``, ``Settings.Secure``, ``Settings.Global``) are not provided.
"""
from __future__ import annotations

from . import java_lang as _l
from .java_lang import Object


class Settings(Object):
    __ayu_requires__ = ("window.overlay.add",)

    ACTION_MANAGE_OVERLAY_PERMISSION = "android.settings.action.MANAGE_OVERLAY_PERMISSION"
    ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION = "android.settings.MANAGE_ALL_FILES_ACCESS_PERMISSION"
    ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION = "android.settings.MANAGE_APP_ALL_FILES_ACCESS_PERMISSION"

    def __init__(self, *arguments):
        raise TypeError("android.provider.Settings has no public constructor")

    @staticmethod
    def canDrawOverlays(context):
        """True: an overlay of the window service is a view of this application, which needs no permission."""
        if context is None:
            raise _l.NullPointerException("context is null")
        return True


class MediaColumns(Object):
    """``MediaStore.MediaColumns``: the column names a plugin puts into ``ContentValues``."""
    _ID, DATA, DISPLAY_NAME, TITLE, MIME_TYPE, SIZE = "_id", "_data", "_display_name", "title", "mime_type", "_size"
    RELATIVE_PATH, IS_PENDING, DATE_ADDED, DATE_MODIFIED = "relative_path", "is_pending", "date_added", "date_modified"

    def __init__(self, *arguments):
        raise TypeError("android.provider.MediaStore$MediaColumns is an interface")


class Downloads(MediaColumns):
    """``MediaStore.Downloads``: the collection ``ContentResolver.insert`` stages a public file in.

    See "Public files" in ``protocol.md``: the row is a file of the bridge's own ``Download``
    directory, published (photo library or export sheet) once its stream is closed and it is not
    pending. Queries of the collection are not provided.
    """
    __ayu_requires__ = ("intents.launch",)
    _COLLECTION = "content://media/external/downloads"

    class _Uri:
        def __get__(self, instance, owner):
            from ayu_bridge import runtime
            return runtime.jclass("android.net.Uri").parse(Downloads._COLLECTION)

    EXTERNAL_CONTENT_URI = _Uri()

    @staticmethod
    def getContentUri(volumeName):
        from ayu_bridge import runtime
        if volumeName not in ("external", "external_primary"):
            raise _l.unsupported("MediaStore.Downloads on the volume " + str(volumeName))
        return runtime.jclass("android.net.Uri").parse(Downloads._COLLECTION)


class Media(MediaColumns):
    """``MediaStore.Images.Media``: ``insertImage(resolver, bitmap, title, description)``, a picture for the gallery.

    As Android writes it: a JPEG of quality 90 named by the title (``Image`` without one), so a transparent
    bitmap lies over black. It is staged in the bridge's ``Pictures`` directory and published once (the
    user's photo library, "Public files" in ``protocol.md``); the result is the row's URI text, or null when
    it could not be written. The description is not stored, as on Android 10 and later. The collection
    itself (queries, ``getBitmap``, ``EXTERNAL_CONTENT_URI``) is not provided.
    """
    __ayu_requires__ = ("intents.launch",)

    def __init__(self, *arguments):
        raise TypeError("android.provider.MediaStore$Images$Media has no public constructor")

    @staticmethod
    def insertImage(cr, source, title, description):
        import os
        import android_utils
        from ayu_bridge import runtime
        from . import android_bitmap, android_media, android_os, java_io
        if cr is None:
            raise _l.NullPointerException("cr is null")
        if isinstance(source, str):
            raise _l.unsupported("MediaStore.Images.Media.insertImage of an image path")
        if source is not None and not isinstance(source, android_bitmap.Bitmap):
            raise TypeError("MediaStore.Images.Media.insertImage takes a Bitmap")
        title = "Image" if title is None or str(title) == "" else str(title)
        stem = title.replace("/", "_").replace("\0", "_")
        directory = android_os._shared_storage(android_os.Environment.DIRECTORY_PICTURES)
        path, number = os.path.join(directory, stem + ".jpg"), 0
        while os.path.exists(path):
            number += 1
            path = os.path.join(directory, f"{stem} ({number}).jpg")
        try:
            if source is None:
                raise _l.NullPointerException("source is null")
            stream = java_io.FileOutputStream(path)
            try:
                source.compress(android_bitmap.Bitmap.CompressFormat.JPEG, 90, stream)
            finally:
                stream.close()
        except (OSError, _l.Throwable) as error:
            android_utils.log(f"MediaStore: Failed to insert image: {error}")
            try:
                os.unlink(path)
            except OSError:
                pass
            return None
        rows = _l.scoped_store("media_store_images")
        identifier = rows["next"] = rows.get("next", 1000) + 1
        context = runtime.jclass("org.telegram.messenger.ApplicationLoader").applicationContext
        android_media.MediaScannerConnection.scanFile(context, [path], ["image/jpeg"], None)
        return f"content://media/external/images/media/{identifier}"


class Images(Object):
    __ayu_requires__ = ("intents.launch",)
    Media = Media

    def __init__(self, *arguments):
        raise TypeError("android.provider.MediaStore$Images has no public constructor")


class MediaStore(Object):
    VOLUME_EXTERNAL, VOLUME_EXTERNAL_PRIMARY = "external", "external_primary"
    MediaColumns = MediaColumns
    Downloads = Downloads
    Images = Images

    def __init__(self, *arguments):
        raise TypeError("android.provider.MediaStore has no public constructor")


def _rows():
    """Staged Downloads rows of the current plugin generation by URI text."""
    return _l.scoped_store("media_store_downloads")


def row(text):
    """The staged row a ``content://media/external/downloads/<id>`` URI names, else None."""
    return _rows().get(text)


def is_collection(text):
    return text.rstrip("/") in (Downloads._COLLECTION, "content://media/external_primary/downloads")


def insert(values):
    """``ContentResolver.insert(Downloads.EXTERNAL_CONTENT_URI, values)``: an empty staged file and its URI text."""
    import os
    import time
    from . import android_os
    known = {MediaColumns.DISPLAY_NAME, MediaColumns.MIME_TYPE, MediaColumns.RELATIVE_PATH, MediaColumns.IS_PENDING,
             MediaColumns.TITLE, MediaColumns.DATE_ADDED, MediaColumns.DATE_MODIFIED}
    given = {} if values is None else {str(key): values.get(key) for key in values.keySet()}
    for key in sorted(set(given) - known):
        raise _l.unsupported("MediaStore.Downloads with the column " + key)
    name = given.get(MediaColumns.DISPLAY_NAME)
    name = str(int(time.time() * 1000)) if name is None else str(name)
    if not name or "/" in name or "\0" in name or name in (".", ".."):
        raise _l.IllegalArgumentException("Invalid display name " + name)
    relative = str(given.get(MediaColumns.RELATIVE_PATH) or android_os.Environment.DIRECTORY_DOWNLOADS)
    parts = [part for part in relative.split("/") if part]
    if not parts or parts[0] != android_os.Environment.DIRECTORY_DOWNLOADS or ".." in parts or "\0" in relative:
        raise _l.IllegalArgumentException(f"Primary directory {parts[0] if parts else None} not allowed for "
                                          f"{Downloads._COLLECTION}; allowed directories are [Download]")
    directory = android_os._shared_storage(*parts)
    stem, extension = os.path.splitext(name)
    path, number = os.path.join(directory, name), 0
    while os.path.exists(path):
        # Android's own rule for a taken name.
        number += 1
        path = os.path.join(directory, f"{stem} ({number}){extension}")
    with open(path, "wb"):
        pass
    rows = _rows()
    identifier = 1 + max((item["id"] for item in rows.values()), default=1000)
    text = f"{Downloads._COLLECTION}/{identifier}"
    pending = given.get(MediaColumns.IS_PENDING)
    rows[text] = {"id": identifier, "path": path, "name": os.path.basename(path), "mime_type": given.get(MediaColumns.MIME_TYPE),
                  "pending": pending not in (None, 0, False), "open": 0, "written": False, "published": False}
    return text


def settle(text):
    """Publishes a row once: its stream is closed, something was written and it is not pending."""
    record = _rows().get(text)
    if record is None or record["published"] or record["pending"] or record["open"] or not record["written"]:
        return
    record["published"] = True
    from ayu_bridge import runtime
    from . import android_media
    context = runtime.jclass("org.telegram.messenger.ApplicationLoader").applicationContext
    mime = record["mime_type"]
    android_media.MediaScannerConnection.scanFile(context, [record["path"]], None if mime is None else [str(mime)], None)


def update(text, values):
    record = _rows().get(text)
    if record is None:
        return 0
    given = {} if values is None else {str(key): values.get(key) for key in values.keySet()}
    for key in sorted(set(given) - {MediaColumns.IS_PENDING}):
        raise _l.unsupported("ContentResolver.update of the column " + key + " of a staged download")
    if MediaColumns.IS_PENDING in given:
        record["pending"] = given[MediaColumns.IS_PENDING] not in (None, 0, False)
    settle(text)
    return 1


def delete(text):
    import os
    record = _rows().pop(text, None)
    if record is None:
        return 0
    if not record["published"]:
        try:
            os.unlink(record["path"])
        except OSError:
            pass
    return 1


CLASSES = _l.register({
    "android.provider.Settings": Settings,
    "android.provider.MediaStore": MediaStore,
    "android.provider.MediaStore$MediaColumns": MediaColumns,
    "android.provider.MediaStore$Downloads": Downloads,
    "android.provider.MediaStore$Images": Images,
    "android.provider.MediaStore$Images$Media": Media,
})
