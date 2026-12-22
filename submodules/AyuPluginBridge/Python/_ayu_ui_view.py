"""Instance hook signatures for the host's plugin-owned android.view.View objects."""

_VIEW = "android.view.View"
_DRAWABLE = "android.graphics.drawable.Drawable"
_TEXT = "java.lang.CharSequence"

# AyuBridgeUI applies these properties and reads them from the same AyuBridgeView.
# Keep the declaring class even when the receiver is a widget subclass.
SIGNATURES = (
    (_VIEW, "setAlpha", ("float",), "void"),
    (_VIEW, "getAlpha", (), "float"),
    (_VIEW, "setTranslationX", ("float",), "void"),
    (_VIEW, "getTranslationX", (), "float"),
    (_VIEW, "setTranslationY", ("float",), "void"),
    (_VIEW, "getTranslationY", (), "float"),
    (_VIEW, "setScaleX", ("float",), "void"),
    (_VIEW, "getScaleX", (), "float"),
    (_VIEW, "setScaleY", ("float",), "void"),
    (_VIEW, "getScaleY", (), "float"),
    (_VIEW, "setRotation", ("float",), "void"),
    (_VIEW, "getRotation", (), "float"),
    (_VIEW, "setRotationX", ("float",), "void"),
    (_VIEW, "getRotationX", (), "float"),
    (_VIEW, "setRotationY", ("float",), "void"),
    (_VIEW, "getRotationY", (), "float"),
    (_VIEW, "setPivotX", ("float",), "void"),
    (_VIEW, "getPivotX", (), "float"),
    (_VIEW, "setPivotY", ("float",), "void"),
    (_VIEW, "getPivotY", (), "float"),
    (_VIEW, "setCameraDistance", ("float",), "void"),
    (_VIEW, "getCameraDistance", (), "float"),
    (_VIEW, "setVisibility", ("int",), "void"),
    (_VIEW, "getVisibility", (), "int"),
    (_VIEW, "setContentDescription", (_TEXT,), "void"),
    (_VIEW, "getContentDescription", (), _TEXT),
    (_VIEW, "setPadding", ("int", "int", "int", "int"), "void"),
    (_VIEW, "getPaddingLeft", (), "int"),
    (_VIEW, "getPaddingTop", (), "int"),
    (_VIEW, "getPaddingRight", (), "int"),
    (_VIEW, "getPaddingBottom", (), "int"),
    (_VIEW, "setBackgroundColor", ("int",), "void"),
    # AyuPluginNativeHost resolves the drawable and retains its handle or snapshot.
    (_VIEW, "setBackground", (_DRAWABLE,), "void"),
    (_VIEW, "getBackground", (), _DRAWABLE),
)
