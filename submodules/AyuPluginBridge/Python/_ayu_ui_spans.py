"""Local Android calls that build the text and runs sent to UIKit by setText."""


def signatures(Signature):
    """Declare only concrete instance methods; provider installation binds their bodies."""
    string = "android.text.SpannableString"
    builder = "android.text.SpannableStringBuilder"
    sequence = "java.lang.CharSequence"
    span = "java.lang.Object"
    style = "android.text.style."
    return (
        Signature(string, "setSpan", (span, "int", "int", "int"), "void", static=False),
        Signature(string, "removeSpan", (span,), "void", static=False),
        Signature(builder, "setSpan", (span, "int", "int", "int"), "void", static=False),
        Signature(builder, "removeSpan", (span,), "void", static=False),
        Signature(builder, "clearSpans", (), "void", static=False),
        Signature(builder, "clear", (), "void", static=False),
        Signature(builder, "append", (sequence,), builder, static=False),
        Signature(builder, "insert", ("int", sequence), builder, static=False),
        Signature(builder, "replace", ("int", "int", sequence), builder, static=False),
        Signature(builder, "delete", ("int", "int"), builder, static=False),
        Signature(style + "ForegroundColorSpan", "getForegroundColor", (), "int", static=False),
        Signature(style + "BackgroundColorSpan", "getBackgroundColor", (), "int", static=False),
        Signature(style + "StyleSpan", "getStyle", (), "int", static=False),
        Signature(style + "TypefaceSpan", "getFamily", (), "java.lang.String", static=False),
        Signature(style + "RelativeSizeSpan", "getSizeChange", (), "float", static=False),
        Signature(style + "AbsoluteSizeSpan", "getSize", (), "int", static=False),
    )
