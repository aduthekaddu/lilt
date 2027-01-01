.PHONY: build test check app release run probe fixtures clean

build:
	swift build

test:
	swift test

# All tests, then a release build of every product. What CI runs is in docs/testing.md.
check: test
	swift build -c release

app:
	scripts/build-app.sh release

# The app as it goes into a release. Stops when it is not signed with the release certificate (see scripts/check-release.sh).
release: app
	scripts/check-release.sh build/Lilt.app

run: app
	open build/Lilt.app

probe:
	cd tools/probe && swift build -c release

# Tools for driving and measuring the island: the screen probe and two fixture apps.
fixtures: probe
	tools/fixtures/build-testplayer.sh
	tools/fixtures/build-fullscreen-fixture.sh
	tools/fixtures/build-drag-source.sh

clean:
	rm -rf .build build tools/probe/.build
