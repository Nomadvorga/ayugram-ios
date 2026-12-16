# Media Folders keyboard handoff

The keyboard implementation addresses the three P2 findings in `media-folders-review.md` in source. Native execution and visual acceptance are pending in the parent workstream. This workstream targets `ayu/plugin-functional-hooks` and edits only `ChatEntityKeyboardInputNode/**` and `EntityKeyboard/**`.

## Implemented paths

- Message-added GIFs, stickers, and custom emoji outside the native catalog resolve asynchronously from persisted message IDs. Resolution and catalog preparation run on utility. Source messages, pack files, and inline emoji resolve in windows of 16, 128, and 64 respectively. These are presentation/request windows; persisted membership has no cap.
- Whole-pack subtabs follow the stored pack order and aliases. The individual-item subtab remains separate. Keyboard management can rename, move, and remove packs. Featured previews do not stand in for complete packs.
- Membership rows rebuild from live snapshots, with mutation closures capturing folder IDs. Equal display names do not share row state.
- Store loading uses `AyuMediaFolders.load(account:)` with `String(context.account.id.int64)` for every enable generation. Loading retains native input. Store mutations run on utility and pass terminal thread-safe flags to `whileActive`; workers never evaluate UIKit/current-owner closures.
- Page disappearance, request disposal, helper dismissal, backgrounding, destination changes, visibility/availability/search changes, and enable-generation changes revoke the applicable captured gates. Reappearing pages receive a new gate; old queued mutations retain the revoked gate. Input dialogs also retain their original page and mutation-lifetime gates.
- Resolved displayed items carry their source identity, valid media reference, and authorization through native premium checks and menus. Actions check the current catalog before and after refresh. Refreshed message validation requires positive server-presence confirmation and a live message/peer/protection read. Native pack screens and sticker editors keep their own sending callbacks after they open.
- Search stays on native unfiltered content and clears back to the selected folder. Selected GIF folders and hidden trending use the recent/folder route. The folder strip supports 44-point targets, long horizontal names, 44/88-point heights, and clipping alongside the native top panel.
- The reusable resolver-page cache is limited to eight entries and 4,096 resolved items. It stores references/data and rebuilds actions for each visit. Account/generation/revision/kind/folder/subtab/page/native-source-version changes prevent stale reuse.

## Pack refresh integration

The parent fixed `_internal_loadedStickerPack` to forward `ignoreCache` into `_internal_cachedStickerPack`. The keyboard resolver now calls `loadedStickerPack(reference:forceActualized:ignoreCache:)` with both flags equal to `refresh`. Initial display uses `refresh == false`, preserving the installed/cached fast path. Send-time pack validation uses `refresh == true`, bypassing the installed-local early return, filters `.fetching`, and retains `takeLast` so a cached emission cannot authorize a send before the final answer. The existing 20-second timeout still rejects as unavailable.

The earlier missing-forwarding limitation is addressed at the API forwarding and resolver call sites. This does not establish a server result. The parent owns the TelegramCore fix and its tests; no broad `forceRemote` change is part of this workstream. The owned input-node module has no resolver test target or injectable engine/network stubs, so no mock-account test was added. Installed local + remote changed/deleted/same-hash responses and cancellation still need the parent's core tests and native execution. Do not report those cases as server-tested here.

## Synthetic production-layout coverage

`EntityKeyboardPanelLayout.swift` supplies the top-container constructor and panel hide policy used by both `EntityKeyboardComponent` and the new simulator harness. `AyuMediaFoldersKeyboardLayoutHarness.swift` constructs a real `PagerComponent`, `EntityKeyboardTopContainerPanelComponent`, icon-based `EntityKeyboardTopPanelComponent` panels for emoji/stickers, the production empty GIF panel, real folder/subtab bars, and `EntityKeyboardBottomPanelComponent`. Measuring children receive Pager's actual insets and `pagerUpdateBackground` heights, and drive its actual scrolling callbacks. The helper never injects a visibility fraction into the production panels.

`AyuMediaFoldersIntegratedLayoutTests` adds four scenarios to the existing globbed `EntityKeyboardTests` target:

- Reservation, collapse/resume in 21 steps, folder selection through the production callback, and search hide/close for emoji, stickers and GIFs at 44/88 points; widths 320/402/466 and both internal and external top containers.
- A no-folder native baseline for emoji/stickers. Additional reservation must be exactly the row height times visibility; native bottom-tab geometry must agree within floating-point tolerance.
- Relayout through 0/44/88/44 points and kind switches with collapse disabled. Input/search/pager markers and actual bottom tabs must stay at their anchors.
- `revealHiddenPanels` and switching away from a collapsed kind through Pager's navigation/state path.

Assertions measure child insets, visible host reservation, raw Pager panel state, content exclusion height and scroll offset, native/row transforms, clip bounds, and root/container hit testing over button centres and the former row band. Fully expanded folders must be reachable; rows at visibility <= 0.99 must receive no hits. Native bottom tabs intentionally hide on scroll/search, so absolute stationarity is asserted only where that matches native policy. GIFs have no native pack-row height; their folder reservation is checked separately.

`ayuMediaFoldersKeyboardPreview(_:)`, the existing owned entry point called by the parent's probe, now awaits two distinct helpers. `mediaFolders == true` requires both to return true:

1. `ayuMediaFoldersBarPreview`: the existing standalone rendered production bar with manually placed surrounding markers. It is row-level coverage.
2. `ayuMediaFoldersIntegratedLayoutPreview`: the new production Pager/top-container recording helper. It sweeps 320/device widths, light/dark, 44/88 points, every media kind, collapse/resume, animated kind navigation, search policy, selection, and collapse disabled. It records model/presentation observations on `CADisplayLink` and writes `Documents/media-folders-layout.json` with scope, policy, phase, uptime, geometry and pass/failure details. An optional `evidenceDirectory` changes that destination. Failure attempts to save the collected samples before rethrowing; cancellation invalidates the display link.

These are synthetic layout checks. Content, input and search surfaces are labeled measuring markers. No `AccountContext`, network, real media grid, `ChatEntityKeyboardInputNode`, native search controller, input-node/chat relayout, or send is constructed. Keeping those markers stationary is not proof that the real chat's composer/search stays stationary. During `.hide`, Pager sets visible host height and row visibility to zero **after** calculating its raw panel-state/child-background height; the harness preserves and reports that distinction. `EntityKeyboardComponent` suppresses its external extension callback while search is active. The real search overlay remains a separate native acceptance case.

## Validation and remaining acceptance

Before this acceptance-helper pass, WSL Swift 6.1.3 frontend parsing covered the original 12 changed/new owned Swift sources/tests and scoped `git diff --check` was clean. For this pass, frontend parsing passed for the six changed/new Swift inputs listed below, and scoped `git diff --check` passed. Parsing is not Swift type checking or an iOS build. `AyuMediaFoldersGeometryTests` retains the original arithmetic coverage at 320/402/466-point widths, 0/34/48-point native heights, both row heights and 101 visibility fractions.

This Windows/WSL workstream has no Apple SDK or iOS runtime. The new UIKit integration tests, preview, full build, server cases and recorded-frame review have **not** run here. A supplied helper and model/presentation assertions do not constitute rendered visual acceptance, FPS, object-release or real-chat evidence.

Local validation commands, from the Windows checkout:

```powershell
wsl --exec bash -lc 'set -eu; cd /mnt/c/Users/PC/ayugram-ios-master; swiftc -frontend -parse submodules/TelegramUI/Components/EntityKeyboard/Sources/AyuMediaFoldersKeyboardLayoutHarness.swift submodules/TelegramUI/Components/EntityKeyboard/Sources/EntityKeyboardPanelLayout.swift submodules/TelegramUI/Components/EntityKeyboard/Sources/EntityKeyboard.swift submodules/TelegramUI/Components/EntityKeyboard/Tests/AyuMediaFoldersIntegratedLayoutTests.swift submodules/TelegramUI/Components/ChatEntityKeyboardInputNode/Sources/AyuMediaFoldersKeyboardResolver.swift submodules/TelegramUI/Components/ChatEntityKeyboardInputNode/Sources/AyuMediaFoldersKeyboardSupport.swift'
git diff --check -- submodules/TelegramUI/Components/ChatEntityKeyboardInputNode submodules/TelegramUI/Components/EntityKeyboard
```

Parent commands on macOS, from the checkout with the documented codesigning environment loaded:

```sh
python3 build-system/Make/Make.py --overrideXcodeVersion --cacheDir ~/telegram-bazel-cache \
  build --configurationPath build-system/appstore-configuration.json \
  --gitCodesigningRepository git@gitlab.com:peter-iakovlev/fastlanematch.git \
  --gitCodesigningType development --gitCodesigningUseCurrent --buildNumber=1 --configuration=debug_sim_arm64

python3 build-system/Make/Make.py --overrideXcodeVersion --cacheDir ~/telegram-bazel-cache \
  test --configurationPath build-system/appstore-configuration.json \
  --gitCodesigningRepository git@gitlab.com:peter-iakovlev/fastlanematch.git \
  --gitCodesigningType development --gitCodesigningUseCurrent \
  --target //submodules/TelegramUI/Components/EntityKeyboard:EntityKeyboardTests
```

For the existing disposable-simulator smoke, run `date +%s > "$BUILD_START"` **before** building and pass that file via `--build-start-file`. With `BUILD_START` pointing to that file and `OUT` to a new scratch output directory:

```sh
AYU_PLUGIN_PROBE=1 python3 tools/extera_simulator_smoke.py \
  --ipa bazel-bin/Telegram/Telegram.ipa --build-start-file "$BUILD_START" --output "$OUT"
```

That script records `manager.mp4` with native simctl and requires `restore.json`'s `mediaFolders` to be true. It copies `Documents/media-folders-layout.json` to the evidence output on success or failure before deleting its disposable simulator, and requires a passed report with samples on success. The parent's probe invokes the helper after the earlier previews. For a retained, already prepared dedicated probe simulator, the following records the same path and preserves the layout JSON. `U`, `BUNDLE`, and a new scratch `OUT` must name that simulator, its installed build and the output directory:

```sh
mkdir -p "$OUT"
xcrun simctl terminate "$U" "$BUNDLE"
xcrun simctl io "$U" recordVideo --codec=h264 --force "$OUT/media-folders.mp4" > "$OUT/rec.log" 2>&1 &
REC=$!
# Wait for "Recording started" in rec.log before launching the already prepared probe.
xcrun simctl launch "$U" "$BUNDLE" --ayu-plugin-probe --ayu-restore --ayu-manager-preview
# After probe.json reaches done or failed, stop recording with SIGINT (never SIGKILL).
kill -INT "$REC"
wait "$REC"
DATA=$(xcrun simctl get_app_container "$U" "$BUNDLE" data)
cp "$DATA/Documents/probe.json" "$OUT/probe.json"
cp "$DATA/Documents/media-folders-layout.json" "$OUT/media-folders-layout.json"
ffprobe -v error -select_streams v:0 -show_frames \
  -show_entries frame=best_effort_timestamp_time,pts_time,pkt_dts_time \
  -of json "$OUT/media-folders.mp4" > "$OUT/frame-timestamps.json"
```

Before recording, expected motion for the new helper is: each display-link scroll collapse/resume lasts about 0.25 s without overshoot; native pack content and folder content share the `-totalHeight / 2 * (1 - visibility)` local shift. Visible reservation and the measuring content edge travel `totalHeight * visibility`, in the same phase with twice the local travel. Folder clipping must stay inside that reservation and vanish at collapse, with no orphan row or touch target. Native bottom tabs follow their own downward hide path in the same visibility phase; they must add no displacement relative to the no-folder baseline. Input/search markers and Pager's outer frame stay fixed. Search uses a 0.25 s ease-in-out and restores the selection on close; kind navigation uses Pager's native 0.4 s spring. Read the frames for clipping, phase differences and any spring settling rather than assuming equal travel for differently moving elements.

Choose each interval's `START`/`END` from the recording and crop/track coordinates from its actual rest frame, in points. For each collapse, resume, search and kind-switch interval:

```sh
python3 tools/animation_sheet.py "$OUT/media-folders.mp4" "$OUT/sheet-$SCENE" \
  --start "$START" --end "$END" --crop "$CROP" \
  --track "native=$NATIVE_RECT" --track "folders=$FOLDER_RECT" \
  --track "content=$CONTENT_RECT" --track "bottom=$BOTTOM_RECT" \
  --tile-width 400 --columns 6 --rows 4
```

For collapse/leaving tracks add `--track-reference first`. Omit the native track for GIF scenes. Presentation samples use system uptime, not video PTS: use the visible phase caption to locate the interval, then use **ffprobe** frame times for evidence. Inspect every flagged gap/jump and the full sheets, including marker and bottom-tab positions. Report concrete `#frame`/`t=seconds` references before accepting motion. No such references exist from this Windows run.

The parent must still exercise these account-backed acceptance cases using prepared fixture data:

1. Add an unsaved message GIF and an uninstalled sticker/custom emoji, select their folders, and send through normal, silent, and scheduled paths. Repeat after clearing native recents and restarting. Deleted/protected/unconfirmed sources must not send; verify the unavailable feedback.
2. Put two equal-named folders side by side and toggle a file, whole pack, and plain emoji in only one. Compare every visible row and persisted ID membership. Rename/reorder pack subtabs, select individual items and each pack, then reopen and restart.
3. Hold the actual store mutation lock, queue each keyboard mutation, dismiss/pop the helper or cancel its request, release the lock, and assert no publication. Repeat across backgrounding, search/content/destination changes, disable/re-enable, and account replacement. Hold input dialogs and source/premium/menu callbacks across those changes too.
4. Hide/reorder/rename All, delete the selected folder, and hide All with no folders remaining. Check empty results, reachable management/search, media bans, editing/business-link modes, and GIF trending/search transitions with no native saved GIFs.
5. Record the actual chat keyboard at 44 and 88 points, light/dark, narrow/regular widths, rotation, Reduce Transparency, search, expansion, and fast scroll collapse with collapse enabled and disabled. Before recording, expect the native panel, folder strip and content reservation to share their intended phase, with no gap/overlap/clipped active control; hidden rows must not intercept touches. Compare input/search positions and the native bottom-tab policy. Use `simctl io recordVideo` and the repository's timestamped frame-sheet workflow; inspect every flagged gap/jump and cite actual frame/time evidence. Keep this evidence separate from both synthetic helpers.
6. Measure cold restore, first/warm projection, cache eviction/reload, native-catalog replacement, mutation-to-visible latency, main-thread scroll work, and object release after normal completion/cancellation. No FPS, retained-memory, or lifetime result is established by the syntax checks or preview.
