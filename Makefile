# Tests build into their own folder: Xcode's compiler and the Command Line Tools' one cannot
# share build products. Tests need XCTest, which ships with Xcode, not the Command Line Tools. If xcode-select points at
# the Command Line Tools, this uses the Xcode in /Applications for the test run only.
XCODE_DEV := /Applications/Xcode.app/Contents/Developer

.PHONY: build test app run demo clean install release

build:
	swift build

test:
	DEVELOPER_DIR=$(XCODE_DEV) swift test --build-path .build-test

app:
	./scripts/bundle.sh

run: app
	open build/Flurry.app

# Simulated typing in a throwaway database, rendered to PNGs. Never touches real data.
demo: build
	rm -rf build/demo && mkdir -p build/demo
	.build/debug/flurry-dev simulate build/demo/demo.sqlite 24
	.build/debug/flurry-dev render build/demo/demo.sqlite build/demo/screens
	FLURRY_DB=build/demo/demo.sqlite .build/debug/flurry week

# Build, copy to /Applications and run setup: the whole install in one command.
install:
	./scripts/install.sh

# A zip of the app plus its checksum, as a release publishes them (build/release).
# Built apart from build/Flurry.app and ad-hoc signed: a signature made with this Mac's own
# local identity would not verify on anyone else's.
release:
	FLURRY_APP_DIR=build/release FLURRY_SIGN_IDENTITY=- ./scripts/bundle.sh
	cd build/release && rm -f Flurry.zip && ditto -c -k --keepParent Flurry.app Flurry.zip && shasum -a 256 Flurry.zip | tee Flurry.zip.sha256
	# The website serves the installer and the release itself (server/public/install.sh and
	# download/), so an install needs no host but Flurry's own. Deploying the site publishes them.
	mkdir -p server/public/download
	cp build/release/Flurry.zip build/release/Flurry.zip.sha256 server/public/download/
	cp scripts/get-flurry.sh server/public/install.sh

clean:
	rm -rf .build .build-test build
