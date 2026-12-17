.PHONY: all far phone mac site run online test clean

# The Mac app carries the phone app, so that comes first.
all: far phone mac

# The bridge to other networks, for both. Needs Rust and the Android NDK.
far:
	./far/build.sh phone mac

phone:
	cd android && ./gradlew -q assembleRelease

mac:
	./mac/scripts/build-app.sh

# Puts the phone app on the website, where the code on a computer's screen leads.
site: phone
	cp android/app/build/outputs/apk/release/app-release.apk docs/app/shoooot.apk

run: all
	open dist/Shoooot.app

# Makes it work away from your Wi-Fi. Needs a free Cloudflare account; opens a browser to sign in.
online: phone
	./relay/deploy.sh
	$(MAKE) mac
	pkill -x Shoooot || true
	sleep 1
	open dist/Shoooot.app

test:
	cd android && ./gradlew -q testDebugUnitTest
	./mac/scripts/test.sh
	cd relay && npm test
	node --test --disable-warning=MODULE_TYPELESS_PACKAGE_JSON protocol/*.test.mjs

clean:
	rm -rf dist far/target mac/.build mac/Far android/app/build android/app/src/main/jniLibs
