"""Instance hooks on plugin-owned UI backed by ui.present, not native app dialogs."""


def signatures(Signature):
    # AOSP android/app/AlertDialog.java and Telegram ui/ActionBar/BottomSheet.java.
    # Inherited Dialog methods are not declarations on AlertDialog or BottomSheet.
    alert = "android.app.AlertDialog"
    sheet = "org.telegram.ui.ActionBar.BottomSheet"
    ab, sb = alert + "$Builder", sheet + "$Builder"
    text = "java.lang.CharSequence"

    def method(owner, name, parameters=(), result="void"):
        return Signature(owner, name, parameters, result, static=False)

    return (
        method(alert, "setTitle", (text,)),
        method(alert, "setMessage", (text,)),
        method(ab, "setTitle", (text,), ab),
        method(ab, "setMessage", (text,), ab),
        method(ab, "setCancelable", ("boolean",), ab),
        method(ab, "create", (), alert),
        method(ab, "show", (), alert),
        method(sheet, "setTitle", (text,)),
        method(sheet, "setTitle", (text, "boolean")),
        method(sheet, "setApplyTopPadding", ("boolean",)),
        method(sheet, "setApplyBottomPadding", ("boolean",)),
        method(sheet, "setDimBehind", ("boolean",), sheet),
        method(sheet, "setDimBehindAlpha", ("int",)),
        method(sheet, "setCanDismissWithSwipe", ("boolean",)),
        method(sheet, "setCanDismissWithTouchOutside", ("boolean",)),
        method(sheet, "setBackgroundColor", ("int",)),
        method(sheet, "show"),
        method(sheet, "dismiss"),
        method(sb, "setTitle", (text,), sb),
        method(sb, "setTitle", (text, "boolean"), sb),
        method(sb, "setApplyTopPadding", ("boolean",), sb),
        method(sb, "setApplyBottomPadding", ("boolean",), sb),
        method(sb, "setDimBehind", ("boolean",), sheet),
        method(sb, "create", (), sheet),
        method(sb, "show", (), sheet),
    )
