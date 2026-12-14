# Turn Timer architecture

Last audited: 2026-10-24. Session restore, template drafts, and iPhone
completion alerts (PR #138, merged 2026-11-08) and History session timeline
and By name totals (PR #142, merged 2026-11-09) are reflected below.
Routine stopwatch recordings (Stopwatch module and `StopwatchRecordings` storage
rows) are also reflected. The public App Store 1.0 listing sentence was updated
2026-11-08; other sections were not re-audited.

Turn Timer has SwiftUI apps for iOS 18+ and watchOS 11+, a WidgetKit extension,
and a local-first React web app. The Xcode project uses Swift 5 language mode
and Xcode 26 settings. Keep platform and language changes separate from
unrelated work.

## Branches and delivered code

Ordinary changes branch from and target `nightly`, then follow
`nightly` → `weekly` → `main`. `main` is the GitHub default branch and serves
GitHub Pages from `docs/`. The October 17 promotion included the web app,
history sync, widgets, and embedded Watch companion. These are implemented
architecture, rather than future work. Implementation, a signed upload, and
physical-device behavior remain separate evidence. Public App Store 1.0 listing
is recorded in the [readiness ledger](docs/app-store/readiness.md) as of
2026-11-08.

The [readiness ledger](docs/app-store/readiness.md) holds dated delivery
receipts and remaining release checks. [Website maintenance](docs/website.md)
explains the static site and committed web build.

## Product model

The quick timer, built-in starters, one custom saved template, and recent
history are free on Apple platforms. Turn Timer Pro is a one-time StoreKit
non-consumable, `turntimer.pro.unlock`, for unlimited saved templates, full
history/export, iCloud sync, sharing, widgets, and advanced customization.
The app displays StoreKit's localized price.

The browser app has no purchase gate or Apple entitlement emulation. Templates,
preferences, and history stay in browser storage. `.turntimer` files are its
portability boundary.

## Apple app layers

| Layer | Main types | Responsibility |
|---|---|---|
| Timer | `TimerViewModel`, `TimerState`, `TimerVisualProgress`, `QuickTimerStore`, `TimerAlertScheduler` | Guarded countdown transitions, timestamp-derived remaining time and pie progress, sleep prevention, quick-timer restore, opt-in iPhone completion alerts |
| Sound | `TimerSound`, `SoundManager` | Audio session and synthesized WAV tones |
| Sequence | `GameViewModel`, `GameSequence`, `Round`, `ActiveSessionStore` | Ordered rounds, repeats, skip, restart, do-over, turn progress, in-progress session restore |
| Templates | `GameEditorViewModel`, `StarterTemplateLibrary`, `TemplateLibraryStore`, `TemplateDocumentCodec`, `GameFileParser` | Editing, built-ins, persistence, import/export, legacy reads, unsaved editor draft |
| Stopwatch | `StopwatchViewModel`, `StopwatchSession`, `StopwatchRecordingStore`, `StopwatchWorkspace` | Guarded step timing, immutable source snapshots, device-local recordings, review/Apply projections and retained in-memory workspace; see [stopwatch templates](docs/stopwatch-templates.md) |
| History | `HistoryViewModel`, `GameRecord`, `SessionEvent`, `SessionTimeline` | Local session storage, review, export; proportional session timeline and By name totals; `GameRecord.roundColors` is optional, with palette fallbacks for older records |
| iCloud | `TemplateCloudSyncEngine`, `HistoryCloudSyncEngine`, record mappers, `UbiquitousSettingsStore` | Pro private-database sync and sound preferences |
| Pro | `ProAccessViewModel`, `ProFeature`, access policies | Verified StoreKit entitlement, purchase/restore, feature gates |
| Widgets | `WidgetSnapshotStore`, `TurnTimerDeepLink`, `TurnTimerWidgets` | App Group snapshots, timelines, template launch URLs |
| Watch | `WatchTemplateConnectivity`, `WatchTemplateStore`, `WatchTimerAlertCoordinator` | Paired-template delivery, local snapshots, completion alerts |
| Presentation | `MainTabView`, `GamePlaybackView`, `GameEditorView`, `TimerComponents`, `TimerVisualView`, `SessionDetailView`, leaf controls | Declarative UI, shared glass controls and time captions, observation, action callbacks |
| Theme | `Theme` | Shared labels, symbols, colors, spacing, animation values |

View models and storage/parser helpers own business logic. Leaf views receive
values and callbacks. Keep CloudKit, StoreKit, file parsing, and state-machine
rules out of leaf SwiftUI views. Feature containers may observe their owners.

Countdowns reconcile from elapsed dates on pause and activation. A sequence
starts its next round on return rather than catching up through several missed
rounds. The separate session elapsed counter has different behavior; do not
infer background-alarm delivery from countdown reconciliation. iPhone can
schedule one opt-in local notification for the running countdown's finish date
(`TimerAlertScheduler`); that is not a guaranteed background alarm.

The unused `ContentView` entry point is gone; `Visual_TimerApp` hosts
`MainTabView`. `TimerVisualView` remains the iPhone dial.

History session detail (`SessionDetailView`) draws a `SessionTimeline`: one
block per turn on a coloured spine, hatched pause stretches, round headings
when the sequence repeats, a went-back marker, and a Finished/Ended end
marker. By name totals offer Share, Average, and Turns; the last choice is
kept in `@AppStorage("historyTotalsStyle")`. Drawing lives in
`SessionTimelineSpine.swift` and `SessionTotalsViews.swift`. Records without
`roundColors` use fallback palette colours on the timeline and the History
list ribbon. This is display only; history storage and CloudKit format are
unchanged.

## Documents and sync

Apple templates are JSON at
`Documents/Templates/<templateID>.turntimer`. Legacy `.vtgame` files still load.
Imports assign a new local identity and conflict-safe title instead of
replacing an existing document. The web codec uses the same portable shape.

iPhone state and saved stopwatch recordings use Codable JSON files in Application
Support (tests may inject another directory):

| File | Owner | Restored when |
|---|---|---|
| `ActiveSession.json` | `ActiveSessionStore` / `GameViewModel` | A playing session after an app close. Snapshots older than four hours come back paused at the saved round. Malformed files are discarded. |
| `ResumableSession.json` | `ActiveSessionStore` / `GameViewModel` | A saved session that ended because the app was away, with the id of the History record its ending wrote, until it is resumed, dismissed or replaced by a new routine. |
| `QuickTimer.json` | `QuickTimerStore` | A running or paused quick timer. Snapshots older than four hours, or malformed files, are discarded. |
| `TemplateDraft.json` | `GameEditorViewModel` | Unsaved editor edits and clean sources not yet saved as templates, including current/clean snapshots, starter identity, `stopwatchTemplateID`, `savedTemplateID` and `pendingStopwatchApplication`. Malformed drafts are discarded. |
| `StopwatchRecordings/<id>.json` | `StopwatchRecordingStore` | Explicitly saved stopwatch recordings (schema v1), device-only and never CloudKit. Malformed/unreadable files are kept for recovery while valid neighbours load. |

These files stay on the device. They are not CloudKit records and are not
widget snapshots. Live Watch routine playback is restored through `LiveRoutine.json`; see the live
routine synchronization section. Watch quick-timer recovery remains separate.

### Ending sessions left alone

On iPhone and iPad a session ends on its own when the app has been in the
background for the auto-end time (Settings, default 10 minutes, Off available).
`SessionAutoEnd.idleSince` sets when the session went quiet: the moment the app
left the foreground, or later, when the step still counting down at that moment
ran out. A running step therefore keeps its session until it runs out, and a
running last step completes the routine as before. The session ends at that
quiet moment, not when the app returns, so History shows its real length; a step
that ran out records `roundFinished` then, and nothing new starts after it.

The check runs before anything can advance the session: in
`LiveRoutineController.tick()` ahead of `reconcile` (live routines), and in
`GameViewModel.handleTimerFinished`, at launch after `restoreSavedSession`, and in
`appReturned` (saved sessions). Only the owning device ends a live routine; a
command from the other device counts as use, and a tap on this device clears the
away time. The Watch does not track time away, so routines it owns are not ended
by this rule. The away time is persisted (`LiveRoutineJournal.awaySince`,
`ActiveSessionSnapshot.awaySince`) so a relaunch judges it the same way.

The ended session reaches History at once and stays resumable
(`LiveRoutineJournal.resumable` or `ResumableSession.json`). The timer screen
offers Resume and Dismiss while idle. Resume removes the early History record
(and its CloudKit copy through `HistoryViewModel.deleteRecord`) and continues at
the same place, not running: a live routine as a new `LiveRoutineSession`
(ended ids are retired) that keeps the earlier events and start time, a saved
session through the normal restore path. A step that had run out resumes at the
next step. Ending it later writes one History record for the whole session.

The private CloudKit container is `iCloud.Dan.Visual-Timer`:

| Data | Zone | Record type |
|---|---|---|
| Saved templates | `TurnTimerTemplates` | `Template` |
| Completed history | `TurnTimerHistory` | `HistoryRecord` |

`MainTabView` enables both sync engines when Pro is unlocked. Local editing,
playback, and history remain usable offline or without iCloud. Sound
preferences use `NSUbiquitousKeyValueStore`. Source configuration does not
prove production schema or signed-account behavior.

## Widgets and Watch

Widgets read compact snapshots from App Group `group.Dan.Visual-Timer`, not
Documents. Their links use `turntimer://starter/<id>` and
`turntimer://template/<uuid>`; the main app routes them into existing owners.

The iPhone app embeds companion `Dan.Visual-Timer.watchkitapp`.
`WatchTemplateConnectivity` sends full saved-template snapshots using
WatchConnectivity application context and file transfers. App Group files alone
do not cross devices. Revision ordering and atomic writes reject stale data;
revoking Pro clears Watch templates without deleting the iPhone library.

Watch quick timer and starter playback are separate paths. Foreground
completion uses sound and haptics; permitted local notifications cover
completion off screen. No extended runtime or guaranteed background execution
is implemented. See the dated [Watch quality plan](docs/watch-quality-plan.md).

## Web and public website

`web/src/domain` owns pure transitions and template parsing.
`useTurnTimerController` orchestrates templates, history, and timer actions;
`usePersistentState` owns versioned local storage. React views receive state and
callbacks. The browser timer derives remaining time from timestamps.

Vite builds the installable client into `web/dist/`, or committed `docs/app/`
with `make web-pages`. `web/public/sw.js` caches the application shell. Apple
StoreKit, CloudKit, widgets, and Watch integrations remain native features.

The public homepage, support, privacy, 404, and devlog pages are plain HTML with
shared `docs/assets/site.css`. Weekly devlog automation replaces only marked
blocks in the HTML and Markdown pair. See [web documentation](web/README.md)
and [website maintenance](docs/website.md).

## Release engineering and verification

Release workflows execute from the default branch, check out the selected train,
and restore that workflow ref's Fastlane config. Signing reads bundle identifiers
from the train's Xcode project. Schedules compare effective app inputs with the
last successful delivery and skip unchanged binaries. Documentation changes do
not imply a new app upload. See [release delivery](.github/RELEASE_DELIVERY.md).

Native CI builds iOS and Watch targets, runs iOS tests and a focused Watch UI
test, and checks release controls. Web CI runs tests, TypeScript checks, and a
production build. Follow [contributor validation](CONTRIBUTING.md#testing) for
the affected area; use the Mac build-slot wrapper for local Apple commands.

The app has no developer-run accounts, advertising, or analytics SDKs. Each
Apple executable has a privacy manifest. Manifest presence, archive reports,
App Store questionnaire answers, and live service behavior need their own
evidence; the [privacy page](docs/privacy.html) describes the data paths.

## Live routine synchronization

`LiveRoutineSession` is the versioned, immutable-plan state machine shared by both
Apple targets. The starting device is the sole writer. Commands from the paired
replica carry a session UUID, expected revision and step occurrence. The writer
reconciles one overdue step before validating a command and replies with an
explicit command acknowledgement. Offline commands are not queued. Replica completion alerts are suppressed on both
platforms; the authority owns completion feedback. A disconnected
replica can leave locally; it cannot take authority or end the other device's run.

`LiveRoutineController` persists `LiveRoutine.json` atomically, including current
state, independent-session conflicts, terminal identities and history receipts.
`RoutineDeviceID` stores device identity separately. A persisted join marker distinguishes a joined routine from an available remote
routine, so it cannot replace a restored quick timer. Only the owner writes History,
using the session UUID as the record identity. A local terminal receipt prevents
relaunch from recreating a deleted record. Legacy phone sessions retain their
existing path until they end. Watch sessions now recover from this journal.

The existing `WatchTemplateConnectivity` delegate routes both channels. Context
composition keeps template and live payloads independent; wire snapshots omit history events and bound terminal markers; payloads above 24 KB
travel as files and revisions reject delayed deliveries. Reachability and foreground
activation trigger an identity/state handshake. Small round-trip uncertainty lets
the replica render from owner time; until calibrated it freezes the last sampled
state and disables remote controls. Process-local timing uses the sleep-inclusive Darwin continuous clock,
with Date anchors for persistence and relaunch. Recovery across process death uses
the persisted wall-clock anchors and advances at most one overdue step.

Selecting another plan joins an active routine by default. The playback screen
offers explicit End-and-start. Two independent offline runs remain separate until
the user selects the other run; ending a local owner still records its history.
No backend, authority takeover, quick-timer sync or stopwatch sync is involved.
Implementation and tests do not establish paired hardware behavior.
