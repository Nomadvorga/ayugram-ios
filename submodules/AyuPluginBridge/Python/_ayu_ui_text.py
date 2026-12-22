"""Android declarations backed by the plugin view host, before SDK argument conversion.

The owner is the declaring class. Receiver support is narrower: compound buttons
have only the first group, and the final group requires an editable field.
"""

_TEXT = "android.widget.TextView"
_EDIT = "android.widget.EditText"
_FACE = "android.graphics.Typeface"

SIGNATURES = (
    # AyuBridgeUI.apply/read: label, field, multiline editor or control title.
    (_TEXT, "setText", ("java.lang.CharSequence",), "void"),
    (_TEXT, "getText", (), "java.lang.CharSequence"),
    (_TEXT, "setTextColor", ("int",), "void"),
    (_TEXT, "setTextSize", ("float",), "void"),
    (_TEXT, "setTextSize", ("int", "float"), "void"),
    (_TEXT, "getTextSize", (), "float"),

    # AyuPluginNativeHost resolves the owned face and queues its UIKit style.
    (_TEXT, "setTypeface", (_FACE,), "void"),
    (_TEXT, "setTypeface", (_FACE, "int"), "void"),
    (_TEXT, "getTypeface", (), _FACE),
    (_TEXT, "setGravity", ("int",), "void"),
    (_TEXT, "getGravity", (), "int"),
    (_TEXT, "setSingleLine", ("boolean",), "void"),
    (_TEXT, "setMinLines", ("int",), "void"),
    (_TEXT, "setMaxLines", ("int",), "void"),

    # AyuBridgeViewMembers: attributed text and measured size. These are
    # TextView's pixel minima, distinct from View.setMinimumWidth/Height.
    (_TEXT, "setLineSpacing", ("float", "float"), "void"),
    (_TEXT, "getLineSpacingExtra", (), "float"),
    (_TEXT, "getLineSpacingMultiplier", (), "float"),
    (_TEXT, "setLetterSpacing", ("float",), "void"),
    (_TEXT, "getLetterSpacing", (), "float"),
    (_TEXT, "setMinWidth", ("int",), "void"),
    (_TEXT, "getMinWidth", (), "int"),
    (_TEXT, "setMinHeight", ("int",), "void"),
    (_TEXT, "getMinHeight", (), "int"),
    (_TEXT, "setHeight", ("int",), "void"),

    # TextView and Button display the transformed string but retain the source.
    (_TEXT, "setAllCaps", ("boolean",), "void"),
    (_TEXT, "isAllCaps", (), "boolean"),

    # EditText and EditTextBoldCursor: keyboard, caret and UITextInput offsets.
    (_TEXT, "setInputType", ("int",), "void"),
    (_TEXT, "setImeOptions", ("int",), "void"),
    (_TEXT, "setCursorVisible", ("boolean",), "void"),
    (_TEXT, "isCursorVisible", (), "boolean"),
    (_TEXT, "getSelectionStart", (), "int"),
    (_TEXT, "getSelectionEnd", (), "int"),
    (_EDIT, "setSelection", ("int",), "void"),
)
