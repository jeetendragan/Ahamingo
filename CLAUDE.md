# Ahamingo: notes for working on the code

A macOS menu bar app (Swift package, no Xcode project). Point at or select something, press the shortcut (⌘1), pick an action, and a floating card answers.

## Build and test
- `./build.sh` builds, signs and installs `/Applications/Ahamingo.app`, quitting the running copy. `NO_INSTALL=1 ./build.sh` only builds.
- `Scripts/test.sh` runs the unit tests (Swift Testing). Tests, the bare `.build` binary, `--` commands and `HOOKS=1` builds keep their chats and stats apart from the real ones (`TestRun.swift`).
- `HOOKS=1 ./build.sh` adds test commands other programs can post (`Debug.swift`, `Scripts/lens-debug.swift`). Never leave that build installed.
- `ContextLens --render-card out.png [light|dark]`, `--render-smart`, `--render-settings <folder>` and `--render-tour <folder>` draw the UI offscreen.
- `Scripts/update-cookie-rules.sh` fetches the newest cookie pop-up rules. Run it before a release.

## Names
The app was called Context Lens, then Accha. The package, executable, bundle ID, Keychain service, signing identity and data folder keep old names on purpose: changing them resets people's permissions, keys or saved chats.

## Where things are (Sources/ContextLens)
- `App.swift`, `Shortcut.swift`, `HotKey.swift`: launch, menu bar, shortcuts.
- `ContextCapture.swift`, `ScreenSnapshot.swift`, `ScreenOCR.swift`: what's under the pointer. Password fields are skipped.
- `SmartMenu.swift`, `SmartActions.swift`, `QuickActions.swift`: the action menu, sums, Save to Notes.
- `Lens.swift`, `CardView.swift`, `WebCard.swift`, `SourceTracker.swift`: cards, page previews, and keeping them with their window or tab.
- `EditMode.swift`, `EditTarget.swift`, `EditText.swift`, `RichText.swift`: editing selected text. Only editable text is ever replaced.
- `Prompt.swift`, `ClaudeClient.swift`, `LocalModel.swift`, `SearchProvider.swift`, `SearchSteps.swift`: prompts, models and search. Text from the screen and the web is untrusted data.
- `SearchEngines.swift`: our own SearXNG is asked for two engines at a time, taking turns, and one that refuses rests 30 minutes to 6 hours. Never try to get past a refusal. When all of them rest, lookups use Wikipedia and the card says so on top (`SearchNote`). Test runs search Wikipedia unless given `-searchProvider`, `LAT_SEARCH_CACHE` or `AHAMINGO_SEARCH=<address of a pretend server>`: tests must not get someone's real search blocked.
- `SourceLinks.swift`, `LinkText.swift`, `PageFocus.swift`: checking links against the pages found, and scrolling to the cited passage.
- `FreeSetup.swift`, `Onboarding.swift`: the free model and search, and the welcome tour.
- `CookiePopups.swift`: DuckDuckGo's autoconsent in previews.
- `KeyVault.swift`, `Keys/`: keys in the Keychain through a small XPC service. Don't edit `Keys/` casually: a new build of it makes macOS ask for a password once per key.
- `Feedback.swift`, `feedback-server/`: a thumb on a card opens a sheet with everything that would be sent; only Send sends it, to a Cloudflare Worker that can only take feedback in. Never add a field the sheet doesn't show, and keep the limits in `FeedbackDraft` and `worker.js` the same. Test runs never reach the real server. `feedback-server/README.md` has the tests.
- `Updater.swift`, `Scripts/update.sh`: update.json on the latest GitHub release, signed with our update key, names the newest version; a dot on the menu bar icon, and nothing happens until a click. The app checks the signature, the download's hash, our certificate and the version before it swaps itself. Never add anything about the person to the request (a test checks its headers). Not Sparkle, whose framework needs library validation off. `HOOKS=1 NO_INSTALL=1 ./build.sh && Scripts/update-test.sh` runs real updates and attacks between test copies. `--render-update <folder>` draws it all.
- `CardHistory.swift`, `Metrics.swift`, `InteractionLog.swift`: chats, stats and an optional log (off by default), all local.
- Clear all history (`ClearHistory.swift`, top of Settings › Privacy): chats, past questions, menu picks, usage stats, the interaction log and the previews' website data, after a question. Anything new that remembers what someone looked up belongs in `ClearHistory.run` and its question.
- Swipe to delete (`SwipeDelete.swift`): in every `ChatList`, two fingers to the left on a row show a Delete button (however far the swipe goes); only a click on it, or right-click > Delete, deletes, for good and without Undo. `SwipeRow` is the gesture, `SwipeSpots` reads the scroll events. `CardHistory.delete` removes the file, the chat's past questions, the menu pick that opened it and, through `InteractionLog.forget`, every log line and picture about it; an answer still being written doesn't bring it back. Render: `--render-swipe <dir> [dark] [frames]`.

## Releasing an update
Raise both `CFBundleShortVersionString` and `CFBundleVersion` (the app compares the second). Build with `NO_INSTALL=1 ./build.sh`, zip with `ditto -c -k --norsrc --keepParent`, then `Scripts/update.sh make Ahamingo.zip notes.txt`. Upload `Ahamingo.zip`, `Ahamingo-update.zip` and `update.json` to a **draft** release and publish it once all three are there: a latest release without `update.json` leaves everyone's check failing quietly. The update key and the `Context Lens Dev` certificate live only in the maker's Keychain, and updates need both. `Scripts/update.sh backup` puts both in one encrypted file and checks it; `check-backup <file>` checks it again. Nobody but the maker runs those, and never print either secret.

## Gotchas
- `NSEvent.mouseLocation` has a bottom-left origin; Accessibility and ScreenCaptureKit use top-left. Convert with `y = NSScreen.screens[0].frame.maxY - y`.
- Chrome often gives no text positions through Accessibility, so screen text recognition fills in.
- In views, use the dynamic `NSColor.cardText88/90/92`, never `labelColor.withAlphaComponent`, which freezes to one appearance.
- Never commit real screens, messages or private names in tests or benchmark cases. Make them up.
