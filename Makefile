.PHONY: all phone mac run online test clean

# The Mac app carries the phone app, so that comes first.
all: phone mac

phone:
	cd android && ./gradlew -q assembleRelease

mac:
	./mac/scripts/build-app.sh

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
	rm -rf dist mac/.build android/app/build
