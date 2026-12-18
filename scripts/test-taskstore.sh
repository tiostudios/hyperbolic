#!/bin/sh
set -e
cd "$(dirname "$0")/.."
out=$(mktemp -d)
mkdir "$out/src" && cp scripts/test-taskstore.swift "$out/src/test.swift" && cp intervalwidget/TaskStore.swift intervalwidget/SyncClient.swift intervalwidget/LiveChannel.swift intervalwidget/IntervalTimerManager.swift intervalwidget/DayLayout.swift "$out/src/"
swiftc -parse-as-library -Onone -module-name intervalwidget -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  "$out/src"/*.swift -o "$out/t" 2>&1
for mode in roundtrip migrate migrate3 migrate4 migrate5 migrate6 migrate7 overtime backlog sync runs crossmac unstart requeue live; do "$out/t" $mode; done
dl=$(mktemp -d)
swiftc -parse-as-library -Onone -module-name daylayout scripts/test-daylayout.swift intervalwidget/DayLayout.swift -o "$dl/t" 2>&1
"$dl/t"
sc=$(mktemp -d)
swiftc -parse-as-library -Onone -module-name screenchoice scripts/test-screenchoice.swift intervalwidget/Notch/ScreenChoice.swift -o "$sc/t" 2>&1
"$sc/t"
fs=$(mktemp -d)
swiftc -parse-as-library -Onone -module-name fullscreen scripts/test-fullscreen.swift intervalwidget/Notch/FullScreenDetector.swift -o "$fs/t" 2>&1
"$fs/t"
