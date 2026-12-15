#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_bin="$(mktemp -t niuma-workday-tests.XXXXXX)"
trap 'rm "$test_bin"' EXIT
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 \
  -o "$test_bin" Sources/AppStore.swift Sources/PunchLedger.swift Sources/WorkExpense.swift Sources/Payroll.swift Sources/WorkdayCalendar.swift Sources/Format.swift \
  Sources/PrivacyPassword.swift Tests/WorkdayCalendarTests.swift
TZ=Asia/Shanghai "$test_bin"
