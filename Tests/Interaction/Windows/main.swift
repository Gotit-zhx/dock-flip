import ApplicationServices
import Foundation

precondition(pid != ProcessInfo.processInfo.processIdentifier)
let registry = MinimizedWindowSpaceRegistry()
var flipper = SystemAppFlipper(minimizedRegistry: registry)

func reset() {
    registry.clearAll()
    s = State()
    flipper = SystemAppFlipper(minimizedRegistry: registry)
}
func minimize(
    _ scope: MinimizeScope = .allWindows, currentOnly: Bool = true,
    prefetched: PrefetchedMinimizeSnapshot? = nil, fallback: Bool = true
) {
    _ = flipper.flipWithReceipt(
        pid: pid, action: .minimize, minimizeScope: scope,
        fallbackToHide: fallback, currentSpaceOnly: currentOnly,
        prefetchedMinimize: prefetched, shouldContinue: { true })
}
@discardableResult
func restore(
    _ all: Bool = true, prefetched: [AXUIElement]? = nil,
    shouldContinue: () -> Bool = { true }
) -> MinimizedRestoreResult {
    flipper.restoreMinimizedWindowsDetailed(
        pid: pid, prefetchedWindows: prefetched,
        restoreAll: all, currentSpaceOnly: true, shouldContinue: shouldContinue)
}
func check(_ description: String, _ ok: Bool, _ details: String = "") {
    compare(ok, description, "calls \(s.calls) focus \(s.focus) hidden \(s.hidden) \(details)")
    s.calls = []
    s.focus = []
}

reset()
minimize()
check(
    "W-A01 minimize current only, focused 503 last",
    s.calls == ["min(502)", "min(501)", "min(503)"])
restore()
check(
    "W-A02 restore current in original order with focus 503",
    s.calls == ["res(502)", "res(501)", "res(503)"] && s.focus == [503])
reset()
minimize(.frontWindowOnly)
check("W-A03 minimize focused only", s.minimized == [503])
reset()
minimize(currentOnly: false)
check("W-A04 explicit global scope", s.minimized == Set(s.windows))
reset()
s.minimized = Set(s.windows)
restore(false)
check(
    "W-B01 restore one, leave four minimized",
    s.minimized == [502, 503, 801, 802] && s.focus == [501])

reset()
s.windows = [801, 802]
s.minimized = [801, 802]
let selected = flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: { true })
_ = flipper.restoreOtherSpaceMRUMinimizedWindows(pid: pid, prefetched: selected, shouldContinue: { true })
check(
    "W-C01 only other space has two minimized windows",
    selected?.targetSpaceID == 8 && s.calls == ["res(802)", "res(801)"])
reset()
s.windows = [801, 802]
s.minimized = [802]
let visible = flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: { true })
check("W-C02 other space has visible window, skip expansion", visible == nil)
s.missing = [801]
let unknown = flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: { true })
check(
    "W-C03 same as C02 with missing visible window ID, skip expansion",
    unknown == nil, "selected \(unknown?.targetSpaceID ?? 0)")
reset()
s.active = [9]
s.minimized = Set(s.windows)
registry.recordMinimizedWindowIDs(pid: pid, spaceID: 5, frontToBackWindowIDs: [501, 502, 503], timestamp: 1)
registry.recordMinimizedWindowIDs(pid: pid, spaceID: 8, frontToBackWindowIDs: [801, 802], timestamp: 2)
_ = flipper.restoreOtherSpaceMRUMinimizedWindows(pid: pid, prefetched: nil, shouldContinue: { true })
check("W-C04 two groups minimized, restore only newer group 8", s.minimized == [501, 502, 503])

reset()
s.active = [5, 8]
s.focused = 802
minimize()
check(
    "W-D01 both displays, focused 802 last",
    s.minimized == Set(s.windows) && s.calls.last == "min(802)")
restore()
check("W-D02 restore all, return focus to 802", s.focus == [802] && s.minimized.isEmpty)
reset()
s.active = [5, 8]
s.focused = 802
minimize()
s.calls = []
restore(false)
check("W-D03 restore only original front 802", s.calls == ["res(802)"] && s.focus == [802])

reset()
s.windows = [501, 801]
s.full = [501]
s.focused = 501
minimize()
check(
    "W-E01 full screen plus window on another space, avoid global hide",
    s.minimized.isEmpty && !s.hidden)
reset()
s.missing = [801]
minimize()
check(
    "W-E02 unresolved 801 on another space must stay untouched",
    !s.minimized.contains(801) && !s.hidden)
reset()
s.minimized = Set(s.windows)
s.active = []
restore()
check("W-E03 active spaces no longer available, avoid global expansion", s.calls.isEmpty)
reset()
s.windows = [501]
s.full = [501]
s.focused = 501
minimize()
check("W-E04 full screen, single space with fallback enabled", s.hidden)
reset()
s.windows = [501]
s.full = [501]
s.focused = 501
minimize(fallback: false)
check("W-E05 full screen with fallback disabled", !s.hidden && s.calls.isEmpty)

reset()
s.minimized = Set(s.windows)
s.failures = [501: .invalidUIElement]
let partial = restore()
check(
    "W-F01 closed front window, focus only a restored window",
    !s.focus.contains(501) && partial.expectedFrontWindow.map(id) != 501)
reset()
s.minimized = Set(s.windows)
s.failures = [501: .cannotComplete, 502: .cannotComplete]
restore()
check(
    "W-F02 two timeouts, avoid focusing still minimized windows",
    s.focus.allSatisfy { !s.minimized.contains($0) })
reset()
s.minimized = Set(s.windows)
let cached = flipper.prefetchMinimizedWindows(pid: pid, currentSpaceOnly: true, shouldContinue: { true })
s.active = [8]
let staleRestore = restore(prefetched: cached)
check(
    "W-F03 desktop change after prefetch, skip stale restore",
    [501, 502, 503].allSatisfy { s.minimized.contains($0) } && !staleRestore.shouldReplayClick)
reset()
let cachedMin = flipper.prefetchMinimizableWindows(
    pid: pid, scope: .allWindows,
    currentSpaceOnly: true, shouldContinue: { true })
s.active = [8]
s.focused = 802
minimize(prefetched: cachedMin)
check(
    "W-F04 same app on new desktop, skip stale minimize",
    s.minimized.isDisjoint(with: [501, 502, 503]))
reset()
s.minimized = Set(s.windows)
restore(prefetched: [501, 502, 503].map(handle), shouldContinue: { s.calls.isEmpty })
check("W-F05 cancellation after one write, no focus request", s.focus.isEmpty)
reset()
s.active = [5, 8]
s.focused = 802
s.full = [802]
minimize(.frontWindowOnly, fallback: false)
check(
    "W-F06 full-screen front on second display, leave first display alone",
    s.minimized.isEmpty && !s.hidden)
reset()
s.windows = [501]
s.focused = 501
s.failures = [501: .attributeUnsupported]
s.menuTimeout = true
minimize()
check("W-F07 menu lookup timed out, avoid global hide", !s.hidden)
reset()
s.minimized = Set(s.windows)
s.failures = [501: .invalidUIElement, 502: .invalidUIElement, 503: .invalidUIElement]
let failed = restore()
check(
    "W-F08 all writes failed, no delayed front-window candidate",
    !failed.restoredAny && failed.expectedFrontWindow == nil,
    "candidate \(failed.expectedFrontWindow.map(id) ?? 0)")
reset()
s.failures = [502: .cannotComplete, 501: .cannotComplete]
minimize()
check(
    "W-F09 stop after two consecutive timeouts without hiding",
    s.calls == ["failed(502)", "failed(501)"] && !s.hidden)

reset()
minimize()
s.minimized.remove(501)
s.spaces[501] = [8]
s.minimized.insert(501)
s.calls = []
restore()
check(
    "W-G01 manually moved and re-minimized 501, leave it on space 8",
    s.minimized.contains(501))
reset()
registry.recordMinimizedWindowIDs(pid: pid, spaceID: 5, frontToBackWindowIDs: [501], timestamp: 1)
registry.recordMinimizedWindowIDs(pid: pid, spaceID: 8, frontToBackWindowIDs: [801], timestamp: 2)
registry.recordMinimizedWindowIDs(pid: pid, spaceID: 5, frontToBackWindowIDs: [502], timestamp: 3)
registry.removeRestored(pid: pid, windowIDs: [502])
let mru = SpaceWindowResolver.selectMRUMinimizedSpace(
    minimizedWindowSpacesInOrder: [8, 5],
    lastMinimizedTimestampBySpace: registry.lastMinimizedTimestamps(for: pid))
check(
    "W-G02 newest window restored, remaining newest is on space 8",
    mru == 8, "selected \(mru ?? 0)")
reset()
for i in 1...33 {
    registry.recordMinimizedWindowIDs(
        pid: Int32(i), spaceID: 5,
        frontToBackWindowIDs: [UInt32(i)], timestamp: Double(i))
}
let retained = (1...33).filter { !registry.recordedWindowIDs(for: Int32($0), in: [5]).isEmpty }
check("W-H01 adding app 33, retain recent app 32", retained.contains(32), "retained \(retained)")
reset()
s.windows = Array(501...520)
s.spaces = Dictionary(uniqueKeysWithValues: s.windows.map { ($0, [5]) })
s.focused = 507
minimize()
check(
    "W-H02 20 windows, each minimized once, original front last",
    s.calls.count == 20 && s.minimized == Set(s.windows) && s.calls.last == "min(507)")
restore()
check(
    "W-H03 20 windows, each restored once, original front focused",
    s.calls.count == 20 && s.minimized.isEmpty && s.focus == [507])

reset()
s.windows = [501]
s.focused = 501
s.eligibilityTimeout = [501]
minimize()
check("W-I01 window inspection timeout, no writes or hide", s.calls.isEmpty && !s.hidden)
reset()
s.windows = [501]
s.focused = 501
s.failures = [501: .attributeUnsupported]
s.menuPressResult = .success
minimize()
check("W-I02 supported menu fallback still works", s.calls == ["failed(501)", "menu_press"] && !s.hidden)
s.menuPressResult = .cannotComplete
minimize()
check("W-I03 menu press timed out, no second action", s.calls == ["failed(501)", "menu_press"] && !s.hidden)
reset()
s.active = [5, 8]
s.focused = 802
s.full = [802]
minimize(.frontWindowOnly)
check("W-I04 full screen front, avoid hiding another visible window", s.calls.isEmpty && !s.hidden)
reset()
let selectedFront = flipper.prefetchMinimizableWindows(
    pid: pid, scope: .frontWindowOnly, currentSpaceOnly: true, shouldContinue: { true })
s.focused = 502
minimize(.frontWindowOnly, prefetched: selectedFront)
check("W-I05 focus changed within the same app, no stale minimize", s.calls.isEmpty && !s.hidden)
reset()
s.minimizedReadTimeout = [503]
flipper.confirmRestoredFrontWindowIfDrifted(
    pid: pid, expectedFrontWindow: handle(503), currentSpaceOnly: true, shouldContinue: { true })
check("W-I06 cannot verify restored state, no late focus request", s.focus.isEmpty)
reset()
s.windows = [501]
s.focused = 501
s.minimized = [501]
s.spaces[501] = []
let manual = flipper.prefetchMinimizedWindows(pid: pid, currentSpaceOnly: true, shouldContinue: { true })
restore(prefetched: manual)
check("W-I07 no competing desktop, retain manual restore with missing Space tag", s.calls == ["res(501)"])
reset()
s.windows = [801, 802]
s.minimized = [801, 802]
let other = flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: { true })
s.active = [9]
_ = flipper.restoreOtherSpaceMRUMinimizedWindows(pid: pid, prefetched: other, shouldContinue: { true })
check("W-I08 third desktop selected, no stale group expansion", s.calls.isEmpty && s.minimized == [801, 802])
s.active = [8]
_ = flipper.restoreOtherSpaceMRUMinimizedWindows(pid: pid, prefetched: other, shouldContinue: { true })
check("W-I09 native Dock entered the intended desktop, expand that group", s.minimized.isEmpty)
reset()
s.windows = [501, 502, 503]
s.roles[503] = kAXSheetRole
minimize()
check("W-I10 visible document sheet protects its window group", s.calls.isEmpty && !s.hidden)
reset()
s.windows = [501, 502, 503]
s.modal = [503]
minimize()
check("W-I11 visible modal window protects its window group", s.calls.isEmpty && !s.hidden)
reset()
s.windows = [503]
s.roles[503] = kAXGroupRole
minimize()
check("W-I12 no normal window, no hide fallback", s.calls.isEmpty && !s.hidden)
reset()
s.roles[501] = kAXGroupRole
minimize()
check("W-I13 unrelated panel leaves ordinary windows actionable", s.minimized == [502, 503] && !s.hidden)
reset()
s.modal = [801]
minimize()
check("W-I14 unrelated desktop dialog leaves local windows actionable", s.minimized == [501, 502, 503] && !s.hidden)

reset()
s.windows = [501, 502, 503]
s.minimized = Set(s.windows)
s.minimizedReadTimeout = s.minimized
let timedOut = flipper.prefetchMinimizedWindowsForRestore(pid: pid, currentSpaceOnly: true, shouldContinue: { true })
let failedRead = restore()
check("W-J01 unknown state is not an empty confirmed result", timedOut == nil && !failedRead.shouldReplayClick)
reset()
s.windowListTimeout = true
let listFailure = restore()
check("W-J02 window list timeout does not replay the old click", !listFailure.shouldReplayClick && s.calls.isEmpty)
reset()
s.windows = []
let empty = flipper.prefetchMinimizedWindowsForRestore(pid: pid, currentSpaceOnly: true, shouldContinue: { true })
let confirmed = restore(prefetched: empty)
check("W-J03 confirmed closed group allows native handling", empty?.isEmpty == true && confirmed.shouldReplayClick)
reset()
s.windows = [501]
s.minimized = [501]
s.axWindows = []
let orderedOut = flipper.prefetchMinimizedWindowsForRestore(pid: pid, currentSpaceOnly: true, shouldContinue: { true })
let orderedOutRestore = restore(prefetched: orderedOut)
check("W-J03a ordered-out offscreen window with empty AX allows native replay",
      orderedOut?.isEmpty == true && orderedOutRestore.shouldReplayClick)
reset()
s.windows = [501, 801]
s.minimized = [501]
s.axWindows = [801]
let orderedOutWithOtherSpace = flipper.prefetchMinimizedWindowsForRestore(pid: pid, currentSpaceOnly: true, shouldContinue: { true })
let orderedOutOtherRestore = restore(prefetched: orderedOutWithOtherSpace)
check("W-J03b ordered-out local window plus visible other-space window allows native replay",
      orderedOutWithOtherSpace?.isEmpty == true && orderedOutOtherRestore.shouldReplayClick)
reset()
s.windows = [501]
s.minimized = []
let alreadyVisibleRestore = restore(prefetched: [])
check("W-J03c visible window on active space still blocks replay",
      !alreadyVisibleRestore.shouldReplayClick)
reset()
let interrupted = flipper.flipWithReceipt(
    pid: pid, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true, currentSpaceOnly: true,
    prefetchedMinimize: nil, shouldContinue: { s.calls.isEmpty })
check(
    "W-J04 stop after cancellation and remember only successful writes",
    s.calls == ["min(502)"] && interrupted?.minimizedAXWindows.map(id) == [502]
        && registry.recordedWindowIDs(for: pid, in: [5]) == [502] && !s.hidden)
reset()
let focusPrefetch = flipper.prefetchMinimizableWindows(
    pid: pid, scope: .frontWindowOnly, currentSpaceOnly: true, shouldContinue: { true })
s.loseFocusWhenReading = kAXFocusedWindowAttribute
minimize(.frontWindowOnly, prefetched: focusPrefetch)
check("W-J05 app changed during focus lookup, no stale write", s.frontPID != pid && s.calls.isEmpty && !s.hidden)
reset()
s.windows = [501]
s.focused = 501
s.failures = [501: .attributeUnsupported]
s.menuPressResult = .success
s.loseFocusWhenReading = kAXEnabledAttribute
minimize()
check(
    "W-J06 app changed while reading menu, skip press and hide",
    s.frontPID != pid && s.calls == ["failed(501)"] && !s.hidden)

@discardableResult
func minimizeManaged(
    _ prefetched: PrefetchedMinimizeSnapshot? = nil, shouldContinue: () -> Bool = { true }
) -> FlipReceipt? {
    flipper.minimizeManagedWindows(pid: pid, prefetchedMinimize: prefetched, shouldContinue: shouldContinue)
}
@discardableResult
func restoreManaged(_ shouldContinue: () -> Bool = { true }) -> MinimizedRestoreResult {
    flipper.restoreManagedWindows(pid: pid, shouldContinue: shouldContinue)
}
func prepareManaged() {
    reset()
    s.minimized = [501, 801]
    _ = minimizeManaged()
    precondition(s.calls == ["min(502)", "min(503)"])
    s.calls = []
}
func signalRestoredOrClosed(_ window: UInt32) {
    for handler in Array(s.observers.values) { handler(handle(window)) }
}

reset()
s.minimized = [501, 801]
let managedReceipt = minimizeManaged()
check(
    "W-K01 only ordinary visible windows in this space enter the batch",
    managedReceipt?.minimizedAXWindows.map(id) == [503, 502] && s.calls == ["min(502)", "min(503)"]
        && registry.hasManagedWindows(pid: pid) && s.observers.count == 1)
let managedResult = restoreManaged()
check(
    "W-K02 restore the exact batch, preserve both manual windows and original focus",
    managedResult.restoredAny && !managedResult.shouldReplayClick && managedResult.expectedFrontWindow.map(id) == 503
        && s.calls == ["res(502)", "res(503)"] && s.focus == [503] && s.minimized == [501, 801]
        && !registry.hasManagedWindows(pid: pid) && s.observers.isEmpty)
check("W-K02a both managed actions refresh window IDs, only discovery classifies offscreen spaces",
      s.windowLists == 3 && s.spaceScans == 1)
let manualOnly = restoreManaged()
check(
    "W-K03 no batch, never replay a consumed click or expand a manual window",
    !manualOnly.restoredAny && !manualOnly.shouldReplayClick && s.calls.isEmpty && s.focus.isEmpty)
reset()
s.minimized = [501]
minimize()
s.calls = []
let legacy = restoreManaged()
check("W-K04 ordinary minimize history does not authorize selective restore",
      !legacy.restoredAny && !legacy.shouldReplayClick && s.calls.isEmpty && !registry.hasManagedWindows(pid: pid))
restore()
check("W-K05 ordinary restore still expands manually minimized windows", s.calls.count == 3 && s.minimized.isEmpty)
reset()
let managedPrefetch = flipper.prefetchMinimizableWindows(
    pid: pid, scope: .allWindows, currentSpaceOnly: true, shouldContinue: { true })
s.minimized = [501]
minimizeManaged(managedPrefetch)
restoreManaged()
check("W-K06 manually minimized between down and up, excluded from both actions",
      s.calls == ["min(502)", "min(503)", "res(502)", "res(503)"] && s.minimized == [501])
prepareManaged()
s.minimized.remove(502)
signalRestoredOrClosed(502)
s.minimized.insert(502)
restoreManaged()
check("W-K07 manual restore and re-minimize relinquishes ownership", s.calls == ["res(503)"] && s.minimized == [501, 502, 801])
prepareManaged()
s.windows.removeAll { $0 == 502 }
s.minimized.remove(503)
let stale = restoreManaged()
check("W-K08 closed and already visible targets removed without replay",
      s.calls.isEmpty && !stale.shouldReplayClick && !registry.hasManagedWindows(pid: pid) && s.observers.isEmpty)
prepareManaged()
s.active = [8]
let elsewhere = restoreManaged()
check("W-K09 no restoration on another space, preserve the original record",
      s.calls.isEmpty && !elsewhere.shouldReplayClick && registry.hasManagedWindows(pid: pid))
s.active = [5]
s.spaces[502] = [8]
restoreManaged()
check("W-K10 skip a moved managed window", s.calls == ["res(503)"] && s.minimized == [501, 502, 801])
prepareManaged()
s.owners[502] = pid - 1
restoreManaged()
check("W-K11 changed process owner is not a target", s.calls == ["res(503)"])
prepareManaged()
s.windows.removeAll { $0 == 502 }
s.windows.append(902)
s.windowIDs[902] = 502
s.minimized.insert(902)
restoreManaged()
check("W-K12 recycled CG window ID with new AX identity is not a target",
      s.calls == ["res(503)"] && s.minimized.contains(902))
prepareManaged()
s.windows.append(902)
s.windowIDs[902] = 502
s.minimized.insert(902)
restoreManaged()
check("W-K13 ambiguous duplicate ID excluded, restore other valid members", s.calls == ["res(503)"])
prepareManaged()
s.terminated = true
let afterExit = restoreManaged()
check("W-K14 terminated app, no restore or replay", s.calls.isEmpty && !afterExit.shouldReplayClick)
prepareManaged()
s.stillAnimating = [502, 503]
restoreManaged()
check("W-K15 AX confirms minimized despite stale on-screen animation", s.calls == ["res(502)", "res(503)"])

reset()
s.modal = [503]
minimizeManaged()
check("W-L01 save dialog blocks group minimize and hide", s.calls.isEmpty && !s.hidden)
reset()
s.focused = 905
s.roles[905] = kAXSheetRole
minimizeManaged()
check("W-L02 focused sheet absent from window list still blocks minimize", s.calls.isEmpty && !s.hidden)
prepareManaged()
s.focusedSheet = 906
s.roles[906] = kAXSheetRole
let sheet = restoreManaged()
check("W-L03 attached save sheet blocks expansion and preserves retry",
      s.calls.isEmpty && !sheet.shouldReplayClick && registry.hasManagedWindows(pid: pid))
s.focusedSheet = nil
restoreManaged()
check("W-L04 retry after sheet closes", s.calls == ["res(502)", "res(503)"])
reset()
s.windows = [503]
s.failures[503] = .attributeUnsupported
s.menuPressResult = .success
let noManagedReceipt = minimizeManaged()
check("W-L05 unsupported write never triggers menu or global hide",
      noManagedReceipt == nil && s.calls == ["failed(503)"] && !s.hidden && !registry.hasManagedWindows(pid: pid))
reset()
s.windows = [503]
s.full = [503]
minimizeManaged()
check("W-L06 fullscreen never triggers hide", s.calls.isEmpty && !s.hidden)
reset()
s.notificationsAvailable = false
minimizeManaged()
s.minimized.remove(502)
s.calls = []
restoreManaged()
check("W-L07 without AX notifications verify current membership and state",
      s.calls == ["res(501)", "res(503)"] && s.observers.isEmpty)
prepareManaged()
s.windowListTimeout = true
let unavailable = restoreManaged()
check("W-L08 AX unavailable leaves batch intact without replay",
      !unavailable.shouldReplayClick && s.calls.isEmpty && registry.hasManagedWindows(pid: pid))
prepareManaged()
restoreManaged { s.calls.isEmpty }
check("W-L09 cancellation mid-restore, keep only pending targets",
      s.calls == ["res(502)"] && s.focus.isEmpty && registry.recordedWindowIDs(for: pid, in: [5]) == [503])
reset()
s.failures[502] = .attributeUnsupported
minimizeManaged()
s.failures = [:]
s.minimized.insert(502)
s.calls = []
restoreManaged()
check("W-L10 failed write followed by manual minimize is not in the batch",
      s.calls == ["res(501)", "res(503)"] && s.minimized == [502])

prepareManaged()
s.minimized.remove(502)
minimizeManaged()
s.calls = []
restoreManaged()
restoreManaged()
check("W-M01 a new group on the same desktop replaces older records",
      s.calls == ["res(502)"] && s.minimized == [501, 503, 801] && !registry.hasManagedWindows(pid: pid))
prepareManaged()
s.active = [8]
minimizeManaged()
s.calls = []
restoreManaged()
check("W-M02 another desktop can keep its own managed group",
      s.calls == ["res(802)"] && registry.hasManagedWindows(pid: pid) && s.observers.count == 1)
s.active = [5]
restoreManaged()
check("W-M03 return to previous desktop, expand only that batch",
      s.calls == ["res(502)", "res(503)"] && s.minimized == [501, 801] && s.observers.isEmpty)
prepareManaged()
registry.recordMinimizedWindowIDs(pid: pid, spaceID: 8, frontToBackWindowIDs: [801])
registry.clearManagedWindows(pid: pid)
restoreManaged()
check("W-M04 removing the rule releases observers, keeps ordinary history",
      s.calls.isEmpty && !registry.hasManagedWindows(pid: pid) && s.observers.isEmpty
          && registry.recordedWindowIDs(for: pid, in: [8]) == [801])
prepareManaged()
registry.clearManagedWindows()
check("W-M05 permission revocation releases all observers", !registry.hasManagedWindows(pid: pid) && s.observers.isEmpty)
prepareManaged()
registry.clear(pid: pid)
check("W-M06 app exit releases observers", !registry.hasManagedWindows(pid: pid) && s.observers.isEmpty)
prepareManaged()
for i in 1...32 {
    registry.recordMinimizedWindowIDs(pid: Int32(i), spaceID: 5, frontToBackWindowIDs: [UInt32(i)])
}
check("W-M07 bounded cache evicts old observers", !registry.hasManagedWindows(pid: pid) && s.observers.isEmpty)
prepareManaged()
check("W-M08 another desktop with manual windows alone does not claim a selective click",
      registry.hasManagedWindows(pid: pid, in: [5, 8]) && !registry.hasManagedWindows(pid: pid, in: [8]))
reset()
var activitySeen = false
minimizeManaged {
    if !s.calls.isEmpty && !activitySeen {
        activitySeen = registry.hasManagedActivity(pid: pid)
        registry.clearManagedWindows(pid: pid)
    }
    return true
}
check("W-M09 rule removal mid-write prevents re-registering a stale batch",
      activitySeen && s.calls == ["min(502)"] && !registry.hasManagedActivity(pid: pid) && s.observers.isEmpty)
reset()
minimizeManaged { s.calls.isEmpty }
check("W-M10 pause stops subsequent writes but retains finished ones",
      s.calls == ["min(502)"] && registry.hasManagedWindows(pid: pid)
          && registry.recordedWindowIDs(for: pid, in: [5]) == [502])
restoreManaged()
check("W-M11 after resume only the successful member is restored",
      s.calls == ["res(502)"] && !registry.hasManagedActivity(pid: pid))
prepareManaged()
s.windows = [UInt32(pid), UInt32(pid)]
let badWindows = restoreManaged()
let badNormalWindows = restore()
check("W-M12 AXApplication in AXWindows is an invalid list, not a closed batch",
      !badWindows.shouldReplayClick && !badNormalWindows.shouldReplayClick
          && s.calls.isEmpty && registry.hasManagedWindows(pid: pid))
s.windows = [501, 502, 503]
s.roles[502] = kAXApplicationRole
restoreManaged()
check("W-M13 invalid role during animation preserves the batch", s.calls.isEmpty && registry.hasManagedWindows(pid: pid))
s.roles.removeAll()
restoreManaged()
check("W-M14 recovered AX handles allow retry", s.calls == ["res(502)", "res(503)"] && s.minimized == [501, 801])

reset()
s.failures[501] = .cannotComplete
s.appliedBeforeTimeout = [501]
let recoveredMin = minimizeManaged()
check("W-N01 one lost acknowledgment, read back within 80 ms and continue, never write twice",
      s.calls == ["min(502)", "timeout(501)", "min(503)"] && s.shortReads == [501]
          && recoveredMin?.minimizedAXWindows.map(id) == [503, 501, 502] && s.messageTimeouts[501] == 0.40)
s.shortReads = []
let recoveredRestore = restoreManaged()
check("W-N02 restore acknowledgment lost, verified member removed from registry once",
      s.calls == ["res(502)", "timeout(501)", "res(503)"] && s.shortReads == [501]
          && recoveredRestore.expectedFrontWindow.map(id) == 503 && !registry.hasManagedWindows(pid: pid))
reset()
s.failures = [502: .cannotComplete, 501: .cannotComplete]
s.appliedBeforeTimeout = [502, 501]
let noPriorSuccess = minimizeManaged()
check("W-N03 first writes both time out, no speculation or fallback",
      s.calls == ["timeout(502)", "timeout(501)"] && s.shortReads.isEmpty && noPriorSuccess == nil && !s.hidden)
reset()
s.failures = [501: .cannotComplete, 503: .cannotComplete]
s.appliedBeforeTimeout = [501, 503]
let onlyOneRead = minimizeManaged()
check("W-N04 adjacent timeouts get one bounded verification, do not claim unverified writes",
      s.shortReads == [501] && onlyOneRead?.minimizedAXWindows.map(id) == [501, 502])
reset()
s.failures = [501: .cannotComplete, 503: .cannotComplete]
s.appliedBeforeTimeout = [501, 503]
s.failShortReads = true
let unconfirmed = minimizeManaged()
check("W-N05 verification itself times out, keep the breaker and original timeout",
      s.shortReads == [501] && unconfirmed?.minimizedAXWindows.map(id) == [502]
          && s.messageTimeouts[501] == 0.40 && !s.hidden)
reset()
s.failures[501] = .cannotComplete
s.appliedBeforeTimeout = [501]
let interruptedTimeout = minimizeManaged { !s.calls.contains("timeout(501)") }
check("W-N06 stop during timeout, no verification or writes after cancellation",
      s.shortReads.isEmpty && s.calls == ["min(502)", "timeout(501)"] && interruptedTimeout?.minimizedAXWindows.map(id) == [502])
reset()
s.failures[501] = .cannotComplete
s.appliedBeforeTimeout = [501]
let movedDuringWrite = minimizeManaged {
    if s.calls.contains("timeout(501)") { s.spaces[501] = [8] }
    return true
}
check("W-N07 target changed space before timeout verification, exclude it",
      s.shortReads.isEmpty && movedDuringWrite?.minimizedAXWindows.map(id) == [503, 502])
reset()
s.failures[501] = .cannotComplete
let unchangedState = minimizeManaged()
check("W-N08 timeout without a real change is not a successful write",
      s.shortReads == [501] && unchangedState?.minimizedAXWindows.map(id) == [503, 502] && !s.minimized.contains(501))
reset()
let modalDuringBatch = minimizeManaged {
    if !s.calls.isEmpty { s.modal.insert(501) }
    return true
}
check("W-O01 save dialog opens mid-minimize, stop when detected",
      s.calls == ["min(502)"] && modalDuringBatch?.minimizedAXWindows.map(id) == [502] && !s.hidden)
prepareManaged()
s.windows.append(906)
s.windowIDs[906] = 502
s.roles[906] = kAXSheetRole
let duplicateSheet = restoreManaged()
check("W-O02 sheet sharing its document's ID blocks the full restore",
      s.calls.isEmpty && !duplicateSheet.shouldReplayClick && registry.hasManagedWindows(pid: pid))
prepareManaged()
s.axWindows = []
let temporarilyMissing = restoreManaged()
check("W-P01 empty AX list with live WindowServer targets, preserve retry",
      !temporarilyMissing.shouldReplayClick && s.calls.isEmpty && registry.hasManagedWindows(pid: pid))
s.axWindows = nil
s.missing = [502]
s.spaces[503] = []
restoreManaged()
check("W-P02 missing window number or space never authorizes a write",
      s.calls.isEmpty && registry.recordedWindowIDs(for: pid, in: [5]) == [503, 502])
s.missing = []
s.spaces[503] = [5]
restoreManaged()
check("W-P03 retry after numbers and spaces recover", s.calls == ["res(502)", "res(503)"] && s.minimized == [501, 801])
prepareManaged()
s.windows = []
s.axWindows = []
let definitivelyGone = restoreManaged()
check("W-P04 both lists confirm closure, release history for future native clicks",
      s.calls.isEmpty && !definitivelyGone.shouldReplayClick && !registry.hasManagedActivity(pid: pid) && s.observers.isEmpty)

// The production wait path only runs on the action queue. The main thread yields
// exclusive use of all fixtures to one worker until all animation cases finish.
let animationDone = DispatchSemaphore(value: 0)
DispatchQueue.global().async {
    defer { animationDone.signal() }
    func prepareInterruptedRead(restoring: Bool) {
        reset()
        s.minimized = [801]
        if restoring {
            minimizeManaged()
            precondition(s.calls == ["min(502)", "min(501)", "min(503)"])
            s.calls = []
        }
        s.interruptedEligibility = 503
        s.animationFrames = restoring ? [[502], [501, 502]] : [[501, 503], [503]]
    }

    prepareInterruptedRead(restoring: false)
    let completed = minimizeManaged()
    check("W-Q01 two confirmed minimizes finish animating, read eligibility once more",
          s.calls == ["min(502)", "min(501)", "min(503)"] && s.interruptedReads == 2 && s.animationPolls == 2
              && completed?.minimizedAXWindows.map(id) == [503, 501, 502])
    prepareInterruptedRead(restoring: true)
    let expanded = restoreManaged()
    check("W-Q02 observed restore progress allows one retry, preserving original front window",
          s.calls == ["res(502)", "res(501)", "res(503)"] && s.interruptedReads == 2 && s.animationPolls == 2
              && s.minimized == [801] && s.focus == [503] && expanded.expectedFrontWindow.map(id) == 503)
    prepareInterruptedRead(restoring: false)
    s.animationFrames = [[503]]
    minimizeManaged()
    check("W-Q03 no pending animations, do not retry an uncertain minimize",
          s.interruptedReads == 1 && s.animationPolls == 1 && s.calls == ["min(502)", "min(501)"] && !s.hidden)
    prepareInterruptedRead(restoring: true)
    s.animationFrames = [[]]
    restoreManaged()
    check("W-Q04 no visible progress, leave uncertain restore pending",
          s.interruptedReads == 1 && s.animationPolls == 1 && s.calls == ["res(502)", "res(501)"]
              && registry.recordedWindowIDs(for: pid, in: [5]) == [503])
    // A 400 ms AX read can outlast both visibility transitions. Seeing both
    // confirmed restores on the first snapshot warrants re-reading, never a blind write.
    prepareInterruptedRead(restoring: true)
    s.animationFrames = [[501, 502]]
    let settledRestore = restoreManaged()
    check("W-Q04a settled before first poll, recheck the last managed window",
          s.interruptedReads == 2 && s.animationPolls == 1 && s.calls == ["res(502)", "res(501)", "res(503)"]
              && s.minimized == [801] && s.focus == [503] && settledRestore.expectedFrontWindow.map(id) == 503)
    prepareInterruptedRead(restoring: true)
    s.animationFrames = [[501, 502]]
    restoreManaged {
        if s.animationPolls > 0 { s.modal.insert(503) }
        return true
    }
    check("W-Q04b settled before first poll, dialog still vetoes restore",
          s.interruptedReads == 2 && s.calls == ["res(502)", "res(501)"] && s.minimized == [503, 801])
    prepareInterruptedRead(restoring: true)
    s.animationFrames = [[501, 502]]
    restoreManaged {
        if s.animationPolls > 0 { s.active = [8] }
        return true
    }
    check("W-Q04c settled before first poll, Space change vetoes retry and focus",
          s.interruptedReads == 1 && s.calls == ["res(502)", "res(501)"] && s.focus.isEmpty)
    prepareInterruptedRead(restoring: false)
    s.animationFrames = [[501, 503], [502, 503]]
    minimizeManaged()
    check("W-Q05 animation reverses direction, never infer completion",
          s.interruptedReads == 1 && s.animationPolls == 2 && s.calls == ["min(502)", "min(501)"])
    prepareInterruptedRead(restoring: false)
    minimizeManaged { s.animationPolls == 0 }
    check("W-Q06 pause while waiting prevents the read and any new minimize",
          s.interruptedReads == 1 && s.animationPolls == 1 && s.calls == ["min(502)", "min(501)"]
              && registry.recordedWindowIDs(for: pid, in: [5]) == [501, 502])
    prepareInterruptedRead(restoring: true)
    restoreManaged {
        if s.animationPolls > 0 { s.active = [8] }
        return true
    }
    check("W-Q07 space change while waiting cancels managed restore and focus",
          s.interruptedReads == 1 && s.animationPolls == 1 && s.calls == ["res(502)", "res(501)"]
              && s.focus.isEmpty && registry.recordedWindowIDs(for: pid, in: [5]) == [503])
    prepareInterruptedRead(restoring: false)
    minimizeManaged {
        if s.animationPolls > 0 { s.modal.insert(503) }
        return true
    }
    check("W-Q08 dialog opened during animation vetoes a write after rechecking",
          s.interruptedReads == 2 && s.animationPolls == 2 && s.calls == ["min(502)", "min(501)"] && !s.hidden)

    reset()
    s.windows = [501, 502, 503, 504]
    s.spaces[504] = [5]
    s.focused = 504
    s.failures[501] = .cannotComplete
    s.animationFrames = [[501, 502, 504], [501, 504]]
    _ = flipper.flipWithReceipt(
        pid: pid, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true,
        currentSpaceOnly: true, prefetchedMinimize: nil, shouldContinue: {
            if s.animationPolls > 0 { s.active = [8] }
            return true
        })
    check("W-Q09 space change during lost acknowledgment stops ordinary minimize batch",
          s.animationPolls == 1 && s.calls == ["min(503)", "min(502)", "failed(501)"] && !s.hidden)
    reset()
    s.windows = [501, 502, 503, 504]
    s.spaces[504] = [5]
    s.minimized = Set(s.windows)
    s.failures[502] = .cannotComplete
    s.animationFrames = [[504], [503, 504]]
    restore(prefetched: s.windows.map(handle), shouldContinue: {
        if s.animationPolls > 0 { s.active = [8] }
        return true
    })
    check("W-Q10 space change during lost acknowledgment stops ordinary restore batch",
          s.animationPolls == 1 && s.calls == ["res(504)", "res(503)", "failed(502)"] && s.focus.isEmpty)

    prepareInterruptedRead(restoring: false)
    s.interruptedEligibility = nil
    s.animationFrames = [[501, 503], [503], []]
    s.failures[503] = .cannotComplete
    s.appliedBeforeTimeout = [503]
    let delayedMin = minimizeManaged()
    check("W-Q11 wait for timed-out minimize itself, then use only the short read budget",
          s.animationPolls == 3 && s.shortReads == [503] && s.animationReadbacks.isEmpty
              && s.calls == ["min(502)", "min(501)", "timeout(503)"]
              && delayedMin?.minimizedAXWindows.map(id) == [503, 501, 502])

    prepareInterruptedRead(restoring: true)
    s.interruptedEligibility = nil
    s.animationFrames = [[502], [501, 502], [501, 502, 503]]
    s.failures[503] = .cannotComplete
    s.appliedBeforeTimeout = [503]
    let delayedRestore = restoreManaged()
    check("W-Q12 after timed-out window becomes visible, allow one restore read up to 350 ms",
          s.animationPolls == 3 && s.animationReadbacks == [503] && s.shortReads.isEmpty
              && s.messageTimeouts[503] == 0.40 && s.calls == ["res(502)", "res(501)", "timeout(503)"]
              && delayedRestore.expectedFrontWindow.map(id) == 503 && !registry.hasManagedWindows(pid: pid))

    prepareInterruptedRead(restoring: true)
    s.interruptedEligibility = nil
    s.animationFrames = [[502], [501, 502], [501, 502, 503]]
    s.failures[503] = .cannotComplete
    let notConfirmed = restoreManaged()
    check("W-Q13 animation alone cannot acknowledge a failed restore",
          s.animationReadbacks == [503] && s.calls == ["res(502)", "res(501)", "failed(503)"]
              && notConfirmed.expectedFrontWindow == nil && s.focus == [501]
              && registry.recordedWindowIDs(for: pid, in: [5]) == [503])

    prepareInterruptedRead(restoring: true)
    s.interruptedEligibility = nil
    s.animationFrames = [[501, 502, 503]]
    s.failures[503] = .cannotComplete
    s.appliedBeforeTimeout = [503]
    restoreManaged()
    check("W-Q14 already visible before polling, no extended restore read budget",
          s.animationPolls == 1 && s.shortReads == [503] && s.animationReadbacks.isEmpty && s.focus == [503])

    for recovered in [true, false] {
        reset()
        s.windows = [501, 502, 503]
        s.minimized = Set(s.windows)
        s.animationFrames = [[503], [503, 502]]
        restore(prefetched: s.windows.map(handle), shouldContinue: {
            if s.calls.count == 2 { s.missing = recovered && s.animationPolls >= 2 ? [] : [501] }
            return true
        })
        if recovered {
            check("W-Q15 ordinary restore waits for the original window number to return",
                  s.animationPolls == 2 && s.calls == ["res(503)", "res(502)", "res(501)"] && s.focus == [501])
        } else {
            check("W-Q16 ordinary restore skips an unidentifiable remaining window",
                  s.animationPolls == 2 && s.calls == ["res(503)", "res(502)"] && s.focus == [502])
        }
    }

    prepareInterruptedRead(restoring: false)
    s.interruptedEligibility = nil
    s.animationFrames = [[501, 503]]
    s.failures[503] = .cannotComplete
    s.appliedBeforeTimeout = [503]
    let stalled = minimizeManaged()
    check("W-Q17 stalled multi-window animation limits snapshots and still checks the write via AX",
          (1...5).contains(s.animationPolls) && s.shortReads == [503] && s.animationReadbacks.isEmpty
              && s.calls == ["min(502)", "min(501)", "timeout(503)"]
              && stalled?.minimizedAXWindows.map(id) == [503, 501, 502], "snapshots=\(s.animationPolls)")

    prepareInterruptedRead(restoring: true)
    s.interruptedEligibility = nil
    s.animationFrames = [[502], [501, 502], [501, 502, 503]]
    s.failures[503] = .cannotComplete
    restoreManaged { s.animationPolls < 2 }
    check("W-Q18 cancel while a batch winds down, no extra readback, snapshot or focus",
          s.animationPolls == 2 && s.shortReads.isEmpty && s.animationReadbacks.isEmpty
              && s.calls == ["res(502)", "res(501)", "failed(503)"] && s.focus.isEmpty
              && registry.recordedWindowIDs(for: pid, in: [5]) == [503])
}
animationDone.wait()

// Two distinct animation runs can block the same batch. Never reissue the timed-out writes.
func prepareSeparatedTimeouts() {
    reset()
    s.windows = [501, 502, 503, 504, 505]
    s.focused = 501
    for window in s.windows { s.spaces[window] = [5] }
    s.failures = [504: .cannotComplete, 501: .cannotComplete]
    s.appliedBeforeTimeout = [504, 501]
}
prepareSeparatedTimeouts()
let separatedMinimize = minimizeManaged()
check("W-R01 two acknowledged groups in one minimize batch preserve the front window",
      s.calls == ["min(505)", "timeout(504)", "min(503)", "min(502)", "timeout(501)"]
          && s.shortReads == [504, 501] && separatedMinimize?.minimizedAXWindows.map(id) == s.windows)
s.shortReads = []
let separatedRestore = restoreManaged()
check("W-R02 two acknowledged groups in one restore batch preserve ordering and focus",
      s.calls == ["res(505)", "timeout(504)", "res(503)", "res(502)", "timeout(501)"]
          && s.shortReads == [504, 501] && separatedRestore.expectedFrontWindow.map(id) == 501
          && s.focus == [501] && !registry.hasManagedWindows(pid: pid))
prepareSeparatedTimeouts()
s.failShortReads = true
let uncertainWrites = minimizeManaged()
check("W-R03 unconfirmed first write disables further verification in this batch",
      s.shortReads == [504] && uncertainWrites?.minimizedAXWindows.map(id) == [502, 503, 505] && !s.hidden)

// A real 20-window batch lost the last AX reply and its short readback. The next
// scan can confirm what actually minimized, even when AX returns a different order.
func prepareLostReply(_ target: UInt32 = 501, applied: Bool = true) {
    reset()
    s.windows = Array(501...520)
    s.focused = 501
    for window in s.windows { s.spaces[window] = [5] }
    s.failures[target] = .cannotComplete
    s.appliedBeforeTimeout = applied ? [target] : []
    s.failShortReads = true
    minimize()
    s.failures = [:]
    s.failShortReads = false
}
prepareLostReply()
check("W-U01 lost reply does not count as success, space evidence or managed ownership",
      s.shortReads == [501] && s.calls.count == 20 && s.calls.last == "timeout(501)"
          && registry.recordedWindowIDs(for: pid, in: [5]) == Array(s.windows.dropFirst())
          && registry.recordedSpaceID(for: pid, windowID: 501) == nil && !registry.hasManagedWindows(pid: pid))
let originalOrder = s.windows.reversed().map { "res(\($0))" }
s.windows.reverse()
let recoveredFront = restore()
check("W-U02 recover the original front once all 20 minimized windows are visible to AX",
      s.calls == originalOrder && s.focus == [501] && recoveredFront.expectedFrontWindow.map(id) == 501)
prepareLostReply(511)
s.calls = []
restore()
check("W-U03 a missing reply in the middle of a batch preserves both neighbors",
      s.calls == originalOrder && s.focus == [501])
prepareLostReply(applied: false)
s.calls = []
restore()
check("W-U04 a failed write cannot insert a visible window into the next restore",
      s.calls == Array(originalOrder.dropLast()) && s.focus == [502])
prepareLostReply()
s.calls = []
s.windowIDs[501] = 701
s.spaces[701] = [5]
restore(false)
check("W-U05 a reused AX element with a new window number cannot take focus",
      s.calls == ["res(502)"] && s.focus == [502])
prepareLostReply()
s.calls = []
s.active = [5, 8]
s.spaces[501] = [8]
restore(false)
check("W-U06 moving to the other display invalidates the uncertain window's original rank",
      s.calls == ["res(502)"] && s.focus == [502])

// The active desktop may remain unchanged while a single window moves.
reset()
s.windows = [501, 801]
s.focused = 501
minimize()
s.calls = []
s.spaces[501] = [8]
s.missing = [501]
let lostFirst = restore()
check("W-S01 stale desktop history alone cannot authorize an unidentified first window",
      s.calls.isEmpty && s.focus.isEmpty && !lostFirst.restoredAny && !lostFirst.shouldReplayClick)
reset()
s.focused = 501
minimize()
s.calls = []
s.spaces[503] = [8]
s.missing = [503]
restore()
check("W-S02 skip the unconfirmed first member and restore its valid peers",
      s.calls == ["res(502)", "res(501)"] && s.focus == [501] && s.minimized == [503])
reset()
s.focused = 501
minimize()
s.calls = []
restore(shouldContinue: {
    if !s.calls.isEmpty { s.spaces[501] = [8] }
    return true
})
check("W-S03 ordinary restore skips a front window moved mid-batch",
      s.calls == ["res(503)", "res(502)"] && s.focus == [502] && s.minimized == [501])
reset()
s.focused = 501
let movedDuringMinimize = flipper.flipWithReceipt(
    pid: pid, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true, currentSpaceOnly: true,
    prefetchedMinimize: nil, shouldContinue: {
        if !s.calls.isEmpty { s.spaces[501] = [8] }
        return true
    })
check("W-S04 ordinary minimize skips a member moved mid-batch without hiding",
      s.calls == ["min(503)", "min(502)"] && movedDuringMinimize?.minimizedAXWindows.map(id) == [502, 503] && !s.hidden)
reset()
s.windows = [501, 801]
s.focused = 501
minimize()
s.calls = []
s.unavailableIDReads[501] = 2
restore()
check("W-S05 first window ID recovers after discovery, restore once on the original space",
      s.calls == ["res(501)"] && s.focus == [501] && s.minimized.isEmpty)
reset()
s.windows = [801, 802]
s.minimized = [801, 802]
let currentOther = flipper.prefetchOtherSpaceMRUMinimizedWindows(pid: pid, shouldContinue: { true })
_ = flipper.restoreOtherSpaceMRUMinimizedWindows(pid: pid, prefetched: currentOther, shouldContinue: {
    if !s.calls.isEmpty { s.spaces[801] = [9] }
    return true
})
check("W-S06 other-space restore never follows a member moved out of the selected group",
      s.calls == ["res(802)"] && s.minimized == [801] && s.focus.isEmpty)

// Cancellation can arrive during any single synchronous AX request.
for limit in 1...2 {
    reset()
    s.windowListTimeout = true
    let stale = flipper.prefetchMinimizableWindows(
        pid: pid, scope: .allWindows, currentSpaceOnly: true, shouldContinue: { s.reads.count < limit })
    check("W-T01 cancelled list fallback stops at read \(limit)", stale == nil &&
          s.reads == Array(["AXWindows", "AXFocusedWindow"].prefix(limit)) && s.calls.isEmpty, "\(s.reads)")
}
reset()
let cancelledFront = flipper.prefetchMinimizableWindows(
    pid: pid, scope: .frontWindowOnly, currentSpaceOnly: true, shouldContinue: { s.reads.isEmpty })
check("W-T02 cancelled focused-window lookup skips eligibility", cancelledFront == nil &&
      s.reads == ["AXFocusedWindow"], "\(s.reads)")
reset()
s.focused = 999
let cancelledOrder = flipper.prefetchMinimizableWindows(
    pid: pid, scope: .allWindows, currentSpaceOnly: true, shouldContinue: { !s.reads.contains("AXFocusedWindow") })
check("W-T03 cancelled window ordering skips main-window query", cancelledOrder == nil &&
      s.reads.last == "AXFocusedWindow", "\(s.reads)")
reset()
s.batchUnsupported = true
let cancelledBatch = flipper.prefetchMinimizableWindows(
    pid: pid, scope: .allWindows, currentSpaceOnly: true, shouldContinue: { !s.reads.contains("AXFullScreen") })
check("W-T04 cancelled individual fallback stops before the next attribute", cancelledBatch == nil &&
      s.reads == ["AXWindows", "batch", "AXFullScreen"], "\(s.reads)")
reset()
s.batchUnsupported = true
minimize()
check("W-T05 active individual fallback still minimizes in order", s.calls == ["min(502)", "min(501)", "min(503)"])
reset()
s.minimized = [501]
let cancelledRestore = flipper.prefetchMinimizedWindowsForRestore(
    pid: pid, currentSpaceOnly: true, shouldContinue: { s.reads.count < 2 })
check("W-T06 cancelled minimized query skips role and cannot imply empty", cancelledRestore == nil &&
      s.reads == ["AXWindows", "AXMinimized"], "\(s.reads)")
reset()
s.windows = []
let cancelledEmpty = flipper.prefetchMinimizedWindowsForRestore(
    pid: pid, currentSpaceOnly: true, shouldContinue: { s.reads.isEmpty })
check("W-T07 cancelled empty list cannot imply native replay", cancelledEmpty == nil && s.reads == ["AXWindows"])
reset()
s.windows = [801]
s.minimized = [801]
let cancelledOther = flipper.prefetchOtherSpaceMRUMinimizedWindows(
    pid: pid, shouldContinue: { s.reads.count < 2 })
check("W-T08 cancelled other-space result is discarded", cancelledOther == nil && s.reads == ["AXWindows", "batch"])
reset()
_ = minimizeManaged()
s.reads = []
s.calls = []
let cancelledManaged = flipper.restoreManagedWindows(pid: pid, shouldContinue: { s.reads.count < 2 })
check("W-T09 cancelled managed discovery skips focused control", !cancelledManaged.restoredAny &&
      s.calls.isEmpty && s.reads == ["AXWindows", "AXFocusedWindow"], "\(s.reads)")
finish()
