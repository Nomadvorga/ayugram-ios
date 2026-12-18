# Request and update hook contracts

This network contribution adds **0 Xposed method targets and 0 overload signatures**.
It fixes object propagation in the four existing typed `BasePlugin` callbacks.
Those callbacks are not additional Java method targets and must not count toward
the team's Xposed target total.

## What the current host actually supplies

| Host callback | Python callback | Supplied context |
|---|---|---|
| `on_request(account, request)` | `pre_request_hook(name, account, request)` | Main-session TL function before transmission |
| `on_response(account, constructor, response, error)` | `post_request_hook(name, account, response, error)` | Sent request constructor and boxed TL response/error |
| `on_update(account, update)` | `on_update_hook(name, account, update)` | One TL update before application |
| `on_updates(account, updates)` | `on_updates_hook(name, account, updates)` | One TL container before processing |

The protocol is `submodules/AyuPluginBridge/Python/protocol-telegram.md`,
`telegram.hooks.set`. The three non-response payloads can already contain a
replacement from an earlier plugin; they do not carry the initially selected
constructor separately. A computed name describes the object being delivered.

## Android methods that remain unsupported

The Android source examined was the read-only decompilation in
`C:/Users/PC/ayugram-apk-src/sources`. The complete engine implementation was read
from `C:/Users/PC/exteragram-reference/TMessagesProj/src/full/java/com/exteragram/messenger/plugins/`.
In the decompilation, `PluginsController` itself is the no-engine pass-through
variant; it is not evidence that a per-plugin callback wraps the controller call.

| Android method | Missing context or phase |
|---|---|
| `ConnectionsManager.sendRequest` (seven overloads, `int` result) | Actual completion/timestamp/quick-ack/write delegates, flags, datacenter, connection type, immediate flag and allocated request token; the typed pre-request point is inside asynchronous request handling, after `sendRequest` returns its token |
| `ConnectionsManager.onRequestComplete(int, int, long, int, String, int, long, long, int)` | Request token, native buffer address, timing/connection metadata and actual delegate invocation |
| `ConnectionsManager.onUnparsedMessageReceived(long, int, long)` | Native buffer address and native message id before parsing |
| `RequestDelegate.run(TLObject, TL_error)` | Actual delegate instance and the call around its execution; a response interception is earlier |
| `RequestDelegateTimestamp.run(TLObject, TL_error, long)` | Actual delegate instance, timestamp and its call phases |
| `MessagesController.processUpdates(Updates, boolean)` | Queue/context flag, actual method receiver and processing completion |
| `MessagesController.processUpdateArray(ArrayList, ArrayList, ArrayList, boolean, int)` (`boolean` result) | Whole update/user/chat lists, context flag/date and actual processing result |
| `PluginsController.executePreRequestHook`, `executePostRequestHook`, `executeUpdateHook`, `executeUpdatesHook` | Before/after phases around the entire cross-plugin chain and the controller receiver; the host invokes each plugin inside that chain |

No mapping supplies `None`, zero, false or a synthetic request token for a missing
Android argument. Declaring `telegram.hooks.set` does not authorize any of these
Xposed methods. Static preflight and runtime registration retain the
`hooks.java_method` refusal.

## Typed object propagation fix

Android's `PythonPluginsEngine.kt:1745` initializes `modifiedValue` with the
original Java object. It returns that object after `DEFAULT`, no result, invalid
replacement types or ordinary exceptions. Nested object and list writes therefore
survive without an explicit `HookResult(MODIFY, ...)`. Its post-request path at
line 1843 independently retains the response and error, and ignores `CANCEL`.

`_ayu_hooks._tl_hook_outcome` now snapshots each delivered object's serialized TL
value before plugin execution, then compares its serialized value afterwards.
This catches nested fields, vectors and flag-derived data without retaining the
delivery between calls. Changed originals are returned as `MODIFY` when necessary
so the existing host can apply them. A valid explicit replacement takes precedence
for its own field. Missing or wrong-class replacements keep in-place edits;
`MODIFY_FINAL` still ends the chain. Ordinary failures while reading result fields
retain changes already accepted, without incorrectly making the result final.

Request/update cancellation discards edits before attempting to serialize them.
Post-request cancellation preserves edits and cannot cancel a response. Bridge
errors, execution timeouts and unencodable mutations still fail the delivery;
existing host failure handling continues with the previous chain value.

Constructor allowlists, refused request families, account validation, subscription
priority selection and rollback remain enforced. The helper runs synchronously
inside the existing interpreter callback, keeps snapshots only for that call and
adds no worker, queue, native wait or new delivery mechanism. TL serialization and
the existing callback result/CPU bounds continue to apply.

## Real application firing paths

All paths below already exist and were inspected read-only:

- Outgoing requests: `TelegramCore/Sources/AyuPlugins/AyuPluginHookedRequestService.swift`,
  `add(_:plugin:)` at line 90, through `AyuPluginTelegramAdapter.swift:481` to
  `AyuPluginTelegramBridge.interceptRequest` in `Integration/AyuPluginTelegramHooks.swift:199`.
  This covers the account's main session, including app and plugin requests;
  worker-session file transfers and refused functions are excluded.
- Responses: `AyuPluginHookedRequestService.swift:179` and `:192`, through
  `ayuPluginInterceptResponse` and `AyuPluginTelegramAdapter.swift:491` to
  `AyuPluginTelegramHooks.swift:225`, before delivery to the caller.
- Containers: `TelegramCore/Sources/AyuPlugins/AyuPluginUpdateHooks.swift`,
  `ayuPluginDefersUpdates` at line 150 and `ayuPluginHookContainer` at line 201,
  through adapter line 499 to `AyuPluginTelegramHooks.swift:216`. This includes
  pushed containers and processed `Updates` responses.
- Individual updates: `ayuPluginHookUpdateList` at line 125, reached from supported
  containers and `ayuPluginHookedDifferenceUpdates` at line 217, through adapter
  line 509 to `AyuPluginTelegramHooks.swift:209`. Native sequence validation still
  rejects replacements that move an update's `pts`/`pts_count`, channel or `qts`.

The adapter paths are in `submodules/AyuPluginTelegramAdapter/Sources/` and the
bridge paths in `submodules/AyuPluginBridge/`; the abbreviated TelegramCore paths
above are under `submodules/`. Delivery still uses the existing bounded,
generation-owned asynchronous host chain and interpreter queue.

## Validation

The authored synthetic suite `Tests/Python/test_xposed_network.py` has 17 tests.
It checks rejected Xposed targets and preflight, in-place request/nested update/
container/vector/response/error changes, explicit replacement precedence,
cancellation, ordinary errors, malformed result properties, bridge failure,
Int64 accounts, constructor filtering, atomic subscription refusal, callback
cleanup and stale generation rejection.

From the repository root on this Windows checkout:

```powershell
& 'C:\Users\PC\AppData\Local\Python\pythoncore-3.14-64\python.exe' -X utf8 -B -m unittest discover -s submodules/AyuPluginBridge/Tests/Python -p test_xposed_network.py -v

$env:PYTHONPATH = 'C:\Users\PC\ayugram-ios-master\submodules\AyuPluginBridge\Tests\Python'
& 'C:\Users\PC\AppData\Local\Python\pythoncore-3.14-64\python.exe' -X utf8 -B -m unittest test_telegram_host test_group3_subscriptions test_send_hook_in_place test_hook_point_wiring -q
```

Results: **17/17 network tests and 59/59 regression tests passed**. This is Python
synthetic validation plus native source tracing. No native build, simulator run
or device network validation was performed. Plugin attachments were not executed.
Catalog hashes are left for the parent, per this task's explicit ownership.
