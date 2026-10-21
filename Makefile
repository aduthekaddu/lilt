.PHONY: build test check app run probe fixtures clean

build:
	swift build

test:
	swift test

# What CI runs: the unit tests, then a release build of every product.
check: test
	swift build -c release

app:
	scripts/build-app.sh release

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
