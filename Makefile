.PHONY: build test check app run probe testplayer clean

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

testplayer:
	tools/fixtures/build-testplayer.sh

clean:
	rm -rf .build build tools/probe/.build
