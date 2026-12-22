"""Android instance signatures for the bridge's plugin-owned UIKit widgets."""

_IMAGE = "android.widget.ImageView"
_COMPOUND = "android.widget.CompoundButton"
_PROGRESS = "android.widget.ProgressBar"
_SEEK = "android.widget.SeekBar"
_TINT = "android.content.res.ColorStateList"
_FILTER = "android.graphics.ColorFilter"

SIGNATURES = (
    # ImageButton inherits these. BackupImageView shares native storage, not Android ancestry.
    (_IMAGE, "setImageBitmap", ("android.graphics.Bitmap",), "void"),
    (_IMAGE, "setImageDrawable", ("android.graphics.drawable.Drawable",), "void"),
    (_IMAGE, "setImageResource", ("int",), "void"),
    (_IMAGE, "setScaleType", ("android.widget.ImageView$ScaleType",), "void"),
    (_IMAGE, "setAdjustViewBounds", ("boolean",), "void"),
    (_IMAGE, "getAdjustViewBounds", (), "boolean"),
    (_IMAGE, "setColorFilter", ("int",), "void"),
    (_IMAGE, "setColorFilter", ("int", "android.graphics.PorterDuff$Mode"), "void"),
    (_IMAGE, "setColorFilter", (_FILTER,), "void"),
    (_IMAGE, "getColorFilter", (), _FILTER),
    (_IMAGE, "clearColorFilter", (), "void"),

    # CheckBox and Switch are native; RadioButton is composed locally in Python.
    (_COMPOUND, "setChecked", ("boolean",), "void"),
    (_COMPOUND, "isChecked", (), "boolean"),
    (_COMPOUND, "setButtonTintList", (_TINT,), "void"),
    (_COMPOUND, "setOnCheckedChangeListener", ("android.widget.CompoundButton$OnCheckedChangeListener",), "void"),

    (_PROGRESS, "setMax", ("int",), "void"),
    (_PROGRESS, "getMax", (), "int"),
    (_PROGRESS, "setProgress", ("int",), "void"),
    (_PROGRESS, "getProgress", (), "int"),
    (_PROGRESS, "setProgressTintList", (_TINT,), "void"),
    (_PROGRESS, "setProgressBackgroundTintList", (_TINT,), "void"),
    (_PROGRESS, "setIndeterminate", ("boolean",), "void"),
    (_PROGRESS, "isIndeterminate", (), "boolean"),
    (_PROGRESS, "setIndeterminateTintList", (_TINT,), "void"),
    (_PROGRESS, "setProgressDrawable", ("android.graphics.drawable.Drawable",), "void"),

    # These inherited overloads are served only by AyuBridgeSeekBar, not by the plain bar.
    (_SEEK, "setMin", ("int",), "void"),
    (_SEEK, "getMin", (), "int"),
    (_SEEK, "incrementProgressBy", ("int",), "void"),
    (_SEEK, "setProgress", ("int", "boolean"), "void"),
    (_SEEK, "setThumbTintList", (_TINT,), "void"),
    (_SEEK, "setOnSeekBarChangeListener", ("android.widget.SeekBar$OnSeekBarChangeListener",), "void"),
)
