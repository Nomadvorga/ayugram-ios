# AyuPluginBridge Telegram host contract

Operations the Python SDK uses to reach Telegram itself: API requests, request/update/send hooks, sending and
editing, cached peers and messages, the chat list, the visible screen, files, the audio player, menus and the plugin list.
Everything here extends `protocol.md` (transport, ownership, generations, limits) and nothing replaces it.

The SDK side is tested against a
synthetic host (`Tests/Python/test_telegram_*.py`). The Swift bridge side of the `telegram.*` operations exists
(`Integration/AyuPluginTelegramBridge.swift`: validation, ownership, quotas, hook chains) and is tested against a fake
backend; it reaches Telegram through `AyuPluginTelegramBackend`, which the app implements for every `telegram.*`
operation of this document (`Resources/CommonBridge/TELEGRAM-BACKEND.md` lists the differences from this
contract; none of it has run on a device). `menus.add` has its Swift side (`Integration/AyuPluginMenus.swift`)
and is declared only while that backend serves `telegram.peer` and `telegram.messages`; `resources.resolve` is
implemented and declared (`Integration/AyuPluginResources.swift`); `plugins.list`, `plugins.settings` and
`ui.layout_params` are implemented and always declared (`Integration/AyuPluginRegistryBridge.swift`,
`Sources/AyuBridgeLayoutParams.swift`). A host declares an operation in `runtime.capabilities.operations` only when it implements it
exactly as written; until then the SDK reports the dependent classes and entry points as preflight blockers and
raises `UNSUPPORTED_API` at call time.

## Conventions

- **Threading.** Every operation is dispatched on the Python queue thread and returns on it. The host may block that
  thread briefly to read state (a Postbox transaction, a main-thread snapshot); it must never make main wait for
  Python. Callbacks are delivered later through `invoke_callback_json`, never inside the dispatch that registered them.
- **Ownership.** Tokens, request ids, hook sets and menu items belong to the calling plugin generation.
  `plugin.deactivate` cancels in-flight requests (their callbacks never fire), clears the hook set and removes
  send hooks and menu items.
- **Accounts.** `account` is the bridge's account index (the value of `UserConfig.selectedAccount`), a nonnegative
  integer. An unknown or inactive index fails with `account_unavailable`.
- **Ids.** Dialog ids are Android dialog ids as signed 64-bit integers: user id for a private chat, the negated chat
  or channel id for groups and channels. Message ids are 32-bit; constructor ids are unsigned 32-bit integers.
- **Errors.** `invalid_arguments` for a malformed call (unknown key, wrong type, out of range), `UNSUPPORTED_API` for
  a well-formed request the host does not serve, `resource_limit` for a quota, `account_unavailable`,
  `screen_unavailable`, `timeout` when the app did not answer a state read or queue an action within 5 seconds. A
  host never answers a request it cannot serve with an empty or default result.
- **Unknown keys.** Arguments are closed objects: the host rejects a key this document does not list.
- **Existing operations.** The account, user-config and fragment adapters behind `client.call` stay as they are;
  the Python-local `AccountInstance`, `LaunchActivity` and fragment classes compose them.

### TL values

A TL object crosses the bridge as `{"tl": "<base64>"}`: the standard-alphabet, padded base64 of its *boxed* binary
TL serialization (constructor id first), exactly what `Api.parse(Buffer)` reads and `serialize(buffer, true)` writes.
The SDK serializes with the Android class table generated for **layer 233** (`_ayu_javalib/_telegram_tl_schema.py`,
`LAYER`), which is the layer of `submodules/TelegramApi/swift_scheme.tl`. A host built for another layer must not
declare any operation that carries TL values until the table is regenerated
(`Build/generate_tl_schema.py`). Bounds: 1 MiB (1,048,576 bytes) decoded for a value the SDK sends, 4 MiB
(4,194,304 bytes) for a value the host sends. The SDK refuses to encode a larger value (`ValueError`) and the host
answers one with `invalid_arguments`; a larger response is replaced by a `TL_error` with code 500 and text
`RESPONSE_TOO_LARGE`. The SDK raises `PROTOCOL_ERROR` for bytes it cannot decode, including a constructor outside
its table and trailing bytes.

These bound one value. A value also has to fit the envelope that carries it (`protocol.md`, "Limits and
validation"), and the envelopes are sized so that the two paths plugins depend on carry a full value:

| Envelope | Bound | TL it carries |
|---|---|---|
| Request of a `telegram.*` operation | 1,572,864 bytes of JSON | one 1 MiB value (1,398,104 base64 characters) and 170 KiB of other arguments; several values share it |
| Arguments of a `telegram.request` callback | 5,900,000 bytes of JSON | one 4 MiB response |
| Arguments of a hook callback | 5,900,000 bytes of JSON | the hooked object up to 4 MiB; a request and its response together must fit |
| Result of a `telegram.*` operation (`telegram.peer`, `telegram.messages`) | 1,048,576 bytes of JSON | about 767 KiB in total |
| Answer of a hook callback | 1,048,576 bytes of JSON | a modified object of about 767 KiB |

The host does not escape `/` in JSON, so a value costs four characters per three bytes whatever its content. A
response that does not fit its callback is replaced by `RESPONSE_TOO_LARGE`
as above, a dispatch result that does not fit fails with `resource_limit`, a hook answer that does not fit fails
(`RESOURCE_LIMIT`) and counts as strategy 0, and an object too large to show a hook
passes that hook unchanged.

A function response that is a bare TL vector (`Vector<int>`, `Vector<User>`, ...) is sent as the vector's own
serialization (`0x1cb5c415`, count, items). A `Bool` is `boolTrue`/`boolFalse`. An RPC error is the TL object
`error#c4b9f9bb code:int text:string`.

A TL `bytes` field is Python `bytes`, except the eight that Android declares as `NativeByteBuffer`:
`upload.file.bytes`, `upload.webFile.bytes`, `upload.cdnFile.bytes`, `upload.saveFilePart.bytes`,
`upload.saveBigFilePart.bytes` and `data` of `messages.sendEncrypted`, `sendEncryptedFile` and
`sendEncryptedService`. The SDK decodes those into its `NativeByteBuffer` at position 0 with the limit at the
length, and writes one from its start to its limit (`bytes` are still accepted when a plugin sets the field).
`NativeByteBuffer.buffer` is Android's public field: a direct little-endian `java.nio.ByteBuffer` over the same
bytes that shares the position and limit, so `buffer.rewind()`, `remaining()` and `get()` work as on Android.

### Other value shapes

- A **message reference** (the wire form of an SDK `MessageObject`): `{"dialog_id": int64, "id": int32,
  "message": {tl}}`. The host identifies the message by `dialog_id` and `id`; `message` is the SDK's copy.
- A **resource id** (`R.drawable.msg_x`, `R.raw.x`): `{"resource": "<kind>", "name": "<name>"}`.
  Android resource integers do not exist on iOS. The class `R` exists only on a host that declares
  `resources.resolve` (below); such a host accepts this object in the members that section lists, resolves the
  name against its own icon table, and rejects a name it does not map. Menu icons are sent as the bare drawable
  name string, as Android's `MenuItemData.icon` is.

## Requests

### `telegram.request`

Backs `client_utils.send_request`, `AccountClient.send_request`, `ConnectionsManager.sendRequest`.
`send_request(request, fn)` sends whatever `fn` is, as Android does (it binds the value and calls it when the
response arrives): a `None` delegate is skipped, any other value that is not callable is logged as a failed delegate.

| | |
|---|---|
| Arguments | `{account:int, request:{tl}, flags:int, callback:$callback}`. `request` is an API function. `flags` is Android's `ConnectionsManager.RequestFlag*` bit set (0..2^31-1); the host honours `RequestFlagFailOnServerErrors` (2) and may ignore the others |
| Result | request id: integer in `1..2^31-1`, unique among the generation's in-flight requests |
| Callback | exactly once, `(response, error)`: `({tl}, null)` on success, `(null, {tl error})` on an RPC or transport failure (transport failures use code -1 and a short text), `(null, null)` when a pre-request hook of any plugin cancelled the request. The callbacks of one generation arrive in the order the responses did. A burst of responses is queued, never dropped (`protocol.md`, "Delivery queue"): each generation has a slot for all 64 callbacks and 8 MiB for their bytes, and a response that arrives when those bytes are taken is delivered as the transport failure `CALLBACK_QUEUE_FULL` |
| Bounds | 64 in-flight requests per generation (`resource_limit`); request and response sizes as in *TL values* |
| Errors | `invalid_arguments` for bytes that are not a function of the host's layer; `UNSUPPORTED_API` for functions the host refuses to send for plugins. The host must refuse `auth.*`, `account.deleteAccount`, `account.resetAuthorization`, `account.resetPassword`, `account.updatePasswordSettings` and wrapped requests (every generic function that carries another query: `invokeAfterMsg`, `invokeAfterMsgs`, `invokeWith*`, `initConnection`); it may refuse more, never silently |

The request goes through the account's normal network stack, after the request hooks below. The host does not
apply the response to its own state unless the function's normal handling does (a returned `Updates` is processed as
if the app had sent the request). The callback's result is ignored.

### `telegram.request.cancel`

Backs `ConnectionsManager.cancelRequest`. Arguments `{account:int, request_id:int}`; result `null`. Cancels an
in-flight request of the calling generation; its callback is not invoked. An unknown or finished id is not an error.

### `telegram.connection`

Backs `ConnectionsManager.getCurrentTime`, `getCurrentTimeMillis`, `getTimeDifference`, `getConnectionState`,
`getCurrentDatacenterId`, and the `date` of `client_utils._prepare_document`.

Arguments `{account:int}`. Result `{time_ms:int, time_difference:int, state:int, datacenter_id:int}`: server-corrected
Unix time in milliseconds, server minus local clock in seconds, Android's connection state (1 connecting, 2 waiting
for network, 3 connected, 4 connecting to proxy, 5 updating) and the main datacenter id.

## Hooks

Hook callbacks return a JSON object that the host must wait for before continuing with the request, update or
message. The wait is asynchronous (the network or state queue continues with other work) and bounded: after
2 seconds (30 seconds for `on_send_message_hook`, see `telegram.hooks.send_message`), or when the callback fails,
the host continues as if the plugin had returned strategy 0. Strategies are
Android's: `0` DEFAULT (no change), `1` CANCEL, `2` MODIFY (use the returned object, continue with the next plugin),
`3` MODIFY_FINAL (use it and call no further plugin). A MODIFY result whose object is `null`, or is not a valid
value for the hook, changes nothing; MODIFY_FINAL still ends the chain. An answer that is not an object of the
listed keys is a failed callback. Plugins are called in descending priority, ties in ascending plugin id; one plugin
is called once per event. A host bounds the events that wait for hook answers (256) and passes further ones
unchanged.

### `telegram.hooks.set`

Backs `BasePlugin.add_hook`/`remove_hook` and the `pre_request_hook`, `post_request_hook`, `on_update_hook`,
`on_updates_hook` methods. Android matches hooks by the Java simple class name; the SDK resolves names to
constructor ids, so the host matches ids only.

| | |
|---|---|
| Arguments | `{requests:[[constructor, priority]], updates:[[constructor, priority]], containers:[[constructor, priority]], on_request:$callback, on_response:$callback, on_update:$callback, on_updates:$callback}`. Each list is sorted by constructor, has no duplicate constructor, and the three together hold at most 4096 entries; `priority` is a signed 32-bit integer |
| Result | `null`. The call replaces the generation's whole hook set atomically; three empty lists clear it. The four callback references stay the same across calls of one generation |

- `requests`: functions. Before any outgoing API request (the app's own and plugins') whose constructor is listed is
  sent, the host calls `on_request(account, {tl request})` → `{strategy, request:{tl}|null}`. CANCEL drops the
  request: a plugin that sent it gets the `(null, null)` callback, and an app caller is never answered, as on
  Android. A modified request replaces the original and must be a function that `telegram.request` does not
  refuse. A plugin's own request may become any such function and its callback receives the response of what was
  sent. A request of the app keeps its typed caller: it may be replaced by the same function with other arguments,
  or by a function with the same result type; any other replacement is ignored and the original is sent.
- Scope of `requests`: the account's main session, which carries every API call of the app and of plugins. File
  parts (`upload.getFile`, `upload.saveFilePart`, `upload.saveBigFilePart`, `upload.getCdnFile`,
  `upload.getWebFile` and the other requests of the download and upload sessions) are never shown, and neither is
  a function `telegram.request` refuses (`auth.*`, the password and deletion functions, wrappers): a hook cannot
  read what a plugin may not send. While a hooked request waits, later requests that the app orders after it
  (messages to one chat) wait behind it; unrelated requests are not delayed.
- When the response of such a request arrives, before it is delivered, the host calls
  `on_response(account, constructor, {tl response}|null, {tl error}|null)` (`constructor` is the id of the request
  that was sent) → `{strategy, response:{tl}|null, error:{tl}|null}`. Strategy 1 is never returned. With MODIFY a
  non-null `response` replaces the response and a non-null `error` replaces the error.
- `updates`: constructors of type `Update`. For each listed update inside a processed `updates`, `updatesCombined`
  or `updateShort` container, and inside the `other_updates` of `updates.getDifference` and
  `updates.getChannelDifference`, the host calls `on_update(account, {tl update})` → `{strategy, update:{tl}|null}`;
  CANCEL drops that update. The updates of one container are asked about together, in order, and the container
  continues when all are answered. An update keeps its place in the update sequence: a replacement must carry the
  same `pts`/`pts_count` (and channel) or `qts` as the original, else it is ignored; a cancelled update of a
  container that carries `pts` is processed as a deletion of no messages with that `pts`, so it is neither
  applied nor fetched again, and one that carries `qts` (secret chat messages, bot updates) cannot be dropped and
  is processed unchanged; a cancelled update of a difference is left out. The messages of a difference (`new_messages`) are not updates and are not shown, as on
  Android; neither are the messages of `updateShortMessage` and `updateShortChatMessage`, which are containers.
- `containers`: constructors of type `Updates` (`updates`, `updatesCombined`, `updateShort`, `updateShortMessage`,
  `updateShortChatMessage`, `updateShortSentMessage`, `updatesTooLong`). Before a listed container is processed the
  host calls `on_updates(account, {tl updates})` → `{strategy, updates:{tl}|null}`; CANCEL drops the container
  (the app then sees a gap and fetches the difference, as Android does). This covers containers the server
  pushes, `Updates` responses of requests and containers passed to `telegram.action.process_updates`. Containers of
  one account are processed in the order they arrived: while one waits for a plugin, later ones wait behind it.

A host that cannot intercept one of the four streams must not declare the operation. Cost: the host serializes and
parses only objects whose constructor is listed.

The SDK preserves in-place edits to the delivered TL objects, including nested fields and vectors, when a callback
returns `None`, `DEFAULT`, an invalid replacement, or raises an ordinary exception after editing. It compares boxed
TL serialization before and after the call and answers `MODIFY` when needed. A valid explicit replacement wins for
its own field; response and error are handled independently. `MODIFY_FINAL` still stops the chain without a change.
Request/update/container `CANCEL` discards edits before serialization. Responses cannot be cancelled, so a post-request
`CANCEL` preserves edits. Bridge errors, timeouts and unencodable changes fail the callback and leave the host's previous
chain value in place. These typed callbacks do not provide the arguments or phases of Android `ConnectionsManager`
or `MessagesController` Xposed methods; those targets remain unsupported.

### `telegram.hooks.screen_lifecycle`

Observers of 40 native screen kinds (198 signatures), available only with the bound screen/navigation/peer backend.
`DialogsActivity` and `ProfileActivity` retain their four existing `void()` targets: `onResume`,
`onBecomeFullyVisible`, `onPause` and `onBecomeFullyHidden`. The following 38 screens add **190 targets**:
those four methods and `onFragmentDestroy`, all zero-argument `void()` observers that accept **after only**.

| Kind | Android class (`org.telegram.ui` unless qualified) | Native screen and scope |
|---|---|---|
| `contacts` | `ContactsActivity` | `ContactsController` |
| `calls` | `CallLogActivity` | `CallListController` |
| `invite_contacts` | `InviteContactsActivity` | `InviteContactsController` |
| `blocked_users` | `PrivacyUsersActivity` | Blocked-users controller; no other privacy-list modes |
| `sessions` | `SessionsActivity` | Recent devices and web sessions |
| `data_settings` | `DataSettingsActivity` | Data and storage settings |
| `language` | `LanguageSelectActivity` | Authenticated language settings; no authorization chooser |
| `notification_settings` | `NotificationsSettingsActivity` | Notifications and sounds settings |
| `privacy_settings` | `PrivacySettingsActivity` | Privacy and security settings |
| `privacy_control` | `PrivacyControlActivity` | Selective privacy settings |
| `passcode_settings` | `PasscodeActivity` | Passcode options, not entry or setup |
| `installed_stickers` | `StickersActivity` | Installed packs |
| `featured_stickers` | `FeaturedStickersActivity` | Featured packs via settings search, not the trending sheet |
| `archived_stickers` | `ArchivedStickersActivity` | Archived packs |
| `proxy_list` | `ProxyListActivity` | Proxy list with account context |
| `data_usage` | `DataUsage2Activity` | Network statistics |
| `storage_usage` | `CacheControlActivity` | Global storage, not per-chat usage |
| `appearance` | `ThemeActivity` | Appearance settings |
| `wallpapers` | `WallpapersListActivity` | Global wallpaper grid, not per-chat selection |
| `chat_folders` | `FiltersSetupActivity` | Folder list |
| `admin_rights` | `ChatRightsEditActivity` | Admin editor and bot invitation |
| `channel_members` | `ChatUsersActivity` | Channel members list |
| `channel_visibility` | `ChatEditTypeActivity` | Generic visibility editor only, not channel creation |
| `invite_links` | `ManageLinksActivity` | Invite link management |
| `invite_link_edit` | `LinkEditActivity` | Create or edit an invite link |
| `join_requests` | `MemberRequestsActivity` | Pending membership requests |
| `discussion_link` | `ChatLinkActivity` | Discussion group setup |
| `chat_reactions` | `com.exteragram.messenger.reactions.ReactionsEditActivity` | Group reaction editor |
| `secret_key` | `IdenticonActivity` | Key visualization screen lifecycle only |
| `proxy_edit` | `ProxySettingsActivity` | Add or edit a proxy with account context |
| `auto_download` | `DataAutoDownloadActivity` | Auto-download settings by connection type |
| `power_settings` | `LiteModeSettingsActivity` | Energy saving settings |
| `username` | `ChangeUsernameActivity` | Username setup |
| `auto_delete` | `AutoDeleteMessagesActivity` | Global auto-delete settings |
| `archive_settings` | `ArchiveSettingsActivity` | Archive settings |
| `folder_edit` | `FilterCreateActivity` | Create or edit a chat folder |
| `admin_log` | `ChannelAdminLogActivity` | Recent administrative actions |
| `notification_category` | `NotificationsCustomSettingsActivity` | Private chats, groups, channels and stories, not reaction settings |

The final 30 rows map 150 signatures against `exteraSquad/exteraGram@b4d852f48f2734a0bee1a74a0939be621612262a`,
including methods inherited from `BaseFragment`. These observers expose no settings values, links, proxy details,
passcodes, keys, fingerprints, traffic statistics or member lists.

| | |
|---|---|
| Arguments | `{kind:<one of the 40 kinds>, method:<supported name for that kind>, callback:$callback|null}`; exactly these keys |
| Result | `null`. Replaces this generation's subscription for that kind/method; `null` removes it |
| Callback | `(controller_identity, {account, account_identity, dialog_id?})`; only profile requires `dialog_id`, all other kinds omit it; IDs remain signed Int64 numbers |

`viewDidAppear` publishes resume then fully-visible; `viewWillDisappear` publishes pause and `viewDidDisappear`
publishes fully-hidden. For the 38 after-only kinds, release of the controller or its owned observer publishes fragment-destroy after a
verified appearance. iOS resume therefore observes a settled appearance, and destruction may occur later than removal
from navigation. These mappings do not reproduce Android lifecycle timing. Delivery is asynchronous on the bounded
generation-owned callback path and never suspends navigation. The original two kinds retain before/after observers;
the new kinds reject before callbacks and replacements during static preflight and runtime installation. No observer
can suppress navigation, change a result, throw into UIKit or rewrite arguments. `thisObject` is an immutable
account/profile snapshot of the emitting controller, without views or a live fragment handle. It is never identified
by looking up whichever screen has since become visible.

The host weakly tracks at most 64 verified controller lifetimes while subscriptions exist, including exit-only and
destroy-only subscriptions. Hidden lifetimes for the 38 after-only kinds retain only their pinned values and a weak
controller reference until destruction, context reset or generation expiry. Destroy notifications contain values
only, with no controller object; the binding moves off-main destruction to main using those values.
An appearance captures only published SDK generations with a matching callback subscription at that time. Deduplication
compares the native controller, stable controller UUID, phase, kind, account identity, profile peer and captured
generations, so a fresh verified appearance after reload can establish the new generation. Every exit must match that
capture and the current account and SDK generation. Activation, generation publication and callback registration never
synthesize or replay an appearance; a plugin that missed it cannot inherit another generation's later exit. A cancelled
interactive exit may publish pause followed by resume without fully-hidden.

Lock, background/inactive and primary-account/context changes reset capture and revoke pending screen callbacks from
the old context while preserving subscriptions. Each callback carries a thread-safe reset epoch and subscription
epoch through `AyuBridgeNativeCallback.send(_:ifCurrent:)`; both must remain current until the delivery queue hands it
to the interpreter (see "Delivery queue" in `protocol.md`). Replacement, unsubscription and detach revoke that
subscription's pending callbacks. Repeating the same callback subscription preserves its epoch. Ordinary disappearance
removes the legacy kinds' capture and preserves the new kinds' lifetime capture. It keeps the legitimate queued phase chain
current. Revocation cannot recall a callback already handed to the interpreter, which still checks its own callback
and plugin-generation lifetime.

On reactivation, unlock or primary-account/context rebinding, the application binding uses its existing authorized
`visibleController` lookup to request a typed native recapture from the matching controller. The emitter reuses
its UUID and requires the current account-context object, a completed native `viewDidAppear`, a loaded visible view in
a window and no appearance/navigation transition. It posts the same appearance notification, producing resume then
fully-visible and establishing a fresh capture; it never loads a view or calls UIKit lifecycle methods. Rebinding
publishes the new account identities before recapture. A controller that is still transitioning or otherwise ineligible
is left untracked until a verified appearance. Equivalent account signals preserve an existing capture. Recapture is
not triggered by loading a plugin or registering a callback.

Preview, side/forum lists, unlisted settings screens, Saved Messages' media browser, secret/local peer identifiers and non-primary
accounts are excluded. The `secret_key` screen emits only the same account snapshot as other non-profile screens.
Unload releases native callbacks, and old callback IDs cannot deliver into a later subscription
or generation. No creation, `createView` or transition-argument method is served; destruction is available only for
the 38 after-only kinds. The Python tests exercise synthetic host delivery; native compilation and controller execution
require separate iOS validation.

### `telegram.hooks.send_message`

Backs `BasePlugin.add_on_send_message_hook` and `on_send_message_hook` with Android's `SendMessageParams` fields.
When it is not declared the SDK uses the existing `hooks.register` kind `send_message` (peer, message, caption only).

| | |
|---|---|
| Arguments | `{priority:int32, callback:$callback}` |
| Result | Nonempty token. `hooks.unregister {token}` removes the hook. The host allows 16 per generation and calls the highest-priority registration once. |
| Callback | `(account, params)` → `{strategy, params:object|null}`, called before an outgoing message is enqueued (text, media, forwards excluded) |

The SDK keeps the exact `send_message_hook` registration and the highest priority among matching substring
registrations independently. Repeating a name with the same match mode keeps its first priority. Removing a
match restores the highest remaining priority.

Android passes the same `SendMessageParams` object along the chain. To carry edits across the bridge, the SDK
answers `MODIFY` with the changed fields when the plugin returns `None` or `DEFAULT` or raises an ordinary
exception after editing the object. With no edits it answers `DEFAULT` with `params: null`. For `MODIFY` and
`MODIFY_FINAL`, a valid explicit `params` object takes precedence. With a missing or wrong-class object the SDK
uses the in-place edits and keeps the strategy, so `MODIFY_FINAL` stops the chain even without edits. `CANCEL`
discards all edits. Bridge errors and timeouts follow the callback failure rules, including *Replaced file* below.
The three-field route applies the same rules to `message` and `caption`.

`params` to the plugin, all keys optional except `peer`: `peer` (dialog id), `message` (text of a text message),
`caption` (caption of a media message), `entities` (`[{tl MessageEntity}]`, UTF-16 offsets into message or caption),
`replyToMsg` and `replyToTopMsg` (`{tl Message}` of the replied message and of the thread's top message), `path`
(local file being sent), `document`/`photo` (`{tl}` when the media already is a Telegram document or photo),
`notify` (bool, false = silent), `scheduleDate`, `scheduleRepeatPeriod`, `searchLinks`, `invert_media`, `effect_id`,
`hasMediaSpoilers`, `monoForumPeer`, `quick_reply_shortcut_id`, `payStars`, `webPage`, `mediaWebPage` and
`replyQuote`. A key the host omits has Android's Java default in the plugin's object (`notify` true).

Link preview. When the text goes out with a preview the composer has loaded, the host sends both of Android's
fields: `webPage` (`{tl WebPage}`, a `webPage` with the page's id, URLs, type, site name, title, description,
embed, duration, author and its photo or document when those are the server's; the instant-view page and the page
attributes are not rebuilt) and `mediaWebPage` (`{tl messageMediaWebPage}` around the same page, whose
`force_large_media`/`force_small_media`/`manual`/`safe` flags are the preview options chosen in the composer; no
size flag means the server decides). A message without a loaded preview (none found, still pending, switched off)
has neither key, and a hook reads `None`, as on Android. `webPage` is read-only. A hook may answer `mediaWebPage`:
a `messageMediaWebPage` around the delivered page with another size flag (set in place or as a new object), or
`null` to leave the size to the server. The page is sent either way (the app sends `inputMediaWebPage` with the
page's URL, as Android does). Another page, a preview for a message that has none, both size flags, or changed
`manual`/`safe` is refused in the SDK (`UNSUPPORTED_API`, the hook fails and the message goes out unchanged).

Reply quote. When the reply quotes a part of the replied message and `replyToMsg` describes that message, the host
sends `replyQuote`: `{text:string, offset:int|null, entities:[{tl MessageEntity}]}`, the quoted text, where it
starts in the replied message's text and its entities with offsets into `text` (all in UTF-16 units; `offset` is
`null` when the application did not record it, and the SDK then takes the first occurrence, as the server does). The
plugin reads Android's `ChatActivity.ReplyQuote` (`Python/_ayu_javalib/telegram_quote.py`): `message` is the
`replyToMsg` object, `start`/`end`/`offset`/`length`, `text` and `entities`. A reply without a quote, and one
whose quote the host cannot describe (a part of a rich message; a to-do item or a poll option, which Android
also carries in this object), has no key and a hook reads `None`. A hook may answer `replyQuote` when it changed
it: the same three keys (`text` not empty and at most 4,096 units, `offset` an int from 0 or `null`), or `null`
to reply without a quote. The quote must be a part of `replyToMsg` as the hook leaves it (the SDK refuses a
`ReplyQuote` of another message with `UNSUPPORTED_API`; Android would move the reply to that message), and the
host refuses a quote for a message that is not a reply, or for a reply to a to-do item, a poll option or a part
of a rich message. A hook that changes `replyToMsg` and not the quote loses the quote. The server checks the
text against the replied message and rejects the message when it is not there (`QUOTE_TEXT_INVALID`), as it does
for Android. `ReplyQuote.from(message)` quotes the whole text up to Android's default `quoteLengthMax` of 1024
units, trimmed, with the bold, italic, underline, strike, spoiler and custom-emoji entities inside it; the
`from(message, start, end)` and `from(message, text, offset)` forms are Android's too. To-do, poll-option and
rich quotes (`from(message, taskId)`, `fromPollOption`, `fromRich`) and `checkEdit` are not provided.

Replaced file. `path` is delivered for a document sent from a local file (a photo or video sent "as file"), and
Android uploads whatever `path` names when the hook returns, so a hook swaps it for a copy it processed (stripped
metadata, a re-encoded image). A hook may answer `path` when it changed it: an absolute path of a readable,
nonempty regular file. The app queues the same document (name, type, attributes, thumbnails) with that file and
its size; the plugin's file is not deleted after the upload. Android sends the object the hook was handed, so
the write counts whatever the hook returns: `DEFAULT`, or an exception after the write, is answered as `MODIFY`
of that object. The original file is never sent in place of a replacement: when the new path cannot be sent (no
such file, an empty or relative one, a message that has no local file, a backend whose
`sendHookMutableFields` lacks `path`, a file the app cannot read when it queues the message), when the hook
replaced `document`, `photo`, `videoEditedInfo` or `cover` (which no host applies), or when the callback fails
after such a write (`EXECUTION_TIMEOUT` of the CPU budget included), the SDK answers `CANCEL` and logs why, and
the host cancels an answer naming `path` that it cannot apply. A hook that cancels on its own, or changes
nothing, is unaffected.

`complete: true` (never `false`) says that these keys are all there is to the message: no attachment, reply quote,
story reply, chosen link-preview option or other part the keys cannot carry (the default link preview of a text
counts as described: the server builds it again). A host that declares this operation MUST send it for every such
message. The plugin's object then has the Java default in every other Android field, and
`SendMessagesHelper.sendMessage(params)` on it (Android's cancel, change, send again) queues a NEW message through
`telegram.send_message` with the fields as the plugin left them (an untouched `webPage`/`mediaWebPage` is left out
of that request: the server builds the default preview of the new message). Without `complete` the fields the keys do not
name are unreadable (`UNSUPPORTED_API`) and sending the object again is refused, because the new message would
silently lose what was not described; a hook that cancelled such a message has then dropped it.

`params` from the plugin (MODIFY/MODIFY_FINAL) may contain any subset of `peer`, `message`, `caption`, `entities` (`[{tl}]` or `null` for
none), `replyToMsg`, `replyToTopMsg` (message id or `null`), `notify`, `scheduleDate`, `scheduleRepeatPeriod`,
`searchLinks`, `invert_media`, `effect_id`, `hasMediaSpoilers`, and `mediaWebPage`, `replyQuote` and `path` only
when the hook changed them (see *Link preview*, *Reply quote* and *Replaced file*). Omitted keys keep the current
chain value. In particular, a reply id set by an earlier hook may have no TL message to deliver, so the SDK omits
an absent reply even in an explicit result. When a typed hook rewrites text or a caption, the SDK moves
unchanged inherited entity objects to UTF-16 offsets in the new text before the next hook sees them.
New and explicitly edited entities already refer to the returned text. An unchanged label in the common
prefix or suffix keeps its entity, as does a unique intact label between edits. Styles enclosing a replacement
follow it. A lost or ambiguous interior label loses its link. The host applies text, caption and entities as given
(it does not remap its own entities), and validates everything: an invalid result, or a changed `peer`, reply
target or other field the host cannot honour, discards that plugin's modification as a whole (and cancels the
message when the answer names `path`). Text can be rewritten
but not removed, emptied or moved between `message` and `caption`. CANCEL suppresses the send.

Hooks registered here and three-field hooks registered through `hooks.register` run as one chain in the order
above; a plugin that registered both ways is called through this hook only.

Time. Android calls `on_send_message_hook` synchronously on the thread that sends, and the send waits for it
however long it takes; plugins rely on that and make a blocking HTTPS request in the hook before they rewrite the
text. Here the app never blocks: the message is held, off the main thread, until the chain has answered, and each
plugin has 30 seconds (`Limits.sendHookAnswerTimeout`) instead of the 2 seconds of the other hooks. The two ways a
hook can run long end differently:

- Waiting (a socket, `time.sleep`, a `join`) costs no CPU. The plugin gets the whole 30 seconds, and the message
  is then sent as it decided. When the time is up the host stops waiting for that plugin, treats it as strategy 0
  and goes on with the next one; an answer that arrives later is ignored, including a CANCEL.
- Computing is bounded by the callback budget of the interpreter, 250 ms of interpreter-thread CPU time
  (`Runtime.budget` in `ayu_bridge.py`; time blocked in I/O does not count, the TLS handshake and parsing do). A
  hook that spins or returns after using more than the budget fails with `EXECUTION_TIMEOUT`. The host continues
  with the prior chain value unless the SDK answers `CANCEL` after a media replacement.

A stuck hook can delay the text as the user typed it (a command such as `.usd 5`) by 30 seconds per plugin.
That is a deliberate difference from Android,
where a hook that never returns freezes the app and the message with it. A plugin that later cancels and sends
its own message after the host stopped waiting produces both messages.

Order. The messages of one chat (account and dialog id) complete `interceptSendMessage` in the order of the calls:
a message whose hooks answered waits for an earlier one that is still with a plugin, and is handed over right
after it. Messages of other chats are independent. The composer is cleared when the user sends, so further
messages can be typed while one waits; they queue behind it. Messages the app does not show to hooks at all
(forwards) are outside this order and can overtake a waiting message. A plugin that blocks in its hook also
blocks the one interpreter thread: every other callback of every plugin waits behind it, exactly as long.

### `hooks.activity_context`

Arguments `{}`. The result is an owned `android.content.Context` for the selected account. The SDK requests it
only when a plugin observes `LaunchActivity.onResume()`, `onPause()` or `onStop()` and that event arrives for
its active generation. A single context serves as `thisObject` for both phases. It stays available without a
visible screen, while window-dependent members still require one. Without a selected account the normal app
event is delivered alone.

Before observers run in priority order, then the plugin's `on_app_event`, then after observers in reverse order.
The app transition has already happened. Observers have no arguments and cannot skip the transition or set
a result or throwable. `START` denotes plugin activation and does not raise an activity hook.

### `hooks.url_open`

Backs Xposed hooks on `org.telegram.messenger.browser.Browser.openUrl` and `openUrlInSystemBrowser` (hook point
`url.open`). Declared only by a host that asks before it opens a URL the user chose.

| | |
|---|---|
| Arguments | `{priority:int32, callback:$callback}` |
| Result | null. One dispatcher per generation: a second call replaces the first. The SDK calls it when the generation's highest hook priority on the point changes |
| Callback | `(url:string, system_browser:bool)` → `{url:string|null}`, called before the URL is opened; `system_browser` is true when the app opens it outside itself |

The SDK runs the generation's hooks of the method (`openUrlInSystemBrowser` for `system_browser`) in Xposed order
with `args = [Context, url]` and no `thisObject`, and answers with `args[1]` as the hooks left it, or `url: null`
when a before hook set a result or a throwable (Xposed then skips the original). The host asks the plugins in
descending `priority` (ties in ascending plugin id), hands each the URL the previous one answered, stops at the
first `null` and then opens nothing. No answer within the hook timeout, an answer of another shape, an empty URL or
one above 8192 UTF-8 bytes changes nothing; a URL above 8192 bytes is opened without asking.

Differences from Android: Xposed orders the callbacks of all plugins in one list, the host asks plugin by plugin;
Android's `openUrl` overloads call each other, so a `hook_all_methods` hook runs several times for one tap there
and once here, always with the `(Context, String)` arguments.

What the iOS app routes: every URL that reaches its external-URL opener (a tapped link that is not a Telegram link
the app resolved itself, a link button, a link another screen opens; `system_browser` when the caller forces the
opening outside the app). Not routed: a Telegram link a chat resolves to a chat, profile or other in-app
destination, and a URL a plugin opens itself: `startActivity(ACTION_VIEW)` never enters `Browser.openUrl` on Android,
and a hook that cancels a link and opens another must not be asked about its own URL. A plugin's own call of
`Browser.openUrl` shares that route, so unlike on Android it does not run the hooks either.

### `hooks.reaction_send`

Backs Xposed hooks on `org.telegram.messenger.SendMessagesHelper.sendReaction` (hook point `reaction.send`).
Declared only by a host that asks before it applies a reaction the user set or removed.

| | |
|---|---|
| Arguments | `{priority:int32, callback:$callback}` |
| Result | null. One dispatcher per generation, replaced by a second call, as for `hooks.url_open` |
| Callback | `(account:int, message:{tl}, reactions:[reaction], added:reaction|null, big:bool, add_to_recent:bool)` → `{big:bool}`, called before the reaction is stored and queued |

A `reaction` is `{emoticon:string}`, `{document_id:int64}` (a custom emoji) or `{star:true}`. `reactions` are the
reactions the message will have chosen, `added` the one being set (null when one is removed).

The SDK runs the generation's hooks in Xposed order with Android's seven arguments: `MessageObject` (over the
`Message`), `ArrayList<VisibleReaction>`, the added `VisibleReaction` or null, `big`, `addToRecent`, the visible
fragment (null when the host cannot describe the screen) and a `Runnable` that does nothing (the app redraws a
message when its stored reactions change); `thisObject` is the account's `SendMessagesHelper`. It answers with
`args[3]` as the hooks left it. The host asks the plugins in descending `priority` (ties in ascending plugin id),
hands each the flag the previous one answered and applies the reaction with the last one. No answer within the hook
timeout or an answer of another shape changes nothing.

Only `big` can be rewritten. The app shows a reaction the moment the user picks it, so a hook cannot stop one: a
callback that sets a result or a throwable, replaces the method, writes another argument or hands its `param` to
code static inspection cannot follow keeps the hook a `hooks.java_method` blocker (`<target>: <what it does>`),
and at run time such a write is logged and dropped.

What the iOS app routes: every change of the account's reactions on one message (the reaction picker of the message
menu, a tap on a reaction under a message, the double-tap quick reaction, reactions and tags set from other
screens), at the one function that stores and queues it. Not routed: a call that sets the reactions of several
selected messages at once (Android has no such call), a paid star reaction's count (Android sends it through
`StarsController`), and a message that is not stored as a server message.

`SendMessagesHelper.sendReaction` called by a plugin runs that plugin's own hooks, then sends Android's
`messages.sendReaction` through `telegram.request` and hands the answer to `telegram.action.process_updates`; it
does not pass the hooks of other plugins and does not touch Android's local list of recent reactions.

### `hooks.call_start`

Backs Xposed hooks on the four `startCall` overloads of `org.telegram.ui.Components.voip.VoIPHelper` (a user with
and without `confirmed`, a chat with and without `checkJoiner`) and on `showGroupCallAlert` (hook point
`call.start`). Declared only by a host that asks where a call to a user starts and where a chat's voice chat is
joined, created or scheduled.

| | |
|---|---|
| Arguments | `{priority:int32, callback:$callback}` |
| Result | null. One dispatcher per generation, replaced by a second call, as for `hooks.url_open` |
| Callback | `(account:int, peer_id:int, video:bool, confirmed:bool, stage:string[, invite:string\|null])` → `{confirmed:bool\|null}`, called before the call is placed or asked about. `stage` is `entry` (the tap) or `confirmed` (after the person agreed) for a user, and `join`, `create` or `recreate` for a chat, with `video` false, `confirmed` true and the hash of a joined link as `invite` |

`confirmed` is whether the app goes on without asking: Android always asks first ("Call this user?") and calls the
method again with `confirmed` set; this app asks only with its "Confirm calls" setting on, so the point is raised
with `confirmed = true` otherwise, and a second time, with `true`, after the person agreed. The SDK runs the
generation's hooks in Xposed order with Android's arguments: the `TLRPC.User`, `video`, whether the user takes
video calls (false while the full user is not cached), the activity, the cached `TLRPC.UserFull` or `None`, the
`AccountInstance` and `confirmed`. A callback may assign `args[6]` and may skip the call (a before hook that sets a
result, or a replacement): `{confirmed: null}` places no call and asks nothing, `false` makes the app ask, `true`
places the call. On the second raise only a skip is honoured. No answer within the hook timeout, or one of another
shape, changes nothing. The point covers calls the person starts to a user (every screen goes through
`AccountContext.requestCall`), not incoming calls. On the `entry` raise the SDK first runs the hooks on the overload
without `confirmed`, which Android enters and which calls the other; a skip there ends the call.

A chat's voice chat or live stream is raised before anything of it is shown, and a skip leaves nothing behind
(`{confirmed: null}`; any other answer goes on). The SDK runs the hooks in the order Android calls the methods:
for `create` and `recreate` `showGroupCallAlert(fragment, chat, null, recreate, account)` (`recreate` is the chat's
"voice chat ended" message, `create` the profile, the live stream screen and scheduling, which Android offers
inside the same flow), then for every stage `startCall(chat, null, invite, createCall, activity, fragment,
account)` and the overload it calls with `checkJoiner` null. Their arguments are read-only; the fragment is `None`
(the bridge has no `BaseFragment` of the asking screen) and the activity is the application context. Differences
from Android: a voice chat the app created is then joined through the same gate, so the hooks see a second
`startCall` with `createCall` false where Android creates and joins inside one call; a join from a link, which
Android sends straight to the longer overload, is raised on both. Conference calls (`joinConference`) are not
raised. `VoIPHelper` itself is a name for hooks only: a plugin cannot place a call through it, and
`hook_all_methods` on a name it lacks registers nothing and returns `None`, as Android's SDK does.

### `hooks.message_copy`

Backs Xposed hooks on `org.telegram.ui.ChatActivity.getMessageContent` (hook point `message.copy`). Declared only
by a host that asks before the message menu copies a message's text.

| | |
|---|---|
| Arguments | `{priority:int32, callback:$callback}` |
| Result | null. One dispatcher per generation, replaced by a second call, as for `hooks.url_open` |
| Callback | `(account:int, message:{tl}, text:string)` → `{text:string}`, called before the text reaches the clipboard |

`text` is what the app is about to copy. The SDK runs the generation's hooks in Xposed order with
`args = [MessageObject, 0, false]` (Android's call for one message of the menu; the method is static, so there is
no `thisObject`), `text` as the result of the original method (a `SpannableStringBuilder`) for the after hooks, and
answers with the result they leave as plain text. A before hook or a replacement that sets a result supplies the
text without the original. A null result or a throwable leaves `text`: Android fails there. A message with a
caption is answered unchanged without running a hook, because Android's menu copies a caption through
`getMessageCaption` and never calls this method for it. The host asks the plugins in descending `priority`, hands
each the text the previous one answered and copies the last one as plain text (the formatting entities describe the
text that was replaced). No answer within the hook timeout, an answer of another shape or a text above 65,536
UTF-8 bytes changes nothing.

The arguments are read-only: a callback that assigns one, sets a throwable or hands its `param` to code static
inspection cannot follow keeps the hook a `hooks.java_method` blocker.

What the iOS app routes: the "Copy" action of a message's menu in a chat, for the message text, its translation,
its summary, a voice transcription or the restriction text, whichever the app copies. Not routed: Android's
`getMessageContent(message, previousUid, name)` calls of the multi-selection copy (iOS has no such action, so the
sender-name form is never raised), a rich message's structured copy, a dice, a copied image, the copy of a
sponsored or ephemeral message and of a quick-reply or greeting message, and text selected inside a message.

`ChatActivity.getMessageContent` called by a plugin runs that plugin's own hooks around the caption or the message
text; the sender-name line (`name` true) and a restricted message are refused.

### `hooks.override.bot_button_color`

Backs an Xposed before hook (or replacement) on `org.telegram.messenger.BotInlineKeyboard$ButtonBot.getColor` that
answers `BotInlineKeyboard.BackgroundColor.NONE`. Arguments `{enabled:bool}`, result null, as the overrides below:
a flag per generation, never a call into Python. While a plugin holds it, the buttons a bot sent under a message
are drawn without their style colour (`ayuPluginBotButtonColor` in TelegramCore, read by
`ChatMessageActionButtonsNode` where a button is laid out; a message already on screen changes when it is laid out
again). As on Android the keyboard under the input field keeps its colours (it does not ask `getColor`), and so do
the buttons the app makes itself. The hook may carry the filter `HookFilter.Condition("this.button.style != null")`:
a button without a style answers `NONE` by itself, so the filtered hook is the same override; any other filter,
value or callback stays `hooks.java_method`. The SDK has the names only: `BotInlineKeyboard`, its `BackgroundColor`
enum (`NONE`, `PRIMARY`, `SUCCESS`, `DANGER`) and `ButtonBot`, which cannot be constructed.

### `hooks.override.unviewed_downloads`

Backs an Xposed hook (before, after or replacement) on `org.telegram.messenger.DownloadController.hasUnviewedDownloads`
that answers true. Arguments `{enabled:bool}`, result null: a flag per generation, never a call into Python. On
Android the method keeps the downloads button of the chat list visible with its "done" icon; while a plugin holds
the flag, this app's chat list shows its downloads button in the search field the same way when nothing is
downloading or unseen (`ayuPluginForcesUnviewedDownloads` in TelegramCore, read by `ChatListController` where the
button's state is decided), and a tap opens the Downloads tab of search as usual. The state is decided when the
list of downloads changes or a chat list is opened, so a flag set later shows from then on. Any other value or
callback stays `hooks.java_method`. The SDK has the name only: `DownloadController` cannot be constructed and has
no other method.

### `hooks.override.admin_rank_tap`, `hooks.override.boost_counter_tap`

Static overrides: each backs Xposed hooks on one Android method whose callback only sets a constant, and stands for
one behaviour the host switches. The host is told that a plugin holds the override and never calls the plugin.

| Operation | Android target and constant | What the host does while a plugin holds it |
|---|---|---|
| `hooks.override.admin_rank_tap` | `org.telegram.ui.Cells.ChatMessageCell.checkAdminTouchEvent` → `false` | A tap on a member's rank badge next to the sender's name in a chat does nothing |
| `hooks.override.boost_counter_tap` | `ChatMessageCell.checkAdminMotionEvent` → `false` | A tap on the boost badge next to the sender's name does nothing |

| | |
|---|---|
| Arguments | `{enabled:bool}` |
| Result | null. The flag belongs to the generation and is dropped when it is deactivated |

The SDK calls the operation with `true` when the generation's first hook on the target is added and with `false`
when its last one is removed. A hook is accepted only when every phase of its callback, run once at that moment
with a `param` that has no call to describe (`args`, `thisObject` and `method` raise `UNSUPPORTED_API`), sets
exactly the target's constant (same type) before the method: a before hook, or a replacement that returns it. An
after hook is refused for these two targets, whose originals have side effects. Hook filters are refused. The
callback is not run again, so anything else it did would happen once instead of per call; static preflight
therefore admits only a callback that is `param.setResult(<literal>)` (or `return <literal>` in a replacement),
optionally inside a `try` whose handlers do not touch the param, and reports every other shape, and a literal of
another value, as `hooks.java_method (<api>(): <target>: <reason>)`.

`ChatMessageCell` itself is a name for hook targets only: it cannot be constructed and has no members.

Three static overrides have no operation, because the iOS app already behaves like their constant. The SDK accepts
such a hook under the same rule (the callback must set exactly the constant; a before, after or replacing phase
all do for the two getters; the touch handler must be answered before it runs) and asks nothing of the host:

| Android target and constant | Why it holds on iOS |
|---|---|
| `org.telegram.ui.ActionBar.BaseFragment.isSupportEdgeToEdge` → `true` | Every screen lays out under the status bar and the home indicator. The fragment facade's own `isSupportEdgeToEdge()` answers `true` |
| `org.telegram.ui.ArticleViewer$WindowView.handleTouchEvent(MotionEvent)` → `false` (before hook or replacement) | On Android the handler is only the left-to-right swipe back to the previous page of the browser's and Instant View's own page stack. This app's browser (`BrowserUI`) goes back by its button and has no such swipe (pinned in `Tests/Python/test_wave9_hooks.py`), so the plugin changes nothing visible. The swipe that closes the browser's sheet is another gesture and is deliberately not gated: the Android handler never closes the viewer. The class is a name for the hook only |
| `com.exteragram.messenger.feed.ads.FeedAdController.isEnabled` → `false` | The news feed inserts no promotional posts (pinned on the feed's sources in `Tests/Python/test_hook_point_wiring.py`). The class is a name for the hook only |

The opposite constant, or a callback that computes its answer, stays a `hooks.java_method` blocker.

`hook_utils.find_class` answers `None`, as on Android, for the classes in `_ayu_hook_map.ABSENT_CLASSES`: classes
exteraGram 13.2.2 does not have (AyuGram-Android handlers, a class another plugin's DEX would define). A plugin
then takes its own "class not found" branch, and static preflight counts a hook whose class is certainly such a
lookup as registering nothing. A class Android has and this bridge does not provide is still refused.

## Sending and editing

### `telegram.send_message`

Backs `client_utils.send_message`, `send_text`, `send_photo`, `send_document`, `send_video`, `send_audio`, the
`AccountClient` forms, `SendMessagesHelper.sendMessage(SendMessageParams)` and the private static
`SendMessagesHelper.prepareSendingDocumentInternal`, which plugins reach through `getDeclaredMethods()` and
`Method.invoke`. That one has Android's 28 parameters of this version (`getParameterTypes()` names them, a type the
bridge does not model by its name alone) and its results: 1 without a path or for a missing or empty file, else
0 after one `telegram.send_message` with `attach.kind` `document` (`audio` for mp3, m4a, flac, opus, ogg) carrying
the path, caption, entities, replies, `notify`, schedule, effect, `invert_media`, `payStars` and `monoForumPeer` it
was given. `mime` plays no part with a path (Android uses it for a content `Uri` only); `docType[0]` is written as
Android writes it. Refused with `UNSUPPORTED_API`: a content `Uri`, an edit, an album (`groupId[0]` not 0),
`SendMessageChatArguments`, and a GIF or WebP without `forceDocument` (Android sends an animation or a sticker).
A decoded `TLRPC.Document` has `file_name_fixed` filled as Android's `Document.TLdeserialize` fills it.

The public `SendMessagesHelper.prepareSendingPhoto`, `prepareSendingDocument`, `prepareSendingDocuments`,
`prepareSendingVideo` and `prepareSendingMedia` overloads use the same operation for one local attachment.
They keep the explicit account, UTF-16 caption entities, reply and topic, silent flag and schedule. Video
requires an MP4 without conversion. Grouped albums, content URIs, editing and non-default options the app
cannot represent fail before queuing. Ogg audio requires readable metadata and a supported codec. The SDK
helper `client_utils._prepare_document` builds a `TL_document` with its filename, MIME type, byte length and
server timestamp for plugins that prepare a document before sending.

Arguments `{account:int, params:object}`; result `null` once the message is queued for sending (delivery is
asynchronous, as on Android). `params` holds only the `SendMessageParams` fields that differ from the Android SDK
defaults; the host rejects (`UNSUPPORTED_API`, naming the key) any key it cannot honour rather than dropping it:

| Key | Value |
|---|---|
| `peer` | dialog id, required |
| `message` / `caption` | text of a text message / caption of an attachment, at most 65,536 UTF-8 bytes |
| `entities` | `[{tl MessageEntity}]` for the message, else the caption |
| `replyToMsg`, `replyToTopMsg` | message reference; reply target and thread top message |
| `notify` | `false` sends silently (absent means notify) |
| `scheduleDate`, `scheduleRepeatPeriod`, `ttl`, `effect_id`, `quick_reply_shortcut_id`, `monoForumPeer`, `payStars`, `stars`, `dice_stake` | integers |
| `searchLinks` | `false` disables link preview |
| `invert_media`, `hasMediaSpoilers`, `updateStickersOrder`, `sendingHighQuality` | booleans |
| `params` | `{string: string}`, Android's message params map |
| `path` + `attach:{kind}` | a local file to send as `photo`, `document`, `video` or `audio`; the host reads the file (which must lie inside the app container), detects the MIME type and prepares sizes, thumbnail, dimensions and duration itself. `attach` needs `path`; `path` needs `attach`, or a `document` or `photo` that describes the file |
| `document`, `photo`, `location`, `poll`, `game`, `invoice`, `mediaWebPage`, `webPage`, `replyMarkup`, `user`, `todo`, `cover`, `richMessage` | `{tl}`; with `path` a `document` describes the upload (MIME type, attributes), without `path` it must reference an existing document |

### `telegram.edit_message`

Backs `client_utils.edit_message`. Arguments `{account:int, dialog_id:int64, message_id:int, text?:string,
entities?:[{tl}], attach?:{kind, path, spoiler:bool}, params?:{string:string}}` with at least `text` or `attach`;
`kind` is `photo`, `video`, `audio` or `document`. Result `null` once the edit is queued. `invalid_arguments` when
the message is not editable by the account.

## Menus

### `menus.add`

Backs `BasePlugin.add_menu_item` for all five Android menu types; `menus.unregister {token}` removes the item.
When it is not declared the SDK uses `menus.register` (message context menu only).

| | |
|---|---|
| Arguments | `{type, item_id:string, text:string, priority:int32, on_click:$callback, icon?:string, subtext?:string, on_long_click?:$callback, condition?:$callback}`; `type` is `message_context_menu`, `chat_action_menu`, `profile_action_menu`, `drawer_menu` or `main_menu`; `icon` is an Android drawable name the host maps to its own icon or shows no icon for |
| Result | nonempty token |
| Bounds | 64 items per generation; `text`/`subtext` 256 UTF-8 bytes; `item_id` 128 bytes, unique per generation (the SDK unregisters a replaced id first) |

Items of one menu are ordered by descending priority, then by registration; one menu shows at most 64 plugin
items. Before showing an item with a `condition` the host calls `condition(context)` and shows the item only for
`true` (bounded like hooks: no answer in 2 seconds hides it); the menu itself must not wait on main: the native
rows appear at once and the plugin rows are added when the answers arrive. `on_click(context)` and
`on_long_click(context)` (a long press on the row) run after the tap with the context the menu was opened with;
their results are ignored, and nothing is delivered when the item was removed or the visible screen or account
changed meanwhile. The item's callbacks count toward the generation's callback quota (`resource_limit`). A string
`condition` is refused with `UNSUPPORTED_API`, a second item of an `item_id` with `invalid_arguments`. `context` is `{account:int, dialog_id?:int64, message?:{tl Message}, user?:{tl User},
chat?:{tl Chat}, user_full?:{tl UserFull}, chat_full?:{tl ChatFull}, encrypted_chat?:{tl EncryptedChat}}`:

- `message_context_menu`: `dialog_id`, `message` (the pressed message), and `user` or `chat` of the dialog;
- `chat_action_menu` (the chat's header menu): `dialog_id` and `user` or `chat`, plus `user_full`/`chat_full` when cached;
- `profile_action_menu`: the same for the profile's peer;
- `drawer_menu` and `main_menu` (the app's main/side menu, where iOS has one): `account` only.

A menu whose promised values cannot be rebuilt from the cache (the dialog's `user` or `chat`, the pressed
`message`) shows no plugin items instead of a partial context; a `user_full`/`chat_full` too large for one
callback is left out. `encrypted_chat` is never sent by the iOS host: a secret chat has no Android dialog id, so
its menus show no plugin items.

Where the iOS host shows them: the message context menu; the context menu of the chat header's avatar (iOS has no
"⋮" button there; this menu holds the same kind of chat actions); the profile's "More" menu; and, for
`drawer_menu` and `main_menu` together (Android's main menu lists the drawer items too), a "Plugin menu" section
of the plugin manager screen, because iOS Telegram has neither a drawer nor a global main menu. An `icon` name is
looked up in the host's drawable table (see `resources.resolve`); a name it lacks shows no icon.

A `condition` is a Python callable or, as on Android, an MVEL expression string over the context map. The host
only ever sees a callback: the SDK evaluates the string itself (`_ayu_mvel.py`) with the rules of exteraGram's
`MenuItemRecord.checkCondition`: an empty string always holds; an evaluation that throws on Android (a name the
map lacks, a member of `null`, a non-boolean result) hides the item. Implemented: `null`/`nil`, `true`, `false`,
numbers, quoted strings, names of the map, `a.b` (field, `getB()`/`isB()`, or a method `b()`), `a.m(...)`, static
members of a fully qualified class, `!`, `&&`, `||`, `==`, `!=`, `<`, `<=`, `>`, `>=`, parentheses, and on a
string `length`, `isEmpty`, `equals`, `equalsIgnoreCase`, `contains`, `startsWith`, `endsWith`, `toLowerCase`,
`toUpperCase`, `trim`. Any other MVEL (arithmetic, `contains`/`instanceof`/`empty`, ternaries, indexing, `new`,
assignments) raises `UNSUPPORTED_API` when the item is added, and a literal such condition is a preflight blocker
(`sdk.unprovided_member (MenuItemData condition, …)`), as is a member of `message`, `user`, `chat`, `userFull`,
`chatFull` or a named class that the SDK's model of that class lacks (`MEMBER`). A condition computed at run time
is only a preflight warning (`DYNAMIC_MENU_CONDITIONS`). Deviation: where a condition reads something the SDK
cannot answer (`MessageObject.messageText` of a media or service message, which is a localized label on
Android), that operand is unknown; `&&` and `||` still answer when the other operand decides, and otherwise the
item is hidden and the fact is logged once per item. Without `menus.add` a string condition stays unsupported.

### Hook filter conditions

`HookFilter.Condition(expression, object)` on a method hook is the same language, evaluated by the SDK before the
callback as exteraGram's `HookFilter.execute` does: the variables are `param` (the `MethodHookParam`), `result`
(null in the before phase) and `object`; the hooked object is MVEL's context, so `this` names it and a name that is
not a variable is read as its property. Here `a[n]` indexes an array or a list (an index out of range fails).
The filter passes only on `true`: a failed evaluation, `null`, a filter without a string expression or with a
blank one do not pass, as on Android. An expression outside the subset raises `UNSUPPORTED_API` when the hook is
added, and a literal one is a preflight blocker (`sdk.unprovided_member (HookFilter condition, …)`), as is a class
the host lacks (`CLASS`) or a static member its model lacks (`MEMBER`); a computed expression is a warning
(`DYNAMIC_HOOK_CONDITIONS`). Deviations: where the expression reads something the SDK cannot answer (a member the
model of the hooked object lacks, a Python list or dict passed as `object`), or yields a value that is neither a
boolean nor null (MVEL converts it), the hook does not run and the fact is logged once per expression.

## State

### `telegram.peer`

Backs `MessagesController.getUser`, `getChat`, `getUserFull`, `getChatFull`, `getUserOrChat`, the input-peer builders
(`getInputPeer`, `getInputUser`, `getInputChannel`, `getPeer`), `ChatActivity.getCurrentUser`/`getCurrentChat` and the
account overloads of `ChatObject`.

Arguments `{account:int, kind:"user"|"chat"|"user_full"|"chat_full", id:int64}` (`id` is the positive user, chat or
channel id). Result `{tl}` of type `User`, `Chat` (`chat`, `channel`, `chatForbidden`, `channelForbidden`),
`UserFull` or `ChatFull` rebuilt from the local cache, or `null` when the peer is not cached; no network request is
made. The object must carry the access hash and the flags the cache knows (`self`, `bot`, `deleted`, `megagroup`,
`broadcast`, `forum`, `left`, `creator`, admin and banned rights, usernames).

`ChatObject` and `UserObject` exist only with this operation: without it the only users and chats a plugin can get
are the host's `TLRPC$User`/`TLRPC$Chat` snapshots (four and three fields), which those predicates cannot judge.
Such a snapshot handle is never mistaken for a TL object. `isinstance` answers for the snapshot's own class and its
bases and raises `UNSUPPORTED_API` for a concrete subclass (`TL_channel`); the static helpers of `ChatObject`,
`UserObject`, `DialogObject`, `MessageObject` and `FileLoader` raise for any host object; the input-peer builders
replace a snapshot by the cached object of their own account, or raise when it is not cached.

### `telegram.peer_photo`

Backs `BackupImageView.setForUserOrChat` and `setImage` of a peer's photo location (`_ayu_javalib/telegram_avatars.py`).

Arguments `{account:int, kind:"user"|"chat", id:int64, callback}`. Result: a request id, at once. The callback gets
one argument: the path of the peer's small profile photo once the application's avatar cache holds the whole file
(fetched as the application's own avatar views fetch it), or `null` for a peer without a photo, one the cache does
not know, or a fetch that failed. `{cancel:id}` drops a request. At most 16 requests are in flight per plugin
(`RESOURCE_LIMIT` beyond); unload cancels them and their callbacks. No image bytes cross the bridge: the SDK
decodes the file with `image.decode` and gives the bitmap to the view. The SDK keeps the last 64 photos per plugin
generation and asks once per photo while views wait for it; a view that was given something else meanwhile is not
changed by a late answer.

A second form, `{account:int, document:{tl}, thumb:string, callback}`, reads one thumbnail of a `Document` (`thumb`
is the `PhotoSize.type`, such as `"m"`): the callback gets the path once the media store holds the whole file, or
`null` for a document without that thumbnail or a fetch that failed. It backs `BackupImageView.setImage` of
`ImageLocation.getForDocument(photoSize, document)` with the document as the parent object (the still preview of an
animated or video sticker), which `telegram.files.*` cannot name. It shares the request ids, the bound of 16 and
`{cancel:id}` with the first form; the SDK starts at most 8 image downloads of both kinds at a time per plugin and
keeps the rest waiting, and gives a thumbnail up after 30 seconds.

### `telegram.stickers.fave`

Backs `MediaDataController.addRecentSticker(TYPE_FAVE, parentObject, document, date, remove)`.

Arguments `{account:int, document:{tl}, remove:bool}`. Result `null` once the change is started; nothing is waited
for and no outcome is reported, as on Android. The application adds the sticker to the account's favourites the way
its sticker menu does (`toggleStickerSaved`): its own list changes first, the oldest favourite leaves when the
account's limit (the premium one for a premium account) is reached, and the server follows through the
saved-stickers synchronization; `remove` takes the sticker out. `invalid_arguments` for a document that is not a
sticker. The SDK returns without a call for a document without a sticker attribute and for `TYPE_GREETINGS`, as
Android does, and refuses every other list (`TYPE_IMAGE` recent stickers included). Android's own "added to
favourites" bulletin is not shown.

`get_media_data_controller` returns the SDK's `MediaDataController` for that account. `getStickerSet` checks
the in-memory index by ID or short name. On a miss with `cacheOnly` false it uses `telegram.request` to send
`messages.getStickerSet`. Requests for the same target and account in one plugin generation share a callback
delivery. `loadStickersByEmojiOrName` and `getStickerSetByEmojiOrName` use a separate case-sensitive index.
Each index holds at most 64 sets per plugin generation, keyed by account and cleared on unload.
The controller does not enumerate the app's installed packs.

`loadRecents(type, gif, cache, force)` asynchronously refreshes a list through `telegram.request`. GIFs use
`messages.getSavedGifs`, favourites use `messages.getFavedStickers`, greetings and premium stickers use
`messages.getStickers`, and the other lists use `messages.getRecentStickers` with `attached` set for masks.
Each plugin load keeps its own in-memory lists by account and type, up to 64 lists of 2,048 documents each.
`cache` needs no database read. A successful refresh lasts an hour unless forced. Concurrent refreshes of
one list share a request. The Android document hash covers the first 200 entries. `NotModified` retains the
list, failed requests allow a retry, and changes through `addRecentSticker(TYPE_FAVE, ...)` made while loading
are applied to the returned favourites. After a full result or a successful local favourite edit the account
centre posts `recentDocumentsDidLoad` (87) with `[gif, type]` to this generation. A cache hit, failure or
`NotModified` does not post. There is no persistent recent-document database.

Until a load completes, getters read the previous list (initially empty). `getRecentStickersNoCopy(type)`
returns the current mutable list. `getRecentStickers(type[, withEmpty])` copies the first 20 entries and can
prepend a `TL_documentEmpty` to a nonempty copy. Premium stickers return a full copy with no placeholder.
`isStickerInFavorites` compares the document ID and DC. `getRecentGifs()` copies the GIF list and
`hasRecentGif(document)` moves a matching ID to the front.

`MediaDataController.setPlaceholderImageByIndex(view, name, index, filter[, null])` uses the same lookup.
It clears the `BackupImageView`, tags it and requests the indexed document on the controller's account.
The file loader serves still images using `telegram.files.path` and `telegram.files.load`. The bounded load queue
uses `scheduler.schedule` to check for completion and `image.decode` for the resulting file.
Animated and video stickers use a still thumbnail from `telegram.peer_photo`
and require a document with a usable preview. Results for a reused view are discarded. A custom resources
provider is unsupported. There is no intermediate SVG outline or animated playback on this route.

### `telegram.messages`

Backs `MessagesStorage.getMessage`. Arguments `{account:int, dialog_id:int64, ids:[int]}` with 1 to 100 ids. Result:
a list of the same length, each `{tl Message}` rebuilt from the local store or `null` when it is not stored.
`null` is also the answer for a stored message the host cannot rebuild: a wrong object is never returned in its
place. A service message is a `messageService` when its action is one the app stores completely
(`messageActionChatAddUser`, `ChatDeleteUser` of one user, `ChatJoinedByLink`, `ChatJoinedByRequest`,
`ChatEditTitle`, `ChatEditPhoto`, `ChatDeletePhoto`, `PinMessage`, `HistoryClear`, `ChannelCreate`,
`ChatMigrateTo`, `ChannelMigrateFrom`, `GroupCall`, `GroupCallScheduled`, `InviteToGroupCall`, `ScreenshotTaken`,
`ContactSignUp`, `SetMessagesTTL`, `BoostApply`, `GameScore`) and `null` for every other action: a basic group's
`ChatCreate` (the app keeps the title, not the member list), topics, payments, calls, gifts, stars, custom text,
bot and web-view actions, wallpapers and themes, to-do and poll actions, and the kinds newer than Android's layer.
The same holds wherever a stored message is handed to a plugin (menu contexts, reply targets of the send hook,
reaction hooks).

### `telegram.dialog_muted`

`MessagesController.isDialogMuted(did, topicId=0, chat=None)` sends `account`, `dialog_id` and `topic_id`
and returns a boolean. An explicit topic setting overrides the chat setting, which overrides the account
default for the stored peer type. A missing topic inherits the chat setting. An unknown cloud peer fails.
The optional Android `Chat` hint is unnecessary because TelegramCore reads the peer in the same transaction.

### `telegram.dialogs`

Backs `MessagesController.allDialogs`, `getAllDialogs`, `getDialogs`, `dialogs_dict` and `getDialog`.

Arguments `{account:int}`. Result: a list of at most 2,000 entries
`{dialog:{tl Dialog}, last_message_date:int, pinned_num:int}`, the chat list as the app holds it locally (main
list and archive; no request is made), in any order:

- `dialog` is a `dialog` rebuilt from the local store: `peer`, `folder_id` (1 for an archived dialog), `pinned`,
  `unread_mark`, `unread_count`, `unread_mentions_count`, `unread_reactions_count`, `top_message`, the read maxima
  and `notify_settings` as far as the store knows them; or, once and only while the archive holds a chat, the
  `dialogFolder` of the archive's row (`folder.id` 1, `pinned`).
- `last_message_date` is the date of the dialog's newest message, 0 when it has none (Android's local field of
  that name); `pinned_num` is Android's `pinnedNum`: 0 for an unpinned dialog, otherwise larger for a higher row.
- No dialog appears twice. An account with more dialogs than the bound gets its pinned and most recent ones.
  Secret chats are not listed.

The SDK sets each object's local `id`, `last_message_date`, `pinnedNum` and `isFolder` and orders the list as
Android's `dialogComparator` does: the archive's row, pinned dialogs by `pinnedNum`, then the newest first.
`getDialogs(0)` is the main list with the archive's row, `getDialogs(1)` the archive. Deviations: Android's lists
are live objects, here every read returns a new snapshot (a change to a returned object or list does not reach
the app). A plugin generation keeps the last account's validated wire entries for a quarter second. A state
change through the SDK invalidates all generations' snapshots. `getDialog` decodes just the matching entry
on a cache hit. A draft does not move a dialog up. Android lists what it has loaded so far, the host what
the bound allows. `dialogsServerOnly`, `dialogsForward` and the other filtered lists are not provided.

### `telegram.screen`

Backs `client_utils.get_last_fragment` and the fragment classes (`BaseFragment`, `ChatActivity`, `ProfileActivity`,
`DialogsActivity`), which wrap the fragment adapter of `client.call get_last_fragment`.

Arguments `{}`. Result `null` when no screen is visible, else `{kind, account:int, dialog_id?:int64, topic_id?:int,
thread_id?:int64, chat_mode?:int}`: `kind` is `chat`, `profile`, `dialogs` or `other`; `dialog_id` is present for `chat` and `profile`;
Channel post discussions outside forums and monoforums carry a positive `thread_id` with absent or zero
`topic_id`. On both visible and lifecycle receivers `getThreadId()` returns that ID, `getTopicId()` returns
zero and `isThreadChat()` is true. For forum topics both ID getters use `topic_id`. `chat_mode` is Android's
`ChatActivity.MODE_*` (0 default, 1 scheduled, 2 pinned, 3 saved, 5 quick replies). The snapshot and the fragment
adapter must describe the same screen.

#### Scrolling the visible chat history

`ChatActivity.getChatListView()` and the read-only private `chatListView` field use `client.call` with
`name="get_chat_list_view"`, `args=[fragment]` and `kwargs={account, dialog_id, topic_id, chat_mode}` plus
the exact `thread_id` for a channel discussion, so a parent chat cannot stand in for its comments.
The host checks the owned fragment against these `telegram.screen` values (zero for absent topic and mode)
and the visible history. The result is a nonconstructible `org.telegram.ui.Components.RecyclerListView`
handle scoped to that history, account, screen and plugin generation. Constructed chats have no list.

`java.invoke` supports `canScrollVertically(direction)` for a nonzero signed int32, returning a boolean
from the corresponding edge, and `smoothScrollBy(0, dy[, null])` for integer `dy` in −8192…8192.
One pixel is one point. Positive moves down towards newer messages in a rotated chat, negative up towards
older ones. Zero requests no motion. A custom interpolator, duration or horizontal movement is unsupported.
`null` acknowledges queueing. The queue holds eight pending effects per owner and 32 in total. Main checks
visibility and generation again before moving and on every native frame. Stale queued work is discarded.
Same-direction steps accumulate up to 8192 outstanding points on one display link. Reversing direction,
replacing the owner, reaching the edge or manual scrolling ends the previous motion. An unresolved receiver
of `smoothScrollBy` remains an `sdk.unprovided_member` blocker.

### `telegram.navigation.open`

Backs `presentFragment(ChatActivity(args))`, `ChatActivity.of(dialogId[, messageId])`,
`presentFragment(ProfileActivity(args))` and `MessagesController.openByUserName`.

Arguments `{account:int, dialog_id:int64, screen:"chat"|"profile", message_id?:int}` or `{account:int,
username:string, type:int32}`. Result `null` once navigation is queued on main. `invalid_arguments` for a peer the
account does not know; a username is resolved through the app's own resolver and failures are shown by the app.
`type` is Android's `openByUserName` argument: `0` opens the profile of a user that is not a bot and the chat of a
bot, group or channel; any other value opens the chat. The SDK sends the call only for a fragment that is on screen
and raises for a `Browser.Progress` argument.

A third form, `{account:int, sticker_set:{id:int64, access_hash:int64} | {short_name:string}}`, backs
`StickersAlert(...).show()` (`_ayu_javalib/telegram_stickers.py`): the application presents its own sticker set
screen (what `t.me/addstickers/<name>` opens) over the screen that is on top. That screen loads the set, shows a
missing one as it does for a link, and adds or removes the set at the user's tap; the plugin hears nothing of it
and cannot close it. `SCREEN_UNAVAILABLE` without a Telegram screen of that account.

### `telegram.files.path`

Backs `FileLoader.getPathToMessage` and `getPathToAttach`. Arguments `{account:int, target:{tl}, cache:bool}` where
`target` is a `Message`, `Document`, `PhotoSize`, `VideoSize` or `Photo`. Result: an absolute path string. When the
file is completely downloaded it is the path of the local copy; otherwise it is a path inside the app's cache
directory at which no file exists, so `File.exists()` answers as on Android. The path ends in the extension of the
document's file name (`.jpg` for a photo), as Android's `<dc>_<id>.<ext>` does, when that is plain letters and digits;
the name before it is the app's resource id, not Android's. A `PhotoSize` or `VideoSize` carries
no file identity in this layer's TL; a host that cannot resolve one fails with `UNSUPPORTED_API`.

### `telegram.files.load`

Backs `FileLoader.loadFile` and `cancelLoadFile`. Arguments `{account:int, target:{tl}, priority:int, cache_type:int,
parent?:{tl}}` to start a download (`priority` is Android's 0..3; `parent` is the message that owns the file and
supplies the file reference), or `{account:int, target:{tl}, cancel:true}`. Result `null`. No notification is
delivered: completion is observed by polling `telegram.files.path`, and the fate of the download by the third form
`{account:int, target:{tl}, status:true}`, whose result is `{state:"idle"}` (no plugin download of the file is in
flight: none was started, or it ended without an error), `{state:"loading", progress:number}` (the downloaded part,
0..1) or `{state:"failed"}` (it ended in an error; told once, then `idle`). A host that serves the operation must
answer this form; one that cannot tell fails with `UNSUPPORTED_API` and never answers `idle` in its place.

`NotificationCenter.getInstance(account)`, `client_utils.get_notification_center(account)` and
`getNotificationCenter()` on `AccountInstance`, `MessagesController` and `BaseFragment` share the same
account centre within a plugin generation. The no-argument client helper also routes global events to the host.

Each plugin generation owns its account observers and one polling timer for all its pending files. Unloading
discards those observers and polls. Native downloads and the host's file status remain shared by account.
The SDK polls every 250 ms on the host scheduler for each `Document` a plugin loads with
`FileLoader.loadFile`, keyed by `FileLoader.getAttachFileName(document)`. On that account's `NotificationCenter` it
posts `fileLoadProgressChanged(name, loaded, total)` while the downloaded part grows (`total` is the document's
`size`) and at completion, `fileLoaded(name, File)` once the file is complete (also when it already was),
`fileLoadFailed(name, 0)` when the host reports a failure and `fileLoadFailed(name, 1)` after `cancelLoadFile`;
`isLoadingFile(name)` is true in between. The ids are Android's (141, 142, 143). Limits: downloads the app or the
user started raise nothing, and a host that refuses the status form reports no failure.

### `telegram.ghost_mode`

Backs AyuGram Android's `com.radolyn.ayugram.controllers.AyuGhostController`: `getInstance(account)` and
`isGhostModeActive()`, nothing else. Arguments `{}`; the result is a bool: the master switch of the app's own
ghost mode, one setting for every account (Android's controller is per account). A host without the operation is a
client that is not AyuGram: `getInstance` raises, as the import does on exteraGram, and a plugin's guard takes its
"not AyuGram" branch. The app applies ghost mode itself to what a plugin sends: while it hides read receipts
(story views, for stories) a read made with `telegram.action.read_dialog` stays on the device, and a raw
`messages.readHistory`, `channels.readHistory` or `stories.readStories` completes with `400 AYU_GHOST_DROPPED`.

### `telegram.media.waveform`

Backs `MediaController.getWaveform(path)`, Android's native waveform of a voice file.

| | |
|---|---|
| Arguments | `{path:string}`: an absolute path of at most 4,096 bytes |
| Result | the waveform as base64 of exactly 63 bytes (100 peaks of 5 bits, the bytes of `documentAttributeAudio.waveform`), or null |
| Errors | `invalid_arguments` for a path that is not absolute; `UNSUPPORTED_API` from a backend without a decoder |

The host decodes the Ogg Opus file as Android does: one peak of |pcm| per `total / 100` samples, each limited to 1.8
times the mean peak (at least 2500), scaled to 0..31 and packed 5 bits each, low bits first. Null is Android's answer
for a file its decoder cannot open: a path that is not a regular file, any other format (MP3, AAC, WAV) and a stream
that fails to decode. The host also answers null, with a log line, for audio longer than 30 minutes (Android has no
bound). The work is done off the main thread and the call waits for it.

### `telegram.player`

Backs `MediaController.getPlayingMessageObject`, `isMessagePaused`, `isPlayingMessage`, `pauseMessage`,
`playMessage` (resume of the current message), `playNextMessage`, `playPreviousMessage`, `cleanupPlayer`,
`seekToProgress`.

Arguments `{action}` with `action` one of `state`, `pause`, `resume`, `next`, `previous`, `stop`, or
`{action:"seek", progress:number}` (0..1). Result, always the state after the action: `{account:int, paused:bool,
message?:{tl Message}, progress?:number, position_ms?:int, duration_ms?:int}`; `message` and the three numbers are
absent when nothing is loaded in the shared audio player, and `account` is then the selected account. The state
is read once the player shows the action, or after one second; nothing is reported as loaded while the player
switches items, or while it plays something that is not a cloud message (the actions still apply to it). The
SDK also derives `getProgressMs` and `getDuration` from this state. Reading the playlist (`getPlaylist`,
`getPlayingMessageObjectNum`), `playMessage` of a message that is not loaded, playback speed and waveforms are
not part of the operation; `setPlaylist` is the state change `telegram.action.set_playlist`.

## State changes

Backs the `MessagesController` members that change state, and two of `MediaDataController` and
`MediaController`. Each action is its own operation, so a host declares
exactly the ones it carries out; there is no generic "call a controller method". Every action takes `account`,
returns `null` (`add_dialogs_to_folder`: its result) once the change is applied locally or queued for the server
(delivery is asynchronous, as on Android), and goes through the same code as the app's own user action, so the app's rules apply (ghost mode,
what a deletion removes for whom, how cached peers are merged).

| Operation | Arguments | Backs | Effect |
|---|---|---|---|
| `telegram.action.delete_messages` | `{account, dialog_id:int64, ids:[int], revoke:bool}`; 1 to 100 distinct positive ids; `dialog_id` 0 for no dialog | `deleteMessages` (every overload) | Deletes the cloud messages `ids` of the dialog, for this account only or, with `revoke` (Android's `forAll`), for everyone; in a channel always for everyone. With `dialog_id` 0 (Android's `dialogId == 0`) the ids are account-wide ids of messages outside channels (private chats, basic groups, Saved Messages): each stored one is removed from its own chat, and every id is sent to the server in `messages.deleteMessages`, which names no chat. An id that is not stored is removed on the server only |
| `telegram.action.delete_messages_local` | `{account, dialog_id:int64, ids:[int]}`; 1 to 100 distinct positive ids of one known dialog | `deleteMessages(..., cacheOnly = true)` | The stored cloud messages `ids` of the dialog leave this device's database and every list that shows them; nothing is sent (the removal the account applies for `updateDeleteMessages`). An id that is not stored changes nothing. Android also deletes the messages' cached files; here they stay in the cache the application manages. Local messages (ids not above zero) and `dialogId` 0 are refused by the SDK |
| `telegram.action.read_dialog` | `{account, dialog_id:int64, max_id:int}` | `markDialogAsRead` | Marks incoming messages up to the stored message `max_id` as read. An update hook runs before its update is applied, so an id above the newest stored message of the dialog is accepted and the read is applied once that message is stored (looked for over the next few seconds, then dropped and logged); `invalid_arguments` for any other id that is not stored |
| `telegram.action.read_reactions` | `{account, dialog_id:int64, message_id:int}`; `message_id` 0 or a positive id | `markReactionsAsRead(dialogId, 0)` (0), `MessagesStorage.markMessageReactionsAsRead(dialogId, 0, messageId)` | With 0, every reaction of the dialog becomes seen and `messages.readReactions` is queued, the reaction half of the app's "mark all reactions as read" (poll votes are untouched, as on Android). With an id, the reactions of that one stored message become seen on this device and the dialog's counter drops by one; nothing is sent, as on Android, and a message that is not stored or has no unseen reaction changes nothing. Topics (`topicId` other than 0) are refused by the SDK |
| `telegram.action.read_stories` | `{account, dialog_id:int64, max_id:int}`; positive | `StoriesController.markStoriesAsReadFromServer` (through `MessagesController.getStoriesController()`, which provides this member only) | Records on this device that the peer's stories are read up to `max_id` (never lowering what is stored), as the app does when the server reports a read made on another device; nothing is sent |
| `telegram.action.read_all_dialogs` | `{account, folder_id:int32}` | `MessagesStorage.readAllDialogs` | Marks every dialog that has unread messages as read, forum topics included: the main list (`folder_id` 0), the archive (1), both (negative); any other folder holds nothing. A dialog with no unread message that is only marked unread keeps its mark |
| `telegram.action.process_updates` | `{account, updates:{tl Updates}}` | `processUpdates` | Processes the container as if the server had sent it, update hooks included |
| `telegram.action.store_peers` | `{account, users:[{tl User}], chats:[{tl Chat}]}`; at most 200 each, not both empty | `putUser`, `putUsers`, `putChat`, `putChats` | Merges the objects into the peer cache as the users and chats of a response are merged (a `min` object does not replace a full one); `fromCache` has no meaning here |
| `telegram.action.load_full_peer` | `{account, kind:"user"|"chat", id:int64}` | `loadFullUser`, `loadFullChat` | Starts the request that refreshes the cached `UserFull`/`ChatFull`, which `telegram.peer` then returns; `invalid_arguments` for a peer the account does not know |
| `telegram.action.add_dialogs_to_folder` | `{account, dialog_ids:[int64], folder_id:int}`; 1 to 100 distinct dialog ids, `folder_id` 0 (main list) or 1 (archive) | `addDialogToFolder` (both overloads) | Moves the dialogs into the folder as the chat list's Archive and Unarchive do, which unpins them. Skipped, as on Android: a dialog that is not in the chat list, and for the archive Saved Messages, the service notifications chat (777000) and a promoted chat. Returns Android's integer: 0 when no dialog was accepted, 2 when the archive held no chat before the move, otherwise 1 (also for a dialog that already is in the folder) |
| `telegram.action.load_stickers` | `{account, type:int}`; `type` 0 (`TYPE_IMAGE`), 1 (`TYPE_MASK`) or 5 (`TYPE_EMOJIPACKS`) | `MediaDataController.loadStickers` | Queues the synchronization of the account's installed sets of that kind with the server, the one the app runs when the server says the sets changed. It compares hashes, so current sets stay as they are. Android's `cache` and `force` do not cross: Android reloads its own cache and asks the server only when that is over an hour old, and the app has no second cache to reload |
| `telegram.action.set_playlist` | `{account, messages:[{tl Message}], index:int}`; 1 to 100 distinct cloud messages whose document the player plays as music (a non-voice audio attribute, else an `audio/` MIME type or a `.wav`/`.opus` name), `index` a position in the list | `MediaController.setPlaylist` | Replaces the shared player's playlist with `messages` and starts `messages[index]` from its beginning. The list is in the player's order: in its default order the track after `messages[i]` is `messages[i+1]`. A message need not be stored (a search result plays); its file is fetched with the reference the object carries. The app's shuffle and repeat settings apply, as Android's do. Declared only while the app's player is bound |

`invalid_arguments` also answers a `dialog_id` the account does not know and bytes that are not an object of the
named type. The SDK splits longer lists into several calls, and raises `UNSUPPORTED_API` for what no action
covers: a secret chat, scheduled or quick-reply messages, a cache-only deletion, reading a thread, a
`loadFullUser` callback, `addDialogToFolder` with a pinned position (`pinnedNum` above zero) or a pending task
(`taskId`), `loadStickers` of another type or with a completion callback, `setPlaylist` with global search
parameters, with `loadMusic` false (a list that always loops), with a current message that is not music, with
unsent messages, with messages of several accounts or with more than 100 tracks.

`setPlaylist` builds Android's playlist in the SDK: the music messages of the list ordered by id, or the current
message alone when it is not among them (also when the list is empty); one message named twice is one track. It
then sends that list reversed, because Android's default order moves towards lower ids. It returns true once the
host started the track and false for a null current message. Android also appends the other music its database
holds for the current message's dialog (`loadMusic`, `mergeDialogId`, `topicId`); here the playlist is exactly
the given messages. A message that already plays restarts (Android keeps playing when the very same object is
passed).

`MediaDataController.putStickerSet` and `getStickerSetByName` need no operation: the SDK keeps the
`TL_messages_stickerSet` objects plugins store, by account and lowercased short name (the 64 newest, shared by
all plugins until the process ends). Android's cache also holds the installed sets once they are loaded; this one
does not, so a set no plugin stored is null and the caller asks the server, as it must on Android before the
sets are loaded. The app does not read this cache, `notify` posts nothing, and nothing is written to disk. `deleteDialog`, `pinMessage`, `forwardMessages`,
`blockPeer` and `markReactionsAsRead` have no operation.

`MessagesController.sendTyping(dialogId, threadMsgId, action[, emojicon], classGuid)` and `cancelTyping` need no
operation of their own: the SDK applies Android's rules (nothing for the account itself, for a chat the account
writes to under another name, for a broadcast channel, or for a user whose status is not online; one request per
action, dialog and thread until its answer arrives) and sends `messages.setTyping` through `telegram.request` with
`RequestFlagFailOnServerErrors`, actions 0..11 mapped to Android's constructors (1 is `sendMessageRecordAudioAction`).
Android's `onlinePrivacy` (users with a hidden status who wrote in the last 30 s) is not known, so those users get no
action; `classGuid` is not bound; secret chats (`messages.setEncryptedTyping`) are refused. The app's own typing
manager is not involved, so the action is not repeated or cancelled by the host.

A function whose result is `Bool` hands its delegate the `TL_boolTrue`/`TL_boolFalse` object, as Android's
`TLMethod<Bool>` does. A Java `double` field that a layout writes as int32 (`TL_documentAttributeAudio.duration`)
takes a float, is written as Java's `(int)` cast and is read back as a float.

## Plugins and layout

### `plugins.list`

Backs `PluginsController.getInstance().plugins` and `isPluginActive`. Arguments `{}`. Result: at most 1024 records
`{id:string, name:string, enabled:bool, version?:string, description?:string, author?:string, icon?:string,
error?:bool}` for every installed plugin, the caller included.

`enabled` is true for a plugin that is running and for the caller itself, which is running even while the manager
still shows it as loading. `error` is sent, as `true`, only for a plugin that failed and is not running (Android's
`Plugin.hasError`). `version` is absent when the metadata declares none, `icon` is the `__icon__` text. Large
snapshots use pages of complete records within the 192 KiB limit. See [Installed plugin snapshots](protocol.md#installed-plugin-snapshots)
for the continuation arguments and revision checks.

### `plugins.settings`

Backs `PluginsController.loadPluginSettings`, `openPluginSettings`, `showInstallDialog`,
`presentFragment(PluginSettingsActivity)` and `presentFragment(PluginsActivity())`. Arguments `{action:"reload", plugin_id}` (re-serialize and redraw the
settings rows; only the caller's own id is accepted), `{action:"open", plugin_id, link_alias?:string}` (push the
settings screen of an enabled plugin), `{action:"manager"}` (show the list of installed plugins) or
`{action:"install", path}` (show the application's import screen for a plugin file). Result `null`.

- `install`: `path` is an absolute path of a regular file inside the plugin storage (`Application Support/AyuPluginFiles`
  or `Caches/AyuPluginFiles`, links resolved; any other file is `UNSUPPORTED_API`, a missing one or a directory
  `invalid_arguments`) whose name ends with `.plugin`, `.elyx` or `.eaf` (`invalid_arguments`); no other argument.
  Needs a visible screen (`screen_unavailable`). After the call returned the screen that a `.plugin` attachment
  opens is pushed onto the stack of plugin screens or presented: it copies and inspects the file without running
  it, and installing (an update needs the installed plugin turned off first) and the trust consent before the
  plugin first runs are the user's own steps there. The plugin is not told what the user did.
  `PluginsController.showInstallDialog(fragment, path[, trusted])` sends it; as on Android it does nothing without a
  fragment, without a path, or for a file no engine takes, and the overload that takes a `MessageObject` is not
  defined. `PluginsController.getPluginEngine(File | id)` answers a `PluginsEngine` for a file with one of those
  extensions or for an installed plugin's id, else `None`; the engine has `isPlugin(file[, message])` and
  `getPluginPath(id)` only. Loading, enabling, disabling and deleting plugins (`loadPluginFromFile`,
  `setPluginEnabled`, `deletePlugin`, `init`, `shutdown`) are not defined.

- `manager`: takes no other argument (`invalid_arguments`). Needs a visible screen as `open` does
  (`screen_unavailable`). After the call returned, the plugin list that is already in the visible stack of plugin
  screens comes to the top; else a new one is pushed onto that stack, or presented over the application.

- `reload`: another plugin's id is `UNSUPPORTED_API`. The plugin's settings screens that are on screen serialize
  their rows again (the root page through `serialize_settings`, a sub-page through its `create_sub_fragment`
  callback), coalesced like a `reload_settings` write. Rows are serialized whenever a screen opens, so with no
  screen open there is nothing to redraw.
- `open`: `plugin_id` must name an installed plugin (`invalid_arguments`) that is enabled and not being loaded or
  unloaded (`invalid_state`; this includes the caller inside its own `on_plugin_load`). Without a visible screen
  to show it from, the plugin manager's top screen or the application's visible controller, the call fails with
  `screen_unavailable`. The screen is pushed onto the manager's stack or presented over the application after the
  call returned, and loads its rows then; main never waits for Python.
- `link_alias` is Android's `targetSettingName`: row aliases joined with `:`, at most 512 bytes and 8 aliases,
  none empty (`invalid_arguments`); an empty string names no row. Each leading alias opens the sub-page of the
  first row that carries it, and the row carrying the last alias is scrolled to and highlighted. An alias no row
  carries is reported to the user on the screen; the call has returned `null` by then, as Android's does.

### `ui.layout_params`

Backs `LayoutHelper.createFrame*` and `createLinear*`. The existing `LayoutParams` adapters take width and height
only; this operation builds the params in one call.

Arguments `{kind:"frame"|"linear", width:number, height:number, weight?:number, gravity?:int, margins?:[4 numbers],
relative?:true, margins_in_pixels?:true}`. `width`/`height` are `-1` (MATCH_PARENT), `-2` (WRAP_CONTENT) or dp;
`margins` are left, top, right, bottom in dp (pixels with `margins_in_pixels`, which are points: "Units" in `protocol.md`); with `relative` the first
and third margins are start and end and `gravity` may use `Gravity.START`/`END`, resolved for the interface
direction. Result: an owned reference of class `android.widget.FrameLayout$LayoutParams` or
`android.widget.LinearLayout$LayoutParams` that `ViewGroup.addView` and `View.setLayoutParams` accept.

- Bounds: sizes are `-1`, `-2` or 0…100000; `weight` is 0…100000 and belongs to `linear` only; margins are within
  ±100000; the two flags are `true` or absent. Anything else is `invalid_arguments`.
- Units: the host stores native points. A dp value is rounded up, as `AndroidUtilities.dp` rounds at this host's
  density of 1; pixel margins are taken as they are (a pixel is a point) and not rounded.
- `gravity` is `-1` (Android's unspecified value, nothing is stored) or `Gravity` flags within `0x00800077` whose
  horizontal part is none, left, right, center or fill and whose vertical part is none, top, bottom, center or
  fill (`invalid_arguments` otherwise). The clip flags are valid Android gravity the layout does not apply:
  `UNSUPPORTED_API`.
- `relative` is resolved once, when the parameters are created, as `createFrameRelatively` does: the margins
  become left and right and the gravity goes through `Gravity.getAbsoluteGravity` for the interface direction
  (`UIView.userInterfaceLayoutDirection`). Without `relative` a `START`/`END` gravity is kept as given and laid
  out as left/right, which is what Android does for Telegram's always left-to-right views.
- Layout: a `FrameLayout` child, and the single child of a scroll view, is placed as `FrameLayout.layoutChildren`
  places it (centering adds the leading margin and subtracts the trailing one; fill and an unspecified gravity are
  top-left; along its scroll axis a scroll view applies gravity only while the child is shorter than the
  viewport). In a `LinearLayout` the child's gravity replaces the container's on the cross axis, including
  Android's rule that a horizontal layout drops the top margin of a child whose gravity has no vertical part;
  positive weights share the remaining main-axis space.
- The object exposes `width`, `height`, `gravity` (`-1` when unset), `leftMargin`, `topMargin`, `rightMargin`,
  `bottomMargin` and, for `linear`, `weight` as readable and writable fields, and `setMargins`; a write reaches
  the views the parameters are attached to. `createLinearRelatively` sends its absolute gravity as `weight` and
  no `gravity`, because Android's helper passes it to the `(width, height, weight)` constructor.

### `resources.resolve`

Backs `org.telegram.messenger.R` for icons: `R.drawable.<name>` and `R.raw.<name>`. The SDK offers `R` only when
this operation is declared and reports it as a preflight blocker otherwise.

Arguments `{resource:string, name:string}`: a resource kind and an Android resource name (ASCII letters, digits
and `_`, at most 128 bytes each; anything else is `invalid_arguments`). Result `true` when the host maps that
name to one of its own icons, `false` when it does not (always `false` for a kind other than `drawable` and
`raw`). The SDK does not call the operation itself; it only checks that it is declared.

Android names do not exist on iOS. The host keeps an explicit table from the Android names the plugin corpus uses
to icons it really has: Telegram-iOS context-menu image sets, else SF Symbols available on iOS 15. An exteraGram
icon-pack or size variant (`_solar`, `_remix`, `_hw`, `_ny`, `_art`, `_old`, `_14`, `_24`) maps as its base
name. A `raw` name (an Android Lottie animation) maps to a still icon; the animation is not played.

Declaring the operation commits the host to accept the resource-id object of *Other value shapes* in exactly
these places, and to fail with `invalid_arguments` for a name it does not map rather than show nothing:

- `ImageView.setImageResource` / `ImageButton.setImageResource` (`drawable`): the icon is set as a template image,
  so `setColorFilter` tints it;
- the `icon` of a `ui.present` bulletin, which backs `BulletinHelper.show_simple`, `show_two_line` and
  `show_with_button` (`raw` or `drawable`). A bulletin shown over a plugin's own dialog takes no icon
  (`UNSUPPORTED_API`, as for its other options).

`getDrawable`, `BulletinFactory.createSimpleBulletin`, action-bar menu members and an alert's top image or
animation remain unsupported. Other kinds (`style`, `id`, `color`, `dimen`, `attr`, `layout`, ...) require
the reserved `resources.android` operation.

### `resources.strings`

`Resources.getSystem()` returns a resource handle independent of any one activity. Its display metrics and
configuration use the current window through the same providers as `Context.getResources()`.

`{name: string}` returns a label of at most 16,384 UTF-8 bytes. Only a host bound to the app's string provider
advertises this operation. The app reads the current `PresentationStrings` snapshot on each lookup and uses
its bundle display name for app-name keys. The SDK's `R.string` fields match the explicit mapping in
`AyuPluginThemePalette.swift`. An unmapped field is a preflight `MEMBER` blocker. `Resources.getIdentifier`
returns zero for unknown names. The SDK resolves `Context.getString(id)`, `Resources.getString(id)` and
`LocaleController.getString(id)`, `getString(key)` and `getString(key, fallbackId)` over these labels.
An unknown key without a fallback yields Android's `LOC_ERR:` prefix. Unrecognized numeric IDs, resources of
another kind, plurals and formatted overloads are unsupported.

## Images

Implemented in `Sources/AyuBridgeImages.swift` (`AyuBridgeImageService`, with `AyuBridgeImageOps.swift` and
`AyuBridgeImageDrawing.swift`) and declared by the host. The SDK client is `_ayu_images.py`; `PIL` and the
`android.graphics` bitmap classes (`_ayu_javalib/android_bitmap.py`) are built on it. Pixels stay in the host: an
image is an opaque string handle owned by one plugin generation and dropped with it. An image has a `mode` (`L`,
`LA`, `RGB`, `RGBA`), eight bits per band, straight (non-premultiplied) alpha, rows top to bottom. Every operation
that returns an image returns `{image, mode, width, height}`; a color is a list with one value 0...255 per band.
Unknown argument keys fail with `invalid_arguments`, an unknown handle with `invalid_handle`, an unknown mode,
filter, format or kind with `UNSUPPORTED_API`.

Limits per plugin generation: 64 images, 134,217,728 pixel bytes, 32 fonts; one image at most 16,384 pixels a side
and 16,777,216 pixels; a file read by the host at most 67,108,864 bytes; one pixel transfer at most 131,072 raw
bytes; 256 draw commands a call; 16,384 bytes of text; 4,096 path segments. Exceeding one fails with
`resource_limit`. A path is absolute, at most 4,096 bytes, and names a regular file.

| Operation | Arguments | Result and rules |
|---|---|---|
| `image.create` | `mode`, `width`, `height`, `color?` | New image filled with `color` (zeros by default) |
| `image.decode` | `path` or `data` (base64), `bounds?`, `frame?` (default 0) | One frame of a JPEG, PNG, GIF, WebP, BMP or TIFF, decoded by ImageIO without color management; the result adds `format`, `orientation` (EXIF 1...8, not applied), `frames` and, where the file states them, `duration` (of that frame, milliseconds: GIF, APNG, animated WebP) and `loop` (0: forever). A frame of an animation is the whole picture at that moment (partial frames are drawn over the earlier ones, as the file's disposal says). A multi-frame file is never decoded whole: each call decodes the asked frame only (for a GIF ImageIO replays the frames before it, so walking n frames costs about n²/2 frame decodes), and only that frame counts against the pixel quota. `frame` outside the file is `invalid_arguments`. Mode comes from the file: gray or color, with alpha when the file has it. With `bounds: true` only the header is read: no `image` key, nothing is stored. An unreadable file fails with `io_error`, an unidentified one with `image_format` |
| `image.encode` | `image`, `format` (`PNG`, `JPEG`, `WEBP`, `BMP`, `GIF`, `TIFF`), `path`, `quality?` (0...100, default 75); or `images` (1...512 ids of one size), `format: "GIF"`, `path`, `durations?` (milliseconds, one per frame, 0...655350), `loop?` (0...65535; absent: the file states none and plays once) | Writes the file atomically and returns `{bytes}`. The second form writes an animated GIF from images the plugin holds. Only JPEG and WebP use `quality`; BMP, PNG and TIFF are lossless and GIF is reduced to 256 colors by ImageIO. JPEG refuses an image with alpha (`invalid_arguments`). `WEBP` fails with `UNSUPPORTED_API` where ImageIO has no WebP encoder |
| `image.release` | `images?`, `fonts?` (lists of at most 256 handles) | Frees them; unknown handles are ignored |
| `image.copy` | `image` | A copy |
| `image.convert` | `image`, `mode` | Pillow's `convert`: gray from color by ITU-R 601 luma, alpha added as 255 or dropped (color bands are kept as stored, not composited) |
| `image.band` | `image`, `band` | One band as an `L` image |
| `image.merge` | `mode`, `bands` | One `L` image of the same size per band of `mode` |
| `image.putalpha` | `image`, `alpha` (an `L` image handle of the same size, or 0...255) | In place; `L` becomes `LA` and `RGB` becomes `RGBA`. Returns the new description |
| `image.pixels.get` | `image`, `box` `[left, top, right, bottom]` | `{data}`: base64 of the interleaved bytes of the box, which lies inside the image and holds at most 131,072 bytes |
| `image.pixels.put` | `image`, `box`, `data` | Replaces the bytes of the box in place |
| `image.point` | `image`, `table` (256 values per band) | New image through the lookup table |
| `image.stats` | `image`, `kind`, `max?` | `histogram`: 256 counts per band; `extrema`: `[low, high]` per band; `bbox`: the box of non-zero pixels (alpha only when the mode has alpha) or null; `colors`: at most `max` (default 256, bound 4,096) distinct colors with counts, null beyond that |
| `image.crop` | `image`, `box` | New image of the box; the part outside the source is zero |
| `image.resize` | `image`, `width`, `height`, `filter` (`nearest`, `box`, `bilinear`, `hamming`, `bicubic`, `lanczos`), `box?` | Pillow's resampling of the source box (the whole image by default) |
| `image.transpose` | `image`, `method` (`flip_left_right`, `flip_top_bottom`, `rotate_90`, `rotate_180`, `rotate_270`, `transpose`, `transverse`) | New image |
| `image.transform` | `image`, `width`, `height`, `matrix` (six numbers, output pixel to source pixel), `filter` (`nearest`, `bilinear`, `bicubic`), `fill?` | Affine transform; uncovered pixels take `fill` (zeros by default) |
| `image.paste` | `image`, `box` `[x, y]`, `source` or `color`, `mask?` | In place. `source` has the image's mode; a `color` needs a `mask`; the mask (`L`, `LA` or `RGBA`, the size of the source) weighs the paste by its last band |
| `image.alpha_composite` | `image`, `source` | Two `RGBA` images of one size; a new image with `source` over `image`, with Pillow's rounding |
| `image.blend` | `image`, `source`, `alpha` | Same mode and size; `image * (1 - alpha) + source * alpha`, clipped |
| `image.chop` | `image`, `kind` (`difference`, `multiply`, `add`, `subtract`, `offset`), `source?`, `scale?`, `offset?`, `dx?`, `dy?` | Pillow's `ImageChops`; the result has the common size |
| `image.filter` | `image`, `kind` (`gaussian_blur`, `box_blur` with `radius`; `kernel` with `size` 3 or 5, `kernel`, `scale`, `offset?`; `rank` with odd `size` up to 15 and `rank`; `unsharp` with `radius`, `percent`, `threshold`) | New image; every band is filtered on its own with Pillow's kernels and borders |
| `image.draw` | `image`, `commands` | In place; the whole list is validated before the first pixel changes. A command has `op`: `rect`, `round_rect`, `ellipse` (`box`, `radius` or `radii`, `ring?`), `arc` (`box`, `start`, `sweep`, `center?`), `line` (`points`), `path` (`segments` of `M`, `L`, `Q`, `C`, `Z`), `fill` (the whole image), `text` (`text`, `origin` on the baseline, `font` handle or `size`, `stroke_width?`, `stroke_ink?`) or `image` (`source`, `dst`, `src?`, `alpha?`, `filter?`). Shared keys: `fill` and `stroke` inks, `width`, `cap`, `join`, `antialias`, `blend` (`replace`, Pillow's default, or `over`, source-over), `matrix` (six numbers) and `clips` (at most 32 of `{matrix, rect}`). `paint` and `path` may instead be references to an `android.graphics.Paint` and `Path` the plugin owns in the host; the paint then supplies color, style, stroke, text size and filtering and the command blends `over` |
| `image.font.load` | `size` (1...2048), `path?`, `index?`, `weight?` (100...900), `italic?` | `{font, size, ascent, descent, family, style, variations}`: a font file, or the system font without `path`; only then `weight` and `italic` choose its face (the SDK sends them for an Android system font file such as `/system/fonts/Roboto-Bold.ttf`, which iOS does not have). A variable font is one face (`index` 0) loaded at the default of every axis; `variations` lists the names of its instances in the file's order and is empty for any other font |
| `image.font.vary` | `font`, `name` | A new font, described as by `image.font.load`: the instance `name` (one of `variations`, at most 256 UTF-8 bytes) of a variable font at the same size, with the axes the instance does not name at their defaults. It counts against the font quota; the source font stays valid. `invalid_arguments` for a name the font does not have |
| `image.font.measure` | `font`, `text`, `stroke_width?` | `{advance, ink, ascent, descent}`; `ink` is the outline box relative to the pen on the baseline |

An image reaches a view only through `ImageView.setImageBitmap`/`setImageDrawable` with `{image}`: the host copies
the pixels for that view, and the copy counts against the plugin's decoded-image quota.

Frames and files of the `PIL` facade. An image opened from a multi-frame file keeps the file (its path, or its bytes when it was opened from a file object) and shows one frame: `n_frames`, `is_animated`, `tell()`, and `seek(n)`, which decodes frame n in place of the current one (the previous frame is released; a derived image, such as a `copy()`, has one frame), with `info["duration"]` of the current frame and `info["loop"]`. `seek` outside the file raises `EOFError`. `PIL.ImageSequence` is Pillow's `Iterator` and `all_frames` over them. So the host holds one decoded frame per open image, plus whatever copies the plugin keeps, all counted in its pixel quota: walking a 576x1024 GIF of 232 frames peaks at one 2.4 MB RGBA frame (two for the moment of a `seek`) and ImageIO's own working canvas, not 547 MB. Deviation from Pillow: the first frame of a GIF is `RGB` or `RGBA`, not `P`. `save` writes PNG, JPEG, BMP, TIFF and GIF; WebP only where the system has an encoder (`UNSUPPORTED_API` otherwise); an animated GIF with `save_all`, `append_images`, `duration` (one number or one per frame; a frame's own `info["duration"]` when omitted) and `loop` (equal neighbouring frames are not merged, as Pillow would); and a PDF of JPEG pages for `L` and `RGB` images (`save_all`, `append_images`, `resolution`). Any other parameter that would change the file is refused.

Single-pixel access of the `PIL` facade (`load()`, `getpixel`, `putpixel`) does not cost a host call per pixel. The
image keeps the rows it has touched in strips of at most one pixel transfer (`image.pixels.get`), changes them
locally, and sends the changed strips (`image.pixels.put`) before the next operation that names the image; an
operation that changes the image in the host drops the kept strips. So the host never works on pixels older than
the plugin's writes, and a read never returns pixels older than the host's. At most 256 strips (32 MiB) are kept
per image; beyond that the oldest half is sent and dropped. `ImageFont.getbbox` and `ImageDraw.textbbox` follow
Pillow: the box holds the pen line from the origin to the advance as well as the ink, so a space has its width.

## Reserved names

The SDK names these operations in preflight blockers. They have no contract and a host must not declare them.

| Operation | Android feature | Status |
|---|---|---|
| `hooks.java_method` | `hook_method`, `hook_all_methods`, `hook_all_constructors` (Xposed) | Patching arbitrary Java methods has no iOS counterpart. A hook is served only on a target `_ayu_xposed.TARGETS` lists, through that point's own operation (`intents.launch`, `hooks.url_open`, `hooks.reaction_send`, `hooks.message_copy`, `hooks.call_start`, `hooks.override.*`), and only while its callback stays inside the target's contract; every other hook is reported under this name |
| `hooks.partial` | `hook_call_site`, `hook_field_read`/`write`, `hook_string_constant`, `hook_return_value` | Bytecode patching; the SDK always raises |
| `telegram.contacts`, `telegram.location`, `telegram.notifications`, `telegram.secret_chats`, `telegram.downloads` | the matching `client_utils.get_*` controller getters | not designed |
| `resources.android` | `R.style`, `R.id`, `R.color`, `R.dimen`, `R.attr`, `R.layout` and the other Android-only kinds | No iOS counterpart |
| `sdk.unprovided_member` | A call to a listed member on an unresolved receiver, such as `smoothScrollBy` on an unknown chat list | Known receivers use their own member tables. For example, both plugin-owned scroll views implement `smoothScrollBy`. See *Member coverage*. |

### Member coverage

Preflight checks classes and SDK entry points, not the members a plugin uses on the objects it gets. A plugin can
therefore pass and still fail on a member that its host adapter or local class lacks. `runtime.capabilities` lists
class names only, and the host's member names are spread over adapter dictionaries and `switch` cases, so the SDK
has no member list to check against. Closing this needs the host to publish each class's members in
`runtime.capabilities`, the SDK to accept that key, and static inspection to resolve the class of a receiver
(`x = Class.getInstance(...)`, `get_messages_controller()`); until then only the names above are reported.
