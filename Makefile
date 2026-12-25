# net-monitor local gate.
#   make test     Swift package tests (NetMonCore, NetMonServices); no network needed
#   make project  regenerate NetMonitor.xcodeproj from project.yml
#   make build    build the app without code signing
#   make replay   run the app with the invented sample network
#   make lint     SwiftFormat (check only) and SwiftLint
#   make check    test + build + lint

.PHONY: test project build replay lint check

test:
	swift test

project:
	xcodegen generate

build:
	xcodebuild -project NetMonitor.xcodeproj -scheme NetMonitor -configuration Release -destination 'platform=macOS' -derivedDataPath build/unsigned CODE_SIGNING_ALLOWED=NO build

replay:
	swift run NetMonApp --replay

lint:
	swiftformat --lint .
	swiftlint lint --strict

check: test build lint
