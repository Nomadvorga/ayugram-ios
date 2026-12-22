"""Instance hooks for the SDK's bitmap image service, scoped to the calling plugin.

The provider and registry both load during SDK initialization. Keep this table
independent of both; the registry supplies its signature type. Host-owned
arguments bypass local helper dispatch (drawBitmap accepts a null Paint).
"""

_CANVAS = "android.graphics.Canvas"
_BITMAP = "android.graphics.Bitmap"
_MATRIX = "android.graphics.Matrix"
_RECT = "android.graphics.Rect"
_RECTF = "android.graphics.RectF"
_PAINT = "android.graphics.Paint"


def signatures(Signature):
    return (
        Signature(_CANVAS, "setBitmap", (_BITMAP,), "void", static=False),
        Signature(_CANVAS, "save", (), "int", static=False),
        Signature(_CANVAS, "getSaveCount", (), "int", static=False),
        Signature(_CANVAS, "restore", (), "void", static=False),
        Signature(_CANVAS, "restoreToCount", ("int",), "void", static=False),
        Signature(_CANVAS, "concat", (_MATRIX,), "void", static=False),
        Signature(_CANVAS, "setMatrix", (_MATRIX,), "void", static=False),
        Signature(_CANVAS, "translate", ("float", "float"), "void", static=False),
        Signature(_CANVAS, "scale", ("float", "float"), "void", static=False),
        Signature(_CANVAS, "rotate", ("float",), "void", static=False),
        Signature(_CANVAS, "clipRect", (_RECT,), "boolean", static=False),
        Signature(_CANVAS, "clipRect", (_RECTF,), "boolean", static=False),
        Signature(_CANVAS, "clipRect", ("int", "int", "int", "int"), "boolean", static=False),
        Signature(_CANVAS, "clipRect", ("float", "float", "float", "float"), "boolean", static=False),
        Signature(_CANVAS, "drawColor", ("int",), "void", static=False),
        Signature(_CANVAS, "drawRGB", ("int", "int", "int"), "void", static=False),
        Signature(_CANVAS, "drawARGB", ("int", "int", "int", "int"), "void", static=False),
        Signature(_CANVAS, "drawBitmap", (_BITMAP, _MATRIX, _PAINT), "void", static=False),
        Signature(_CANVAS, "drawBitmap", (_BITMAP, "float", "float", _PAINT), "void", static=False),
        Signature(_CANVAS, "drawBitmap", (_BITMAP, _RECT, _RECT, _PAINT), "void", static=False),
        Signature(_CANVAS, "drawBitmap", (_BITMAP, _RECT, _RECTF, _PAINT), "void", static=False),
        Signature(_BITMAP, "copy", (_BITMAP + "$Config", "boolean"), _BITMAP, static=False),
        Signature(_BITMAP, "eraseColor", ("int",), "void", static=False),
        Signature(_BITMAP, "setPixel", ("int", "int", "int"), "void", static=False),
        Signature(_BITMAP, "getPixel", ("int", "int"), "int", static=False),
    )
