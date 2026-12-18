# Python-local helper hook contracts

The helper contribution provides **63 method symbols and 90 exact Java signature
entries**. A symbol is one fully qualified class plus method name; overloads
share a symbol. These hooks wrap existing Python SDK helper calls within the
calling plugin generation, with an explicit local-port opt-in. They have **no
global native effect**: registering a helper hook does not intercept
Telegram-iOS's renderer, native peer cache, permission checks, player or
arbitrary application calls.

The separate screen contribution provides eight visibility observer signatures.
Together these contributions add **98 exact signature entries across 71 method
symbols**: 90 local helpers plus eight native screen observers. The registry
baseline had 23 symbols/26 signatures; the measured complete registry has
**94 symbols/124 signatures**. Network and player contributions advertise zero
additional Xposed signatures. These counts do not measure plugin compatibility
or native interception coverage.

| Helper class | Method symbols | Exact signatures |
|---|---:|---:|
| `android.text.TextUtils` | 4 | 5 |
| `org.telegram.messenger.DialogObject` | 5 | 6 |
| `org.telegram.messenger.UserObject` | 5 | 6 |
| `org.telegram.messenger.ChatObject` | 7 | 12 |
| `org.telegram.messenger.FileLoader` | 3 | 7 |
| `org.telegram.messenger.MessageObject` | 39 | 54 |
| **Local helper total** | **63** | **90** |

Relative to the initial 61-symbol/88-signature helper table, `isUserSelf` adds
one symbol/signature, the three TextUtils predicates add three, and withdrawing
`canSendMessages` and `canPinMessages` removes exactly **two symbols and two
signatures**. No replacement targets were added to reach a numerical threshold.

The executable inventory is
[`_ayu_xposed_helpers._SIGNATURES`](../submodules/AyuPluginBridge/Python/_ayu_xposed_helpers.py).
Additional signatures cover connected peer identity, user/chat classification,
message metadata, media classification and file naming, subject to the limits
below.

## Explicit local-port scope

A plugin intentionally ported to use these Python SDK calls must declare this
metadata once at module scope, as a literal string:

```python
__ayu_hook_scope__ = 'python_local'
```

This opt-in is available to single-source ports. Archive manifests do not carry
the scope, so declarations inside package modules cannot unblock these hooks.

`ayu_bridge` extracts this metadata without executing the source. The central
Xposed static inspector and runtime registration enforce it for every target
whose point name starts with `python.helper.`. With no declaration, preflight
retains the reserved `hooks.java_method` requirement and runtime registration
raises `UnsupportedAPI`. A computed value or duplicate declaration does not
establish this scope. Normal helper calls without hook registration need no
scope opt-in. Existing capability and callback checks still apply after opt-in.

The declaration acknowledges that only calls within the plugin's Python SDK
scope can reach these hooks. Adding the flag alone cannot port a callback that
depends on an Android application call stack, renderer or native state.

The independent read-only saved-corpus inventory found just two overlapping
helper names at three hook sites: `TextUtils.join` in `better_previews` and `itt`,
and `ChatObject.areTabsEnabled` in `always-tabs-forums.plugin`. The preview
callbacks also expect Android's `DispatchQueue.run` stack. The unchanged forum
plugin previously passed helper preflight with only `log.write` and
`telegram.peer` despite being unable to affect native forum tabs; the scope
guard restores its `hooks.java_method` blocker. None of these sources was
executed or compiled, and these overlaps establish no plugin coverage.

## Reference evidence and exclusions

The read-only Android reference examined is
`C:/Users/PC/ayugram-apk-src/sources/`. Line numbers below refer to that checkout.
All four declarations are public static methods returning `boolean`, with one
argument and no overloaded variant among these candidates.

| Candidate | Declaration and behavior evidence | Outcome |
|---|---|---|
| `UserObject.isUserSelf(TLRPC.User)` | `org/telegram/messenger/UserObject.java:41`: null is false; otherwise an old self-user constructor or `user.self` is true | Added for local TL users. The current schema has no `TL_userSelf_old3`; supported constructors are classified by their `self` flag. No account lookup or inferred identity is substituted. |
| `ChatObject.isLeftFromChat(TLRPC.Chat)` | `org/telegram/messenger/ChatObject.java:2162`: save-deleted mode returns `chat == null || chat.left`; the other branch also classifies empty, forbidden and deactivated chats as left | Blocked: the local implementation has only the latter data rules. |
| `ChatObject.isKickedFromChat(TLRPC.Chat)` | `ChatObject.java:2169`: save-deleted mode also uses only null/left; otherwise null, empty, forbidden, kicked, deactivated and a `view_messages` ban determine the result | Blocked: the Android preference is absent locally. |
| `ChatObject.isNotInChat(TLRPC.Chat)` | `ChatObject.java:2177`: save-deleted mode uses null/left; otherwise it includes empty, forbidden, kicked and deactivated chats | Blocked despite an existing local consumer in `canSendMessages`: that consumer cannot supply the missing preference. |

`com/radolyn/ayugram/AyuConfig.java:72` initializes `saveDeletedMessages` with
`BooleanPref(true, ...)`; lines 122 and 126 expose its getter and setter. This is a
material default, not an optional argument that can be dropped. For example, a
non-null chat with `left == false` and `kicked == true` gives false for Android's
`isNotInChat` and `isKickedFromChat` in save-deleted mode; the existing local
facade returns true. A deactivated chat with `left == false` also demonstrates
the `isLeftFromChat` difference.

No configuration value is invented to reach a target count. The existing local
chat predicates remain callable with their existing behavior, but are absent
from the hook factory. Runtime hook registration refuses them and static
inspection retains the reserved `hooks.java_method` requirement.

`canSendMessages(Chat)` and `canPinMessages(Chat)` were also removed from the
target table. `ChatObject.java:2460` shows that `canSendMessages` reaches the
setting-dependent `isNotInChat` and the boost restriction bypass absent from the
local body. `canPinMessages` is withdrawn with the permission helpers pending
separate semantic coverage; its declaration at line 2527 does not itself
establish a save-deleted preference dependency. Their existing Python methods
remain callable under the local facade's limits, without advertised hooks.

All **85 retained Telegram declarations** were checked against parameter order,
types, return types and staticness in `DialogObject.java`, `UserObject.java`,
`ChatObject.java`, `FileLoader.java` and `MessageObject.java`. The other five
entries are TextUtils methods. The three predicates follow pinned AOSP
[`android-15.0.0_r1/TextUtils.java`](https://raw.githubusercontent.com/aosp-mirror/platform_frameworks_base/android-15.0.0_r1/core/java/android/text/TextUtils.java):
`isEmpty` at line 610, `getTrimmedLength` at line 653 and `equals` at line 678;
both `join` overloads are in the same file. Declaration matching establishes the
inventory's shape, while the local behavior and explicit limits below determine
what an original call can do.

## Exact supported signatures

In this inventory, `S` means static and `I` means instance. `User`, `Chat`,
`Message`, `MessageMedia`, `Document`, `Photo`, `PhotoSize`, `Peer`, `InputPeer` and
`Dialog` mean nested classes of `org.telegram.tgnet.TLRPC` (Java binary names use
`TLRPC$...`). `TLObject` means `org.telegram.tgnet.TLObject`. `MessageObject` means
`org.telegram.messenger.MessageObject`; `String`, `CharSequence`, `Object` and
`Iterable` use `java.lang`, and `ArrayList` uses `java.util`. Each alternative
parameter list below is a separate exact signature.

```text
android.text.TextUtils
  S join(CharSequence, Object[]) -> String
  S join(CharSequence, Iterable) -> String
  S isEmpty(CharSequence) -> boolean
  S equals(CharSequence, CharSequence) -> boolean
  S getTrimmedLength(CharSequence) -> int

org.telegram.messenger.DialogObject
  S getDialogId(TLObject) -> long
  S getPeerDialogId(Peer) / (InputPeer) -> long
  S isEncryptedDialog(long) -> boolean
  S isFolderDialogId(long) -> boolean
  S initDialog(Dialog) -> void

org.telegram.messenger.UserObject
  S isBot(User) -> boolean
  S isDeleted(User) -> boolean
  S isUserSelf(User) -> boolean
  S getUserName(User) -> String
  S getPublicUsername(User) / (User, boolean) -> String

org.telegram.messenger.ChatObject
  S areTabsEnabled(Chat) -> boolean
  S isChannel(Chat) / (long, int) -> boolean
  S isMegagroup(Chat) / (int, long) -> boolean
  S isForum(Chat) / (int, long) -> boolean
  S isMonoForum(Chat) / (int, long) -> boolean
  S getPublicUsername(Chat) / (Chat, boolean) -> String
  S hasAdminRights(Chat) -> boolean

org.telegram.messenger.FileLoader
  S getDocumentFileName(Document) -> String
  S getAttachFileName(TLObject) / (TLObject, String) / (TLObject, String, String) -> String
  S getClosestPhotoSizeWithSize(ArrayList, int) / (ArrayList, int, boolean)
      / (ArrayList, int, boolean, PhotoSize, boolean) -> PhotoSize

org.telegram.messenger.MessageObject
  I getId() -> int
  I getRealId() -> int
  I getDialogId() -> long; S getDialogId(Message) -> long
  I getChatId() -> long; S getChatId(Message) -> long
  S getPeerId(Peer) -> long
  I getFromChatId() -> long; S getFromChatId(Message) -> long
  S getMedia(Message) / (MessageObject) -> MessageMedia
  I getDocument() -> Document; S getDocument(Message) -> Document
  I getPhoto() -> Photo; S getPhoto(Message) -> Photo
  I getSize() -> long
  S getMessageSize(Message) -> long
  I getFileName() -> String
  S getFileName(Message) / (Document) / (MessageMedia) -> String
  I getDocumentName() -> String
  I getDuration() -> double
  I getMusicTitle() / (boolean) -> String
  I getMusicAuthor() / (boolean) -> String
  I isMediaEmpty() -> boolean; S isMediaEmpty(Message) -> boolean
  I isVoice() -> boolean; S isVoiceMessage(Message) -> boolean
  I isRoundVideo() -> boolean; S isRoundVideoMessage(Message) -> boolean
  I isGif() -> boolean; S isGifMessage(Message) -> boolean
  I isVideo() -> boolean; S isVideoMessage(Message) -> boolean
  I isMusic() -> boolean; S isMusicMessage(Message) -> boolean
  I isPhoto() -> boolean; S isPhoto(Message) -> boolean
  I isForwarded() -> boolean; S isForwardedMessage(Message) -> boolean
  S isVoiceDocument(Document) -> boolean
  S isMusicDocument(Document) -> boolean
  S isVideoDocument(Document) -> boolean
  S isRoundVideoDocument(Document) -> boolean
  S isGifDocument(Document) / (Document, boolean) -> boolean
  S isNewGifDocument(Document) -> boolean
  S isStickerDocument(Document) -> boolean
  S isVideoStickerDocument(Document) -> boolean
  S isAnimatedStickerDocument(Document) / (Document, boolean) -> boolean
```

## Dispatch and callback contract

The factory `targets(Target, HookPoint, Contract)` imports neither the providers
nor the central dispatcher. Each entry uses a method-specific
`python.helper.<class>.<method>` point with no host hook operation and
`contract=None`. Provider installers run after class definitions; the TextUtils
installer runs before `HOST_MEMBERS` captures `join`. Reinstalling does not stack
wrappers, and original provider descriptors and local argument guards remain in
place.

A matching call selects an exact Java signature and looks up hooks for the
current plugin generation. Its wrapper passes a callable original to the central
dispatcher and returns `getResultOrThrowable()`. Before hooks can replace
arguments or skip the original with a result/throwable; the original receives
the arguments left by before hooks. After hooks see the actual result or captured
ordinary exception and can replace or recover it. Static calls have
`thisObject == None`; instance calls expose their local receiver. Callback
priority, rollback on callback failure and generation cleanup are owned by the
central Xposed dispatcher.

Reflection calls `validate_invocation(target, receiver, arguments)` **before**
its target-exception wrapper. Validation checks the selected signature's arity,
receiver, primitive types/ranges and reference assignability without firing
hooks. It returns normalized arguments; Python list/tuple values can become a
local `Object[]`, `Iterable` or `ArrayList` as the selected parameter requires.
An existing Java `ArrayList` cannot satisfy `Object[]`, a `MessageObject` cannot
satisfy `TLRPC.Message`, and maps or bare Python iterators cannot satisfy a
selected Java Iterable parameter. Static invocation ignores its receiver.

Invalid argument types/arity and wrong receivers raise Java
`IllegalArgumentException` directly; a null instance receiver raises Java
`NullPointerException` directly. Null reference arguments pass validation. Java
throwables raised inside the original body or supplied as the hook result are
wrapped in `InvocationTargetException` by reflection. Direct helper calls expose
their throwable directly; bridge refusals remain explicit refusals.

`is_static(target)` and `invoke(target, receiver, arguments)` retain the exact
selected overload, including ambiguous nulls and array/Iterable calls. `invoke`
also validates and dispatches that signature once. Exact reflected registration
affects only that overload. An Android instance-to-static delegation is a second
method invocation and can fire its own hooks: for example, `isVoice()` calls
`isVoiceMessage(messageOwner)`, and `getDialogId()` consumes the static overload's
result. `getChatId()` reads its own peer directly in this source version;
`obj.getChatId(otherMessage)` selects the static Message signature. Ordinary
round-video classification retains its represented `isRoundVideoCached` state.

The Message overloads of `getMedia`, `getDocument`, `getPhoto` and `getFileName`
throw on null inside the target body. `getMedia(MessageObject)` accepts a null
object or absent `messageOwner`; the Document and MessageMedia overloads of
`getFileName` return `""` on null. Retaining the selected overload preserves
these distinctions.

The self-user tests demonstrate downstream local classification: replacing a
before-hook argument with a self user changes a recipient classification from
`other` to `self`; replacing the result with false changes a self user's
classification to `other`. The original TL flags remain untouched. Other tests
exercise real SDK consumption through outgoing message text, input peers in
request payloads, media predicates and filename-derived download keys.

## Text and metadata behavior

`isEmpty` treats null as empty. `equals` short-circuits identity/nulls, compares
UTF-16 units, ignores spans, and performs no normalization or case folding.
`getTrimmedLength` counts UTF-16 units after removing only edge U+0000–U+0020
units and throws Java `NullPointerException` on null. Custom CharSequences keep
their own `length()` and `charAt()` behavior and exceptions; these predicates
do not stringify them or alter spans.

`join` follows the array or Java iterator selected by its parameter. Null tokens
throw Java `NullPointerException`; a null delimiter is never read for empty or
single-token input and appends `"null"` between multiple tokens. Null token
elements stringify as `"null"`. Custom delimiters are read through CharSequence
accessors when appended.

`ChatObject.getPublicUsername(chat, True)` falls back to `chat.username` after a
null or empty usernames list; a nonempty list with no eligible entry does not
trigger that fallback. Music metadata preserves Android's branch-specific
boolean flag: missing documents still reach the unknown-title/artist fallback
even with `False`, while voice metadata can return null when requested. The
local unknown fallbacks remain the explicit English strings `"Unknown title"`
and `"Unknown artist"`; they do not reproduce Android localization. Voice and
round-video date, quick-reply and sender-name branches that require Android
localization/state raise `UnsupportedAPI`.

## Limits

- Effects apply only where Python SDK or plugin-local code calls these wrapped
  helpers. Native app behavior is unaffected unless plugin code explicitly uses
  the resulting value in a supported bridge action.
- Host-declared classes and members retain precedence. An SDK fallback member
  uses the wrapped provider; a host-declared `TextUtils.isEmpty` still uses the
  host implementation. Local helper registration does not intercept that host
  member automatically.
- Native `RemoteObject`/`JavaClass` snapshots are not full local TL data. Existing
  snapshot guards still refuse them before hooks can manufacture a successful
  result. Local class capability gates, including `telegram.peer`, still apply.
- The current TL schema excludes old-layer constructors such as
  `TL_userSelf_old3`. No legacy constructor equivalence is added by these hooks.
- Local message media reads cover ordinary owner media, the represented extended
  media unwrap, webpages, games, story documents and the single paid-media
  document branch. Rich-message document/photo/video reads raise `UnsupportedAPI`.
  Sponsored media, animated-emoji document overrides, selected video-quality
  documents and native type/layout state are absent from the local facade.
  `getDuration` reads document attributes without Android's native duration
  caches/player override or type-dependent story fallback. `isRoundVideo` has
  its represented cache but no native `type == 5` shortcut. These are bounded
  local originals, not globally exact Android originals.
- Photo filenames with empty size lists return `""`; nonempty lists raise
  `UnsupportedAPI` because the Android photo-size preference is unavailable.
  Document, webpage and ordinary instance filename delegation remain local.
  `areTabsEnabled` reads local `forum_tabs`; Android's
  `SharedConfig.forceForumTabs` debug switch is absent. The excluded chat
  permission methods do not acquire missing configuration through opt-in.
- Python convenience calls outside the advertised signatures retain their
  existing implementation behavior without inventing hook overloads. This
  includes the four-argument closest-photo form. For direct calls, Python
  lists/tuples and local arrays select the join array entry; Java Iterable values
  select Iterable. Python maps and iterators do not become Java Iterable hook calls.
- `FileLoader.changePriority`, native message rendering/layout, player actions,
  WebFile GIF overloads and static document music metadata overloads are outside
  this table. The MediaController snapshot validation integration adds no player
  Xposed targets.
- A clean AST/preflight report proves only that the source has no detected
  static blockers under those capabilities. It is not evidence of plugin
  functionality, native rendering parity or device behavior.

## Verification

[`test_xposed_helpers.py`](../submodules/AyuPluginBridge/Tests/Python/test_xposed_helpers.py)
contains **43 authored synthetic tests**. They exercise every one of the 90
signatures through direct and explicit-target invocation, check one dispatch for
each selected method and exact `param.method` metadata, and verify intentional
nested delegation separately. Coverage includes argument/result consumption,
skip, original exceptions, recovery, hook throwables, unhook/unload, plugin
isolation, idempotent installation, host-member capture and snapshot refusal.

Tests distinguish invalid reflected arguments/arity/receivers (direct Java
errors with no hooks fired) from valid nullable arguments whose target body
throws (wrapped only by reflection). They cover TextUtils Unicode/surrogate
behavior, custom CharSequences and Java Iterables, span preservation, metadata
branches, empty photo filenames, delegation order/cache behavior and results
consumed by send/request/download callers. Authored hook sources opt into
`python_local`; a source without the declaration stays blocked in both static
inspection and runtime registration. Wrong signatures and all five excluded
chat methods retain `hooks.java_method` even with the declaration.

From the repository root on this Windows checkout:

```powershell
& 'C:\Users\PC\AppData\Local\Python\pythoncore-3.14-64\python.exe' -B -X utf8 -m unittest discover -s submodules/AyuPluginBridge/Tests/Python -p test_xposed_helpers.py -v

$env:PYTHONPATH = 'C:\Users\PC\ayugram-ios-master\submodules\AyuPluginBridge\Tests\Python'
& 'C:\Users\PC\AppData\Local\Python\pythoncore-3.14-64\python.exe' -B -X utf8 -m unittest test_xposed_helpers test_xposed_local_scope test_xposed_player test_telegram_messenger test_telegram_host test_javalib_text test_pymembers_helpers test_pymembers_constants test_pymembers_reflection test_wave9_reflection test_xposed_dispatch test_xposed_overloads test_hook_point_wiring test_message_copy_hook test_send_hook_text_entities test_xposed_screens test_xposed_host_reflection -q
```

Results: **43/43 helper tests and 208/208 combined tests passed**. Source checking
matched all 85 retained Telegram declarations, and runtime inventory measured
63/90 helpers and 94/124 total registry symbols/signatures. The combined command
above includes four scope tests, the complete host-reflection module and
`test_photo_of_a_message`. That existing photo test retains its nonnull and
instance assertions and now checks direct Message-null `NullPointerException`,
reflected Message-null wrapping, and the nullable `getMedia(MessageObject)`
overload. The provider's sourced null behavior is preserved.

These helper results use a synthetic Python host and read-only Android source
inspection. UTF-8 mode avoids a Windows default-codepage failure when source
checks read Swift. The full SDK suite and linked native application require
separate validation; this helper suite establishes no simulator or device
behavior. Supplied plugin sources were neither executed nor compiled.
