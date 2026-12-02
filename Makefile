APP        := build/Jarvis Control.app
INSTALLED  := /Applications/Jarvis Control.app
BUNDLE_ID  := com.jarvis.control
CERT_NAME  := Jarvis Local Signing
# Use the stable local certificate if it exists (keeps macOS permissions across
# rebuilds); otherwise fall back to ad-hoc signing.
SIGN_ID    := $(shell security find-certificate -c "$(CERT_NAME)" >/dev/null 2>&1 && echo "$(CERT_NAME)" || echo "-")

VOICE_MODEL := vendor/models/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx

# Voice-ID library: comes with the engine (jarvis-dictate) as the SwiftPM binary target
# SherpaOnnx, an XCFramework that SwiftPM downloads from jarvis-dictate's GitHub release.
# SwiftPM links only the sherpa-onnx C API dylib; the app also needs the onnxruntime dylib
# that one loads, so both are copied from the downloaded XCFramework.
# (Never set JARVIS_LOCAL_SHERPA here: that is only for building jarvis-dictate itself.)
SHERPA_LIBS := .build/artifacts/jarvis-dictate/SherpaOnnx/SherpaOnnx.xcframework/macos-arm64

.PHONY: build app test run install uninstall cert clean voiceid icon dmg

build: app

# One-time download of the voice-ID model ("only my voice"). The library comes from SwiftPM.
voiceid:
	@test -f $(VOICE_MODEL) || ./scripts/fetch-voiceid.sh

app: voiceid
	swift build -c release --product JarvisControl
	cargo build --release -q --manifest-path core/Cargo.toml -p jarvis-commands --bin jarvis-route
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources" "$(APP)/Contents/Frameworks"
	cp .build/release/JarvisControl "$(APP)/Contents/MacOS/JarvisControl"
	cp core/target/release/jarvis-route "$(APP)/Contents/MacOS/jarvis-route"
	cp Resources/Info.plist "$(APP)/Contents/Info.plist"
	cp $(VOICE_MODEL) "$(APP)/Contents/Resources/voiceid.onnx"
	cp Resources/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	cp Resources/LogoLoop.webp "$(APP)/Contents/Resources/LogoLoop.webp"
	cp $(SHERPA_LIBS)/libsherpa-onnx-c-api.dylib $(SHERPA_LIBS)/libonnxruntime.dylib "$(APP)/Contents/Frameworks/"
	codesign --force --sign "$(SIGN_ID)" "$(APP)/Contents/Frameworks/"*.dylib
	codesign --force --sign "$(SIGN_ID)" "$(APP)/Contents/MacOS/jarvis-route"
	codesign --force --sign "$(SIGN_ID)" --identifier $(BUNDLE_ID) "$(APP)"
	@echo "Built $(APP) (signed with: $(SIGN_ID))"

# Rebuild the app + website icons from the Violet logo video (make icon VIDEO=path.mp4).
icon:
	python3 scripts/make-icon-from-video.py "$(or $(VIDEO),$(HOME)/Desktop/Jarvis Logo/Jarvis Logo Violet.mp4)"

# Release installer: build/JarvisControl.dmg (app + Applications shortcut + install notes).
dmg: app
	rm -rf build/dmg build/JarvisControl.dmg
	mkdir -p build/dmg
	cp -R "$(APP)" build/dmg/
	ln -s /Applications build/dmg/Applications
	cp "Resources/dmg/How to open Jarvis.txt" "build/dmg/How to open Jarvis Control.txt"
	hdiutil create -volname "Jarvis Control" -srcfolder build/dmg -ov -format UDZO build/JarvisControl.dmg
	@shasum -a 256 build/JarvisControl.dmg

test:
	swift run JarvisControlChecks
	cargo test --manifest-path core/Cargo.toml

run: app
	-pkill -x JarvisControl
	open "$(APP)"

install: app
	-pkill -x JarvisControl
	rm -rf "$(INSTALLED)"
	cp -R "$(APP)" "$(INSTALLED)"
	open "$(INSTALLED)"
	@echo "Installed to $(INSTALLED)"

uninstall:
	-pkill -x JarvisControl
	rm -rf "$(INSTALLED)"
	tccutil reset All $(BUNDLE_ID) || true

cert:
	./scripts/make-cert.sh "$(CERT_NAME)"

clean:
	rm -rf .build build
