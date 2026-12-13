#!/bin/sh
# Compiles TaskStore.swift with the round-trip test (asserts on, -Onone) and runs it.
set -e
cd "$(dirname "$0")/.."
out=$(mktemp -d)
mkdir "$out/src" && cp scripts/test-taskstore.swift "$out/src/test.swift" && cp intervalwidget/TaskStore.swift "$out/src/"
swiftc -parse-as-library -Onone -module-name intervalwidget "$out/src/test.swift" "$out/src/TaskStore.swift" -o "$out/t" 2>&1
"$out/t"
