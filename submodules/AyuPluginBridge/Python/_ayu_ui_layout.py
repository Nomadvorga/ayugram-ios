"""Android instance declarations backed by the plugin's own UIKit hierarchy."""

_VIEW = "android.view.View"
_GROUP = "android.view.ViewGroup"
_PARAMS = "android.view.ViewGroup$LayoutParams"
_LINEAR = "android.widget.LinearLayout"
_SCROLL = "android.widget.ScrollView"

SIGNATURES = (
    # AyuPluginNativeHost validates insertion indices and parent-specific params.
    # FrameLayout inherits these. The width/height shorthand isn't a host call.
    (_GROUP, "addView", (_VIEW,), "void"),
    (_GROUP, "addView", (_VIEW, "int"), "void"),
    (_GROUP, "addView", (_VIEW, _PARAMS), "void"),
    (_GROUP, "addView", (_VIEW, "int", _PARAMS), "void"),
    (_GROUP, "removeView", (_VIEW,), "void"),
    (_GROUP, "removeAllViews", (), "void"),
    (_GROUP, "getChildCount", (), "int"),
    (_GROUP, "getChildAt", ("int",), _VIEW),
    # AyuBridgeUI clips the child container; scroll views own their clipping.
    (_GROUP, "setClipChildren", ("boolean",), "void"),
    (_GROUP, "getClipChildren", (), "boolean"),
    # AyuBridgeViewMembers -> AyuBridgeTouch.disallowIntercept (ancestor pans).
    (_GROUP, "requestDisallowInterceptTouchEvent", ("boolean",), "void"),

    # AyuBridgeView lays out the weighted line or the rule-free relative block.
    (_LINEAR, "setOrientation", ("int",), "void"),
    (_LINEAR, "getOrientation", (), "int"),
    (_LINEAR, "setGravity", ("int",), "void"),
    (_LINEAR, "getGravity", (), "int"),
    (_LINEAR, "setWeightSum", ("float",), "void"),
    (_LINEAR, "getWeightSum", (), "float"),
    ("android.widget.RelativeLayout", "setGravity", ("int",), "void"),

    # ScrollView overrides these four declarations. The host admits one child
    # into its inner UIScrollView and clamps vertical offsets to that content.
    (_SCROLL, "addView", (_VIEW,), "void"),
    (_SCROLL, "addView", (_VIEW, "int"), "void"),
    (_SCROLL, "addView", (_VIEW, _PARAMS), "void"),
    (_SCROLL, "addView", (_VIEW, "int", _PARAMS), "void"),
    (_SCROLL, "setFillViewport", ("boolean",), "void"),
    (_SCROLL, "isFillViewport", (), "boolean"),
    (_SCROLL, "scrollTo", ("int", "int"), "void"),
)
