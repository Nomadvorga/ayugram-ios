# AyuPluginBridge Python ↔ native protocol v1

## Extensible class adapters (common bridge, first stage)

The Pillow-compatible image service and its quotas are specified in
[`protocol-images.md`](protocol-images.md); Telegram-facing operations are in
[`protocol-telegram.md`](protocol-telegram.md).

`AyuBridgeClassRegistry.standard.adding(...)` supplies explicit compiled native
classes to `AyuPluginService`/`AyuPluginNativeHost`. It cannot replace built-in
view, layout, array or proxy classes. Duplicate names, ambiguous members, reserved
reflection names, invalid constants and undeclared writable fields are rejected
when constructing the registry. No Java/JVM, private selector resolution, Java
subclassing or automatic Android API emulation is introduced.

Adapters declare constructors, static/instance methods, explicit read-only dynamic
`staticFields`, constants, readable and
writable fields, and `validateState`. Only declared members are exposed. Hidden
JSON state is not accessible through the private-field helpers. Constructors,
mutations, field writes and factory-created instances all run schema validation,
owned-reference checks and the aggregate `adapterStateBytesPerPlugin` quota
(default 1 MiB). Results additionally obey the response quota. Failed instance
calls roll back state and newly allocated handles. Adapters must be bounded,
side-effect-free synchronous transformations; irreversible app/UI effects belong
in a real application provider, not these closures.

`AyuBridgeAdapterContext` gives typed, read-only snapshots of current-owner
references. It is host-worker-only and generation-scoped; do not retain it or
start threads. Handles/callback tokens remain host-owned. Adapters cannot invent
callback tokens. Atomic classes below provide serial value operations, not plugin
thread support or a Java memory-model guarantee.

`context.callback(reference)` resolves an already registered Python callback on
the host worker and yields a revocable native sender that may be retained by a
native UI action. Sender delivery is asynchronous, generation/ownership checked,
and payload/reference quota validated before reaching the runtime. Never retain
the context itself. `provider.prepareCall` returns `AyuBridgeProviderResult` with
typed value/instance state, `commit(hostOwnedResult)` and `rollback()`: the host
validates and allocates the result before commit, and cancels prepared effects
when validation fails. Providers may not construct wire handles/callback tags.

Implemented **subsets**, not complete Java classes:

| Class | Implemented surface |
|---|---|
| Integer / Long | bounded constructor/valueOf, decimal parseInt/parseLong, toString, intValue, longValue, MIN_VALUE, MAX_VALUE, TYPE |
| Byte / Short | bounded signed 8-/16-bit constructor/valueOf, decimal parseByte/parseShort, toString, byteValue/shortValue/intValue/longValue with Java signed narrowing, MIN_VALUE, MAX_VALUE, TYPE |
| Boolean | bool/string constructor/valueOf, parseBoolean, booleanValue, TYPE |
| String | bounded empty/text/owned BMP `char[]` constructors; `length` (UTF-16 units), `isEmpty`, `toString`, UTF-16 `equals`/`compareTo`/search/prefix/suffix, Java `hashCode`, ASCII `trim`, concatenation, and bounded one-/two-index `substring`; `valueOf` accepts strings, signed integers, booleans and null only. Substring boundaries may not split a surrogate pair. Other constructors, floating-point/object formatting and String APIs reject. |
| Float | finite bounded numeric constructor, `parseFloat`, `valueOf`, `floatValue` and `TYPE`/finite range constants. NaN/infinities, hexadecimal syntax and Java-specific string formatting reject. |
| Object / CharSequence / WeakReference | `Object()` creates an opaque empty value and may use the host-wide `getClass` metadata path; identity/string methods are not emulated. `CharSequence` is a marker interface for exact bounded type checks and object-array components, not a general string API. `WeakReference` accepts null or a typed owned host reference, with `get`, `clear` and always-false `isEnqueued`; it does not retain the handle, but host values live until explicit release or generation cleanup, so Java GC and `ReferenceQueue` behavior are not provided. |
| ColorStateList | `valueOf(int)` creates an immutable single-color ARGB snapshot with `getDefaultColor`, `getColorForState(int[], int)` and `isStateful == false`. State-array constructors, stateful colors and resource/theme lookup reject. |
| SpannableString / SpannableStringBuilder / style spans | Bounded UTF-16 text snapshots with `length`, `toString`, `subSequence`, `setSpan`, `removeSpan`, `getSpanStart`/`getSpanEnd`/`getSpanFlags` and `getSpans` for Object, an exact registered class, or the bounded CharacterStyle/MetricAffectingSpan/UpdateAppearance/UpdateLayout hierarchy. The four standard inclusive/exclusive boundary constants are exposed. The builder also supports one-argument `append`, three-argument `replace` and two-index `delete`; ranges are checked and bounded, partial-overlap spans are removed on replacement, enclosing spans are expanded and following spans shifted. Value-only `StyleSpan`, `UnderlineSpan`, `StrikethroughSpan`, `TypefaceSpan`, `ForegroundColorSpan` and `BackgroundColorSpan` expose only their documented constructors/getters. `TextView.setText`/`setHint` and `TextUtils.isEmpty` accept bounded owned String/Spannable values; a `TextView` or `Button` label draws the spans of the Spannable given to `setText` (see `ui.text_layout`), every other use reads its plain text. Telegram-specific spans, layouts, measurement, Android rendering and other overloads reject. |
| ByteArrayOutputStream / Collections | Bounded in-memory byte accumulation (`write(int)`, `write(owned byte[], offset, length)`, `writeBytes(owned byte[])`, `size`, `toByteArray`, `reset`, no-op `flush`/`close`) and read-only `Collections.singletonList`. `toByteArray` returns a Python list of signed byte values, not an owned Java `byte[]`; ordinary Python lists are not accepted as Java `byte[]` arguments. File/network streams, `writeTo`, formatting and other collection factories reject. |
| URL / URLEncoder | `URL` parses bounded absolute HTTP(S) values without opening them; selected protocol/host/authority/port/path/query/ref/file getters and string forms only. User-info, other schemes and network methods reject. `URLEncoder.encode` supports bounded UTF-8 form encoding only. |
| Scanner | Bounded in-memory text only, with ASCII-whitespace tokenization, `next`/`hasNext`, line reads, booleans and signed int/long reads. Files, streams, URLs, custom regex delimiters/locales/radices, floating-point parsing and resource APIs reject. |
| ArrayList | empty/capacity/array/list constructor, size, isEmpty, clear, get, set, add, addAll, remove, contains, indexOf, toArray; Python length/indexing |
| `java.lang.reflect.Array` | Bounded one-dimensional arrays of declared primitive or registered object/interface components. `newInstance(Class, length)` creates default-valued arrays; `getLength`, `get` and `set` access owned arrays with component validation. `getBoolean`/`getByte`/`getChar`/`getShort`/`getInt`/`getLong`/`getFloat`/`getDouble` and matching `set*` methods require an exact primitive component type. Generic `get` returns the bridge's JSON primitive value rather than a boxed Java wrapper. Nested/multidimensional arrays, widening conversions, `void`, non-array targets and unregistered component classes reject. Per-plugin total limits are 65,536 elements and 1 MiB encoded array state; the normal owned-object quota also applies. |
| HashMap | empty constructor, size, isEmpty, clear, containsKey, get, put, remove; typed JSON key/value pairs |
| AtomicLong | empty/value constructor, get, set, getAndSet, incrementAndGet, compareAndSet |
| AtomicBoolean | empty/value constructor, get, set, compareAndSet |
| System | currentTimeMillis, monotonic nanoTime |
| SystemClock | `uptimeMillis()` returns a monotonic millisecond reading suitable for measuring short intervals. It is backed by the iOS process uptime clock; Android boot-time origin and deep-sleep semantics are not promised. No sleep, elapsed-realtime or other overloads are exposed. |
| Resources / Configuration | `Resources.getConfiguration()` returns an owned, read-only visible-screen snapshot; `Configuration.orientation` and `ORIENTATION_UNDEFINED`, `ORIENTATION_PORTRAIT`, `ORIENTATION_LANDSCAPE` only |
| Gravity / TextView / LinearLayout / ScrollView | `Gravity` exposes a bounded subset of left/right/start/end/center/top/bottom constants. `TextView.setGravity`/`getGravity` read and apply text alignment; `LinearLayout.setGravity`/`getGravity` read and apply child-group alignment, and `getOrientation` reads its supported horizontal/vertical value. Basic positive `LinearLayout.LayoutParams` weights divide remaining main-axis space. `FrameLayout`/`LinearLayout` `LayoutParams` carry a per-child `gravity` and the four margin fields, laid out as `ui.layout_params` in `protocol-telegram.md` describes. `ScrollView` and `HorizontalScrollView` each own one direct child in a bounded, single-axis `UIScrollView` backing and support their documented fill-viewport flags. A new `LinearLayout` is horizontal, as on Android. A child added without LayoutParams gets the ones its parent generates on Android: `MATCH_PARENT` both ways in a `FrameLayout` or scroll view, `MATCH_PARENT` by `WRAP_CONTENT` in a vertical `LinearLayout`, `WRAP_CONTENT` both ways in a horizontal `LinearLayout` or a `GridLayout` (the orientation at the time of `addView` decides); `getLayoutParams()` then returns them. While a wrapping parent is measured, a `MATCH_PARENT` child counts with its content size and is stretched to the parent's final size afterwards; a scroll view measures its child unbounded along the scroll axis. Gravity clip flags, nested scrolling and Android fling physics are unsupported; clipping is limited to the View APIs documented below. |
| GridLayout | `GridLayout(context)` with `setColumnCount`/`setRowCount` (1–64 or `UNDEFINED`), `setAlignmentMode` (`ALIGN_BOUNDS`, `ALIGN_MARGINS`) and their getters; `GridLayout.spec(int)` and `GridLayout.LayoutParams()` / `LayoutParams(rowSpec, columnSpec)` with `width`, `height`, the four margin fields and `setMargins`. Children are placed as the horizontal Android grid places cells of one row and one column: explicit cells, or the flow along the column count. Not provided: `setOrientation`, the `spec` overloads with a size, alignment or weight, `setGravity` on the parameters, default margins and baseline alignment of a row (cells sit at the top-left of their cell). |
| RelativeLayout | `RelativeLayout(context)` with `setGravity(int)` and `RelativeLayout.LayoutParams(width, height)` with `width`, `height`, the four margin fields and `setMargins`. Only children without rules are modelled, which Android anchors to the layout's top-left corner: each child stands there inside its margins, children overlap in the order they were added, and the layout's gravity moves the block of all children (with their margins) as one inside the padding, past the edges when the block is larger (`RelativeLayout.onMeasure`). A wrapping layout is as large as the block; a child added without LayoutParams wraps its content. Not provided, so a use is refused: `addRule`/`removeRule`/`getRules` and every rule constant (`CENTER_IN_PARENT`, `ALIGN_PARENT_*`, `BELOW`, `TRUE`...; no plugin of the audited set adds a rule), `alignWithParent`, `getGravity`, `setHorizontalGravity`/`setVerticalGravity`, `setIgnoreGravity` and a `gravity` field on the parameters (Android has none). |
| Button / setAllCaps | `Button(context)` is a `TextView` with the defaults of the Material light Button style: text centred, all caps, 14 point medium face, minimum 88 by 48, padding 12/10/12/10, clickable, a grey rounded background inside a 4/6 inset that darkens while pressed. Any background a plugin sets replaces the default one; the padding stays, as on Android for a drawable without padding of its own. `TextView.setAllCaps(boolean)`/`isAllCaps()` (TextView and Button) show the text in upper case of the current locale; `getText()` returns it as set. A `TextView` without a text size has 14 points. The stock ripple and elevation animation of the Android button are not reproduced. |
| StateListDrawable | `StateListDrawable()` and `addState(int[] stateSet, Drawable)` with a `ColorDrawable`, `GradientDrawable`, `ShapeDrawable` or `RippleDrawable` (at most 16 entries; a null drawable is ignored). As a view background the first entry whose spec matches the view is shown, by Android's rule (a positive state must be set, a negated one must not, an empty spec matches everything, no match draws nothing). States followed: `state_pressed` (16842919, only clickable or long-clickable enabled views), `state_enabled` (16842910), `state_selected` (16842913), `state_checked` (16842912), `state_focused` (16842908, read when the state is evaluated), `state_window_focused` (16842909, always set). The entry keeps the drawable as it was when added: a later change to that drawable, or `addState` after `setBackground`, is not followed. Other members are not provided. |
| EditTextBoldCursor | `org.telegram.ui.Components.EditTextBoldCursor(context)` is an `EditText` in every member, with Telegram's caret: a bar `setCursorWidth(float)` points wide (default 2) and `setCursorSize(int)` high (default 24), centred on the caret position, in `setCursorColor(int)` (default `0xff54a1db`, read by `getCursorColor`); `setCursorVisible(false)` hides it and keeps the colour. `setLineColors(color, active, error)` draws the line under the text across the whole view, ending 2 points above its bottom edge: 1 point of `color` (no line while `color` is 0), covered while the field is focused by 2 points of `active`, which grow from the centre in 150 ms and thin out again in 150 ms (Android grows them from the last touch); `error` is accepted and unused, since `setErrorText` is not provided. Not provided: the hint of `setHintText` with `setHintColor`, `setHeaderHintColor` and `setTransformHintToHeader`, and, as for `EditText`, multi-line input |
| AndroidUtilities.shakeView | `AndroidUtilities.shakeView(view)` swings a host view sideways as Android does: `translationX = 4x(1 - x) * sin(4 * pi * x) * 4` points for 300 ms with the default interpolator, replacing a shake already running and leaving `translationX` at 0; null is ignored. Declared only by a host that declares `AndroidUtilities`. `getTranslationX` reads 0 while the shake runs. |
| ProgressBar / CheckBox | `ProgressBar(Context)` maps the audited indeterminate subset to a native activity indicator; `ProgressBar(Context, null, 0x01010078)` maps the audited horizontal subset to a native progress view. The horizontal form supports bounded `setMax`/`getMax`, `setProgress`/`getProgress`, a single-color `ColorStateList.valueOf(int)` or null through `setProgressTintList`, and inherited visibility. The indeterminate form supports visibility only. `CheckBox(Context)` supports plain-text `setText`/`getText`, bounded `setTextSize`/`setTextColor`/`setPadding`, `setChecked`/`isChecked`, a single-color `ColorStateList.valueOf(int)` or null through `setButtonTintList`, and `setOnCheckedChangeListener` with the declared `CompoundButton.OnCheckedChangeListener` proxy. Listener delivery is asynchronous through the generation-owned callback queue. These UIKit controls do not promise Android style, drawable-state, measurement or animation parity; other constructors and overloads reject. |
| ViewConfiguration / haptics | `ViewConfiguration.get(owned Context)` returns a value adapter whose `getScaledTouchSlop()` is a fixed 8 native points; `getLongPressTimeout()` is a fixed 500 ms. These are bounded iOS-side values, not Android density, device-setting or timing parity. `View.performHapticFeedback(int)` accepts only the audited `LONG_PRESS` (0) and `CLOCK_TICK` (4) constants and queues UIKit impact/selection feedback; `true` means the request was accepted into the bounded native UI queue, not that hardware produced a sensation. Other constants, flags and overloads reject. |
| View.MeasureSpec | The static `MODE_SHIFT`, `MODE_MASK`, `UNSPECIFIED`, `EXACTLY` and `AT_MOST` constants plus `makeMeasureSpec(size, mode)`, `getMode(spec)` and `getSize(spec)` use signed 32-bit Android bit layouts. Sizes are restricted to the nonnegative 30-bit range and modes to the three standard values. This is a pure integer adapter; it does not implement `View.measure()` or Android layout traversal. |
| Color / ColorDrawable / GradientDrawable / View background | `Color` supports bounded `argb`, `rgb`, `parseColor` (Android named colors and `#RRGGBB`/`#AARRGGBB`), `HSVToColor`, `alpha`/`red`/`green`/`blue` and common color constants. `ColorDrawable` supports a bounded color-only constructor, `getColor` and `setColor`, preserving signed Java ARGB values. `GradientDrawable` supports solid rectangle/oval color, one corner radius and an optional uniform stroke. `View.setBackground` accepts an owned `ColorDrawable`, supported `GradientDrawable` or `null` and maps it to the native view. `View.getBackground` returns the live owned drawable when available, a validated ColorDrawable/GradientDrawable snapshot for a bounded background mutation, or null when absent. Gradients, per-corner radii, ripple/layer/resource/image drawables and Canvas rendering are unsupported. |
| Bundle / Intent / Uri / MotionEvent / Handler | Bounded local `Bundle` and `Intent` value containers, `Uri.parse` plus common read-only URI components, the host's synthetic `MotionEvent` value snapshot (unused by the SDK, whose Python-local `MotionEvent` overrides it; see "Touch events"), and `Handler.post`/`postDelayed` delivery through revocable callbacks. `Intent` does not launch OS activities; URI parsing does not open links or access the network; handler cancellation and Android queue/looper parity are unsupported. |
| ByteBuffer | `wrap(owned byte[])` copies at most 4,096 signed bytes into an owned cursor supporting capacity/position/limit, remaining/hasRemaining, relative and absolute byte get/put, flip/rewind/clear/mark/reset. Mutators return the same owned buffer handle. Slice/offset overloads, byte-order views, primitive reads/writes and returning a Java backing array are unsupported. |
| Rect / RectF | Bounded zero/four-coordinate constructors, mutable `left`/`top`/`right`/`bottom`, same-class `set`, `setEmpty`, `offset`, `offsetTo`, `inset`, `contains`, `intersect`, `union`, `sort`, `width`/`height`, `centerX`/`centerY`, `exactCenterX`/`exactCenterY` and `isEmpty`; `Rect` coordinates use signed 32-bit arithmetic, `RectF` values are finite bounded IEEE-754 single-precision coordinates. Cross-class conversions and Canvas/Bitmap drawing remain unsupported. |
| Paint | Bounded flags (`ANTI_ALIAS_FLAG`, `FILTER_BITMAP_FLAG`, `DITHER_FLAG`), color/alpha including `setARGB(a,r,g,b)` with 0–255 channels, stroke width/style/cap/join, text size, flag getters/setters, reset and same-class copy; `Paint.Style`, `Paint.Cap` and `Paint.Join` expose only their named enum constants. `hasGlyph(String)` follows Android's rule over CoreText's font cascade for the paint's typeface: true when the whole string is drawn as one glyph and none is missing (a character no font covers is drawn by the Last Resort font and counts as missing); an empty string, several glyphs, or more than 64 code points are false, and an unassigned pair of regional indicators is false. iOS fonts have no variation-sequence tables, so a base and selector pair counts only for `U+FE0F`/`U+FE0E` after an emoji character that CoreText then draws with a colour or a text font respectively; every other selector pair is false. A non-string argument is `INVALID_ARGUMENTS`. Otherwise this is value-state only: Canvas rendering, shaders, paths, font metrics and other Paint APIs remain unsupported. |
| Path | Bounded command values for `moveTo`, `lineTo` (including the Java implicit origin), `close`, `reset`, `rewind`, `isEmpty` and same-class copy. Coordinates are finite and bounded, with at most 1,024 commands. Canvas rendering, curves, transforms, fill types and other Path overloads remain unsupported. |
| Matrix | Bounded 3×3 single-precision affine values with identity/copy/reset, `setScale`/`setTranslate`, and two-axis `preScale`/`postScale`/`preTranslate`/`postTranslate` plus `isIdentity`. Pivot overloads, perspective helpers, array-mutating maps, Canvas integration and other Matrix APIs remain unsupported. |
| TextView / EditText / ImageView | `TextView.setTextSize(size)` (sp) and `(COMPLEX_UNIT_PX|DIP|SP|PT|IN|MM, size)` follow `TypedValue.applyDimension` in the unit model ("Units"): a pixel is a point, never divided by the screen scale, DIP is points, SP is multiplied by the Dynamic Type font scale, and the resulting size must be a finite 1-256 points. `getTextSize()` returns that size in pixels, as Android does. `TextView.setText`/`setHint` accept bounded wire strings and owned `java.lang.String`/Spannable values, flattening them to plain text without Android span rendering. `TextView`/`EditText` support `addTextChangedListener`/`removeTextChangedListener` for owned `TextWatcher` proxies (up to eight registrations per view). For each edit, all registered `beforeTextChanged` callbacks run in registration order, followed by all `onTextChanged`, then all `afterTextChanged`; delivery is asynchronous and subject to the host callback queue bound. Snapshots are bounded plain strings; edit offsets/counts use UTF-16 units and the computed changed range never splits a Unicode scalar. Text input is capped at 65,536 UTF-8 bytes. `EditText.requestFocus()` reports true only when the attached, enabled native field becomes first responder; `hasFocus()` reports native first-responder state and `clearFocus()` resigns it. `requestFocus()` on a view group (`FrameLayout`, `LinearLayout`, `ScrollView`, `HorizontalScrollView`, `GridLayout`, `RelativeLayout`) follows Android in touch mode: the container cannot take the focus itself, the first visible, enabled, attached `EditText` below it that becomes first responder makes it true, and it is false when there is none; every other view class still rejects `requestFocus`. `EditText.setSelection(int)` positions a collapsed selection at a validated UTF-16 offset in its current text; `getSelectionStart()`/`getSelectionEnd()` read the native text-field selection or return -1 when unavailable. Other selection overloads and TextView selection reject. `EditText.setTypeface` follows the supported TextView subset. `EditText.setInputType` maps plain-text, password, visible-password (`0x90`: shown, without suggestions), no-suggestions and multi-line flags and the bare `TYPE_CLASS_NUMBER` (a number pad that keeps the digits of what is typed or pasted, as `DigitsKeyListener` does); every other value raises `UNSUPPORTED_API`. Only Android's password types hide the text (`TextView.isPasswordInputType`). An `EditText` is a single-line `UITextField` until a plugin asks for more than one line: `setInputType` with `TYPE_TEXT_FLAG_MULTI_LINE`, `setSingleLine(false)`, or `setMinLines`/`setMaxLines` above 1 on a field that no input type or `setSingleLine(true)` made single-line (Android's `EditText` wraps by default; the bridge's does only from then on). It is then a text view with the same text, hint, colours, font, caret and watchers: it wraps, is as tall as its lines between `setMinLines` and `setMaxLines` (never under 36 points) and scrolls beyond the maximum. A multi-line password, making a multi-line `EditText` single-line again and `setMinLines` above 1 on a single-line field are unsupported; `setMaxLines` on a single-line field is accepted and changes nothing, as on Android. `setLetterSpacing` does not reach the multi-line editor. `EditText.setBackgroundTintList(ColorStateList)` tints Android's default background, an underline the bridge does not draw: `null` and a fully transparent `ColorStateList.valueOf` colour are accepted (no line, as on Android), a visible colour and a tint over a background the plugin set (other than a fully transparent `ColorDrawable`) are unsupported; a background set after a transparent tint is still drawn (Android would tint it away). `ImageButton` exposes this same bounded image subset and base View click behavior, but does not reproduce Android button chrome. `ImageView.ScaleType` supports `CENTER`, `FIT_XY`, `FIT_CENTER`, `CENTER_INSIDE`, `CENTER_CROP` and identity-only `MATRIX` mapped to the corresponding UIKit content mode; arbitrary image matrices are unsupported. `setColorFilter(int)`, `setColorFilter(int, PorterDuff.Mode)` and `setColorFilter(PorterDuffColorFilter)` support bounded ARGB colors with `PorterDuff.Mode.SRC_IN`; `getColorFilter` returns an owned filter snapshot or null, and `clearColorFilter` removes the tint. `setImageDrawable(null)` and `setImageResource(0)` clear an image; non-null drawables and nonzero resource IDs reject because no Android resource resolver is provided. Other Porter-Duff modes, bitmap and drawable/resource loading semantics remain unsupported. |
| TextUtils | `TextUtils.isEmpty` supports null, bounded wire strings and owned `java.lang.String`/Spannable values, inspecting only their bounded plain-text content. Other `CharSequence` implementations reject. |
| View / ViewGroup child order | `View.setContentDescription`/`getContentDescription` map bounded text to native accessibility labels; null clears the label. `isShown()` walks the native view's ancestor visibility; `isAttachedToWindow()` and the four padding getters read native view state. `getId()`/`setId(int)` preserve a signed 32-bit view ID (default `-1`); `findViewById(int)` searches the supported modeled subtree depth-first, including the receiver, and returns null when absent. `getMinimumWidth()`/`getMinimumHeight()` and their setters map to a bounded 0-100,000 native-point intrinsic-size floor; this is not Android density conversion. `setRotation(float)`/`getRotation()` apply/read a bounded degree value on the native view transform; `getScaleX()`/`getScaleY()` read the bounded view transform scale. `invalidate()` requests native redraw only; it does not provide Android Canvas drawing. `getParent()` returns an owned supported container or null when unparented; a root attached to the host mount has no modeled Android parent and rejects. `getRootView()` returns the top supported modeled view, treating a host-mounted root as its own Android root. `getTag()`/`setTag(Object)` support one bounded default tag containing null, JSON scalar values or a supported owned value/view handle; keyed tags, raw containers, proxy callbacks, reflection and class handles reject. `getChildCount()`/`getChildAt(index)` preserve bounded child order; out-of-range child lookup returns null. `getLayoutParams()` returns the owned object previously assigned or supplied to `addView` when it is still live, otherwise a new owned snapshot of the last known values; it returns null if no params are known. `setClickable(boolean)`/`isClickable()` expose the bounded clickability state; the setter gates the owned click callback, while `setOnClickListener` makes the view clickable. Touch-listener delivery is separate (see "Touch events"). `post(Runnable)` and `postDelayed(Runnable, delayMs)` enqueue bounded, one-shot callbacks and return true when accepted; delivery remains asynchronous on the plugin callback queue and is revoked on generation unload. Delays are limited to 0–60,000 ms; Android Looper affinity, cancellation and frame timing are unsupported. `requestLayout()` queues a bounded host layout invalidation. `View` and supported Frame/Linear/Scroll containers have bounded subtype checks for casts and typed arrays; `ViewParent` and `ViewGroup` accept only those three containers. `ViewGroup.addView(child)`, `(child, index)`, `(child, layoutParams)`, and `(child, index, layoutParams)` use bounded child counts and current-parent indices; `-1` means append. Removing, releasing or unmounting a child updates parent/child snapshots; `bringToFront()` moves a nested child to the end of its parent's child order. Other overloads/params reject. |
| View elevation / clipping | `setElevation(float)`/`getElevation()` map a bounded nonnegative 0–100,000 native-point value to UIKit layer z-order; Android shadow rendering and density conversion are not provided. `FrameLayout`/`LinearLayout.setClipChildren(boolean)`/`getClipChildren()` map to native child-container clipping. `ViewOutlineProvider.BACKGROUND` and null are the only accepted outline providers; `getOutlineProvider()` returns the bounded marker. `setClipToOutline(boolean)`/`getClipToOutline()` track the requested state and clip only when the background provider and a supported ColorDrawable/GradientDrawable outline exist (rect, rounded rect or oval); background-less views have no clip path. ScrollView child clipping remains controlled by its viewport. |
| View Context | View construction accepts no argument, null or an owned `android.content.Context` adapter. `getContext()` returns that retained context or null. `getResources()` forwards only a read-only `android.content.res.Resources` result from the registered Context adapter and reuses a view-owned handle; contextless views and unsupported Context adapters fail explicitly. Context and cached Resources handles cannot be released while a live view retains them. Other Android Context methods remain unsupported. |
| Class | `Class.forName(name)` returns a class handle only for exact class names already registered by this host. Metadata is limited to name/simple name/package, primitive/array/interface/enum flags and registered array component type. `getDeclaredMethod(s)` returns name-only metadata for explicitly exposed members, without signatures or invocation; inherited members and arbitrary JVM/app reflection are unsupported. |
| AndroidUtilities | `dp(float)` accepts one finite value within ±100,000, uses density 1 in native UIKit points, applies `ceil` and returns an integer; `dpf2(float)` returns the unchanged fractional value in points. Neither multiplies by the physical screen scale. `runOnUIThread(Runnable[, delayMs])` schedules a one-shot callback on the serial Python queue with an optional 0–60,000 ms delay. `addToClipboard(text)` aliases the bounded application clipboard-write route and requires the currently visible owned screen context. Cancellation and Looper/thread affinity are unsupported; Python never runs on UIKit's main thread. |
| LocaleController | `getInstance()`, `isRTL()`, `getCurrentLocale()` and `getCurrentLocaleInfo().pluralLangCode` read Telegram's current presentation-language snapshot when bound by the app, with system locale fallback; the locale-info object is immutable and exposes only that read-only field. Android per-account locale overrides and localized-resource lookup are unsupported. |
| Browser | `openUrl(context, url)` queues only absolute HTTP(S) URLs or owned `android.net.Uri` values through the currently bound Telegram navigation route; non-web schemes, other overloads and external-launch behavior reject. |

The View transform subset also supports bounded rotation X/Y, pivot X/Y and positive camera distance in addition to rotation Z, scale and translation. Pivots are local coordinates; the host preserves parent-owned frame and anchor-point layout. UIKit 3D-layer output is not Android rendering parity.

The animation subset is deliberately split from frame callbacks. `LinearInterpolator`,
`DecelerateInterpolator` and `OvershootInterpolator` expose bounded constructors and
`getInterpolation(float)` as pure value adapters. `View.animate()` returns an owned
`ViewPropertyAnimator` descriptor supporting the audited alpha/translation/scale/
rotation-Z/X/Y setters, duration/start-delay, those three interpolators, `withEndAction`,
`start` and `cancel`. UIKit performs the animation natively; Python is never called
per frame. Custom `TimeInterpolator` proxies and Android timing parity remain unsupported.
`ValueAnimator.ofFloat(float...)`/`ofInt(int...)` are Python-local (`_ayu_javalib/concurrency.py`,
need the scheduler): keyframes, `setDuration`, `setStartDelay`, `setRepeatCount`/`setRepeatMode`,
`setInterpolator` (`None` is linear), `AnimatorUpdateListener`s, `start`/`cancel`/`end` and
`getAnimatedValue` (an `int` for `ofInt`), stepped by a 16 ms `Handler` callback of the starting
thread rather than by display frames. `ObjectAnimator.ofFloat(view, name, float...)` is the same
animator calling the view's own setter after each frame for `alpha`, `translationX/Y`, `scaleX/Y`
and `rotation`; one value starts from the view's getter, read when the animation begins. Any other
property name, a setter the host does not serve, `reverse`, pause, `AnimatorListener`
(`addListener`), `AnimatorSet`, `Property` constants (`View.ALPHA`) and
`ObjectAnimator.ofInt`/`ofArgb` are not defined and refuse. `ObjectAnimator.ofPropertyValuesHolder`
takes `PropertyValuesHolder.ofFloat(name, float...)` holders of the same six properties, and
`android.view.animation.PathInterpolator(x1, y1, x2, y2)` is a Python-local cubic Bezier easing
(solved for x by bisection) that these animators accept and a host `ViewPropertyAnimator` does not. `ValueAnimator.areAnimatorsEnabled()` is
provided only as a read-only capability for plugins that gate an already-native
animation path.

Primitive descriptors: byte, short, int, long, char, boolean, float, double, void.

`ScrollView` and `HorizontalScrollView` expose single-axis `getScrollX()`/
`getScrollY()`, `scrollTo`, `scrollBy` and `smoothScrollTo`; the cross-axis
coordinate must be zero, offsets are signed 32-bit native points and clamp to
content bounds. `smoothScrollTo` uses UIKit animation without Android timing or
physics parity. Each supports `setFillViewport(boolean)`/`isFillViewport()`;
fill-viewport expands the single child to at least the available viewport extent
on the scrolling axis, accounting for child padding and margins. `ScrollView`
supports vertical scrollbar visibility, while `HorizontalScrollView` supports
horizontal scrollbar visibility. Both accept `setClipToPadding(true)` and
`setOverScrollMode(OVER_SCROLL_NEVER)`. Other overscroll modes, false
clip-to-padding, the opposite-axis scrollbar, smooth-scroll-by, flings, nested
scrolling, Android scroll callbacks and two-axis scrolling remain unsupported.
`View.setFocusable`/`isFocusable` and `setSelected`/`isSelected` preserve bounded
booleans only; UIKit first-responder behavior and Android state-list drawable
rendering are not implied.
`ViewConfiguration` and haptics use only the fixed values and two feedback
constants documented in the table; Android device configuration and haptic
hardware behavior are not emulated.
The ProgressBar and CheckBox surfaces are restricted to the constructors and
members in the table above; indeterminate progress uses a native activity indicator,
and checkbox-change callbacks remain asynchronous and generation-bound.
`View.setBackgroundDrawable` is an alias for `setBackground` and accepts only
the same owned ColorDrawable/GradientDrawable values or `null`.
Arrays support the eight non-void primitives and bounded arrays of a registered
object/interface component, with `java.lang.reflect.Array` providing the documented
one-dimensional operations. Nulls, owned references and the documented wire-string
values for `Object`/`CharSequence`/`String` components are checked; only explicitly
modeled relationships are assignable, including `EditText`/`CheckBox` to `TextView`
and `CheckBox` to `CompoundButton`, alongside the documented `View`/`ViewGroup`,
`CharSequence`/`Spanned` and span-interface relationships. Arbitrary object arrays
and general Java covariance remain unsupported. ArrayList `toArray` returns a
JSON/Python list, not a Java Object[] instance. Collection equality is typed JSON
value/reference equality, not arbitrary Java `equals`/`hashCode`; `remove(integer)`
is the index overload. Non-listed methods/overloads must fail explicitly.

Static SDK inspection now records aliased/qualified class lookups, imported SDK
symbols, missing SDK symbols and computed class-lookup locations before source
activation. This is conservative AST inventory, not full Python name/scope or
runtime compatibility analysis. `android_utils.OnClickListener` forwards through
the declared generation-owned click proxy; `get_static_private_field` exposes
only declared constants/static readers; `get_client` forwards to an owned AccountClient and
does not manufacture a Telegram provider.

The hash-pinned plugin requirements table lives in
`Resources/CommonBridge/compatibility.json` and its README. It records zero
runtime-verified plugins. Atmospheric Snow retains its exact-hash native route;
the other source routes have independent blockers. The shared service has narrow
native account, visible-screen, basic alert/bulletin, generation-bound app-lifecycle,
global account-change notification, clipboard-write and message-context-menu adapters.
See `Resources/CommonBridge/APPLICATION-BRIDGES.md` for exact supported members.
The only notification id is `activeAccountChanged`; observer proxies must be
declared `NotificationCenter$NotificationCenterDelegate` values and delivery is
asynchronous, owner/generation checked and quota-bounded. Only
`MESSAGE_CONTEXT_MENU` is wired; Android MVEL conditions and other menu types
remain unsupported. Theme control, requests/messages, method hooks, graphics
and media remain unsupported. Camera, passcode, screen-capture and destructive-message
features require real iOS adapters respecting platform and account invariants.

Regenerate the static table with `Build/audit-plugin-requirements.py`, supplying
the pinned source manifest and read-only source directory. Never commit the
reference `.plugin` files. Synthetic SDK tests may execute only test-authored
fixtures, never these supplied plugins. Swift test sources are independent of
Python/offline checks and require the authorized native test environment.

This file describes the implemented Python API contract. An adapter not explicitly implemented by the host must fail with `UNSUPPORTED_API`; registration or member lookup must never pretend success. This SDK is not a sandbox for untrusted Python. One interpreter and one native-owned serial Python queue are required; threads started by plugin code reach the host only through that queue (see Worker threads). UI effects are enqueued on main; main must never synchronously wait for Python. Native callbacks must return to the Python queue after dispatch returns, never re-enter Python inside `_ayu_host.dispatch`.

## Transport and ownership

Injected extension module: `_ayu_host.dispatch(request_json: str) -> response_json: str`. A request is at most 1,572,864 UTF-8 bytes at this entry point (the SDK and the host apply the per-operation bounds of "Limits and validation" first) and a response at most 1,048,576.

`_ayu_host.wake(plugin_id: str) -> bool` may be called on any Python thread and never blocks. It queues one entry of `service_workers(plugin_id)` on the interpreter thread, with that plugin as the trusted owner, and returns `True` when one is queued or already waiting. Wakes are coalesced to one pending entry per plugin, for at most 32 plugins; `False` means the native queue had no room. It carries no request: the entry only executes bridge calls that the plugin's own worker threads have already queued (see "Worker threads").

Request: `{"version":1,"id":"17","plugin_id":"example","operation":"settings.get","arguments":{"key":"enabled","default":false}}`.

Success: `{"version":1,"id":"17","result":false}`.

Failure: `{"version":1,"id":"17","error":{"code":"UNSUPPORTED_API","message":"Adapter is unavailable"}}`.

Response must contain exactly version/id/result or version/id/error. Unknown fields, duplicate JSON keys, mismatched IDs, nonfinite values and malformed reference tags fail. IDs are decimal strings, correlation only. Host MUST use its externally established trusted owner (native TLS), compare request plugin_id with it, and check ownership/generation on every native handle, token and callback. Request plugin_id is not authority. The host must not leak credentials into errors.

`runtime.capabilities` is requested before code execution with request plugin_id `$runtime`; the host may special-case this read-only bootstrap operation when invoked from a native load with a trusted plugin owner. All other operations require exact owner match. Alternatively return the same capability payload under the trusted owner; the Python implementation currently uses the explicit `$runtime` bootstrap ID.

Wire values: null/bool/string/signed-int64/finite-double, arrays, string-keyed objects. Native reference: `{"$handle":"opaque-id","$class":"declared.class.Name"}`. Python callback: `{"$callback":"opaque-generation-bound-id"}`. Java class reference passed as a value: `{"$java_class":"declared.class.Name"}`. Tags are created by SDK objects only. Host return references must name a declared class. Ordinary dictionaries with reserved `$` keys are rejected by the encoder. No raw pointers, native symbol names, arbitrary selectors or dlsym.

## Native-facing Python entry points (ayu_bridge module)

- `inspect_plugin_json(source, filename="plugin.plugin") -> str`: JSON object containing `metadata`, `imports`, `classes`, `requirements` (`__requirements__` split as Android does, see the metadata policy), `warnings`, `sdk_modules`, `python_stdlib_candidates`, `unsupported_imports`. `sdk_modules` lists this SDK's built-in entry modules. `python_stdlib_candidates` is only CPython's potential stdlib inventory, not evidence that an iOS build ships/supports every entry. `unsupported_imports` maps statically observed disallowed imports to explicit reasons (_thread/multiprocessing/subprocess/ctypes). Host-declared extra dependencies remain opt-in. AST only; no plugin execution and no host calls. `threading` and `concurrent` imports are accepted only when the host declares `scheduler.schedule` and `scheduler.cancel`; otherwise preflight reports them as `IMPORT` blockers and load rejects them.
- `preflight_plugin_json(source, filename="plugin.plugin") -> str`: inspection report plus `blockers` (`code`, `detail`) for missing SDK members, forbidden imports, undeclared dependencies, native classes, missing members of those classes (`MEMBER`, see "Class members"), external requirements and declared operations, and `member_accesses` (`verified`, `guarded`, `missing_accesses`, `unknown`, `unknown_java_style` counts of access sites). Uses host capabilities but never authorizes or executes the source. Computed class names add a warning and remain runtime-checked. Unbundled pip requirements and unmet Android version constraints are `REQUIREMENT` and `VERSION_POLICY` blockers decided by the metadata policy below; the application adds no version rule of its own. Empty blockers are not proof that arbitrary method calls or all stdlib candidates will work on iOS.
- `load_plugin(source, filename="plugin.plugin", expected_id=None) -> dict`: parses literals, verifies expected ID, obtains capabilities, preflights classes/imports/threading, requirements and version constraints, obtains explicit host authorization, then activates the owned host generation, compiles/executes source in a unique module, constructs exactly one BasePlugin subclass, and calls on_plugin_load. Raises BridgeError on failure and revokes partially registered work.
- `unload_plugin(plugin_id) -> bool`: calls on_plugin_unload then always atomically deactivates native scope and drops callbacks/module. on_plugin_unload may call native APIs, but cannot schedule/register new work. Old callbacks are invalid before unload code starts.
- `serialize_settings(plugin_id) -> str`: JSON array of component descriptors. Callback tags in the current generation remain live until unload (or component callbacks are replaced by a later settings serialization).
- `invoke_callback_json(text) -> str`: accepts `{"version":1,"plugin_id":"example","callback_id":"...","arguments":[...]}`. Returns JSON-encoded callback result (not an RPC response envelope). Host must authenticate owner and callback registration before entry. Inactive/unknown callbacks raise CALLBACK_EXPIRED as `DeliveryExpired`, before any plugin code runs; the native runtime answers that with error code 7 instead of the general code 2 (so does `emit_event_json` for a stale generation).
- `service_workers(plugin_id) -> bool`: the entry `_ayu_host.wake` queues. Serves the bridge calls waiting from the worker threads of an active plugin; `False` for a plugin that is not loaded and active. It runs no plugin callback and has no result for the host.
- `emit_event_json(text) -> bool`: accepts `{"version":1,"plugin_id":"example","generation":"<exact load generation>","name":"app","arguments":["RESUME"]}`. Missing/stale generations reject rather than target a newer load. Only app events START/RESUME/PAUSE/STOP are accepted. START is emitted after each successful Python activation; STOP is a background transition, not guaranteed OS termination. Hooks use registered callback IDs instead.

All entry points run on the same queue/thread. WRONG_QUEUE is raised on another thread, including a plugin worker thread. Main interpreter execution is not a security isolation boundary; this layer only scopes bridge state, references and callbacks.

Execution module identity is always the unique `_ayu_plugin_<generation>` name registered in sys.modules. The loader rewrites only the top-level literal `__name__` display-metadata assignment (including annotated/chained assignment targets) to `__ayu_display_name__` in the in-memory AST. Parsed metadata and BasePlugin.name retain the original human-readable title. At runtime `__name__` means Python module identity, not display title; this preserves decorators such as dataclass with forward annotations. No sys.modules alias is registered by display title, so two plugins may share a title safely. Subsequent dynamic mutation of runtime __name__ is unsupported and load-rejected when detected.

## Bootstrap, lifecycle, settings and state

| Operation | Arguments | Result |
|---|---|---|
| runtime.capabilities | `{}` | Object `{operations:[str], classes:[str], modules:[str], proxy_interfaces:{className:[methodName]}}` with the optional key `members` (the class member table, see "Class members" below) and no other key; names are explicit supported classes/import dependencies, not arbitrary prefixes |
| plugin.authorize | `{metadata:object, imports:[str], classes:[str], requirements:[str], version_policy:{app_version:str, sdk_version:str}}` | literal `true` only on approval, otherwise error. `classes` holds host-declared classes only. `requirements` holds pip requirements still to be installed; the SDK rejects a load before authorization when any remain, so it is empty, and the host rejects a nonempty list. `version_policy` names the emulated Android versions the SDK evaluated the metadata constraints against; a host without its own `plugin.authorize` provider rejects version-constrained metadata that arrives without it |
| plugin.activate | `{metadata:object, generation:str}` | null on success; native establishes generation before lifecycle registrations |
| plugin.deactivate | `{generation:str}` | null; atomic cleanup barrier: cancel all jobs; unregister hooks, menus, proxies/UI listeners; revoke all handles and callbacks for this owner/generation. Must work even after a failed load before activate |
| settings.get | `{key:str, default:JSON}` | stored value or default; always owner-scoped |
| settings.set | `{key:str, value:JSON, reload_settings:bool}` | null |
| settings.all | `{}` | ordinary JSON dictionary of this owner's settings |
| settings.replace | `{values:object,reload_settings:bool}` | null; validate all keys/values and encoded namespace quota before one owner-scoped write; `{}` clears it |
| state.get | `{key:str, default:JSON}` | transient state value or default, owner-scoped |
| state.set | `{key:str, value:JSON}` | null |
| log.write | `{level:str,message:str}` | null |

Persistent settings belong to plugin ID, transient native state/handles/jobs belong to plugin ID AND generation. Host handles storage type and size limits. Successful writes with `reload_settings=true` enqueue an owner/generation-tagged main-thread notification; settings screens coalesce refreshes and reject stale generations. Metadata literals are parsed without exec. Importing `_thread` is load-rejected; `threading` is served by the worker-thread model below.

## Plugin metadata policy: versions and requirements

Both rules are pure Python in `_ayu_policy.py`, run on parsed metadata literals in preflight and again in `load_plugin` before `plugin.authorize`, and follow exteraGram b4d852f (`PythonPluginsEngine.validatePluginFromFile`, `AppUtils.compareVersions`, `extera_utils.metadata_parser`, `pip/PipController`). Nothing is evaluated by executing plugin code.

Versions. The bridge emulates plugin SDK `1.4.6.5` and exteraGram `13.2.2` (`SDK_VERSION`, `APP_VERSION`). `__min_version__ = "X"` means `app_version >= X` and is ignored when `__app_version__` is present. `__app_version__` and `__sdk_version__` must be `<operator><version>` with operator `>=`, `<=`, `==`, `>` or `<`; the version is trimmed, split on `.`, and compared component by component as signed 32-bit integers with missing components equal to 0 (`1.4` equals `1.4.0.0`, `12.10.06` equals `12.10.6`). Comparison stops at the first differing component, so later components are not validated. A constant is read as `str(value)` and a list as its constants joined by commas. A missing operator, an unparsable reached component, a multi-line value, or a non-constant shape (tuple, dict, nested list) is an invalid constraint. Each unmet or invalid constraint is one `VERSION_POLICY` blocker whose detail states the constraint and the emulated version; `load_plugin` raises `LOAD_REJECTED` with the same text.

Requirements. `__requirements__` is one comma-separated string or a list of constants; a list is joined with commas and split again, and a comma followed by `<`, `>`, `=`, `!`, `~` or `(` continues a version specifier instead of separating. Any other shape, or more than 256 entries, is `LOAD_REJECTED`. Each entry's distribution name is taken as Android's pip controller does (environment marker after `;`, extras and parentheses removed, leading `[A-Za-z0-9_.-]+`, lowercased, runs of `-_.` collapsed to `-`). Nothing is ever installed. A requirement is satisfied only when its distribution is listed in `BUNDLED_DISTRIBUTIONS` and every module it maps to is importable (an SDK module, a module in `capabilities.modules`, or a stdlib name): `requests` (the bundled subset below, when the host declares it) and PyPI backports of stdlib modules (`argparse`, `asyncio`, `contextvars`, `dataclasses`, `enum34`, `ipaddress`, `pathlib`, `statistics`, `typing`). Version specifiers of a bundled distribution are not evaluated, as Android does not evaluate them for its preinstalled packages. A distribution in `PINNED_DISTRIBUTIONS` (the pure-Python packages the app build unpacks from `third-party/ayu-python/packages.lock.json`, see `docs/plugins-python-dependencies.md`) is satisfied only when the host declares its modules and its one pinned version meets every specifier, compared as `PipController.checkVersionSatisfies` does (`==`, `!=` with `.*` wildcards, `>=`, `<=`, `>`, `<`, `~=`, `===`); specifiers of the pinned distributions Android preinstalls (`beautifulsoup4`, `packaging`, `pyyaml`) are not evaluated. Every other requirement is a `REQUIREMENT` blocker whose detail is the normalized distribution name, with a note when the host does not declare the bundled module, when the pinned version does not meet the specifier, or when the package is preinstalled by Android exteraGram only (`debugpy`, `lxml`, `pillow`).

## Scheduling and callbacks

`scheduler.schedule`: `{queue:str,delay_ms:number,callback:{$callback:str}}` → nonempty opaque token string. Queue `main` means schedule a callback back onto the Python serial queue after main scheduling/host prerequisites, NOT execute Python code on main. UI calls made by that callback go to main asynchronously. Other conventional queue names are pluginsQueue/globalQueue/stageQueue/cacheClearQueue/searchQueue/phoneBookQueue/themeQueue/externalNetworkQueue. Host must reject unsupported queues, not run a Python callback on an arbitrary thread. Jobs are one-shot; a callback cannot fire synchronously inside schedule. `scheduler.cancel`: `{token:str}` → null; cancellation must prevent callback entry if it has not begun.

`hooks.register`: `{kind:str,...config}` → opaque token string. Kinds used by SDK: `send_message`, `request` (name,priority), `java_method` (method native ref, before/after callback tags,priority), `java_all_methods` / `java_all_constructors` (class native value, optional name, before/after tags,priority). Unsupported hook kind/target must error before registering. Hook callback receives host-adapted JSON arguments/native refs. `hooks.unregister`: `{token:str}` → null.

`menus.register`: `{type:str,text:str,on_click:callback,...config}` → opaque token.
Only `MESSAGE_CONTEXT_MENU` is wired to the chat message context menu. Supported
optional fields are `item_id` (string), `icon` (one of the native mapped icon
names), `priority` (signed 32-bit integer), and `condition` (Python callback).
`subtext`, `on_long_click`, MVEL condition strings, and other menu types reject
explicitly. A condition and click callback receive one object containing exact
signed-Int64 `account`, `dialog_id`, and `message_id` values; no Java message or
fragment object is constructed. The native provider retains no adapter context,
rechecks callback generation and current chat before dispatch, bounds
registrations/evaluations, and revokes items on unregister or deactivate.
`menus.unregister`: `{token:str}` → null.

Tokens cannot be shared across owners. Host must not invoke retained callback IDs after cancel/deactivate. Python also checks generation and drops one-shot callbacks on invocation.

### Delivery queue

Every host-to-Python delivery (`invoke_callback_json`, `emit_event_json`) passes one bounded queue in front of the interpreter (`Integration/AyuPluginDeliveryQueue.swift`). Nothing waits on main and nothing polls: a delivery is offered to the interpreter when it arrives, when an earlier one completes, and when the runtime reports room after refusing one.

- **Order.** Deliveries of one plugin reach Python in the order their producer handed them over. Plugins take turns, one delivery each. At most 16 deliveries (2 MiB of JSON, or one larger delivery alone) are on the interpreter queue at a time, which leaves its other 48 job slots to load, unload, preflight and settings calls. A delivery the interpreter queue refuses is not an outcome: it keeps its place and is offered again.
- **Bounds per plugin.** 1024 pending deliveries without a producer quota, 256 with one, 8 MiB of pending JSON (24 MiB over all plugins), 6,000,000 bytes for one delivery. A quota-backed delivery of at most 1024 bytes is bounded by its count alone.
- **Unload.** Deliveries still pending for a plugin are discarded when it is unloaded or its load fails; a cancelled timer and a delivery of a revoked generation are discarded when their turn comes. One that is already on the interpreter queue is answered by the interpreter (`CALLBACK_EXPIRED` once the generation is gone).
- **Expiry is not a failure.** A delivery whose callback the plugin released while it waited (a cancelled timer, `Handler.removeCallbacks`, a removed listener), or whose generation was unloaded, runs nothing and is reported nowhere, wherever it was waiting: Android's rule that a cancelled task which has not started never runs. Only an exception from the handler itself marks the plugin's record ("Ошибка обработчика Python").

What happens when a plugin's queue has no room depends on the producer:

| Delivery | Bounded by | No room |
|---|---|---|
| `telegram.request` callback | 64 requests in flight per generation, so a slot always exists | exactly once regardless: when the response bytes do not fit, `(null, error)` with code -1 and text `CALLBACK_QUEUE_FULL` is delivered in its place |
| `scheduler.schedule` timer (`run_on_queue`, `run_on_ui_thread`, `Handler.post*`, `View.post*`, the worker pump) | 128 timers per plugin that are scheduled or have fired but are not yet handed to the interpreter. The slot and the callback id are returned at that hand-over, before the callback runs, so a callback that schedules itself again (the periodic pattern) needs one slot and all 128 can be periodic; at most 16 more are between hand-over and run | never dropped: the 129th `scheduler.schedule` fails with `resource_limit` at the call. `scheduler.cancel` also cancels a timer that fired and has not run, without an error, until the callback starts |
| Lifecycle event (START, RESUME, PAUSE, STOP) | application transitions | queued in order with the quota-backed deliveries; never coalesced |
| Awaited callback: hook answer, menu condition and click, send hook, settings sub-page | the caller | fails at once; the caller continues as for a failed callback (hook strategy 0, hidden menu item, an error in the manager) |
| Listener and notification callbacks (click, text watcher, dialog button, observer), settings `on_change`/`on_click`/`on_long_click` | nothing | discarded; the plugin's record in the manager states that its callback queue overflowed |
| Subscribed event stream (account events: new message, deletion, file loaded) | nothing: the listener class | as a listener: the event is discarded, never reordered or merged, and the record states the overflow |
| One-shot result of a flow the plugin started (activity result, picker) | one result per started flow, so a slot always exists | exactly once regardless: the small substitute is delivered when the result does not fit |

The native host bounds its own hand-over to this queue at 128 callbacks per plugin; a listener callback past that bound, or one larger than 262,144 bytes of arguments, is reported and flagged the same way. Timers and request callbacks are not subject to it. One producer delivers a value that a later delivery supersedes, and only it is coalesced: touch MOVE events (see "Touch events"); settings reloads are a native notification, and a generation has at most one pump timer.

### Touch events

A view with an `OnTouchListener` delivers `onTouch(view, event)` for every phase of the first finger on it. In callback arguments the event is the reserved value `{"$motion_event": {action, x, y, raw_x, raw_y, time, down_time, tool}}`, which only the host produces (a plugin-supplied one is `invalid_arguments`, an incomplete one a protocol error); the SDK decodes it into the Python-local `android.view.MotionEvent`, so reading it costs no host call. `x`/`y` are relative to the listening view and `raw_x`/`raw_y` to the screen, both in the unit of `View.getX` and `getLocationOnScreen` (density 1, unrounded), so `getRawX() - location[0]` is `getX()`; `time` and `down_time` are milliseconds of the uptime clock (`SystemClock.uptimeMillis()`); `tool` is `MotionEvent.TOOL_TYPE_*`. There is one pointer (index 0, id 0) and no history.

DOWN, UP and CANCEL are always delivered, in order. Of MOVE at most one is with the plugin and one waits: a newer position replaces the waiting one (Android batches the samples between two frames into one event as well), and a waiting MOVE is delivered before the UP or CANCEL that ends the gesture. A slow listener therefore loses positions, never order, and cannot build a queue. The listener's boolean result is not awaited (main never waits for Python): every phase is delivered whatever `onTouch` returned for DOWN, and a parent's listener also hears touches of its children.

Ancestor scroll views of a listening view stop delaying content touches, so the view gets its DOWN at once and a scroll may take the gesture afterwards (CANCEL), as on Android. `ViewParent.requestDisallowInterceptTouchEvent(true)` (the five container classes) takes every enabled pan recognizer of the view, its own scrolling and all its ancestors (a scroll view, a sheet or page swipe, the back swipe) out of the touches that are down; they return with the next gesture, which is when Android clears the flag. `false` asks for nothing, so interception cannot be re-allowed within the same gesture.

`View.getLocationOnScreen(int[])`/`getLocationInWindow(int[])` given a Python list answer with the filled array and the SDK stores it into the list (Chaquopy's `copy_output_args`); a tuple is accepted and left alone; a Java `int[]` is filled in place.

A host method that the published member table lists as a method (and not also as a field) is invoked without a preceding `java.member`, one host call instead of two.

A new producer picks one of these classes and does not queue on its own:

- **A stream the plugin subscribed to**, with no bound on how many events the application produces: `AyuBridgeNativeCallback.send(_:)` on the subscription's callback. Events arrive in the order they were sent. The bounds are those of a listener: 128 at the host hand-over, 1024 pending, 262,144 bytes of arguments per event. Past them the event is dropped and the overflow is stated on the plugin's record, so a subscriber sees a gap, never a reordering. A producer that can emit more than 128 events for one plugin in one burst sends them as one event carrying the batch (as Android's `messagesDeleted` carries a list of ids). It must not use the quota-backed call: it holds no quota.
- **One result for something the plugin started**, where the host bounds how many are outstanding (a request in flight, a started activity or picker): `send(_:orOnOverflow:)` with a substitute of at most 1024 encoded bytes that tells the plugin the result was lost, then `release()` for a one-shot callback. It is delivered exactly once.
- **A call whose answer the host needs** (a hook, a condition): `AyuPluginRuntimeRelay.invoke`, which fails at once when there is no room.

## Java facade

`jclass(name)` performs an exact Python-side lookup in capabilities.classes and returns a class facade, or else the Python-local class of that name (below); it does NOT call `java.class` or load a JVM class. Native reflection objects are ordinary owned references returned by supported methods such as getClass/getDeclaredMethod. Arbitrary reflection targets remain unsupported.

Target formats: static class target `{"class_name":"android.view.View"}` or owned object reference `{"$handle":"...","$class":"..."}`. A Java class used in an argument is the separate `$java_class` tag.

| Operation | Exact arguments | Result |
|---|---|---|
| java.member | `{target:target,name:str}` | `{kind:"method"}`, `{kind:"field",value:wireValue}`, or `{kind:"class",class_name:str}`. Missing/unsupported member → error `UNSUPPORTED_API`, never guessed as a method; the SDK raises it as `MissingMember`, an `UnsupportedAPI` that is also an `AttributeError`, so `hasattr` and a `getattr` default see the member as absent |
| java.construct | `{class_name:str,args:[wireValue],kwargs:object}` | owned native reference; adapter may reject overload/kwargs |
| java.invoke | `{target:target,name:str,args:[wireValue],kwargs:object}` | wireValue; supported explicit methods only |
| java.set_field | `{target:target,name:str,value:wireValue}` | null; readonly/unsupported field → error |
| java.length | `{target:objectRef}` | nonnegative int |
| java.get_item | `{target:objectRef,index:int}` | wireValue |
| java.set_item | `{target:objectRef,index:int,value:wireValue}` | null |
| java.array | `{component:str,values:[wireValue]}` | owned array reference with declared class; component is primitive name or declared Java class |
| java.cast | `{class_name:str,value:wireValue}` | type-checked native reference/value; incompatible type → error |
| java.proxy | `{interfaces:[str],callbacks:{methodName:callbackTag}}` | owned listener reference. Interfaces/method names must come from capabilities.proxy_interfaces |
| java.get_private_field | `{target:objectRef,name:str}` | wireValue, explicitly adapted fields only |
| java.set_private_field | `{target:objectRef,name:str,value:wireValue}` | null, explicitly adapted fields only |

`org.telegram.*`, `android.*`, and `java.*` package imports are provided only if a declared class exists below the package; class access still requires exact registration. Nested classes are returned via `java.member` kind=class, e.g. View.OnClickListener. Native import namespaces may be cached by Python, but class/handle lookup always uses current owner. `jint/jlong/jfloat/jdouble/jboolean/jbyte/jshort/jchar` validate/coerce primitive Python values; arrays are host-owned, not placeholder Python lists. dynamic_proxy only supports explicitly declared interfaces and verifies all required methods when exporting the listener.

A proxy of a host interface with one method, and every SDK delegate of `client_utils` (`RequestCallback` and its siblings), can be called like a function, as Chaquopy lets Python call an object of a functional interface: the call runs the interface's method. Plugins rely on it when they hand `send_request` a `RequestCallback`. A proxy of a Python-local interface is not callable this way.

### Python-local Java classes

`_ayu_javalib` holds Java classes implemented in Python. `PROVIDER_MODULES` is a fixed tuple of sibling module names; a listed module that is not bundled is skipped, and providers are imported on the first class lookup, never at SDK import. A provider defines `CLASSES: dict[str, type]` keyed by the fully qualified Java name, with `$` for a nested class, which must also be the attribute of its outer class. A provider that breaks these rules, or declares a name another provider declares, raises `ProviderError` on first use.

A class may set `__ayu_requires__ = ("operation.name", ...)`. It is usable only when `capabilities.operations` contains every listed operation; otherwise it stays a `CLASS` blocker and `jclass` raises `UNSUPPORTED_API` naming the missing operation. The SDK derives `capabilities["local_classes"]` from the validated host answer as the usable local names minus `capabilities.classes`: a class the host declares wins, and the host never sees or declares local classes. The one exception is a local class that sets `__ayu_overrides_host__ = True` in its own body: it replaces the host adapter of the same name (used where the adapter implements less than the local class), stays in `local_classes`, and is not submitted to `plugin.authorize`. `plugin.authorize` receives host classes only.

Local names count as declared classes in preflight, in `load_plugin`, and in the native importer, whose package roots are `android`, `androidx`, `org`, `java`, `javax`, `com`, `dalvik`, `kotlin` and `de` (`java` itself stays the SDK module). `runtime.jclass`, `from <package> import Name`, `java.jclass` and `hook_utils.find_class` return the Python class itself. `from java.lang import X` is a class reference, not a member of the SDK module `java`.

Import shapes follow Chaquopy. Its import hook serves `from <package> import <Class>` only, so an import whose module path names a declared class (`import android.graphics.PorterDuff`, `from android.graphics.PorterDuff import Mode`) raises `ModuleNotFoundError` in the native importer, as it raises ImportError on Android; nested classes are reached as attributes of the outer class or with `$` in `jclass`. Preflight reports such an import as `IMPORT` (`<name> (a Java class is not an importable module)`) and `load_plugin` rejects it, unless every occurrence sits in the body of a `try` whose first matching handler (bare, `ImportError`, `ModuleNotFoundError`, `Exception` or `BaseException`) does not re-raise: then the handler runs exactly as on Android and nothing is blocked. The inspection report lists the Java imports outside such a handler in `unguarded_native_imports` (`modules`, `symbols`). `java.chaquopy` is an SDK module with the public surface of `java` (Chaquopy keeps `jclass`, `dynamic_proxy`, `cast` and `jarray` there). Chaquopy functions that need a JVM or DEX (`static_proxy`, `constructor`, `method`, `Override`, `add_class_loader`, `remove_class_loader`, `get_class_loaders`, `unload_class_loader`, `unload_classes`, `set_import_enabled`, `detach`) are not SDK members: importing them is an `SDK_MEMBER` blocker and reading them raises `UNSUPPORTED_API`.

A local object never becomes a host handle. The encoder sends `value.to_bridge()` when the class defines it and otherwise raises `UNSUPPORTED_API`; a local class object passed as a value is refused the same way rather than being registered as a callback. `java.cast` to a local class is an `isinstance` check, `java.jarray` of a local component is a fixed-length Python list, and `dynamic_proxy` over local interfaces yields a plain Python base class; host-declared and local interfaces cannot be mixed in one proxy.

Overriding classes. The host still declares an overridden name, so its own instances keep working: a reference the host returns for that name decodes to an ordinary owned reference served by the Swift adapter, `java.cast(LocalClass, hostObject)` is forwarded to the host's `java.cast`, and the local class object itself (not a subclass) is sent as `{"$java_class": name}`. Local instances cross only as `to_bridge()` data. The overridden adapters are pure statics or value data that no host member takes or returns: `java.lang.Integer`/`Long`/`Short`/`Byte`/`Boolean`/`Float`/`System`, `java.lang.ref.WeakReference`, `java.util.ArrayList`/`HashMap`/`Collections`, `java.util.concurrent.atomic.AtomicLong`/`AtomicBoolean`, `java.net.URL`/`URLEncoder`, `android.graphics.Color`/`Rect`/`RectF`/`Matrix`, `android.os.Bundle`/`SystemClock`/`Handler` and `android.text.InputType`. Names tied to host UI, host-returned objects, proxy interfaces, type-check families or host-owned arrays (`java.lang.String`, `Object`, `Class`, `CharSequence`, `Runnable`, the Spannable/span classes, `TextUtils`, `Typeface`, enums such as `PorterDuff$Mode`, `Locale`, `ByteBuffer`, `ByteArrayOutputStream`, ...) stay host-first.

SDK-served host members. A provider may define `HOST_MEMBERS = {host class name: {member: value}}` for members of a host class that are pure data, yield a Python-local object, or are composed over members the host answers. `Runtime.member` answers them without calling `java.member`: a constant is returned as is, a function is the method, a `HostField(getter)` is a read-only field computed on each read, and a function marked `with_receiver` (as every `HostField` getter) receives the host object or class facade it was read on. `returns(cls)` declares the class a function always returns, for static preflight. A member the host's own table lists for that kind of target (`methods`/`fields` on an object, `static_methods`/`static_fields` on the class) stays the host's, so an adapter that starts to implement a member takes it over. The SDK also answers two members of a host class itself: a nested class `Outer.Inner` whose `Outer$Inner` is a usable Python-local class the host does not declare (`Paint.Align`, `GradientDrawable.Orientation`; such an enum has no wire form and an adapter given one fails with `UNSUPPORTED_API`), and `Class.getClass()` on the class facade (Chaquopy's `Class.class`), which is the host's `java.lang.Class.forName(name)`.

Served today: `android.content.Context` gets the Android `*_SERVICE` name constants and `getSystemService(name)`, which returns the local `ClipboardManager` for `"clipboard"` when that class is usable, the local `android.view.inputmethod.InputMethodManager` for `"input_method"`, and raises `UNSUPPORTED_API` for every other service. On iOS the keyboard is up exactly while a field has the focus, so `InputMethodManager.showSoftInput(view, flags)` only answers whether the view has it (Android answers `false` for a view that is not focused too) and its other members (`hideSoftInputFromWindow`, `restartInput`, `toggleSoftInput`) are not defined. Preflight reports a request for any other service it can read from the source (a literal name or a `*_SERVICE` constant) as `sdk.unprovided_member (getSystemService(<name>))`, because plugins commonly wrap the request in `try/except` and would otherwise load without their feature; `MODE_PRIVATE`/`MODE_MULTI_PROCESS`/`MODE_APPEND`; `getPackageName()` (`com.exteragram.messenger`, the application the bridge emulates, as `ApplicationLoader.getApplicationId()`); `getApplicationContext()` (the context itself); `getClassLoader()` (the local `ClassLoader`, whose `loadClass` resolves names through the class registry and throws `ClassNotFoundException` otherwise; it cannot be passed to the host); and the directories below as local `java.io.File`. `android.net.Uri.fromFile(file)` is the host's `Uri.parse` of the encoded `file://` URI. `AndroidUtilities.density` is the host's `dpf2(1)` (Android defines `dpf2(v)` as `density * v`), `AndroidUtilities.displaySize` is the local `Point` of the window as `Display.getSize` fills it and `Resources.getDisplayMetrics()` is the local `DisplayMetrics` (both need `window.metrics`; see "Units"), `UserConfig.clientUserId` is `getClientUserId()`, and `AndroidUtilities.TYPEFACE_*`, `UserConfig.MAX_ACCOUNT_COUNT`, the `MessagesController` masks and filter flags, and the `Intent`, `View`, `MotionEvent`, `HapticFeedbackConstants`, `Gravity`, `ValueAnimator`, `GradientDrawable` and `Paint` constants in `android_content.py`/`android_graphics.py` are Android's values; a constant says nothing about whether an adapter accepts it. `java.nio.ByteBuffer.allocate`/`allocateDirect` return the Python-local buffer (a buffer the plugin allocates is its own memory and cannot be passed to a host member), while `wrap` stays the host's.

Also served on host classes. `Resources.getIdentifier(name, defType, defPackage)` (needs `resources.resolve`): the symbolic resource id `R.<type>.<name>` for a name the host's resource table maps, and `0` for every other name, type or package (only the application's own package has resources here), as Android answers `0` for a resource the application lacks; a `package:type/name` name overrides the defaults and a numeric name answers that number. The id is accepted wherever `R.drawable.<name>` is (`ImageView.setImageResource`...). `Context.isFinishing()` and `isDestroyed()` answer `false`: the application's single activity lives as long as the process that runs plugins. `ClipboardManager.getPrimaryClip()`/`getText()` read the pasteboard's text through `client.call` `read_clipboard {peek:false}` → `{text:string|null}` (a pasteboard without text is no clip; more than 262,144 bytes is `resource_limit`; a visible screen is required, as for writes), and `hasPrimaryClip()`/`hasText()`/`getPrimaryClipDescription()` only ask `{peek:true}` → `{text:bool}`, which does not read the content: iOS shows its paste notice or asks the user only when a plugin really reads. Clipboard listeners and `clearPrimaryClip` stay refused. `Class.getConstructor()`/`getDeclaredConstructor()` of a Python-local class return its no-argument `java.lang.reflect.Constructor` (`newInstance()` builds the object; a class that cannot be built without arguments throws `NoSuchMethodException`); a constructor lookup with parameter types is refused, because one Python `__init__` stands for all Java overloads.

Context storage. Every directory is created on demand in the application container and shared by all plugins: `getFilesDir()` and `ApplicationLoader.getFilesDirFixed()` are `Library/Application Support/AyuPluginFiles` (so the plugins directory is its `plugins` child, as on Android), `getCacheDir()` is `Library/Caches/AyuPluginFiles`, `getExternalFilesDir(type)`/`getExternalCacheDir()` are the `external[/type]` children of those two (iOS has no shared storage; `AndroidUtilities.getCacheDir()` is the external cache directory, as Android prefers), `getCodeCacheDir()` is `code_cache` in the cache directory and `getDir(name, MODE_PRIVATE)` is `app_<name>` in the files directory. `getSharedPreferences(name, mode)` returns the local `SharedPreferences` of the calling plugin: one JSON file per name in `shared_prefs/<plugin id>/` of the files directory (at most 1 MiB), never another plugin's file and never the application's, whose own names (`mainconfig`, `userconfing`, `plugin_settings`, ...) raise `UNSUPPORTED_API`. It is not stored through `settings.*`, which is the plugin's settings map (`settings.all` would list it and `settings.replace` would erase it). Values keep their Java type (a getter of another type throws `ClassCastException`), `commit` applies a `clear` first as Android does and returns whether the file was written, `apply` writes before it returns, and listeners are held weakly and called inside `commit`/`apply`, a clear first as a `null` key.

### Class members

`runtime.capabilities` may carry `members`, the table of what each host class provides:

```
"members": {"version": 1, "classes": {"<class name>": {
    "constructor": bool,            // java.construct can succeed for some arguments
    "methods": [str],               // instance methods java.member answers on an object
    "fields": [str],                // readable instance fields
    "writable_fields": [str],       // subset of fields that java.set_field accepts
    "static_methods": [str],        // methods java.member answers on the class target
    "static_fields": [str],         // constants and static fields
    "results": {member: className}  // members whose value or call result is always an instance of that host class, or null
}}}
```

Every key of an entry is required. A class name must be in `classes`; a class without an entry has unknown members. Member names are ASCII identifiers of at most 128 bytes that do not start with `_`, unique within a list; a list holds at most 2,048 names and the table at most 4,096 classes. A `results` key names a member of the entry and its value a class of `classes`. Nested classes are not listed: `Outer.Inner` is a static member of `Outer` exactly when `Outer$Inner` is in `classes`. The SDK rejects a malformed table as `PROTOCOL_ERROR`, ignores a table whose `version` is greater than 1 as a whole, and stores a valid one as `capabilities["members"]` (the `classes` object). A host that sends no `members` key keeps the earlier behaviour: its classes' members are unknown and nothing is blocked for them.

The Swift host builds the table from the registry that serves `java.member`, `java.construct` and `java.set_field` (`AyuPluginNativeHost.classMembers`), so a listed name is one the host answers and an unlisted one is `UNSUPPORTED_API`. It omits the whole table when the names would take more than half of the response quota. `results` comes from `AyuBridgeClassAdapter.results`, an optional declaration the registry validates and the host enforces on every call (another result is `INVALID_ADAPTER`); adapters that declare none publish `{}`. A listed method can still reject an overload or raise for its arguments: the table says a member exists, not that every call succeeds.

Python-local classes need no table. `_ayu_members` reads them from the class objects and the provider sources: the public names of the class, its bases and its metaclass; the instance fields its methods assign (`self.name = ...`, `self.__dict__["name"] = ...`), `__slots__`, and the schema fields of a generated TL class. A member whose definition can only raise is not provided, whatever `hasattr` says: a function whose every path ends in `raise` (unless what it raises is a Java exception class, which is the member's Java behaviour), a descriptor whose `__get__` only raises, and an `__init__` of that kind (no constructor). A class whose `__getattr__` can return, or that fills `__dict__` from data, has unknown members beyond the ones found. A provider whose source cannot be read has unknown members.

Static receiver inference (`_ayu_inspection.member_inventory`) decides, from the AST alone, which class a member access is on. A receiver is resolved when it is: a class bound by `from <java.package> import Class`, `java.jclass("...")` or `hook_utils.find_class("...")` with a literal name; a nested class (`Outer.Inner`); an instance constructed from a resolved class (`Class(...)`); a name, or an attribute of the plugin class's own `self`, whose every binding in its scope yields that one class (`None` assignments aside); a constant of a local class that is itself a local class or instance; and a call or field whose result class is declared: by `results` for a host class, by a Python-local definition all of whose `return`s construct one class or return `self`, or by a `client_utils` controller getter. Parameters, loop and `with` targets, results of any other call, names bound to two classes, an attribute also assigned through another receiver, and classes without a table are unknown receivers: they are counted in `member_accesses.unknown` (`unknown_java_style` counts the camelCase and CONSTANT_CASE names among them) and never produce a blocker. Accesses on classes the host does not declare are left to the `CLASS` blocker.

A member the host adapter lacks but the Python-local class of the same name provides, when that class overrides the adapter and is unusable only because the host does not declare one of its operations (`MessagesController.getInputPeer` without `telegram.peer`), is an `OPERATION` blocker with the detail `<operation> (<class>.<member>)`, not a `MEMBER` one. Any other resolved access to a member that neither the host table nor the local class provides is a `MEMBER` blocker with the detail `<class>.<member>`, `<class>.<member> (write)` for an assignment the class does not accept, or `<class>.<init>` for a class that cannot be constructed; each detail is reported once per source. A probe is not a blocker and is counted in `member_accesses.guarded`: the member name is tested with `hasattr(x, "name")` or `getattr(x, "name", default)` in the same function, or the access is in the body of a `try` whose first matching handler names `AttributeError` and does not re-raise. A blanket `except Exception` or bare `except` is not a probe, because the code behind it would silently never run. `MEMBER` is a preflight blocker only; `load_plugin` does not repeat it and the call itself raises.

The curated list `_ayu_operations.UNPROVIDED_MEMBERS` (reserved operation `sdk.unprovided_member`) stays as the net under unknown receivers: a listed name blocks only when the source uses it on at least one receiver inspection could not resolve. Package preflight (`preflight_package_json`) does not run the member check.

Reflection. `java_reflect` gives `java.lang.Class` its member lookups (`getDeclaredField(s)`, `getField(s)`, `getDeclaredMethod(s)`, `getMethod(s)`) over a model of each class: for a Python-local class the public members of its table above (`to_bridge` excluded), for a host class the names of its published member entry plus its `HOST_MEMBERS`; a host class without an entry has no model and the lookup raises `UNSUPPORTED_API`. A found member is a local `java.lang.reflect.Field` or `Method` that reads, writes or calls the member by name (`Field.get/set`, the typed getters, `Method.invoke`, `setAccessible`, `getDeclaringClass`, `getModifiers`); every modelled member counts as public, `Method.invoke` wraps a Java throwable of the method in `InvocationTargetException`, parameter types select by their count only, and `getParameterTypes`/`getReturnType` exist only where the SDK function declares `__ayu_java_signature__`. A name the model lacks throws `NoSuchFieldException(name)` or `NoSuchMethodException("<class>.<name> [<types>]")`, as Android words them. The lookups are served on the local `Class` mirror (`LocalClass.getClass()`, a primitive's mirror has no members), on a host class facade and on the host's own class object (told from an instance by its `isPrimitive` member); a lookup the host's table lists (`getDeclaredMethod(s)`) stays the host's, and a local class is not its own `Class` object, as in Chaquopy. `Class.forName(name[, initialize, loader])` on the host's `java.lang.Class` returns the local mirror for a usable Python-local class and the host's object otherwise, and throws `ClassNotFoundException` for a name neither knows. Preflight types `getClass()` of a resolved class or instance, then checks a lookup whose name is a string literal against the same model: a member the model lacks is `MEMBER <class>.<name>`. A lookup on a resolved class with any other name, on a class without a model, or on an unresolved receiver keeps the curated `getDeclaredField` blocker (`_ayu_operations.MODELLED_MEMBERS` names the curated members that are provided for modelled classes only).

Constructors. A Python-local class whose constructor refuses some argument values declares `__ayu_constructs__(arguments)` (a static method taking the call's positional arguments where the source spells them as literals, `...` elsewhere); preflight reports a construction it answers false for as `MEMBER <class>.<init>` (`AlertDialog(context, 3)`). A local method may declare its result class with `returns(cls)` when its body does not make it evident (`AlertDialog.Builder.create`).

## Object lifetimes (`objects.sync`)

A Java object lives while anything refers to it, and the plugin's Python reference is one such owner among others. The host keeps every object of a plugin generation in one table; an object stays in it while it is **reachable** from one of these, through the handles in object state (a view's parent and children, its `Context`, its background drawable, its text watchers, its animator, its tag, the listener in a `setOn...Listener` slot, the items of an array or list):

- an object the plugin's Python side **holds**: a facade (`RemoteObject`) of it is alive;
- a view the host shows: a mounted root, the decor view, an overlay of the window service, the content of a dialog, alert or bottom sheet from `ui.present` until it has left the screen (with its dialog reference, which `onClick(dialog, which)` is called with);
- an object named by a callback that waits for the plugin, until that delivery has ended;
- the result of an operation that handed it to an adapter or the provider together with a callback, while that callback is registered.

Everything else is freed at the next collection: views leave main in one hop, and the callback ids only freed objects owned are forgotten. A plugin that keeps one cell of a closed editor keeps the whole tree (a view refers to its parent), as on Android.

**Held.** The host marks an object held when an answer names it (the SDK always decodes an answer). It does not for a callback argument, because a delivery can be dropped; the SDK reports a facade it made from one (`retained`) before the delivery ends. There is one facade per handle and generation: `is`, `==`, `hash` and dictionary keys hold while the plugin keeps it, and a facade made again for an object the host still has (`getParent()`, `getChildAt()`, the view given to `onClick`) carries the same handle, so it equals and hashes like the one that was dropped. A method read from an object (`view.setText`) keeps the object.

`objects.sync {retained?: [handle], released?: [handle], mode?: "note"|"collect"|"trial"}` → `{forgotten: [callback id], more: bool, objects: int, views: int, callbacks: int, pressure: bool, graph}`. `released` are handles whose facade is gone, `retained` handles Python took from a callback; a handle the host does not know is ignored. `note` (the default) lets the host collect when enough was dropped since its last collection (64 handles or a quarter of what that left); `collect` collects now. `forgotten` are callback ids that left the registry since the last answer, at most 2,048 per answer (`more` says the rest waits). `pressure` is true when objects, views or callbacks are halfway from what the last complete collection left to their limit.

The SDK (`_ayu_lifetimes`) never talks to the host from a finalizer: a weak reference callback, which may run inside any allocation and on any thread, only appends to a list. Dropped handles are sent in one `objects.sync` before a later request once 64 wait (or 256 references and callbacks were made since the host was last asked), never from inside a request being built; a request names its objects until it is sent. Nothing is sent for a generation that was unloaded.

**Callbacks.** An id is registered while its owner can call it. Object-owned ids are a listener proxy's methods (`java.proxy`) and a function passed directly to a `setOn...Listener` slot; setting the slot again or to null returns the previous listener to the plugin alone. Such an id also stays while a timer will call it (`View.post`, `Handler.post`: the `Runnable` itself may be dropped), a delivery of it waits, an animation it ends is running (`withEndAction`: for the animation's duration and delay plus five seconds, since a cancelled animation never ends), or an adapter resolved it and has neither scheduled nor released it (an observer registered with the application). Ids the provider resolved from a plain function (alert buttons, hooks, menus, requests) are not object-owned and stay until the provider releases them or the plugin unloads, as before; the buttons of a custom-view dialog and the callbacks of a sheet are released one second after it left the screen. When the host forgets an id, the SDK forgets the function, but only one it registered itself for a function it was handed (`encode` of a callable, a `dynamic_proxy` method): a reference SDK code made with `runtime.callback` can be sent again and stays.

**Collection across both sides** (`mode: "trial"`). A listener usually refers to its view (`self.button`, a closure over the cell): the function keeps the Python reference that keeps the view that owns the function, and the registry keeps the function. Neither side can see alone that nothing else leads there. In `trial` mode the host collects and then describes the objects that only Python keeps alive and that lead to object-owned callbacks no host-kept object names: `graph` is `[[handle or null, [index of a node it refers to...], [callback id...]]...]`, the handle given for objects Python holds. The SDK builds one list per node (the functions of its callbacks and the lists of the nodes it refers to), hangs it on the facade of that handle, takes those functions out of its registry, runs Python's collector and puts back what survived. A function is then alive exactly while a live facade leads to its owner, which is Android's rule. What died is reported with `mode: "collect"`. The SDK does this when an answer says `pressure`, when the application leaves the foreground (`PAUSE`, `STOP`), when its own registry is full, and when a request fails with `RESOURCE_LIMIT` and exactly the message `Remote object quota exceeded` or `Callback registry quota exceeded`: it collects and repeats that request once, so a plugin sees the error only when what is alive exceeds the limit. Interpreter time spent collecting is not charged to the plugin's execution budget.

Limits (`AyuPluginBridgeLimits`): 8,192 objects, of them 2,048 views, 1,024 direct children of one view group, 2,048 registered callbacks; 128 callbacks handed over and not finished and 128 pending timers as before. They count what is alive. `java.release` still frees one object at once and keeps its own refusals. Behaviour a plugin can observe: an object it dropped and nothing else holds is gone (a handle kept as a string is not a reference); a `weakref` to a facade dies with the facade although the host object may live on; `host.metrics` also answers `views`, `callbacks` and `held`.

Not covered: callbacks of application alerts, bulletins, hooks and menus (released by the provider or at unload); images, players, sound pools, tone generators and web views have their own quotas and `release` members; a host object referred to only from the state of the application's provider is kept alive only through the callback rule above.

## Higher-level helpers

Typed Telegram operations (`telegram.*`, `menus.add`, `plugins.*`, `ui.layout_params`), the TL wire form and the reserved operation names are specified in `protocol-telegram.md`; the host declares none of them yet. `inspect_plugin_json` adds `sdk_requirements`, the host operations behind every SDK entry point the source references, and `preflight_plugin_json` reports each one the host does not declare as an `OPERATION` blocker whose detail is `<operation> (<SDK symbol or method()>)`.

`client.call`: `{name:str,args:[wireValue],kwargs:object}` → wireValue. Implemented Python entry helpers: get_last_fragment, get_messages_controller, get_user_config, get_connections_manager, get_send_messages_helper, get_media_data_controller, get_notification_center, get_account_instance, get_selected_account, send_message, edit_message, send_request, copy_to_clipboard (the route used by `android_utils.copy_to_clipboard`). Native host must explicitly implement each name, preserve account/reply/topic/schedule context and error otherwise. AccountClient adds account to kwargs; no plugin-global mutable current account is stored by the SDK.

`ui.present`: `{kind:"alert"|"bulletin"|"sheet",config:object}` → owned native UI reference or null for a fire-and-forget bulletin (a sheet is specified under "Bottom sheets and number pickers"). Alert config contains builder setters including on_click callback tags; fluent setters are local descriptor construction, show performs presentation. Only supported options may be accepted by host. Components: `{type:"Header"|"Divider"|"Text"|"Input"|"Switch"|"Selector",...config}` with callbacks encoded as `$callback` values. Host renders native rows, validates setting keys and dispatches changes/clicks through registered callbacks; a long press on a row of a settings screen runs its `on_long_click` (argument null, as `on_click`), and a row without one ignores the gesture.

## Speech (`speech.*`)

Backs `android.speech.tts.TextToSpeech` (`Python/_ayu_javalib/android_speech.py`), which exists only on a host that
declares all four operations and `scheduler.schedule`. The host keeps one synthesizer per plugin; unloading the
plugin stops it and drops its queue.

| Operation | Arguments | Result |
|---|---|---|
| `speech.speak` | `{text:string, flush:bool, language:string\|null, rate:number, pitch:number}` | `null` once the utterance is queued. `text` is at most 4,000 UTF-16 units (longer is `invalid_arguments`). `flush` stops what the plugin is saying and drops its queue first (`QUEUE_FLUSH`); otherwise the utterance is appended (`QUEUE_ADD`). `language` is a tag `speech.language` accepted, or `null` for the voice of the device language; a tag whose voice is gone is spoken in the device voice. `rate` and `pitch` are Android's factors (1 is normal, positive and finite); the host maps them onto what its synthesizer can do and clamps the rest. A text of white space only says nothing and still flushes. At most 32 utterances of a plugin wait at once (`resource_limit`); a flush starts over |
| `speech.stop` | `{}` | `null`; stops the plugin's speech and drops its queue |
| `speech.language` | `{language:string}` (`ll` or `ll-CC` in ASCII letters and digits, `_` read as `-`, at most 35 bytes; anything else is `invalid_arguments`, so the SDK answers `LANG_NOT_SUPPORTED` for such a locale itself) | 1 when a voice exists for that language and country (`LANG_COUNTRY_AVAILABLE`), 0 when one exists for the language only (`LANG_AVAILABLE`), -2 when none does (`LANG_NOT_SUPPORTED`) |
| `speech.speaking` | `{}` | whether the plugin's synthesizer is speaking or has queued utterances |

The SDK models the rest as Android does: the engine binds after the constructor returns and `onInit(SUCCESS)` then
runs through the main queue; before that and after `shutdown` every call answers `ERROR` without a host call.
Deviations: one engine (the engine package of the constructor is ignored), `Bundle` parameters of `speak` are
ignored, and utterance progress listeners, earcons, `synthesizeToFile` and voice objects are not implemented.

The iOS host (`Integration/AyuPluginSpeech.swift`) uses one `AVSpeechSynthesizer` per plugin on the application's
audio session, as the app's own Speak action does. Calls only validate and record on the host worker; the
synthesizer is driven on main after the call returned, and `speech.speaking` counts the utterances that were
accepted and have not ended, so it is true from the moment `speech.speak` returns. Languages are matched against
the installed voices by language and region (`iw`, `in` and `ji` are read as `he`, `id` and `yi`); without a voice
for the country the system chooses among the voices of the language. Rate: a factor up to 1 scales
`AVSpeechUtteranceDefaultSpeechRate`, and 1 to 2 is spread linearly up to `AVSpeechUtteranceMaximumSpeechRate`,
which is an approximation: the synthesizer documents no speed for its scale. Pitch is clamped to 0.5–2.

## Media player (`media.player.*`)

Backs `android.media.MediaPlayer` (`Python/_ayu_javalib/android_media.py`), which exists only on a host that
declares all seven operations. A player is named by `player`, an integer from 1 to 2,147,483,647 the SDK chooses
per plugin generation; the host holds at most 8 loaded players per plugin (`resource_limit`) and unloading the
plugin stops and frees them all. Sound only: there is no surface.

| Operation | Arguments | Result |
|---|---|---|
| `media.player.prepare` | `{player:int, source:string, wait:bool, serial:int, events:$callback, looping:bool, left:number, right:number}` | Loads `source`: an absolute path of an existing file or an `http://`/`https://` URL, at most 8,192 UTF-8 bytes. `wait:true` is for a file only (a URL is `invalid_arguments`): the host reads it before answering `{duration:int}` in milliseconds, or fails with `invalid_arguments` when it is not audio the system can play. `wait:false` answers `{duration:null}` at once and reports later through `events`. A `player` that is already loaded is replaced. `serial` (1 to 2,147,483,647) is returned in every event of this load; `looping`, `left` and `right` (0...1) are as in `media.player.configure` |
| `media.player.start` | `{player:int}` | `null`; plays, or plays on after a pause. At the end of the sound it plays again from the beginning. Before an asynchronous load is ready it plays as soon as it is |
| `media.player.pause` | `{player:int}` | `null` |
| `media.player.seek` | `{player:int, position:int}` | `null`; `position` in milliseconds from 0, bounded by the duration |
| `media.player.configure` | `{player:int, looping:bool, left:number, right:number}` | `null`. A looping player starts over at the end instead of reporting `completed`. The host plays at the louder of the two volumes: it has no channel balance |
| `media.player.position` | `{player:int}` | The position in milliseconds as the host last knew it, advanced by the time played since; 0 until the load is ready |
| `media.player.release` | `{player:int}` | `null`; stops and frees the player. A `player` that is not loaded is not an error |

Every operation but `prepare` and `release` fails with `invalid_state` for a `player` that is not loaded.
Events are the arguments of the `events` callback, in order, through the delivery queue:
`["prepared", serial, duration]` once an asynchronous load can play (`duration` in milliseconds, -1 for a live
stream), `["completed", serial]` when a player that is not looping reaches the end, and
`["error", serial, what, extra]` with Android's codes when loading or playing fails (`what` 1; `extra` -1004 for an
input or network failure, -1010 for a format the system cannot play, -110 for a timeout, 0 otherwise). After
`error` the host has freed the player.

The SDK owns Android's state machine: which calls a state allows (`IllegalStateException` otherwise), `isPlaying`,
the duration, the listeners, and that an error nobody handled ends in `onCompletion`. It ignores events whose
`serial` is not the current load's, so a late event of a stopped or reset player changes nothing.
`setDataSource` takes a path or `(Context, Uri)`: a missing file is an `IOException` as on Android; `content:`,
`rtsp:` and other schemes are `UNSUPPORTED_API`. Deviations: `prepare()` of a network source is `UNSUPPORTED_API`
(Android blocks the calling thread; here that is the queue of every plugin), so a stream needs `prepareAsync()`;
`setAudioAttributes` and `setAudioStreamType` are kept but do not route the sound; formats are the system's (no
Ogg); `MediaPlayer.create` takes a `Uri` only. Surfaces and displays, buffering, info and seek-complete listeners,
playback parameters, audio sessions, wake modes and `setNextMediaPlayer` are not implemented and stay preflight
blockers.

The iOS host (`Integration/AyuPluginMediaPlayer.swift`) plays each player with an `AVPlayer`. Calls only validate
and record on the host worker and the player is driven on main after the call returned; `wait:true` reads the
file's length on the worker with `AVAudioFile`. `media.player.position` is answered from what the player last
reported (twice a second, and at every pause, seek and stall) advanced by the clock while it plays, so it never
waits for main. Sound goes to the application's audio session: while the app itself plays or records nothing (an
ambient session) the session is switched to a mixing playback one, so a plugin's sound ignores the silent switch
as Android's media stream ignores the ringer mode; during a call or a recording the app's session is left alone.
Not verified on a device: the silent switch, playback in the background, and how the app's own players and calls
interrupt a plugin's sound.

## Sound pool (`media.pool.*`)

Backs `android.media.SoundPool` (`Python/_ayu_javalib/android_media.py`), which exists only on a host that declares
all six operations: short sounds decoded into memory and played at once, several at a time. A pool is named by
`pool`, a sound by `sound` and one playing of a sound (a stream) by `stream`, integers from 1 to 2,147,483,647 the
SDK chooses and never reuses within a pool. The host opens a pool at its first `load`. Per plugin it holds at most
4 pools, 256 sounds per pool and 64 MiB of decoded samples (`resource_limit`); unloading the plugin silences and
frees them all.

| Operation | Arguments | Result |
|---|---|---|
| `media.pool.load` | `{pool:int, sound:int, path:string, streams:int}` | `null` once the sound is decoded and can play. `path` is the absolute path of an existing file, at most 8,192 UTF-8 bytes, with mono or stereo audio the system can decode (`invalid_arguments` otherwise). `streams` (1 to 32) is how many sounds the pool plays at once and is the same in every `load` of a pool. As on Android only the first 1 MiB of 16-bit samples is kept (about 12 s of 44.1 kHz mono) |
| `media.pool.play` | `{pool:int, sound:int, stream:int, left:number, right:number, priority:int, loop:int, rate:number}` | `true` when the sound started as `stream`. `false`, playing nothing, for a sound that is not loaded, and when every stream is taken by a sound of a higher `priority`; otherwise a pool that is full stops its stream of the lowest priority, the oldest among equals, for the new one. `left` and `right` are 0...1, `rate` is 0.5...2 and changes the pitch with the speed, `loop` is how many more times the sound is repeated (0 to 255, -1 for ever) |
| `media.pool.stream` | `{pool:int, stream:int\|null, action:string}` | `null`. `action` is `pause`, `resume` or `stop`. With `stream:null`, `pause` pauses every stream that plays and `resume` plays on only those (Android's `autoPause` and `autoResume`); `stop` needs a stream |
| `media.pool.configure` | `{pool:int, stream:int, left:number\|null, right:number\|null, rate:number\|null, priority:int\|null}` | `null`; `null` leaves a setting as it is, and the two volumes are given together |
| `media.pool.unload` | `{pool:int, sound:int}` | Whether the sound was loaded. Its memory is freed when the streams that play it end |
| `media.pool.release` | `{pool:int}` | `null`; stops and frees the pool. A `pool` that is not open is not an error |

A stream that ended, was stopped or never existed is not an error in `stream` and `configure`: nothing happens, as
on Android. The SDK clamps what Android clamps (volumes, the rate, the stream count of the deprecated constructor),
answers 0 for a missing file or an unloaded sound without asking the host, and keeps the id of a file the host
could not decode, which then never plays. Deviations: a sound is ready when `load` returns (Android decodes in the
background and `play` answers 0 until then); only `load(String, int)` exists, so resources, assets and file
descriptors are `UNSUPPORTED_API`; a `loop` above 255 is `UNSUPPORTED_API`; the audio attributes and the stream
type are kept but do not route the sound; `setLoop` and `setOnLoadCompleteListener` are not defined and stay
preflight blockers.

The iOS host (`Integration/AyuPluginSoundPool.swift`) decodes with `AVAudioFile` on the host worker and allots the
streams there, so `play` answers without waiting for the audio. Each pool has one `AVAudioEngine` on a queue of its
own, with a player and a varispeed unit per stream; the two volumes become a volume (the louder) and a balance. The
engine starts at the first sound and pauses 3 s after the last one, so a silent pool does not keep the output open.
When the output changes (headphones, a call) every stream of the pool ends. The audio session is handled as for
the media player. Not verified on a device: the latency of the first sound after a pause, the silent switch, and
interruptions.

## Tones (`media.tone.*`)

Backs `android.media.ToneGenerator` (`Python/_ayu_javalib/android_tone.py`), which exists only on a host that
declares all three operations. A generator is a number the SDK chooses, from 1; it plays one tone at a time, and
a new tone replaces the one it plays. At most 8 generators per plugin hold a voice (`resource_limit`); unloading
the plugin stops its tones.

| Operation | Arguments | Result |
|---|---|---|
| `media.tone.start` | `{generator:int, tone:int, volume:int, duration:int}` | `true`; the tone starts after the call returned. `tone` is an Android tone type of the table below (any other is `unsupported_api`), `volume` Android's -1000 to 1000 scale, `duration` -1 for no limit or milliseconds from 0 |
| `media.tone.stop` | `{generator:int}` | `null`; the generator's tone stops at once. Nothing playing is not an error |
| `media.tone.release` | `{generator:int}` | `null`; stops the tone and gives the voice back |

The tones are those of Android's generator (`ToneGenerator::sToneDescriptors`): sine waves that share a level of
0.9 of full scale, each tone segment dying away linearly over the 20 ms after its end.

| Tone type | Sound |
|---|---|
| 0 to 15, `TONE_DTMF_0` to `TONE_DTMF_9`, `S` (`*`), `P` (`#`), `A` to `D` | the key's pair of 697, 770, 852 or 941 Hz with 1209, 1336, 1477 or 1633 Hz, until stopped or for `duration` |
| 24 `TONE_PROP_BEEP` | 400 Hz with 1200 Hz, 40 ms |
| 25 `TONE_PROP_ACK` | 1200 Hz, 100 ms on and 100 ms off, twice |
| 26 `TONE_PROP_NACK` | 300 Hz with 400 Hz and 500 Hz, 400 ms |
| 27 `TONE_PROP_PROMPT` | 400 Hz with 1200 Hz, 200 ms |
| 28 `TONE_PROP_BEEP2` | two beeps of 24, 200 ms apart |

A tone that ends by definition is never made longer by `duration`, only cut. The volume is Android's
(`AudioSystem::linearToLog`): 100 is the full level, every step below it half a decibel less (60 is a tenth), 0
is silence, above 100 changes nothing.

The SDK keeps Android's object: `ToneGenerator(streamType, volume)` throws `RuntimeException` for a stream
Android does not have, `startTone(toneType[, durationMs])` answers false for a type past Android's last one and
true otherwise, and every call after `release()` but `release()` throws `RuntimeException`. Not provided: the
supervisory tones (`TONE_SUP_*`, which Android picks by the SIM's country) and the CDMA tones, whose constants
are not defined and stay preflight blockers (a number of theirs given to `startTone` is `UnsupportedAPI`), and
`getAudioSessionId`. Every stream type plays on the one output iOS has, at the system's volume.

The iOS host (`Integration/AyuPluginToneGenerator.swift`) renders a tone to samples on the host worker (a tone
without an end is one second, looped) and plays them on one `AVAudioEngine` for all plugins, a player per
generator, on the application's audio session as the sound pools do; the output closes 3 seconds after the last
tone. Not verified on a device: the sound itself, the latency of the first tone, the silent switch.

## Media description (`media.describe`)

Backs `android.media.MediaExtractor` (`Python/_ayu_javalib/android_media.py`), which exists only on a host that
declares the operation, and the MPEG-4 side of `android.media.MediaMetadataRetriever`. The host reads the file
when it is asked and keeps nothing, so there is nothing to free at unload.

| Operation | Arguments | Result |
|---|---|---|
| `media.describe` | `{path:string}` | `{tracks:[track]}`: the tracks of the file in file order, 1 to 64 of them (`resource_limit` above that). `path` is the absolute path of an existing regular file, at most 8,192 UTF-8 bytes; a file the system cannot read as media is `invalid_arguments` |

A `track` has exactly these fields; a field the system does not state is `null`, never a guess:

| Field | Value |
|---|---|
| `id` | The track's number in its file, an integer from 0 |
| `codec` | The four printable ASCII characters that name the coding (`avc1`, `hvc1`, `aac `, `.mp3`, `lpcm`), or `null` |
| `duration` | Microseconds, an integer from 0 |
| `language` | The language as the file states it (`eng`, `und`), or `null` |
| `bitrate` | Bits per second averaged over the track, an integer from 1, or `null` |
| `width`, `height` | The coded picture of a video track in pixels, before the rotation is applied, or `null` |
| `rotation` | The clockwise quarter turn a video track is displayed with: 0, 90, 180 or 270; `null` for a track without a picture |
| `frame_rate` | Frames per second averaged over a video track, a number above 0, or `null` |
| `sample_rate`, `channels` | Of a sound track: hertz and the channel count, integers from 1, or `null` |

The SDK decides what Android would answer. It first reads the kind of the file from its first bytes: the
`ftyp` family (mp4, m4a, mov, 3gp), WAV, MP3, ADTS AAC and FLAC are asked of the host; HEIF images, Ogg,
Matroska/WebM, AMR, MPEG transport and program streams and MIDI, which Android's extractors read and the
system's reader does not, are `UNSUPPORTED_API`; anything else fails as on Android without a host call.
`codec` becomes Android's MIME type (`avc1` is `video/avc`, `hvc1`/`hev1` `video/hevc`, the AAC family
`audio/mp4a-latm`, `.mp3` `audio/mpeg`, `lpcm` `audio/raw`, ...); a track whose coding has no Android name is
left out, as Android's MPEG-4 extractor leaves out a track it cannot name, so the track count and indices are
those of the named tracks.

`MediaExtractor`: `setDataSource(String path)` (a path or a `file://` URL; other URLs, `Uri`s and file
descriptors are `UNSUPPORTED_API`), `getTrackCount`, `getTrackFormat`, `release`. A missing file, a file no
extractor takes, a file the host cannot read and a second source are Android's
`IOException("Failed to instantiate extractor.")`. Samples are not read: `selectTrack`, `unselectTrack`,
`readSampleData`, `advance`, `seekTo` and the `getSample*` members are not defined and stay preflight blockers.

`MediaFormat` holds typed values under Android's key names. A track's format has `mime` (String), `durationUs`
(Long), and where the host states them `track-id` (Integer, MPEG-4 family only), `language` (String),
`bitrate` (Integer), `width`/`height` (Integer), `rotation-degrees` (Integer, only when it is not 0, as on
Android), `frame-rate` (Integer: whole frames per second, rounded as Android's MPEG-4 extractor rounds),
`sample-rate` and `channel-count` (Integer). Every other key Android may give (`profile`, `level`,
`max-input-size`, `color-*`, `csd-*`, `channel-mask`, `pcm-encoding`, ...) is absent: `containsKey` is false,
`getString` answers null and a number getter throws `NullPointerException`, as for any missing key. A getter of
another type than the value's is a `ClassCastException`. `bitrate` is the measured average, where Android
gives the one the file declares; the system does not measure it outside the MPEG-4 family. Byte buffers and
features are not implemented and stay preflight blockers.

`MediaMetadataRetriever.setDataSource` of an `ftyp` file asks the host (a file it cannot read is Android's
`RuntimeException`; a host without the operation is `UNSUPPORTED_API`) and answers with Android's rules and
formats: `METADATA_KEY_DURATION` is the longest named track in milliseconds, rounded; `NUM_TRACKS` the named
tracks; `MIMETYPE` `video/mp4` with a video track, else `audio/mp4`; `HAS_AUDIO`/`HAS_VIDEO` `"yes"` or null;
`VIDEO_WIDTH`, `VIDEO_HEIGHT` and `VIDEO_ROTATION` (`"0"` when upright) of the first video track, null without
one; `BITRATE` the stated rate of a file that is one sound track, else the file's size over its duration;
`SAMPLERATE` of the first sound track. The SDK reads three things from the file's boxes itself, as Android's
extractor does: `DATE` from the movie header's creation time (`yyyyMMdd'T'HHmmss.000'Z'`, UTC; an unset time is
1904), `LOCATION` from the `©xyz` user-data box, and `TITLE`, `ARTIST`, `ALBUM`, `ALBUMARTIST`, `GENRE` and the
embedded picture from the iTunes items (`moov/udta/meta/ilst`); `COMPOSER` is null, as Android maps no box to
it. Not answered and `UNSUPPORTED_API`: tags of a file with 3GPP user-data tags, `BITS_PER_SAMPLE` of
uncompressed or lossless sound, and every key without a constant here (author, writer, year, capture frame
rate, frame count, colour). Frames are not extracted.

The iOS host (`Integration/AyuPluginMediaExtractor.swift`) reads the tracks with `AVURLAsset` on the host
worker: the media subtype of the first format description, the track's time range, language code, estimated
data rate, coded dimensions, preferred transform (the four quarter-turn matrices Android recognizes; any other
counts as upright there too), nominal frame rate and the sample rate and channels of the stream description.
AVFoundation tells the kind of a file from its name alone, and the application's media store names files
without an extension, so a file whose name does not say what its first bytes say is read through a temporary
symbolic link with the right extension, removed before the call returns. Not verified on a device: that link
inside the application's container, files recorded by Android phones, and how long a very large file takes to
open.

## Notifications (`notifications.*`)

Backs `android.app.NotificationManager`, `NotificationChannel`, `Notification` and its `Builder`,
`androidx.core.app.NotificationCompat` and its `Builder`, and `android.app.PendingIntent`
(`Python/_ayu_javalib/android_notifications.py`), which exist only on a host that declares all four operations, and
`Context.getSystemService("notification")`, which preflight reports as an `OPERATION` blocker without them. A
notification is a local notification of `UNUserNotificationCenter`, delivered at once.

| Operation | Arguments | Result |
|---|---|---|
| `notifications.enabled` | `{}` | `bool`: whether the user lets the application show notifications (`areNotificationsEnabled()`) |
| `notifications.post` | `{id:int, tag:string\|null, title:string, text:string, subtitle:string\|null, group:string\|null, sound:bool}` | `null`; shows the notification, in place of the calling plugin's notification with the same tag and id. A plugin has at most 50 shown at a time (`MAX_PACKAGE_NOTIFICATIONS`, what Android gives a package): a new one beyond that is dropped and logged, as on Android, and there is room again once the user dismisses one. `id` is a 32-bit int; a text has at most 1,024 characters (where Android cuts it), a tag or group at most 256. `group` is the thread the system stacks it in; without one a plugin's notifications share a thread |
| `notifications.cancel` | `{id:int, tag:string\|null}` | `null`; removes that notification of the calling plugin. One that is not shown is not an error |
| `notifications.cancel_all` | `{}` | `null`; removes every notification the calling plugin posted |

`notify` answers nothing on Android, and nothing here: when the user does not allow the application's
notifications the post is dropped, and `areNotificationsEnabled()` is how a plugin learns it. The bridge never
asks for the permission; the application does. As on Android a posted notification outlives the plugin: unloading
or disabling a plugin removes nothing, and after a restart the same plugin can still cancel by tag and id.
The notification carries `userInfo["ayuPluginNotification"]` = the plugin id, so that the application's
notification delegate can tell it from a Telegram one.

The SDK owns Android's rules, those of Android 8 and later (`Build.VERSION.SDK_INT` is 36): a notification whose
channel does not exist or has `IMPORTANCE_NONE` is dropped, and so is one without a small icon (Android logs
"Not posting notification without small icon"; it may still play its sound there, which is not reproduced); the
system keeps its own copy of a channel, so `getNotificationChannel` answers a copy, creating a channel that exists
changes its name and description and can only lower its importance, and channels are kept in the plugin's storage
(`notification_channels/<plugin id>/channels.json`), where a later run finds them; the channel decides the sound (importance default or
higher, a channel sound that was not set to `None`, and no `setSilent(True)`), while the builder's priority,
defaults, sound, vibration and lights are accepted and ignored as Android ignores them. The title and text are
those of `BigTextStyle` when it has them, else the content title and text; the sub text (or the style's summary)
is the subtitle. `PendingIntent.getActivity` throws `IllegalArgumentException` without exactly one of
`FLAG_IMMUTABLE` and `FLAG_MUTABLE`, as it does for an application that targets Android 12, and answers `None`
with `FLAG_NO_CREATE` when no equal one exists. `Context.getApplicationInfo()` is a local `ApplicationInfo`
(`icon`, `packageName`, `processName`, `targetSdkVersion`, `flags`).

Deviations. Channels, ids and the limit of 50 are the plugin's own (on Android all plugins share the
application's). Android's limit on how fast a package posts (about five a second) is not applied. iOS shows the
application's icon and the delivery time: which small icon, the colour, category, visibility, ticker and `setWhen`
are accepted and not shown.
A tap always opens the application and removes the notification, so the only `PendingIntent` is `getActivity` with
the launch intent of the application (any other intent raises `UNSUPPORTED_API`), a notification without a content
intent opens the application too, and `setAutoCancel(False)` keeps nothing. Not provided: large icons, actions,
progress, ongoing notifications, other styles, `getActiveNotifications`, `getBroadcast`/`getService`, delivery at a
later time. A plugin's own timer runs only while the application runs: iOS suspends the application in the
background, so a notification such a timer posts appears when the application runs again. The application's
notification delegate (`TelegramUI/Sources/AppDelegate.swift`) recognises `userInfo["ayuPluginNotification"]`:
`willPresent` answers `[.banner, .list, .sound]`, so a notification posted while the application is open is shown
as Android shows it, and `didReceive` does nothing more than the system did by opening the application.

`UserConfig.saveConfig(withFile)` returns without writing: Android stores the account's configuration in its
preferences there, while this application stores the account as it changes and a plugin can write no field of a
`UserConfig`. A change a plugin made to a `TLRPC.User` or `UserFull` it was given is a change to its own copy and
is not saved by this, where Android's object is the client's own.

## Haptics (`haptics.*`)

Backs `android.os.Vibrator` and `android.os.VibrationEffect` (`Python/_ayu_javalib/android_os.py`), which exist
only on a host that declares all four operations, and `Context.getSystemService("vibrator")`, which preflight
reports as an `OPERATION` blocker without them. As on Android one vibration plays at a time: a new one, of any
plugin, replaces it. Unloading a plugin stops the vibration it started.

| Operation | Arguments | Result |
|---|---|---|
| `haptics.capabilities` | `{}` | `{vibrator:bool, amplitude:bool}`: whether this device plays vibrations of a chosen length, and of a chosen strength |
| `haptics.vibrate` | `{timings:[int], amplitudes:[int], repeat:int}` | `null`; plays the steps in order. The two arrays have the same length, 1 to 128. A timing is 0 to 30,000 milliseconds (a step of 0 is skipped; at least one is above 0); an amplitude is 0 for a pause or 1 to 255 for the strength. `repeat` is -1 to play once or 0 to start over from the first step until `haptics.cancel` |
| `haptics.effect` | `{effect:int}` | `null`; plays Android's predefined effect: 0 click, 1 double click, 2 tick, 5 heavy click |
| `haptics.cancel` | `{}` | `null`; stops the vibration the calling plugin started. Nothing playing is not an error |

On a device without haptics `vibrate` and `effect` answer `null` and play nothing, as Android's vibrator does on
a device without one; `haptics.capabilities` is how a plugin learns it (`hasVibrator`). A vibration the system
declines to play (the application is in the background, the engine was interrupted) is not an error either.

The SDK owns Android's effects and checks. `Vibrator.vibrate(long)` is one step at the default strength,
`vibrate(long[] pattern, int repeat)` and `VibrationEffect.createWaveform(timings, repeat)` alternate pause and
default strength starting with a pause, `createOneShot` and `createWaveform(timings, amplitudes, repeat)` carry
their amplitudes, and `createPredefined` is `haptics.effect`. The exceptions are Android's:
`IllegalArgumentException` from the `create` methods, `ArrayIndexOutOfBoundsException` for a `repeat` outside
the pattern, and the two deprecated `vibrate` forms ignore an effect they cannot build. Mapping and deviations:
`DEFAULT_AMPLITUDE` is 255 (Android leaves it to the device; AOSP's default is full strength); an amplitude `a`
plays at intensity `a/255`; a step longer than 30 s is sent as several of the same strength; a `repeat` above 0
(start over from the middle) and more than 128 steps are `UNSUPPORTED_API`; `AudioAttributes` and
`VibrationAttributes` are accepted and route nothing. Compositions, primitives, `VibratorManager` and
`CombinedVibration` are not defined and stay preflight blockers.

The iOS host (`Integration/AyuPluginHaptics.swift`) plays through Core Haptics on a queue of its own: a step is
a continuous haptic event of its length and intensity (sharpness 0.5), a repeating vibration a looping pattern
player. The predefined effects, whose feel Android leaves to the device, are transient events: click intensity
0.7 and sharpness 0.6, double click two of those 100 ms apart, tick 0.4 and 0.9, heavy click 1.0 and 0.4. The
engine plays haptics only (it takes no part in the audio session) and shuts itself down when idle.
`haptics.capabilities` is `CHHapticEngine.capabilitiesForHardware().supportsHaptics`: true on an iPhone 8 or
later, false on an iPad, on the Mac and on older iPhones, whose Taptic Engine only UIKit's fixed feedback can
drive. Not verified on a device: every vibration (the test host has no haptics), how a continuous event of a
given intensity compares with an Android motor, the system's "System Haptics" setting, and the background.

## Optional HTTPS requests subset

`requests.py` is bundled compatibility code, not upstream requests or a pip installation. It is deliberately NOT in SDK_MODULES: the host must advertise `requests` in capabilities.modules only when this file, Python ssl/socket/native dependencies and valid trust roots are actually packaged. On iOS the opener explicitly loads checksum-pinned packaged `certifi.where()` through `ssl.create_default_context(cafile=...)`; a missing/invalid trust store fails closed, without disabling verification. Other platforms use system default verification. This compatibility layer is not a network sandbox.

Supported: `request/get/post/put/patch/delete/head/options` at module and per-instance `Session` level, with headers and CookieJar, context manager/close; `get` accepts positional params, `post/put/patch` accept positional data, and `head` defaults to allow_redirects=False (explicit override supported); HTTPS-only absolute URLs without embedded userinfo; params, form/text/bytes data or JSON; headers; a timeout of one positive number or a `(connect, read)` pair (default 15 seconds, no maximum; see Timeouts); `files=` uploads with or without `data=` fields (see Uploads); `auth=(username, password)` as HTTP Basic; allow_redirects bool; stream bool; verify=True. Response exposes status_code, content, text, json(), case-insensitive headers, url, ok, raise_for_status(), iter_content(), raw and close(). `requests.utils` holds `quote`, `unquote`, `urlparse` and `urlunparse`, which upstream re-exports from the standard library, and nothing else. urllib HTTP status errors become Response objects; only raise_for_status raises HTTPError for 4xx/5xx. Exceptions namespace includes RequestException, ConnectionError, Timeout, SSLError, HTTPError, InvalidURL, TooManyRedirects, ContentTooLarge, ContentDecodingError, UnsupportedOption, JSONDecodeError. Error messages omit URLs, response bodies and credential values.

Redirects resolve relative paths through urllib; HTTPS→HTTP/nonweb destinations are rejected. Authorization/Proxy-Authorization/Cookie headers are stripped when scheme/host/port origin changes. 307/308 preserve method/body; 301/302/303 use the explicitly implemented requests-style method change. Maximum redirects is five. Transport-controlled Host/Content-Length/Transfer-Encoding overrides are rejected. Bodies are fully buffered with limits of 8 MiB outbound (a `files=` upload is streamed instead, see Uploads) and 16 MiB inbound/decompressed; gzip decoding is bounded, unsupported content encodings error. Accept-Encoding defaults to identity.

Streaming. With `stream=True` the body stays on the connection, which the response owns until it is read to the end or closed (`close()`, the context manager). `iter_content(chunk_size)` reads it in chunks of that size (65,536 bytes for `None`), bounded only by the socket timeout of each read, so a download is not limited to the buffering quota; `content` reads what is left and enforces the 16 MiB limit; a gzip body is decoded as it arrives. A read that fails mid-body raises `ConnectionError`, as upstream; iterating a body that was already consumed raises `StreamConsumedError`, and `content` after that `RuntimeError`. `raw` is the connection's undecoded stream (empty for a buffered response). On a buffered response `iter_content` slices `content`. `decode_unicode=True` and `iter_lines` are not implemented.

Timeouts. There is no host HTTP operation: a request leaves through CPython's own sockets and `_ssl`, so the two numbers mean what they mean in requests. `connect` bounds the TCP connection and the TLS handshake and, as in urllib3, stays in force while the request and its body are sent; `read` bounds each wait for response bytes from then on, for a buffered and for a `stream=True` response alike. One number is both. Any positive finite number is accepted (the corpus waits up to 300 seconds for a model or a download); zero, negative, non-finite and non-numeric values, `None`, lists and pairs of another length are `UnsupportedOption`, which is a `ValueError` as upstream's errors for them are. A buffered (non-`stream`) request additionally ends with `Timeout` once `connect + read` seconds have elapsed in total, checked between redirects and around each bounded read; upstream has no such total. `java.net.HttpURLConnection` keeps its own ceiling of 60 seconds (`MAX_TIMEOUT`).

Uploads. `files=` builds a `multipart/form-data` body byte for byte as requests 2.34 with urllib3 2.8 does (`_encode_files`, `encode_multipart_formdata`): a mapping or a list of pairs; a value that is a file object, `bytes`, `bytearray`, `str` or `(filename, content[, content_type[, part_headers]])`; the fields of `data=` (mapping or list of pairs, a list value repeating the name, `None` skipped) first; a bare file object named after the basename of its `name`, otherwise after the field; no content type unless one is given; names with `"`, CR and LF percent-encoded and otherwise sent as UTF-8; a random 32-digit boundary in `Content-Type` unless the caller set that header. `data=` as a string, a tuple of another length and names that are not text are `UnsupportedOption`; `json=` together with `files=` is refused instead of dropped. Control characters in a part's content type or extra headers are refused (upstream would send them). The body is sent with an exact `Content-Length` and is not held in memory: `bytes` are sent from the plugin's own object, and a seekable binary file (an `open(path, "rb")` file, `BytesIO`) is read in 64 KiB chunks from its current position while it is sent, so the size of an upload is not limited. Only what cannot be streamed counts against the 8 MiB outbound limit and fails with `ContentTooLarge` beyond it: the part headers and text fields, and a file object that is text-mode, not seekable or not an `io` stream, which is read whole as upstream reads every file. A 307/308 redirect sends the same body again; a file that became shorter than it was when the request started fails the request (`ConnectionError`) rather than send a short body.

Not implemented: auth objects other than the Basic pair, custom certificates/verify paths, proxies overrides, retries, `timeout=None` (wait for ever) and `urllib3.Timeout` objects, hooks/adapters, arbitrary requests subpackages or asynchronous cancellation. The shim also checks a monotonic elapsed deadline between redirects and before/after bounded reads. A blocking socket read/open cannot be interrupted by these checks, so this is not a hard total wall timeout. urllib blocks the interpreter queue until completion; UI main must never wait for it. This only addresses a dependency import/API subset; other native adapters may be unavailable. SDK callback/load budgets count interpreter-thread CPU time via time.thread_time, so I/O waiting does not consume the 250 ms callback CPU budget. This does not add asynchronous execution or a native watchdog.

## Default TLS trust

Plugin code that uses `urllib.request`, `http.client` or `ssl` directly (not `requests`) takes OpenSSL's default trust store, whose compiled-in paths do not exist inside an iOS app: a default context would hold no roots and every HTTPS request would fail with `CERTIFICATE_VERIFY_FAILED`. When the SDK is imported (`ayu_bridge`, the first thing the runtime does), `_ayu_tls.install()` sets `SSL_CERT_FILE` on iOS to the packaged, checksum-pinned `certifi` bundle, the same file `requests` passes explicitly; OpenSSL reads the variable every time a context loads its default paths, so `ssl.create_default_context()`, `urllib.request.urlopen` and `HTTPSConnection` verify against it. Verification is never disabled or weakened: without the bundle nothing is set and those requests keep failing closed. Other platforms keep the store of their own OpenSSL build. A context a plugin creates with `ssl.SSLContext(...)` and no `load_default_certs()` has no roots, as everywhere.

## Worker threads

`_ayu_host.dispatch` works only on the interpreter's dedicated thread, inside a native entry whose trusted owner is the calling plugin. Plugin code may still use `threading` (Thread, Timer, Lock/RLock, Event, Condition, Semaphore, `queue`) and `concurrent.futures.ThreadPoolExecutor`; `_ayu_threads` hooks `threading` once and is inert outside plugin code.

- A thread started while a plugin scope is current belongs to that generation. It starts with an empty context holding only that scope (Android threads do not inherit the caller's context variables either). Any other thread still gets `WRONG_QUEUE`, and a worker cannot use the queue-only entry points or another generation's scope.
- `Runtime.call`, `callback`, `schedule` and `register` made on a worker are executed whole on the queue thread, in the plugin's context, while the worker waits; results and exceptions are returned to it. Python callbacks never run on a worker unless plugin code calls them there. A call that is not served within 30 s raises `QUEUE_TIMEOUT`.
- The queue serves a generation's workers at every native entry of that plugin. A worker that queues a call asks for such an entry with `_ayu_host.wake` (see "Transport and ownership"), so an idle queue serves it as soon as the interpreter thread is free, not at the next timer. The fallback, for a host without `wake` or a full native queue, is one generation-owned `scheduler.schedule` pump (`pluginsQueue`) that exists only while the generation has live threads. Its interval is 10 % of the time since a worker last needed the queue, clamped to 10 ms–2 s; starting a thread, submitting to an executor or notifying a condition from the queue thread resets it. A host without `scheduler.schedule`/`scheduler.cancel` cannot serve workers, so thread imports and the thread-backed local classes stay blockers there.
- While the queue thread waits on `Thread.join`, a `Condition` (Event, Queue, Future, Semaphore) or a Lock/RLock created by plugin code, it keeps serving that plugin's workers, so it cannot deadlock against a worker that is calling the bridge. C-level waits (`time.sleep`, sockets, `queue.SimpleQueue`) are not served; workers then wait until the queue returns.
- Bounds: 64 live threads per generation and 256 in the interpreter, 1024 pending tasks per executor, looper or host queue; exceeding them raises `RESOURCE_LIMIT`. Worker threads are outside the cooperative `sys.settrace` budget; queue time spent serving them counts against the entry that serves them.
- Unload sets `BasePlugin.stop_event` before `on_plugin_unload`, which may join its threads. After deactivation every pending and later bridge call of the generation's threads raises `PLUGIN_UNLOADED`, its executors, loopers and timers are shut down, and a reload starts with no threads. Python cannot kill a thread: one that ignores the stop event runs until its function returns, without bridge access, and keeps counting against the interpreter-wide cap.
- An uncaught exception in a plugin thread is not printed; the host log receives `Uncaught <ExceptionType> in plugin thread <name>` only.

`_ayu_javalib/concurrency.py` provides `java.lang.Thread`/`Runnable`/`ThreadLocal`, `java.util.Timer`/`TimerTask`, the `java.util.concurrent` executors, futures, `CountDownLatch`, `Semaphore`, `TimeUnit`, queues, maps, `atomic.*` and `locks.*`, `android.os.Looper`/`Handler`/`HandlerThread`/`Message`/`CountDownTimer`/`AsyncTask`/`Process` and `org.telegram.messenger.DispatchQueue`. The main looper is the serial Python queue: `Looper.myLooper() is Looper.getMainLooper()` there and nowhere else, a worker has no looper until `Looper.prepare()`, and `Handler(Looper.getMainLooper())` posts with `scheduler.schedule` on queue `main` in milliseconds (negative delays become 0); `removeCallbacks` cancels every pending post of an equal runnable with `scheduler.cancel`. The local `android.os.Handler` overrides the host adapter. `Looper.loop()` on the queue thread, `postAtFrontOfQueue` on the main looper, `postAtTime`, `Message` bundles, thread factories and `Process.killProcess`/`sendSignal` raise `UNSUPPORTED_API`. Thread priorities (`Thread.setPriority`, `Process.setThreadPriority`) are recorded hints with no scheduling effect. `Thread.interrupt` wakes only the blocking methods of these classes. Idle pool workers exit after 30 s and are restarted on demand.

## Settings rows, dialogs and storage

`serialize_settings` and every `create_sub_fragment` callback return rows read as the Android host reads them (`ui.settings.android_rows`): a row is any object with the Android row attributes, `None` or an empty sequence means no settings, texts are `str()` of the attribute, a switch default is its truthiness, and a row Android would drop (no `type`, or a required field missing) is dropped. At most 256 rows per page. Wire types stay `Header|Divider|Text|Input|Switch|Selector`; `red` is sent as `destructive`. Descriptors may additionally carry `icon` (string), `on_long_click` (callback, one view argument) and `link_alias` (string) on Text/Input/Switch/Selector rows, and an Android `EditText` row is sent as `Input` with `hint`, `multiline` and `max_length` (always Android's default 256). The native settings screen currently draws no icon and delivers no long click; it resolves a link alias only when a plugin opens the screen through `plugins.settings` (`protocol-telegram.md`); a multiline `Input` is shown as unsupported. An `EditText` with a `mask` or another `max_length` raises `UNSUPPORTED_API`, because the native row applies neither. `Custom` rows and `SimpleSettingFactory` raise `UNSUPPORTED_API`. Row callbacks of a sub-fragment page stay registered for the eight most recently opened pages; older pages answer `CALLBACK_EXPIRED`.

`AlertDialogBuilder` always sends an `on_click` callback for each button and for `items`, so the SDK learns that the dialog closed and releases its callbacks. `set_view` forwards an unparented host view as `view`. The dialog is as wide as Android's (`min(356, screen width - 48)` points) and gives the view that whole width and the height of its content, as `MATCH_PARENT` by `WRAP_CONTENT`; a view taller than the screen allows scrolls inside the dialog, and the dialog is measured again whenever the view tree changes. `cancelable` is sent as `false` when either Android switch (`set_cancelable`, `set_canceled_on_touch_outside`) was turned off on a created dialog. Dismiss listeners run after a reported click, a reported cancel or `dismiss()`. `on_cancel` (a callback taking the dialog) is Android's `OnCancelListener`: the host calls it when the user leaves a cancelable dialog on their own, which here is a tap outside a custom-view dialog (or the accessibility escape) and the Cancel button the host adds to a cancelable alert without a negative button; it is delivered after the dialog left the screen. The SDK sends it whenever a cancel or a dismiss listener is set and runs the cancel listener, then the dismiss listener, as `Dialog.cancel()` does. Without either listener nothing is reported, and when the host removes a dialog itself (lock, account change) there is no callback: the SDK therefore calls the owned dialog's `isShowing` before it relies on a dialog being on screen (`show`, setters, `AlertDialog.isShowing`), and on `false` releases the callbacks and runs the dismiss listener then, not earlier. An alert message is at most 65,536 UTF-8 bytes, a title or a button text 1,024 (`INVALID_ARGUMENTS` past that). `show` on a dialog that is on screen does nothing, as on Android; `show` after any dismissal presents the dialog again with new callbacks. Dim, blur, button colour keys and resource providers have no effect. `make_button_red` is a visual degradation: the alert operation has no destructive-button field, so the button keeps its default colour, the dialog otherwise works, and the SDK logs this once per plugin generation (a non-int button id still raises `TypeError`). Back-button listeners, item icons, top images/animations and clickable message links raise `UNSUPPORTED_API`. Progress styles are an alert `config` with `progress`: `"spinner"` (Android `ALERT_TYPE_SPINNER`; only `context`, `can_cancel`, `on_cancel` may accompany it; any touch asks "stop loading?" unless `can_cancel` is `false`, and Stop sends `on_cancel`) or `"loading"` (`ALERT_TYPE_LOADING`; title, message, buttons, `value` as the initial percent, `cancelable`; a tap outside sends `on_cancel` while cancelable) or `"indeterminate"` (`android.app.ProgressDialog` in `STYLE_SPINNER`: as `"loading"`, but a spinner beside the message instead of the progress line and percent; `value` is ignored, and the returned dialog also answers `setMessage(String|null)` while on screen). None needs a button. The owned dialog of a progress style also answers `setProgress(int)` and `setCancelable(bool)`. The `"loading"` and `"indeterminate"` dialogs redraw `setMessage(String|null)` and `setTitle(String|null)` while on screen; these back `setTitle`/`setMessage` of the dialog `get_dialog()` returns (an unchanged text is not sent, an ordinary alert on screen still refuses a change). On an ordinary alert `on_cancel` (sent only when the plugin set a cancel listener) is reported by the Cancel button the host adds; a custom-view dialog with a cancel listener raises `UNSUPPORTED_API`. The SDK runs the cancel listener, then the dismiss listener.

`org.telegram.ui.ActionBar.AlertDialog` is a Python-local class over this builder wherever the host declares `ui.present` (it overrides the host adapter, whose instances stay the references `ui.present` returns; without the operation its members are `OPERATION` blockers). `AlertDialog.Builder(context[, [progressViewStyle,] resourcesProvider])` chains Android's setters (`setTitle`, `setMessage`, `setPositiveButton`/`setNegativeButton`/`setNeutralButton`/`setButton`, `setItems`, `setView`, `setOnDismissListener`, `setOnPreDismissListener`, `makeRed`, the dim, blur and colour-key hints) into the dialog `create()` and `show()` return; `AlertDialog(context, progressStyle[, resourcesProvider])` takes the same setters directly, with `show`, `dismiss`, `cancel`, `isShowing`, `setCancelable` and `setCanceledOnTouchOutside`. A listener is an implementation of the interface (`AlertDialog.OnButtonClickListener`, `DialogInterface.OnClickListener`, `OnDismissListener`) or a callable and receives the dialog, then `which` (-1, -2, -3 or the item index); the pre-dismiss listener runs before the dismiss listener. A button without a text is not shown. The refusals above apply unchanged, and the Java members that would need them are not defined at all (`setOnCancelListener`, `setOnBackButtonListener`, `setTopImage`, `getButton`, `getWindow`, `setOnShowListener`), so preflight reports them as `MEMBER`. Layout hints the system alert cannot render (`setCustomViewOffset`, `forceVerticalButtons`, `setWidth`, `makeCustomMaxHeight`, `setDimAlpha`) are accepted and logged once per plugin generation. Progress dialogs have no presentation: `ui.present` requires a button and has no spinner or progress kind, so `ALERT_TYPE_LOADING`/`ALERT_TYPE_SPINNER` raise, a literal progress style in `AlertDialog(...)` or `AlertDialog.Builder(...)` is `MEMBER <class>.<init>`, and a reference to `AlertDialogBuilder.ALERT_TYPE_LOADING`/`ALERT_TYPE_SPINNER` is an `OPERATION` blocker under `sdk.unprovided_member`.

**Stacked dialogs.** Android stacks dialogs, and so does the host: an alert, a custom-view dialog, a `Dialog` window, a bottom sheet and a progress dialog are each presented over the topmost dialog the bridge has on screen (of any plugin), or over a screen of the plugin manager (a plugin's settings), in the order they were asked for. `dismiss()` works in any order: a dialog closed while another one is shown over it disappears at once, reports its dismissal (`on_dismiss`, `"closed"`, the dismiss listener) and frees its content view, while the upper one stays; UIKit keeps the closed one as an invisible presenter until what is above it has left. `dismiss()` of a dialog that is already gone does nothing. A dialog requested while the one before it is still leaving or still appearing is presented as soon as that has ended (it answers `isShowing` meanwhile; if the screen is gone or stays covered for 3 seconds it is dismissed and its listeners hear it). A dialog dismissed during its own presentation animation is removed when the animation ends. When something that is not the bridge's covers the screen (a system sheet, the application's own alert) a dialog cannot be shown and `ui.present` answers `SCREEN_UNAVAILABLE`; nothing is accepted and then dropped. A plugin has at most 8 dialogs on screen and all plugins 32 (`RESOURCE_LIMIT`). Bulletins and toasts are drawn over the topmost dialog (over a system alert: in the window) and move to what is below when that dialog closes; a plugin's new bulletin replaces its previous one, as Android's does (toasts are not queued), and bulletins do not count against the dialog bound (16 pending per plugin, 64 in all). Requests that navigate the application (`telegram.navigation.open`, `Browser.openUrl`, an `ACTION_VIEW` intent) close the plugin manager's modal screens first, because Telegram's navigation is below them; `finishFragment` from a plugin's settings closes the settings.

`BulletinHelper.show_undo` is a bulletin with an `Undo` button plus one `scheduler.schedule` job on queue `main` (5000 ms) that runs the action unless undo was pressed.

`file_utils.get_plugins_dir`, `get_cache_dir`, `get_files_dir`, `get_images_dir`, `get_videos_dir`, `get_audios_dir` and `get_documents_dir` create and return directories of the application container, found through `HOME`: `Library/Application Support/AyuPluginFiles/<plugins|files|images|videos|audios|documents>` and `Library/Caches/AyuPluginFiles`. They are shared by all plugins, hold nothing Telegram downloaded, and are not removed when a plugin is deleted. Without a container directory the helpers raise `UNSUPPORTED_API`.

A `.plugin` loaded under a relative `filename` runs with `__file__`, its code objects' filename and tracebacks set to `<plugins dir>/<basename>`, the place the file has on Android, so paths built next to `__file__` are writable. The path is computed from `HOME` only: loading creates no file or directory and stores no source there, and without a container directory the name stays as given. An absolute `filename` is kept.

## Bottom sheets and number pickers

`ui.present` with `kind: "sheet"` presents Telegram's `BottomSheet` and returns the same owned reference as a custom-view alert (`dismiss`, `isShowing`). It is served by the native host itself for every provider that is a dialog host, like the custom-view alert.

| Config key | Value |
|---|---|
| `context` | host `Context` reference or null |
| `view` | an unparented host view: the sheet's custom view, `MATCH_PARENT` by `WRAP_CONTENT` |
| `items`, `on_item` | 1 to 64 row labels (a null entry has no row and keeps its index) and the callback that receives the index of the row that closed the sheet |
| `qr` | `{link, help?, share_title, share_link_title?}`: the QR code of `link` (CoreImage, error correction M, on white), the help text, a button that shares the picture and, with `share_link_title`, one that shares the link |
| `title`, `big_title` | the 48 pt title row: 16 pt in the secondary colour, or 20 pt semibold with `big_title` |
| `apply_top_padding`, `apply_bottom_padding` | Android's 8 dp paddings above and below the content; default true |
| `dim`, `dim_alpha`, `swipe_dismiss`, `outside_dismiss` | the dimmed screen (black at `dim_alpha` of 255, default Android's 51) and the two ways the user closes the sheet; default true |
| `background`, `title_color`, `text_color`, `secondary_text_color`, `accent`, `accent_text` | ARGB colours of the app theme as the SDK read them; a missing one keeps the system colour |
| `on_dismiss` | callback without arguments, sent once when the sheet has left the screen for whatever reason (after `on_item` when a row closed it) |

At most one of `view`, `items` and `qr`; without one the sheet needs a `title`. Any other key is `UNSUPPORTED_API`. The sheet is a card on the bottom edge, as wide as the screen (480 pt at most), as tall as its content and never taller than the screen below the status bar, where the content scrolls. A swipe closes it only from where nothing else scrolls (wheels, scroll views and controls keep their touches). A bulletin shown while the sheet is on screen is drawn above it and moves to the screen when the sheet closes; a sheet that is closing takes no bulletin. A sheet stacks like every other dialog ("Stacked dialogs" under "Settings rows, dialogs and storage").

`org.telegram.ui.ActionBar.BottomSheet`, `BottomSheet.Builder` and `org.telegram.ui.Components.QRCodeBottomSheet` are Python-local classes over this (`_ayu_javalib/telegram_sheets.py`). Provided: the `BottomSheet(context, needFocus[, resourcesProvider])` and every `Builder` constructor (a `ResourcesProvider` must be null), `setCustomView`, `setTitle(title[, big])`, `setItems(items[, icons], listener)` (icons must be null), `setApplyTopPadding`, `setApplyBottomPadding`, `setDimBehind`, `setDimBehindAlpha`, `setCancelable` (Android's back key; iOS has none, so the flag switches nothing), `setCanDismissWithSwipe`, `setCanDismissWithTouchOutside`, `setBackgroundColor`, `setFocusable`/`isFocusable`, `fixNavigationBar` (iOS has no navigation bar to colour), `setOnDismissListener` (an `OnDismissListener`, a `Runnable` or a callable), `setOnHideListener`/`Builder.setOnPreDismissListener`, `show`, `dismiss`, `isShowing`, `isDismissed`, `getContext`, `Builder.getCustomView`/`create`/`show`/`bottomSheet`. The sheet is a description until `show`; changing one that is on screen raises `UNSUPPORTED_API`. As on Android the hide listener runs inside `dismiss()` and the dismiss listener when the sheet is gone, which here is the host's `on_dismiss`. `QRCodeBottomSheet(context, title, link, helpMessage, includeShareLink[, null])` requires a host `Context` (any other first argument is a `TypeError`, so a plugin probing signatures reaches the right one), draws no centre image (`setCenterImage`, `setCenterAnimation` are not defined) and takes its button titles in English or Russian by the interface language. The container and title views, cells, delegates, `setAllowNestedScroll`, the full-screen and full-width switches and item icons are not defined.

`android.widget.NumberPicker` and `org.telegram.ui.Components.NumberPicker` are host views over a `UIPickerView` (`Sources/AyuBridgeNumberPicker.swift`). Their members run on main while the host worker waits, so `getValue` is what the user scrolled to and a setter fails where Android throws (`INVALID_ARGUMENTS`: a negative bound, displayed values too short for the current value). Members: `setMinValue`/`getMinValue`, `setMaxValue`/`getMaxValue`, `setValue`/`getValue`, `setWrapSelectorWheel`/`getWrapSelectorWheel`, `setDisplayedValues` (a list, a `String[]` or null; at most 4096 labels of 512 bytes), `setTextColor`, `setOnValueChangedListener` (`onValueChange(picker, oldVal, newVal)`, sent when the wheel comes to rest, not for every value it passes), and for Telegram's class `setItemCount`/`getItemsCount` (1 to 15) and the `(context, null)` constructor. Each class keeps its own rules: Android's wheel wraps by default once the range is longer than its three items and wraps an out-of-range `setValue`; Telegram's stops wrapping when both bounds were set and restores the value last set (`mFantomValue`). A picker holds at most 1,000,000 values (`RESOURCE_LIMIT`), is 180 pt tall where its parent allows and as wide as its widest label (64 pt at least); a row is `180 / item count` points. Everything else (`getDisplayedValues`, selector and divider colours, scroll listeners, `setAllItemsCount`, text size constructors) is refused.

`setFormatter` is served by the SDK, because main never waits for Python: `NumberPicker.Formatter` is a Python-local interface (`dynamic_proxy(NumberPicker.Formatter)`; a callable is accepted too), and the SDK registers a window function with the host's `setFormatterSource(callback|null)`. The host asks `callback(view, first, count, token)` for pages of 128 values around the value shown (each page once) and the SDK answers `view.setFormattedValues(first, [labels], token)`; labels of another token (an older formatter or range) are dropped, at most 2048 are kept, and a row whose label has not arrived is empty. Displayed values win over a formatter, as on Android. These two members are not Android's and exist only for this exchange.

## Web views (`android.webkit`)

`android.webkit.WebView` is a host view class over `WKWebView` (`Sources/AyuBridgeWebView.swift`): it is constructed with a host `Context` or null, takes every member of a plain `View` and goes into layouts, dialogs and sheets like any other view. Its own members run on main while the host worker waits. The `WKWebView` is created at the first load or script, so an unused `WebView` object costs nothing; a `WRAP_CONTENT` web view has no size (Android sizes it to the page).

Host members, as on Android unless noted:

| Member | Behaviour |
|---|---|
| `loadUrl(url)` | `https:` URLs, `about:blank` and `data:` URLs. `javascript:` URLs run in the current page (percent-decoded; a string result does not replace the document). `http:`, `file:`, `content:` and every other scheme are `UNSUPPORTED_API`. The headers overload is not provided |
| `loadData(data, mimeType, encoding)` | loaded as a real `data:` URL: `base64`, or text whose `%xx` are octets and whose first `#` ends it; the charset is the MIME type's. `getUrl()` then returns the URL in base64 form, not as Android spells it |
| `loadDataWithBaseURL(base, data, mimeType, encoding, history)` | `base` is an `https:` URL, `about:blank` or null (the page's origin and address), or a `data:` URL (then exactly `loadData`); any other base is `UNSUPPORTED_API`. The text reaches WebKit as UTF-8. `getUrl()` and the client see `history`, `about:blank` when null |
| `getUrl`, `getTitle`, `getProgress`, `stopLoading`, `reload` | null, null and 100 before the first load |
| `canGoBack`, `goBack`, `canGoForward`, `goForward`, `clearHistory` | WebKit cannot drop entries: after `clearHistory` the entry shown is the oldest this view goes back to and the forward entries are hidden; the page's own `history` still sees them. WebKit keeps no entry for a page loaded from a string |
| `clearCache(includeDiskFiles)` | clears the caches of the plugin's website data store (all its web views) |
| `clearFormData`, `removeAllViews` | nothing to do: no autocomplete popup, no child views |
| `onPause`, `onResume` | suspends and resumes media playback; JavaScript keeps running, as on Android |
| `setBackgroundColor(color)` | the base colour under the page (white by default); a transparent one shows what is behind the view through a transparent page |
| `setVerticalScrollBarEnabled`, `setHorizontalScrollBarEnabled` | the scroll indicators |
| `setLayerType(type, null)` | `LAYER_TYPE_NONE` and `LAYER_TYPE_HARDWARE` are accepted as the hints they are; a software layer and a layer `Paint` are `UNSUPPORTED_API` |
| `setFocusableInTouchMode(true)`, `requestFocus()` | a web view takes the focus when touched (`false` is `UNSUPPORTED_API`); `requestFocus` answers whether it became first responder (false outside a window) |

Served by the SDK (`_ayu_javalib/android_webkit.py`) over transport members that are not Android's (`evaluateScript`, `setWebSource`, `applyWebSetting`, `readWebSetting`, `setWebClient`, `answerNavigation`, `addWebInterface`, `removeWebInterface`, `destroyWebView`), because main never waits for Python. One callback per plugin generation, given to each view with `setWebSource(callback)`, carries every event as `callback(view, kind, ...)`:

| SDK member | Exchange |
|---|---|
| `evaluateJavascript(script, callback)` | `evaluateScript(script, token)`; token 0 (a null callback) wants no result. Event `("value", token, text)`: `text` is the JSON text of the result (`"null"` for undefined, for a script that throws and while JavaScript is disabled), built in the page with `JSON.stringify`, so a `Date` is its ISO string where Android gives `{}`. A result over 131,072 bytes arrives as null: the SDK logs it and does not call the callback. The callback is a `ValueCallback` (Python-local interface, `dynamic_proxy(ValueCallback)`) or a callable; at most 256 results are pending per view. The script runs in the page's global scope; it travels in one request (262,144 bytes) |
| `getSettings()` | one Python-local `WebSettings` per view over `applyWebSetting(name, value)` / `readWebSetting(name)` |
| `setWebViewClient(client)`, `getWebViewClient()` | `setWebClient(present, [overridden methods])`. Python-local `WebViewClient`; a subclass may override `onPageStarted(view, url, favicon)`, `onPageFinished(view, url)`, `onReceivedError` (either Android signature) and `shouldOverrideUrlLoading(view, request)`, delivered as events `("page", method, url)`, `("error", code, description, url)` with Android's `ERROR_*` codes, and `("navigate", token, url, hasGesture, isRedirect)`. A subclass overriding any other `WebViewClient` method is refused. The request argument is the URL string and answers `getUrl`, `isForMainFrame`, `hasGesture`, `isRedirect`, `getMethod` |
| `addJavascriptInterface(object, name)`, `removeJavascriptInterface(name)` | `addWebInterface(name, [methods])`: the public methods of the object become `window.<name>` in the main frame of the pages loaded afterwards (Android also exposes it to subframes). A call posts its arguments and returns `undefined`; event `("js", name, method, argumentsJSON)`. Numbers, booleans, strings and null arrive, any other value as null. A method that returns a value cannot be honoured: the call fails in the plugin when it does. At most 8 interfaces of 64 methods; a message over 65,536 bytes or beyond 120 per second is dropped |
| `destroy()` | `destroyWebView`: the page is torn down and later calls are ignored, as on Android |

Navigation. The plugin's own loads are not shown to the client. A page may move its main frame to `https:` and `about:blank` only, its subframes also to `data:` and `blob:`; anything else (files, `http:`, `tel:`, app schemes) is cancelled. A move inside the document, a reload and the page's history steps are allowed. Any other navigation of the main frame follows Android: without a `WebViewClient` it is not loaded (Android hands the URL to another app; nothing is handed over here), with the base client it loads, and with an overridden `shouldOverrideUrlLoading` it waits for `answerNavigation(token, override)`. No answer within 2 seconds, a client that raises, or more than 8 undecided navigations cancel it. `window.open` and `target=_blank` load in the same view (`setSupportMultipleWindows(true)` is refused).

`WebSettings`, with Android's defaults (JavaScript off):

| Setter | Behaviour |
|---|---|
| `setJavaScriptEnabled` | page scripts, from the next load; `evaluateJavascript` follows it at once |
| `setUseWideViewPort`, `setLoadWithOverviewMode`, `setSupportZoom`, `setBuiltInZoomControls` | off (the default): a page without a viewport declaration is laid out at the view's width, and pinch zoom is off (`user-scalable=no` is added to the page's viewport). Wide and fitted is WebKit's own behaviour. A wide viewport without overview mode cannot be shown: the next load is `UNSUPPORTED_API` |
| `setMediaPlaybackRequiresUserGesture` | before the first load; changing it afterwards is `UNSUPPORTED_API` |
| `setCacheMode` | `LOAD_DEFAULT`, `LOAD_NORMAL`, `LOAD_CACHE_ELSE_NETWORK`, `LOAD_NO_CACHE` set the cache policy of `loadUrl`'s request; `LOAD_CACHE_ONLY` is `UNSUPPORTED_API` |
| `setUserAgentString`, `setJavaScriptCanOpenWindowsAutomatically` | applied |
| `setMixedContentMode` | `NEVER_ALLOW` and `COMPATIBILITY_MODE` (WebKit's own policy); `ALWAYS_ALLOW` is `UNSUPPORTED_API` |
| `setAllowFileAccess`, `setAllowContentAccess`, `setAllowFileAccessFromFileURLs`, `setAllowUniversalAccessFromFileURLs`, `setSupportMultipleWindows` | only `false`; `true` is `UNSUPPORTED_API` (Android's default for content access is true: here it is always off) |
| `setDomStorageEnabled`, `setDatabaseEnabled`, `setDisplayZoomControls` | kept and read back without effect: WebKit has no switch for DOM storage (it is always available), WebSQL exists in neither engine, and iOS draws no zoom buttons |
| `setDatabasePath` | Android's own no-op since API 19 |

Every other setter is undefined (a `MEMBER` blocker). `CookieManager.getInstance()` accepts the state WebKit has, `setAcceptCookie(true)` and `setAcceptThirdPartyCookies(view, false)`, and refuses the opposite; reading, writing and removing cookies are not provided. `WebStorage` has `getInstance()` only. `WebChromeClient`, `WebResourceRequest` as a class, `shouldInterceptRequest`, JavaScript dialogs (`alert` returns at once, `confirm` false, `prompt` null) and downloads are not provided.

Isolation and bounds. Plugins and the pages they open are not trusted with the app. Website data (cookies, DOM storage, caches) lives in a store of the plugin alone, never the app's: a persistent store named after the plugin id from iOS 17 (removed when the plugin is deleted), an in-memory one before. No file can be read from a page. Camera and microphone requests are denied, link previews and context menus are off, and nothing is handed to another app. A plugin has at most 8 loaded web views (`RESOURCE_LIMIT` at the load; `destroy()` frees one), and all of them are destroyed when the plugin is unloaded or a view's handle is released.

## Units

One model for every length a plugin reads or writes: **one Android pixel is one UIKit point, and the density is 1**. Android code computes `px = dp * density` and expects view sizes, touch coordinates, layout parameters, pixel text sizes and `DisplayMetrics.widthPixels` in pixels; with a density of 1 (160 dpi) all of those identities hold in points, and `dp(x) == x`. The physical scale of the screen (`UIScreen.scale`, 2 or 3) is not part of the model: no length is multiplied or divided by it, on either side.

The model is stated once. Swift: `Sources/AyuBridgeDisplayUnits.swift` (`density`, `dp`, `dpf2`, the font scale, text sizes, the window's metrics); `AndroidUtilities.dp`/`dpf2`/`dpRatio`, `TextView.setTextSize`, `ui.layout_params`, `window.metrics` and `Configuration` take their numbers from it. Python: `android_window.display_metrics()` fills the Python-local `android.util.DisplayMetrics` from `window.metrics` (which carries `density` and `font_scale`), and that one function answers `Resources.getDisplayMetrics()`, `Display.getMetrics`/`getRealMetrics`/`getSize`/`getRealSize`/`getWidth`/`getHeight`, `AndroidUtilities.displayMetrics` and `AndroidUtilities.displaySize`. The host declares no `DisplayMetrics` or `TypedValue` of its own; `TypedValue.applyDimension` is the Python-local class with Android's formula for all six units. `Tests/Python/test_display_units.py` and `Tests/Swift/AyuBridgeDisplayUnitsTests.swift` assert the invariants across the sources at once.

| What | Unit |
|---|---|
| `AndroidUtilities.dp(x)`, `dpf2(x)`, `density`, `dpRatio()` | `ceil(x)`, `x`, 1.0, 1.0 |
| `DisplayMetrics` (every source): `widthPixels`/`heightPixels`, `density`, `scaledDensity`, `densityDpi`, `xdpi`/`ydpi` | the window in points (without the home indicator's strip, as Android leaves out the navigation bar; `getRealMetrics`/`getRealSize` give the whole window), 1.0, `density * font scale`, 160, 160.0 |
| `Configuration.screenWidthDp`/`screenHeightDp`/`smallestScreenWidthDp`, `densityDpi`, `fontScale` | the window's width, its height less the status bar and the home indicator, 160, the font scale |
| Font scale | Dynamic Type's factor at the user's text size (`UIFontMetrics`), 1 at the default size; the same number scales `setTextSize` in sp, so `applyDimension(COMPLEX_UNIT_SP, v, metrics)` is the pixel size `setTextSize(v)` gives |
| `TypedValue.applyDimension(unit, v, metrics)` | PX `v`; DIP `v * density`; SP `v * scaledDensity`; PT `v * xdpi / 72`; IN `v * xdpi`; MM `v * xdpi / 25.4` |
| `TextView.setTextSize(v)`, `(unit, v)`; `getTextSize()` | sp by default; the unit as `applyDimension` (a pixel size is a point size, never divided by the screen scale); `getTextSize()` is pixels |
| View sizes and positions (`getWidth`, `getX`, `getLocationOnScreen`), `MotionEvent`, `LayoutParams` sizes and margins, padding, translation, scroll offsets, corner radius, stroke, elevation, `Window.setLayout`, overlay and dialog attributes, `getWindowVisibleDisplayFrame`, `statusBarHeight`/`navigationBarHeight` | points |
| `LayoutHelper.createFrame`/`createLinear` arguments | dp, rounded up as `dp` rounds; `createFrameMarginPx` margins are pixels, taken as they are |
| `Bitmap`, `Canvas`, `Paint.setTextSize`, PIL images | true image pixels. An `ImageView` shows a bitmap at one image pixel per point (its intrinsic size), so a bitmap created at the size of a view fills it exactly but has one sample per point: on a 2x or 3x screen it looks as soft as on an mdpi Android screen. A plugin that wants a sharp bitmap draws it larger and lets the `ImageView` scale it down. Image processing is unaffected |
| Web views | CSS pixels are points (`devicePixelRatio` is the screen's), as CSS pixels are dp on Android |

Known limitation: sizes a plugin hard-codes as pixel literals tuned for a high-density Android phone (`setPadding(30, 20, 30, 30)`, `LayoutParams(110, 110)`, a speed of 16 pixels per frame) are taken as points, so they come out 2 to 3 times larger and coarser than on that phone, exactly as they would on an mdpi Android device. Sizes computed with `dp`, `density` or the display metrics are right. Making literal pixels match a phone would need the other model (density = screen scale, every length converted at the host boundary), which was decided against.

## Windows: dialogs, the application's window, overlays and audio

Served by the native host itself (`Sources/AyuBridgeWindow.swift`, `Sources/AyuBridgeAudio.swift`). The `window.*` operations are declared where the provider gives the application's window (`AyuPluginOverlayHost`; the application bridge does); `audio.*` always. Every length is in the unit of `View.getWidth` and `AndroidUtilities.dp` (points, a density of 1). The SDK side is `_ayu_javalib/android_window.py`.

### Dialog windows

`ui.present` with `kind: "dialog"` presents Android's `Dialog` and returns the same owned reference as a custom-view alert (`dismiss`, `isShowing`). The config is exactly `{context, view, window, on_event}`: `view` is an unparented host view (the dialog's decor view, a `FrameLayout` the SDK makes and puts the content view into), `window` the attributes below (every key, nothing else, else `INVALID_ARGUMENTS`), `on_event` a callback that receives one string. `window.dialog.update {dialog, window}` changes the attributes of a dialog that is on screen and is a no-op once it left.

| Window key | Value |
|---|---|
| `width`, `height` | a size, `-1` (`MATCH_PARENT`: the whole area) or `-2` (`WRAP_CONTENT`: the decor view's measured size); never larger than the area |
| `gravity`, `x`, `y` | Android `Gravity` flags and the offset from the edge they name (`Gravity.apply`); no axis flag centres, as for every Android window; `START`/`END` are left/right. The frame is moved back inside the area (`Gravity.applyDisplay`) |
| `inset`, `background`, `corner_radius` | the theme's window background: an ARGB colour drawn behind the decor view with that radius, and the margin a floating theme keeps around the window (16). `background` is null once the plugin set its own drawable (which is the decor view's background) |
| `dim`, `alpha` | the black over the screen behind the window and the window's own opacity, 0 to 1 |
| `status_bar_hidden`, `navigation_hidden` | hides the status bar and lets the home indicator fade |
| `top`, `bottom`, `sides` | `"safe"` or `"edge"`: whether the area includes the status bar's strip, the home indicator's, and the left and right safe area |
| `top_band`, `bottom_band` | ARGB of the strips the area leaves free at the top and the bottom; null shows the screen behind |
| `keep_screen_on` | the idle timer is off while the dialog is on screen |
| `soft_input` | `"resize"` (the area ends at the keyboard), `"pan"` (the window moves up as far as the focused field needs), `"nothing"`, or `"auto"`: resize when the content has a scrolling view, else pan, as Android decides |
| `orientation` | `ActivityInfo.SCREEN_ORIENTATION_*` the dialog is held to: -1, 2, 4, 10, 13 any; 0 `landscapeRight`; 8 `landscapeLeft`; 6, 11 both landscapes; 1, 7, 12 portrait |

`on_event` receives `"back"` (a swipe from the left screen edge, or the accessibility escape), `"outside"` (a tap outside the window's frame) and, once, `"closed"` when the dialog left the screen for whatever reason (the plugin's `dismiss`, the host removing its presentations at a lock or account change). The host never closes a dialog for a gesture: the SDK decides, as `Dialog` does on Android. A bulletin or toast shown while the dialog is on screen is drawn over it. A dialog stacks like every other one ("Stacked dialogs").

`android.app.Dialog` (Python-local): `Dialog(context)` is the activity's default dialog theme (floating: `WRAP_CONTENT`, centred, dim 0.6, white background with a 2 unit radius inside a 16 unit inset); `Dialog(context, theme)` takes `android.R.style.Theme_NoTitleBar`, `Theme_Black_NoTitleBar`, `Theme_Light_NoTitleBar`, `Theme_Translucent_NoTitleBar`, `Theme_DeviceDefault_NoActionBar` and their `_Fullscreen` variants (whole-screen windows on the theme's window background; `_Fullscreen` sets `FLAG_FULLSCREEN`); any other theme id is refused. Members: `setContentView(view[, params])`, `show`, `dismiss`, `cancel`, `isShowing`, `create`, `getWindow`, `getContext`, `requestWindowFeature` (`FEATURE_NO_TITLE` only, before the content, else `AndroidRuntimeException` as on Android), `setCancelable`, `setCanceledOnTouchOutside`, `setOnDismissListener`, `setOnCancelListener`, `setOnShowListener`, `setOnKeyListener`, `onBackPressed`, `get/setOwnerActivity`, `get/setVolumeControlStream`. The cancel, dismiss and show listeners run posted, after the call that caused them returns (Android sends them as messages). `"back"` is delivered to the key listener as `KeyEvent` `ACTION_DOWN` then `ACTION_UP` of `KEYCODE_BACK`; when it takes neither, a cancelable dialog is cancelled. `"outside"` cancels a cancelable dialog whose `setCanceledOnTouchOutside` is true (the default of a floating theme). Not provided: a title strip (an untitled floating dialog draws none here, Android draws an empty one without `FEATURE_NO_TITLE`), `setTitle`, `hide`, `findViewById`, layout resources, subclassing.

`android.view.Window` of a dialog. As on Android the theme fixes a floating window's size to `WRAP_CONTENT` when the decor is installed (`setContentView`, `getDecorView`, `show`), so `setLayout` belongs after `setContentView`. Each member is real (rendered), natural (iOS already behaves so and the plugin cannot observe a difference) or refused with `UNSUPPORTED_API`:

| Member | |
|---|---|
| `setLayout`, `setGravity`, `setAttributes` (`width`, `height`, `gravity`, `x`, `y`, `dimAmount`, `alpha`, `flags`, `softInputMode`, `layoutInDisplayCutoutMode`), `setDimAmount`, `setBackgroundDrawable` (null leaves an opaque black window), `setStatusBarColor`, `setNavigationBarColor` (the colours of `top_band`/`bottom_band`), `setDecorFitsSystemWindows` | real |
| `addFlags`/`clearFlags`/`setFlags`: `FLAG_DIM_BEHIND`, `FLAG_KEEP_SCREEN_ON`, `FLAG_FULLSCREEN`, `FLAG_FORCE_NOT_FULLSCREEN`, `FLAG_LAYOUT_NO_LIMITS`, `FLAG_LAYOUT_IN_SCREEN`, `FLAG_LAYOUT_INSET_DECOR`, `FLAG_TRANSLUCENT_STATUS`, `FLAG_TRANSLUCENT_NAVIGATION`, `FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS` | real |
| `setSoftInputMode`: `SOFT_INPUT_ADJUST_*` | real |
| `FLAG_HARDWARE_ACCELERATED`, `FLAG_SPLIT_TOUCH`, `FLAG_DITHER`; `setFormat`; `setWindowAnimations` and `windowAnimations` (the window always fades in and out); `SOFT_INPUT_STATE_UNSPECIFIED/UNCHANGED/HIDDEN/ALWAYS_HIDDEN` (nothing is focused when a window appears); `setStatusBarContrastEnforced`, `setNavigationBarContrastEnforced` (iOS draws no scrim); `requestFeature(FEATURE_NO_TITLE)`; `setVolumeControlStream(STREAM_MUSIC` or the default`)` | natural |
| every other flag (`FLAG_SECURE`, `FLAG_NOT_FOCUSABLE`, `FLAG_NOT_TOUCH_MODAL`, `FLAG_NOT_TOUCHABLE`, `FLAG_BLUR_BEHIND`, `FLAG_SHOW_WHEN_LOCKED`, ...), `SOFT_INPUT_STATE_VISIBLE/ALWAYS_VISIBLE`, `screenBrightness`, window margins and weights, `screenOrientation` of the attributes, another window type, another feature, another volume stream | refused |

How Android's bars map: the status bar is the status bar; the navigation bar is the home indicator's strip; the display cutout is what remains of the top safe area once the status bar is hidden. The window's area ends at the status bar unless the window is laid out under it (`SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN`, `FLAG_LAYOUT_NO_LIMITS`, `FLAG_TRANSLUCENT_STATUS`, `setDecorFitsSystemWindows(false)`); with the status bar hidden (`FLAG_FULLSCREEN`, `SYSTEM_UI_FLAG_FULLSCREEN`) it still stays below the cutout, as Android letterboxes, unless `layoutInDisplayCutoutMode` is `SHORT_EDGES` or `ALWAYS`. It ends above the home indicator unless `SYSTEM_UI_FLAG_HIDE_NAVIGATION`, `SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION`, `FLAG_LAYOUT_NO_LIMITS`, `FLAG_TRANSLUCENT_NAVIGATION` or `setDecorFitsSystemWindows(false)`. A whole-screen theme paints the strips it leaves free black; a floating one leaves them to the screen behind.

`getDecorView()` of a dialog's window is a wrapper of the decor `FrameLayout`: every view member works on it, and it adds `setSystemUiVisibility`/`getSystemUiVisibility` (`FULLSCREEN`, `HIDE_NAVIGATION`, the `LAYOUT_*` and `IMMERSIVE*` flags; the light-bar flags are refused) and `setOnSystemUiVisibilityChangeListener` (`View.OnSystemUiVisibilityChangeListener`, Python-local), which is told the low-profile, navigation and fullscreen bits when a `setSystemUiVisibility` of the showing window changes them; iOS never brings a bar back by itself, so nothing else is reported.

`Activity.setRequestedOrientation`/`getRequestedOrientation` (SDK members of the host `Context`): the request is kept per plugin and is the `orientation` of the dialogs the plugin shows afterwards. The application's own screens keep their orientation. `REVERSE_PORTRAIT`, `NOSENSOR`, `LOCKED` and `BEHIND` are refused. `get/setVolumeControlStream` keeps the value; only the default and `STREAM_MUSIC` are taken, since the volume keys of an iPhone change the media volume.

### The application's window

`window.decor {}` returns the plugin's decor root: a host `FrameLayout` (one per plugin generation, made on first use) that fills a layer above the application's views in the window of the bound screen and leaves with the plugin. The layer and the root take no touch themselves: a touch reaches a plugin view only where one listens (clickable, a touch listener, a control), everything else goes to the application. `SCREEN_UNAVAILABLE` while no screen is visible. `window.keep_screen_on {on}` holds the idle timer off for the plugin until cleared or the plugin ends; it also backs `PowerManager.WakeLock` (`Context.getSystemService("power")`, Android's counting, timed `acquire(ms)`; every level keeps the screen on, because iOS runs the application neither with the screen off nor in the background, where a held lock does nothing) and is on while the window flag or any wake lock asks for it; `WifiManager.WifiLock` is state only; the application's own value comes back with the last holder. `window.metrics {}` returns `{width, height, insets: [left, top, right, bottom], visible: [left, top, right, bottom], rotation, refresh_rate, density, font_scale}` (`density` is the unit model's pixels per dp, 1; `font_scale` is sp per dp; see "Units"): the window's size, its safe area, Android's visible display frame (below the status bar, above the keyboard or the home indicator; the keyboard is followed from the first window operation on), `Surface.ROTATION_*` of the interface and the screen's frames per second.

`Activity.getWindow()` (an SDK member of the host `Context`) returns the one `Window` of the application per plugin. Real: `FLAG_KEEP_SCREEN_ON` through `addFlags`/`clearFlags`/`setFlags`/`setAttributes`, and `getDecorView()`. Natural: the three natural flags, `setFormat`, clearing a flag that is not set. Refused: every other flag and attribute, `setLayout`, `setGravity`, `setBackgroundDrawable`, `setDimAmount`, `setSoftInputMode`, the bar colours: they would restyle the application. Its decor view is a Python-local object over the decor root with exactly these members: `addView(child[, -1][, params])`/`addView(child, width, height)`, `removeView`, `getWidth`, `getHeight`, `getMeasuredWidth`, `getMeasuredHeight`, `getRootView` (itself), `getContext`, `getLocationOnScreen`, `getLocationInWindow`, `isAttachedToWindow`, `isShown`, `post`, `postDelayed`, `performHapticFeedback`, `requestLayout`, `invalidate`, `getSystemUiVisibility` (0), `getWindowVisibleDisplayFrame(Rect)`, `getWindowToken`. It is a `View`, `ViewGroup` and `FrameLayout` to `isinstance` (`JavaClass.__instancecheck__` answers for a host object of exactly that class and for a local object that declares the class in `__ayu_java_types__`). The application's own views are not its children: `getChildAt`, `getChildCount`, `findViewById`, `draw`, `setPadding`, `setBackground`, `setSystemUiVisibility`, `getViewTreeObserver` and every other member are not defined, and static preflight reports each as `sdk.unprovided_member (getDecorView().<member>)`.

### Overlays of the window service

`Context.getSystemService("window")` and `Activity.getWindowManager()` return the window service. `getDefaultDisplay()` gives a `Display`: `getSize`/`getWidth`/`getHeight`/`getMetrics` (the window without the home indicator's strip, as Android leaves out the navigation bar), `getRealSize`/`getRealMetrics` (the whole window), `getRotation`, `getRefreshRate`, `getDisplayId`; metrics have density 1 and 160 dpi. `AndroidUtilities.displayMetrics`, `AndroidUtilities.displaySize` and `Resources.getDisplayMetrics()` are filled by the same function ("Units").

`window.overlay.add {view, params}`, `window.overlay.update {view, params}` and `window.overlay.remove {view}` are `WindowManager.addView`, `updateViewLayout` and `removeView`: an unparented host view becomes an overlay window above every plugin's decor root (at most 32 per plugin) and is the plugin's again once removed. `params` is exactly `{width, height, gravity, x, y, alpha, touchable, modal, in_screen, clamp, keep_screen_on}`: size, gravity and offset as for a dialog; `touchable` false (`FLAG_NOT_TOUCHABLE`) lets every touch through; `modal` (a focusable window without `FLAG_NOT_TOUCH_MODAL`) keeps touches outside it from the application, as on Android; `in_screen` (`FLAG_LAYOUT_IN_SCREEN` or `FLAG_LAYOUT_NO_LIMITS`) places it in the whole window instead of inside the safe area; `clamp` false (`FLAG_LAYOUT_NO_LIMITS`) lets it leave the screen. The SDK refuses what has no rendering: `FLAG_WATCH_OUTSIDE_TOUCH`, `FLAG_DIM_BEHIND`, `FLAG_FULLSCREEN`, `FLAG_SECURE` and the other flags outside that list, system window types (`TYPE_STATUS_BAR`, `TYPE_INPUT_METHOD`, ...), brightness, orientation, margins, and a keyboard adjust mode on a focusable overlay. `TYPE_APPLICATION_OVERLAY`, `TYPE_PHONE`, `TYPE_SYSTEM_ALERT`, `TYPE_SYSTEM_OVERLAY` and `TYPE_TOAST` are taken as application overlays: Android shows them above other applications and asks for the overlay permission, iOS has no such window, so they live inside the application and need no permission (`Settings.canDrawOverlays` is not provided). They sit below dialogs the application presents. Android's exceptions are kept: adding a view twice is `IllegalStateException`, updating or removing one that is not attached `IllegalArgumentException`. While a view is an overlay its `getLayoutParams()` answers the `WindowManager.LayoutParams` it was added or last updated with, as on Android (an SDK answer for that one host object, `Scope.instance_members`).

`window.keyboard.hide {view}` is `InputMethodManager.hideSoftInputFromWindow(view.getWindowToken(), flags)` and `AndroidUtilities.hideKeyboard(view)`: the text input that is first responder in the window of the owned `view` resigns, and the result is whether one did (false for a view outside a window and while no keyboard is up). The keyboard is up exactly while a field has the focus, so unlike Android the field also loses the focus (`hasFocus()` turns false). `View.getWindowToken()` is the SDK's: one token per plugin generation for every attached view, null for a detached one; the flags and a token of another window make no difference because the application has one window.

`ui.text_layout {view}` is `TextView.getLayout()` for the label classes (`TextView`, `Button`, `CheckBox`): null until the label has a width (Android has no layout before the first measure), else `{width, starts, tops}` in UTF-16 offsets and points: the first character of every line closed by the length of the text, and the top of every line closed by the bottom of the last. The lines are TextKit's at the label's text width, which is where the label draws them for wrapped text (`AyuWave9WidgetsTests` compares both); a single-line text and a text with a line limit raise `UNSUPPORTED_API`, as does an `EditText`. The SDK turns the answer into an immutable Python-local `android.text.Layout` (`getLineCount`, `getLineForOffset`, `getLineTop`, `getLineBottom`, `getLineStart`, `getLineEnd`, `getHeight`, `getWidth`): a record of the moment it was asked, so a plugin asks again after `setText`, as it has to on Android where `setText` makes a new layout. The bottom of the last line includes the extra of `setLineSpacing`.

Spans in a label: `setText` of a host `SpannableString`/`SpannableStringBuilder` on a `TextView` or `Button` hands the label its non-empty spans as `{start, end, kind, value}` (UTF-16 units, attachment order) and the label draws them as attributed text over its own font and colour: `foreground` and `background` (ARGB), `underline`, `strikethrough`, `style` (bold and italic bits added to the font) and `typeface` (`monospace`, `serif`; any other family is the default face, as Android answers for a family it does not know). A later span wins over an earlier one; span flags play no part in static text. The spans stay through `setTextColor`, `setTextSize`, `setTypeface`, letter and line spacing and `setAllCaps`, and go with the next `setText`; `getLayout()` measures the drawn text. `setSpan` already refuses every other span class, so no span is dropped on the way. Not drawn: spans in an `EditText` or a `CheckBox` (plain text), a hint, and the spans of text built by the SDK's own Python classes (`Html.fromHtml`, a spannable built where the host classes are not declared), which is sent as plain text. There is no size, superscript, clickable or URL span and no `TextView.append`.

The text of an `EditText` is one model on both sides. `EditText.getText()` is the SDK's (it replaces the host's member, which stays for a host without these operations): a Python-local live `Editable` (`android_text._FieldText`, a `SpannableStringBuilder`) that reads the field with `ui.text_read {view}` (the string; asking for the `Editable` itself reads nothing) and edits it with `ui.text_replace {view, start, end, text, depth}`: UTF-16 offsets, `null` for the end of the text (`clear` is `0..null`, `append` is `null..null`), one call for each of `clear`, `append`, `insert`, `delete`, `replace`. The host replaces the range (`INVALID_ARGUMENTS` outside the text, which the SDK raises as `IndexOutOfBoundsException`), moves the selection as Android moves it (after the edit it shifts, inside it lands behind the new text) and tells the watchers. The field shows plain text: `setSpan`, `removeSpan` and `clearSpans` raise `UNSUPPORTED_API`.

A `TextWatcher` delivery is `beforeTextChanged(text, start, count, after, depth, view)`, `onTextChanged(text, start, before, count, depth, view)`, `afterTextChanged(text, depth, view)`: the host closes the arguments with the depth of the edit and the watched view. The SDK takes both off and hands the plugin's method what Android hands it, the `Editable` of the view: it answers the text of that edit (`toString()`, `str()`, `length()`, `len()`, `charAt`, `subSequence`) without a host call, and in `afterTextChanged` alone it takes changes (Android: changing the text in the other two is an error; here it raises `UNSUPPORTED_API`). An edit made inside a watcher goes to the host one `depth` deeper and comes back to the watchers with it, as Android re-enters them; a plugin guards with a flag as it does there. Android's chain ends in a stack overflow; here the edit that would be the 33rd in a chain is dropped and logged, and the host accepts no `depth` over 64.

`InputFilter`s (`EditText.setFilters`, `getFilters`; the plugin's own `dynamic_proxy(InputFilter)` and the built-in `LengthFilter` and `AllCaps` alike) run in the SDK, and the main thread never waits for Python, so a typed edit is deferred. `ui.text_filters {view, callback | null}` makes the field hold edits back: its delegate refuses every change, and the host calls `callback(view, seq, text, source, dstart, dend)` with the field's text and the replacement the user asked for. The SDK runs the chain as Android does (`filter(source, 0, length, dest, dstart, dend)`, a null result keeps the source, each filter sees what the one before it left) and answers `ui.text_commit {view, seq, text | null}`; the host then replaces `dstart..dend` with `text`, puts the caret behind it and tells the watchers once, with the filtered text. `null` drops the edit: a filter that raised (logged). One edit is with the filters at a time; edits typed meanwhile wait in order (at most 64) and are kept relative to the caret, so they land where they were typed once the one before them is applied. An answer for a `seq` that is no longer awaited is ignored (`false`), and an edit whose answer has not come 2 s later is given up when the next key arrives, so a revoked callback cannot freeze the field. A field with filters turns autocorrection and spell checking off and gives composition up: marked text reaches the filters as an ordinary insertion, so a composing keyboard (pinyin, kana) types its raw keys. The SDK's own edits pass the filters too, as on Android: `setText` (against an empty text) and every edit of the `Editable`.

### Static inspection

`getWindow` and `getDecorView` are no longer curated blockers. `android_window.static_window_uses` follows the results of `getWindow()`, `getDecorView()`, `getSystemService("window"|"audio")`, `getWindowManager()` and `getDefaultDisplay()` by name through assignments, attributes, the plugin's own functions (arguments and results) and literal lists, and reports through the `window_services` inventory: a member the object's class does not define (`getDecorView().getChildAt`, `getWindow().setLayout`, `Dialog.getWindow().setElevation`, `getSystemService(audio).setStreamVolume`), a named flag the window does not take (`getWindow().addFlags(FLAG_SECURE)`, `WindowManager.LayoutParams.flags(FLAG_WATCH_OUTSIDE_TOUCH)`), a visible keyboard state, all as `sdk.unprovided_member (...)`; and `getWindow()`/`getDecorView()`/`getSystemService(window)`/`getSystemService(audio)` as requirements of the operations above. A window is a dialog's only when its receiver is certainly a `Dialog` (`Dialog(...)`, `x.Dialog(...)`, `x["Dialog"](...)`, a name bound to `android.app.Dialog`); any other window is held to what the application's window gives. A value that reaches a container built at run time is not followed, and an argument that is not a named constant is not checked.

### Overlay permission (`android.provider.Settings`)

`Settings.canDrawOverlays(context)` answers true (`Python/_ayu_javalib/android_provider.py`): an overlay of the
window service is a view of this application and needs no permission. The class exists only on a host that
declares `window.overlay.add`. Its `ACTION_MANAGE_OVERLAY_PERMISSION`, `ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION`
and `ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION` are plain strings; an intent built with one opens an Android
settings screen and stays the reserved `intents.android_only` blocker, with one exception static inspection
recognizes (`_ayu_intents.static_actions`): an intent built only where `canDrawOverlays` answered false, which
never happens here. That is the body of an `if` whose test is `not <x>.canDrawOverlays(...)`, alone or as an
operand of `and`, and a method of a class whose only base is `BasePlugin` that is named nowhere in the source
except in such code or in itself (no decorator, not a name the SDK calls, not a string). `Settings.System`,
`Settings.Secure`, `Settings.Global` and `canWrite` are not provided.

### Audio (`audio.*`)

`audio.volume {}` returns `{volume}`: the output volume of the application's audio session, 0 to 1. `audio.focus {gain: true[, on_change]}` makes the session a playback session that mixes with other applications (as the bridge's players do) and returns whether the system accepted; `on_change` then receives `-2` (`AUDIOFOCUS_LOSS_TRANSIENT`) when the session is interrupted and `1` (`AUDIOFOCUS_GAIN`) when the interruption ends. `audio.focus {gain: false}` ends the reports; the session mixes, so nothing was taken from other applications. One holder per plugin, released with it.

`android.media.AudioManager` (Python-local; the instance is `Context.getSystemService("audio")`): the `STREAM_*`, `AUDIOFOCUS_*`, `RINGER_MODE_*`, `MODE_*`, `FLAG_*`, `ADJUST_*` and `FX_*` constants; `getStreamVolume`/`getStreamMaxVolume`/`getStreamMinVolume` for `STREAM_MUSIC` only, in the 16 steps of an iPhone's volume keys (other streams are refused: iOS tells an application no other volume); `requestAudioFocus(listener, streamType, durationHint)` and `abandonAudioFocus(listener)`. Not defined, because an application cannot do it on iOS: `setStreamVolume`, `adjustStreamVolume`, `adjustVolume`, the ringer mode, the audio mode, `dispatchMediaKeyEvent`, `playSoundEffect`, `isMusicActive`, `getDevices`, `AudioFocusRequest`. Unlike Android a gain does not silence other applications' audio.

## Plugin packages (`.elyx`, `.eaf`)

A package is a ZIP archive read as Android's `elyxcore` reads it: `refmap.{yaml,yml,json}` names `main`, `metainfo`, `assets`, `strings` and `wheels`; without a refmap the root `metainfo.*`, `main.py`, `assets/` and `strings/` are used. Manifests and string tables are JSON or a bounded YAML subset (`_ayu_yaml`: block and flow collections, plain/quoted/block scalars, PyYAML 1.1 scalar typing; anchors, tags, complex keys and multiple documents are errors).

Native side: `APBPythonRuntime` has `inspectPackage`, `preflightPackage` and `loadPackage(path:filename:completion:)`, which run on the interpreter thread exactly as the source entry points do (`$inspection` owner for inspection, one admitted job that inspects and then loads under the package's own id, the same queue budget and error codes; an invalid path is the source error 3). `AyuPluginService` accepts `.plugin`, `.elyx` and `.eaf`: a selected archive of at most 64 MiB is streamed into `AyuPlugins/Staging`, hashed and preflighted there, and that same file is moved to `AyuPlugins/<id>.<elyx|eaf>` beside the record's JSON (`packageExtension`); nothing is unpacked or executed. Blockers are shown as for a `.plugin`. Every enable hashes and preflights the stored archive again before `load_package`. Deleting the plugin removes the archive, the record, the settings namespace and `<plugins dir>/ElyxPlugins/<id>`; an update replaces whichever stored form the plugin had and keeps the previous one if a write fails. Restoring installed records never starts Python.

Entry points take the path of the stored archive, never its bytes:

- `inspect_package_json(path, filename="plugin.elyx") -> str` and `preflight_package_json(path, filename) -> str`: the plugin report shape (`metadata` mapped to the `__id__`… keys, `imports`, `classes`, `requirements`, `warnings`, `unsupported_sdk_symbols`, `imported_symbols`, `unsupported_imports`) plus `package: true`, `main`, `refmap`, `modules`, `entries`, `unpacked_bytes`, `sdk_requirements`, `package_findings` and, for preflight, `blockers`. `sdk_requirements` is collected over all modules as for a `.plugin` and yields the same `OPERATION` blockers; a method name counts as the package's own when any of its modules defines a function of that name. Every `.py` module outside the assets/wheels directories and dot-directories is inventoried; imports that resolve to the package's own modules (below the package root as Android resolves them, or beside the importing file) are not dependencies. `elyx` names are checked against the public `elyxcore` API plus `settings`, `refmap`, `metainfo` and, when the package has them, `assets` and `strings`. Additional blocker code `PACKAGE`: `compiled Python bytecode`, `bundled wheels`, `required plugin <id>` (only the built-in `zwylib` satisfies a `requires` entry). Nothing is authorized, unpacked or executed.
- `load_package(path, filename="plugin.elyx", expected_id=None) -> dict`: repeats the analysis, rejects any blocker with `LOAD_REJECTED`, then follows `load_plugin`: `plugin.authorize`, `plugin.activate`, execution, `on_plugin_load`. The archive is unpacked to `<plugins dir>/ElyxPlugins/<id>/`: each entry is streamed in 64 KiB pieces into a new `<name>.ayu-unpack` file (`O_EXCL | O_NOFOLLOW`) that is renamed into place, and a link or directory where a package file, its temporary file or a package directory belongs is `LOAD_REJECTED`, module source is executed from the inspected archive bytes under `ElyxPlugins.<id>.<module>` with real `__file__` paths, and the first `BasePlugin` subclass in the main module is instantiated. `unload_plugin` removes the generation's modules, including ones imported from its unpacked directory, and its `sys.path` entries. The unpacked files stay on disk.

Archive bounds: 64 MiB file, 4096 entries, 256 MiB unpacked, 32 MiB per entry, 4 MiB per Python module, 1 MiB per manifest or string table, 1024 modules, 512-byte entry names, depth 32. Encrypted entries, symbolic links, absolute or `..` paths, names ending in `.ayu-unpack`, backslashes, duplicate (case-folded) names and compression other than stored/deflate are `LOAD_REJECTED`. The cooperative load budget counts lines of every module below the package directory.

## Limits and validation

The source limit is **4 MiB UTF-8**, aligned across the installer, Objective-C load/preflight and Python inspection. Wire request/response limits remain independently bounded; AST depth/node quotas still apply even within the byte limit.

Wire bounds, enforced with the same numbers on both sides (`ayu_bridge.MAX_*`, `AyuPluginBridgeLimits`, `APBPythonRuntimeQueueBudget.h`; `Tests/Python/test_queue_transport.py` compares them):

| Envelope | Bound | Past it |
|---|---|---|
| Dispatch request | 262,144 bytes of JSON; 1,572,864 for `telegram.*` operations | `RESOURCE_LIMIT`, raised by the SDK before the host is called |
| Dispatch result | 262,144 bytes; 1,048,576 for `telegram.*` operations | `resource_limit` |
| Callback or event JSON read by the SDK | 6,000,000 characters | `PROTOCOL_ERROR` |
| Callback arguments from the host | 262,144 bytes; 5,900,000 for a `telegram.request` callback and for hook callbacks | see "Delivery queue" and `protocol-telegram.md` |
| Callback result | 1,048,576 bytes of JSON | `RESOURCE_LIMIT`; the callback counts as failed |

The interpreter queue (`ObjC/APBPythonRuntimeQueueBudget.h`) holds at most 64 jobs and 32 MiB. A queued job is charged its input (four bytes per UTF-16 unit); only the job that is executing also reserves the 7 MiB a maximum result can occupy, and a finished job keeps its input and its actual result charged until its completion has returned on main. Admission always leaves room for one such reservation, so every admitted job can run; when undelivered results leave none, the interpreter thread waits for main to take them. A job that does not fit is refused with code 4 and the runtime tells its client when room returns.

Python bounds: source 4 MiB UTF-8, JSON input 6 million characters, nesting 64, 32 loaded scopes, 4096 callbacks and 1024 registrations per plugin. Host objects and callbacks are bounded by what is alive ("Object lifetimes": 8,192 objects, 2,048 views, 2,048 callbacks per plugin). Native host must separately bound its handles/queues and preserve signed Int64 values. A cooperative `sys.settrace` CPU-time budget uses `time.thread_time` and checks every 64 original-source line events: load 2 CPU seconds, callback/event 250 CPU ms, settings/unload 500 CPU ms. The previous trace is restored. Elapsed wall time and I/O waits are not the budget. This interrupts ordinary Python loops but is catchable and cannot interrupt blocking native/stdlib calls; it is not a hostile-code watchdog or sandbox, and no native watchdog is implemented by this SDK.

No upstream requests/pip installation, Android emulator, arbitrary Java class/member, arbitrary Swift selector, Python native extension loader, unrestricted method hooking, Android Canvas renderer, or full Android layout engine is supplied in these Python files. The optional requests facade above is only its documented subset. Host capabilities must advertise only adapters really implemented. A plugin may pass static inspection and later request a dynamically computed unsupported API: it must then receive an explicit failure. Static inspection is a preflight, not proof of full compatibility or a security sandbox.

Tests in Tests/Python use a fake injected host, test-authored synthetic source and offline source/hash fixtures only. They cover owner isolation, response validation, generation-bound lifecycle events, remote reference round trips, callback lifetime, unload cleanup, enums, undeclared classes and pre-execution rejection. HTTPS fixtures use a fake urllib opener and fake clock; no live service is contacted. No supplied plugin is executed. Offline source wiring and hash checks do not execute Swift, establish native UI behavior or verify device startup. Native integration still requires the authorized iOS test environment and real device/recorded-frame verification.
