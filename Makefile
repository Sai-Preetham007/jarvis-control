APP        := build/Jarvis.app
BUNDLE_ID  := com.jarvis.dictation
CERT_NAME  := Jarvis Local Signing
# Use the stable local certificate if it exists (keeps macOS permissions across
# rebuilds); otherwise fall back to ad-hoc signing.
SIGN_ID    := $(shell security find-certificate -c "$(CERT_NAME)" >/dev/null 2>&1 && echo "$(CERT_NAME)" || echo "-")

VOICE_MODEL := vendor/models/3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx

.PHONY: build app app-control dmg-control install-control run-control uninstall-control test run install uninstall cert clean voiceid icon dmg

build: app

# One-time download of the on-device voice-ID library + model ("only my voice").
voiceid:
	@test -f $(VOICE_MODEL) -a -f vendor/sherpa/lib/libsherpa-onnx-c-api.dylib || ./scripts/fetch-voiceid.sh

app: voiceid
	swift build -c release --product Jarvis
	cargo build --release -q --manifest-path core/Cargo.toml -p jarvis-core --bin jarvis-route
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources $(APP)/Contents/Frameworks
	cp .build/release/Jarvis $(APP)/Contents/MacOS/Jarvis
	cp core/target/release/jarvis-route $(APP)/Contents/MacOS/jarvis-route
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp $(VOICE_MODEL) $(APP)/Contents/Resources/voiceid.onnx
	cp Resources/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	cp Resources/LogoLoop.webp $(APP)/Contents/Resources/LogoLoop.webp
	cp vendor/sherpa/lib/libsherpa-onnx-c-api.dylib vendor/sherpa/lib/libonnxruntime.dylib $(APP)/Contents/Frameworks/
	codesign --force --sign "$(SIGN_ID)" $(APP)/Contents/Frameworks/*.dylib
	codesign --force --sign "$(SIGN_ID)" $(APP)/Contents/MacOS/jarvis-route
	codesign --force --sign "$(SIGN_ID)" --identifier $(BUNDLE_ID) $(APP)
	@echo "Built $(APP) (signed with: $(SIGN_ID))"

# ---- Jarvis Control: the system-control app, installed next to (never over) Jarvis ----
# Same sources, but its own name, bundle ID (own permissions + settings), executable and
# support folder, so the voice-typing Jarvis is never touched.
CONTROL_APP := build/Jarvis Control.app
CONTROL_ID  := com.jarvis.control
CONTROL_VERSION := 1.0.0

app-control: app
	rm -rf "$(CONTROL_APP)"
	cp -R $(APP) "$(CONTROL_APP)"
	mv "$(CONTROL_APP)/Contents/MacOS/Jarvis" "$(CONTROL_APP)/Contents/MacOS/JarvisControl"
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $(CONTROL_ID)" \
		-c "Set :CFBundleName Jarvis Control" -c "Set :CFBundleDisplayName Jarvis Control" \
		-c "Set :CFBundleExecutable JarvisControl" \
		-c "Set :CFBundleShortVersionString $(CONTROL_VERSION)" -c "Set :CFBundleVersion 1" \
		"$(CONTROL_APP)/Contents/Info.plist"
	codesign --force --sign "$(SIGN_ID)" "$(CONTROL_APP)/Contents/Frameworks/"*.dylib
	codesign --force --sign "$(SIGN_ID)" "$(CONTROL_APP)/Contents/MacOS/jarvis-route"
	codesign --force --sign "$(SIGN_ID)" --identifier $(CONTROL_ID) "$(CONTROL_APP)"
	@echo "Built $(CONTROL_APP) (signed with: $(SIGN_ID))"

install-control: app-control
	-pkill -x JarvisControl
	rm -rf "/Applications/Jarvis Control.app"
	cp -R "$(CONTROL_APP)" "/Applications/Jarvis Control.app"
	open "/Applications/Jarvis Control.app"
	@echo "Installed to /Applications/Jarvis Control.app"

# Release installer: build/JarvisControl.dmg
dmg-control: app-control
	rm -rf build/dmg-control build/JarvisControl.dmg
	mkdir -p build/dmg-control
	cp -R "$(CONTROL_APP)" build/dmg-control/
	ln -s /Applications build/dmg-control/Applications
	cp "Resources/dmg/How to open Jarvis.txt" "build/dmg-control/How to open Jarvis Control.txt"
	hdiutil create -volname "Jarvis Control" -srcfolder build/dmg-control -ov -format UDZO build/JarvisControl.dmg
	@shasum -a 256 build/JarvisControl.dmg

run-control: app-control
	-pkill -x JarvisControl
	open "$(CONTROL_APP)"

uninstall-control:
	-pkill -x JarvisControl
	rm -rf "/Applications/Jarvis Control.app"
	tccutil reset All $(CONTROL_ID) || true

# Rebuild the app + website icons from the Violet logo video (make icon VIDEO=path.mp4).
icon:
	python3 scripts/make-icon-from-video.py "$(or $(VIDEO),$(HOME)/Desktop/Jarvis Logo/Jarvis Logo Violet.mp4)"

# Release installer: build/Jarvis.dmg (app + Applications shortcut + install notes).
dmg: app
	rm -rf build/dmg build/Jarvis.dmg
	mkdir -p build/dmg
	cp -R $(APP) build/dmg/
	ln -s /Applications build/dmg/Applications
	cp "Resources/dmg/How to open Jarvis.txt" build/dmg/
	hdiutil create -volname Jarvis -srcfolder build/dmg -ov -format UDZO build/Jarvis.dmg
	@shasum -a 256 build/Jarvis.dmg

test:
	swift run JarvisControlChecks

run: app
	-pkill -x Jarvis
	open $(APP)

install: app
	-pkill -x Jarvis
	rm -rf /Applications/Jarvis.app
	cp -R $(APP) /Applications/Jarvis.app
	open /Applications/Jarvis.app
	@echo "Installed to /Applications/Jarvis.app"

uninstall:
	-pkill -x Jarvis
	rm -rf /Applications/Jarvis.app
	tccutil reset All $(BUNDLE_ID) || true

cert:
	./scripts/make-cert.sh "$(CERT_NAME)"

clean:
	rm -rf .build build
