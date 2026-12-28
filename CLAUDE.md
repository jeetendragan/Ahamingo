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
- `CardHistory.swift`, `Metrics.swift`, `InteractionLog.swift`: chats, stats and an optional log (off by default), all local.

## Gotchas
- `NSEvent.mouseLocation` has a bottom-left origin; Accessibility and ScreenCaptureKit use top-left. Convert with `y = NSScreen.screens[0].frame.maxY - y`.
- Chrome often gives no text positions through Accessibility, so screen text recognition fills in.
- In views, use the dynamic `NSColor.cardText88/90/92`, never `labelColor.withAlphaComponent`, which freezes to one appearance.
- Never commit real screens, messages or private names in tests or benchmark cases. Make them up.
