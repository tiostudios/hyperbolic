#!/bin/sh
# Compiles TaskStore.swift + SyncClient.swift with the tests (asserts on, -Onone) and runs each mode.
set -e
cd "$(dirname "$0")/.."
out=$(mktemp -d)
mkdir "$out/src" && cp scripts/test-taskstore.swift "$out/src/test.swift" && cp intervalwidget/TaskStore.swift intervalwidget/SyncClient.swift "$out/src/"
swiftc -parse-as-library -Onone -module-name intervalwidget "$out/src/test.swift" "$out/src/TaskStore.swift" "$out/src/SyncClient.swift" -o "$out/t" 2>&1
"$out/t"; "$out/t" migrate; "$out/t" sync
