#!/bin/bash
# Invoke the real event callbacks against a private off-screen AppKit child.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src="$here/../../Sources/DockFlipCore"
work=$(mktemp -d "${TMPDIR:-/tmp}/DockFlipNative.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
cp "$src"/*.swift .
swiftc "$here/Fixture.swift" -o Fixture

# Block global event capture and posting, application activation, and native
# focus changes. Replace the frontmost-app query with our nonactivating child.
sed -e '/^    private func installTaps(/,/^    }$/c\
    private func installTaps(on runLoop: CFRunLoop) -> Bool { fatalError("no live taps") }
' -e 's/event\.post(tap: tapLoc)/_ = tapLoc; Fixture.block()/' \
    -e 's/event\.tapPostEvent(proxy)/_ = proxy; Fixture.block()/' \
    -e 's/NSWorkspace\.shared\.frontmostApplication/Fixture.app/g' \
    "$src/DockEventTapService.swift" > DockEventTapService.swift
cat >> DockEventTapService.swift <<'SWIFT'

extension DockEventTapService {
    func inject(_ type: CGEventType) -> Bool {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)!
        event.flags = []
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        return handlePrimaryMouseEvent(type: type, event: event) == nil
    }
    func drain() {
        actionQueue.sync {}
    }
}
SWIFT

sed -e 's/NSWorkspace\.shared\.frontmostApplication/Fixture.app/g' \
    -e 's/AXUIElementSetAttributeValue(/Fixture.setAttribute(/g' \
    -e 's/AXUIElementPerformAction(/Fixture.refuseAction(/g' \
    -e '/let limit = min(deadline, start + readBudget)/a\
        defer { Fixture.recordReadback(id: id, start: start) }
' \
    -e '/if status == .uncertain, awaitProgress() {/i\
                if status == .uncertain { Fixture.requests.append("uncertain") }
' \
    -e '/deadline = min(hardDeadline, deadline + (now - start))/a\
                    Fixture.requests.append("animationWait=" + String((now - start) / 1_000_000) + "ms")
' \
    -e 's/if app.hide() {/Fixture.block(); if false {/' \
    -e 's/nsApp.hide(nil)/Fixture.block()/' \
    -e 's/nsApp.activate(ignoringOtherApps: true)/Fixture.block()/' \
    "$src/WindowActionController.swift" > WindowActionController.swift

sed '/^    public func focusWindowOnCurrentSpace(/,$d' "$src/SpaceWindowResolver.swift" > SpaceWindowResolver.swift
cat >> SpaceWindowResolver.swift <<'SWIFT'
    public func focusWindowOnCurrentSpace(
        pid: pid_t, window: AXUIElement, windowID: CGWindowID?, raiseWindow: Bool
    ) -> Bool {
        Fixture.recordFocus(pid: pid, window: window)
        return true
    }
}
SWIFT

if grep -Eq '\.(post|tapPostEvent)\(|CGEvent\.tapCreate|AXUIElement(SetAttributeValue|PerformAction)\(|\.activate\(|\.hide\(' ./*.swift; then
    echo "Check adapters before testing. A system operation is no longer isolated." >&2
    exit 2
fi
grep 'let timeoutReadbackBudgetNs:' WindowActionController.swift || true
swiftc ./*.swift "$here/main.swift" -o Probe
run_case() {
    local result=0
    ./Probe "$@" || result=$?
    if [[ $result -eq 77 ]]; then exit 77; fi
    return "$result"
}
if [[ "${1:-}" == "--cycles" ]]; then
    failed=0
    run_case 1 0 slow-reply || failed=1
    run_case 1 0 busy || failed=1
    for count in 1 3 10; do
        run_case "$count" 0 idle || failed=1
        run_case "$count" 0 cycling || failed=1
        run_case "$count" 340 cycling || failed=1
    done
    exit "$failed"
elif [[ "${1:-}" == "--stress" ]]; then
    failed=0
    for round in 1 2 3; do
        echo "# Round $round"
        run_case 10 340 managed || failed=1
        run_case 20 0 || failed=1
    done
    exit "$failed"
elif [[ "$#" -gt 0 ]]; then
    ./Probe "$@"
else
    failed=0
    for count in 1 3 10; do
        for delay in 0 340 595; do
            run_case "$count" "$delay" || failed=1
        done
    done
    run_case 3 0 managed-all || failed=1
    run_case 3 0 managed || failed=1
    run_case 3 340 managed || failed=1
    run_case 10 340 managed || failed=1
    run_case 3 0 managed-retake || failed=1
    run_case 20 0 || failed=1
    run_case 20 595 || failed=1
    exit "$failed"
fi
