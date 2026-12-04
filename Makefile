## ql-all — an all-in-one Quick Look suite (preview + thumbnail) for macOS 26.
## Ad-hoc signed, installed locally. See docs/06-ARCHITECTURE-PLAN.md.

SHELL       := /bin/bash
PROJECT     := QLAll
XCODEPROJ   := $(PROJECT).xcodeproj
SCHEME      := $(PROJECT)
CONFIG      := Release
BUILD_DIR   := build
ARCHIVE     := $(BUILD_DIR)/$(PROJECT).xcarchive
APP_IN_ARCH := $(ARCHIVE)/Products/Applications/$(PROJECT).app
INSTALL_DIR := /Applications
INSTALLED   := $(INSTALL_DIR)/$(PROJECT).app
# App/Info.plist only holds $(MARKETING_VERSION), so read the real value from the xcconfig.
VERSION     := $(shell awk -F'= *' '/^MARKETING_VERSION/ {print $$2; exit}' Config.xcconfig 2>/dev/null)

LSREGISTER  := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

## No SKIP_INSTALL=NO here: a command-line setting applies to every target,
## so it overrode the frameworks' and appexes' SKIP_INSTALL=YES and put them
## into the archive as top-level products. The app already defaults to NO.
SIGN_ARGS := CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=""

## Other apps' Quick Look extensions that claim the same types as ours.
## Disabled (not uninstalled) by `make enable`, so which preview wins is not
## left to chance. Transmission's claims org.bittorrent.torrent.
COMPETING_EXTENSIONS := org.m0k.transmission.QuickLookExtension

.DEFAULT_GOAL := help
.PHONY: help bootstrap generate resolve test bench build dist install uninstall reload status logs enable disable clean distclean preview finder-test icon

help: ## Show this help
	@echo "ql-all $(VERSION)"
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	  | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

icon: ## Regenerate App/Assets.xcassets/AppIcon.appiconset (docs/08 §9.11)
	swift Scripts/generate-icon.swift

## Package.resolved is the only record of what the `from:` ranges in
## project.yml actually resolved to, but Xcode keeps it inside the generated
## (gitignored) .xcodeproj. So it is mirrored at the repo root: `generate`
## seeds the project with the committed copy, `build` refuses to deviate
## from it, and `resolve` writes back a fresh resolution. Commit the root copy.
RESOLVED_IN_PROJ := $(XCODEPROJ)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved

## FFmpeg is built from source once per machine (~5 min, arm64, video-only):
## Scripts/build-ffmpeg.sh -> Vendor/FFmpeg/{include,lib}, both gitignored.
## Prereqs: brew install nasm meson ninja pkg-config
FFMPEG_LIBS := Vendor/FFmpeg/lib
## The versions and build revision build-ffmpeg.sh pins; bootstrap rebuilds
## when the stamp the last build left behind names different ones.
FFMPEG_WANT := $(shell awk -F'"' '/^FFMPEG_VERSION=/ {f=$$2} /^DAV1D_VERSION=/ {d=$$2} /^BUILD_REVISION=/ {r=$$2} END {print "ffmpeg-" f " dav1d-" d " r" r}' Scripts/build-ffmpeg.sh)

bootstrap: ## Build the project's FFmpeg (once per machine, again after a version or flag change)
	@if [ -f "$(FFMPEG_LIBS)/libavcodec.a" ] && [ "$$(cat "$(FFMPEG_LIBS)/VERSION" 2>/dev/null)" = "$(FFMPEG_WANT)" ]; then \
	  echo "==> FFmpeg already built ($(FFMPEG_WANT))"; else ./Scripts/build-ffmpeg.sh; fi

generate: ## Regenerate the Xcode project from project.yml
	@test -f "$(FFMPEG_LIBS)/libavcodec.a" || { echo "FFmpeg not built. Run: make bootstrap"; exit 1; }
	@command -v xcodegen >/dev/null || { echo "xcodegen missing: brew install xcodegen"; exit 1; }
	xcodegen generate --spec project.yml
	@if [ -f Package.resolved ]; then \
	  mkdir -p "$(dir $(RESOLVED_IN_PROJ))"; cp Package.resolved "$(RESOLVED_IN_PROJ)"; fi

## After changing a package in project.yml: re-resolve and record the result.
resolve: generate ## Re-resolve Swift packages and update the committed Package.resolved
	xcodebuild -resolvePackageDependencies -project "$(XCODEPROJ)" -scheme "$(SCHEME)"
	cp "$(RESOLVED_IN_PROJ)" Package.resolved

## Builds only ever use the committed Package.resolved: two builds a week
## apart must compile the same dependency code. `make resolve` changes it.
build: generate ## Build + archive (Release, ad-hoc signed)
	@rm -rf "$(ARCHIVE)"
	xcodebuild archive \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration $(CONFIG) \
	  -archivePath "$(ARCHIVE)" \
	  -destination 'generic/platform=macOS' \
	  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
	  -onlyUsePackageVersionsFromResolvedFile \
	  $(SIGN_ARGS)
	@echo ""
	@echo "==> $(APP_IN_ARCH)"
	@ls -1 "$(APP_IN_ARCH)/Contents/PlugIns" 2>/dev/null || echo "!! no PlugIns embedded"

## Only the frameworks and the test bundle are built, never the app, so the
## run registers no extensions with Launch Services.
test: generate ## Run the parser unit tests (malformed and hostile input)
	xcodebuild test \
	  -project "$(XCODEPROJ)" \
	  -scheme QLAllKitTests \
	  -destination 'platform=macOS,arch=arm64' \
	  -onlyUsePackageVersionsFromResolvedFile \
	  $(SIGN_ARGS)

## Release build with testability on, so the numbers are the optimised ones.
## `BENCH` lines are the results: group, size, median ms, best ms.
bench: generate ## Time every renderer from file to finished view (Release)
	TEST_RUNNER_QLALL_BENCH=1 xcodebuild test \
	  -project "$(XCODEPROJ)" \
	  -scheme QLAllKitTests \
	  -configuration Release \
	  -destination 'platform=macOS,arch=arm64' \
	  -only-testing:QLAllKitTests/Benchmarks \
	  -onlyUsePackageVersionsFromResolvedFile \
	  ENABLE_TESTABILITY=YES \
	  $(SIGN_ARGS) 2>&1 | grep -E '^BENCH|\.swift:[0-9]+:[0-9]+: error:|TEST (SUCC|FAIL)'

## A zip you can carry to another Apple Silicon Mac: the app plus an
## install.sh that does what `make install` does, without Xcode. Ad-hoc
## signed, so the installer strips the quarantine flag instead of relying on
## notarization. Build first: `make build dist`. `dist` consumes the
## archive, so to also install locally run `make install` before `dist`.
DIST_DIR  := $(BUILD_DIR)/dist
DIST_NAME := $(PROJECT)-$(VERSION)-arm64
dist: ## Package build output as build/dist/QLAll-<version>-arm64.zip (+ sha256)
	@test -d "$(APP_IN_ARCH)" || { echo "Nothing built. Run: make build"; exit 1; }
	@rm -rf "$(DIST_DIR)/$(DIST_NAME)" && mkdir -p "$(DIST_DIR)/$(DIST_NAME)"
	cp -R "$(APP_IN_ARCH)" "$(DIST_DIR)/$(DIST_NAME)/"
	cp Scripts/install.sh "$(DIST_DIR)/$(DIST_NAME)/install.sh"
	@cd "$(DIST_DIR)" && rm -f "$(DIST_NAME).zip" && ditto -c -k --keepParent "$(DIST_NAME)" "$(DIST_NAME).zip" \
	  && shasum -a 256 "$(DIST_NAME).zip" > "$(DIST_NAME).zip.sha256"
	@rm -rf "$(DIST_DIR)/$(DIST_NAME)"
	## Same trap as `install`: xcodebuild registered the archive's appexes
	## with Launch Services, and an LS entry pointing at a path that later
	## disappears makes ExtensionKit refuse to launch the *installed* copy
	## ("not found in LS database"). Unregister and delete the archive.
	-@for p in "$(APP_IN_ARCH)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; \
	  abs="$$(cd "$$(dirname "$$p")" && pwd)/$$(basename "$$p")"; \
	  pluginkit -r "$$abs" >/dev/null 2>&1 || true; \
	  $(LSREGISTER) -u "$$abs" >/dev/null 2>&1 || true; \
	done
	-@$(LSREGISTER) -u "$$(pwd)/$(APP_IN_ARCH)" >/dev/null 2>&1 || true
	@rm -rf "$(ARCHIVE)"
	@echo "==> $(DIST_DIR)/$(DIST_NAME).zip"; ls -lh "$(DIST_DIR)/$(DIST_NAME).zip" | awk '{print "    " $$5}'

## Install is deliberately paranoid. `xcodebuild archive` registers the app
## extensions with Launch Services from its *intermediate* build location, so
## after every build the LS database points at
##   build/QLAll.xcarchive/.../QLAllFooThumbnail.appex
## and ExtensionKit then refuses to launch the extension with
##   "Launch failed with error: Code=5 ... not found in LS database"
## even though the copy in /Applications is perfectly fine. So we must
## explicitly unregister the build paths *and* delete the archive.
## See docs/99-KNOWN-ISSUES.md, ISSUE-1 root cause B.
install: ## Install to /Applications, purge stale registrations, enable extensions
	@test -d "$(APP_IN_ARCH)" || { echo "Nothing built. Run: make build"; exit 1; }
	@echo "==> purging stale Launch Services / pluginkit registrations"
	-@for p in "$(APP_IN_ARCH)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; \
	  abs="$$(cd "$$(dirname "$$p")" && pwd)/$$(basename "$$p")"; \
	  pluginkit -r "$$abs" >/dev/null 2>&1 || true; \
	  $(LSREGISTER) -u "$$abs" >/dev/null 2>&1 || true; \
	done
	-@$(LSREGISTER) -u "$$(pwd)/$(APP_IN_ARCH)" >/dev/null 2>&1 || true
	-@$(LSREGISTER) -u "$$(pwd)/$(BUILD_DIR)" >/dev/null 2>&1 || true
	## Unregistering the directory does not reach apps nested in it: an old
	## Debug product stayed registered for weeks as a second, untrusted owner
	## of every exported type.
	-@find "$$(pwd)/$(BUILD_DIR)" -name "$(PROJECT).app" -type d -prune 2>/dev/null | while read -r app; do \
	  $(LSREGISTER) -u "$$app" >/dev/null 2>&1 || true; \
	done
	-@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; pluginkit -r "$$p" >/dev/null 2>&1 || true; \
	done
	@rm -rf "$(INSTALLED)"
	cp -R "$(APP_IN_ARCH)" "$(INSTALLED)"
	@rm -rf "$(ARCHIVE)"
	xattr -cr "$(INSTALLED)"
	-@$(LSREGISTER) -f "$(INSTALLED)" || true
	-@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; pluginkit -a "$$p" || true; \
	done
	## Right after a reboot, pluginkit's discovery daemon sometimes doesn't
	## have every appex show up in `pluginkit -m` yet on the very first pass
	## even though the -a call above returned success — a second pass, after
	## a beat, reliably makes the stragglers stick. Cheap and idempotent, so
	## just always do it rather than debugging the exact race.
	-@sleep 1
	-@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; pluginkit -a "$$p" || true; \
	done
	@$(MAKE) --no-print-directory enable
	@$(MAKE) --no-print-directory reload
	@echo "==> installed $(INSTALLED)"
	@codesign -dv "$(INSTALLED)" 2>&1 | head -3 || true

## Order matters: unregister and stop the extension processes while the
## bundle still exists, then delete it.
uninstall: ## Remove the installed app and unregister its extensions
	-@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; pluginkit -r "$$p" 2>/dev/null || true; \
	done
	-@$(LSREGISTER) -u "$(INSTALLED)" 2>/dev/null || true
	-@$(MAKE) --no-print-directory reload
	rm -rf "$(INSTALLED)"

## NOTE: the thumbnail daemon is `com.apple.quicklook.ThumbnailsAgent`, NOT
## `thumbnaild` (that name does not exist on macOS 26). It also survives
## `killall` and plain `pkill -f`; only `pkill -9` actually restarts it, and
## without a restart a UTI/plist change is simply not picked up.
## Each preview .appex is its own long-lived XPC process (see `ps aux | grep
## QLAll`), reused across previews for speed. `cp -R` over /Applications does
## NOT kill a process already running off the old (now-unlinked) binary, so
## without an explicit kill here, a process started before this install keeps
## serving the *old* code indefinitely — the change compiles and installs
## cleanly but silently never shows up. Bundle IDs stay put across rebuilds so
## we can't just diff paths; killing every dev.local.qlall.* PlugIns process by
## name is the only reliable way to force a fresh spawn on the next preview.
reload: ## Kick Launch Services + Quick Look so changes take effect
	-@qlmanage -r >/dev/null 2>&1
	-@qlmanage -r cache >/dev/null 2>&1
	-@pkill -9 -f ThumbnailsAgent 2>/dev/null
	-@pkill -9 -f QuickLookSatellite 2>/dev/null
	-@killall -q QuickLookUIService 2>/dev/null
	-@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; \
	  name="$$(basename "$$p" .appex)"; \
	  pkill -9 -f "PlugIns/$$name.appex/" 2>/dev/null; \
	done
	@echo "==> Quick Look reloaded"

## `pluginkit -p <extension point>` reports "(no matches)" on macOS 26 even for
## registered extensions, so we always query by bundle identifier instead.
status: ## Show registration state of every qlall extension
	@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; \
	  id=$$(plutil -extract CFBundleIdentifier raw -o - "$$p/Contents/Info.plist" 2>/dev/null); \
	  [ -n "$$id" ] || continue; \
	  printf '%s\n' "$$(pluginkit -mvvv -i "$$id" 2>/dev/null | head -1)"; \
	done
	@echo "  (leading '+' = enabled, '-' = disabled, blank = default)"

enable: ## Force-enable all qlall extensions
	-@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; \
	  id=$$(plutil -extract CFBundleIdentifier raw -o - "$$p/Contents/Info.plist" 2>/dev/null); \
	  [ -n "$$id" ] && pluginkit -e use -i "$$id" || true; \
	done
	-@for id in $(COMPETING_EXTENSIONS); do \
	  pluginkit -m -i "$$id" 2>/dev/null | grep -q . && pluginkit -e ignore -i "$$id" || true; \
	done

disable: ## Force-disable all qlall extensions
	-@for p in "$(INSTALLED)"/Contents/PlugIns/*.appex; do \
	  [ -d "$$p" ] || continue; \
	  id=$$(plutil -extract CFBundleIdentifier raw -o - "$$p/Contents/Info.plist" 2>/dev/null); \
	  [ -n "$$id" ] && pluginkit -e ignore -i "$$id" || true; \
	done

logs: ## Stream our own + the thumbnail agent's logs (Ctrl-C to stop)
	log stream --style compact --level debug --predicate \
	  'subsystem == "dev.local.qlall" OR process == "com.apple.quicklook.ThumbnailsAgent" OR process == "QuickLookUIService"'

preview: ## Preview a file through Quick Look:  make preview F=path/to/file
	@test -n "$(F)" || { echo "usage: make preview F=<file>"; exit 1; }
	qlmanage -p "$(F)"

## The only reliable way to exercise a thumbnail extension. `qlmanage -t` and
## QLThumbnailGenerator both bypass third-party providers and hand back the
## system renderer's output, so they cannot be used. The thumbnail cache is
## keyed on file *content*, so the test file must be unique every run.
finder-test: ## Exercise the thumbnail extension via Finder icon view: make finder-test F=<file>
	@test -n "$(F)" || { echo "usage: make finder-test F=<file>"; exit 1; }
	@test -f "$(F)" || { echo "no such file: $(F)"; exit 1; }
	@mkdir -p "$(BUILD_DIR)"
	@rm -rf "$$HOME"/Desktop/qlt-[0-9]*
	@stamp=$$(date +%s); dir="$$HOME/Desktop/qlt-$$stamp"; mkdir -p "$$dir"; \
	 base="$$(basename "$(F)")"; case "$$base" in *.*) suffix=".$${base##*.}";; *) suffix="";; esac; \
	 probe="$$dir/probe-$$stamp$$suffix"; cp "$(F)" "$$probe"; \
	 i=0; while [ $$i -lt $$(( stamp % 13 + 1 )) ]; do printf "\n" >> "$$probe"; i=$$((i+1)); done; \
	 qlmanage -r >/dev/null 2>&1; qlmanage -r cache >/dev/null 2>&1; \
	 pkill -9 -f ThumbnailsAgent 2>/dev/null; pkill -9 -f QuickLookSatellite 2>/dev/null; \
	 killall -q Finder 2>/dev/null; sleep 3; \
	 log stream --style compact --level debug --predicate \
	   'subsystem == "dev.local.qlall" OR process == "com.apple.quicklook.ThumbnailsAgent"' \
	   > "$(BUILD_DIR)/finder-test.log" 2>&1 & wpid=$$!; sleep 2; \
	 osascript -e 'tell application "Finder"' -e 'activate' \
	   -e "set w to make new Finder window to (POSIX file \"$$dir\" as alias)" \
	   -e 'set current view of w to icon view' \
	   -e 'set icon size of icon view options of w to 128' -e 'end tell' >/dev/null; \
	 sleep 14; kill $$wpid 2>/dev/null; \
	 echo "==> $$dir"; echo "--- our log ---"; \
	 grep -iE 'dev\.local\.qlall' "$(BUILD_DIR)/finder-test.log" | cut -c1-180 | grep . || echo "  (nothing — extension never ran)"; \
	 echo "--- launch failures ---"; \
	 grep -iE 'Launch failed' "$(BUILD_DIR)/finder-test.log" | cut -c1-180 | grep . || echo "  (none)"

clean: ## Remove build products
	rm -rf $(BUILD_DIR)

distclean: clean ## Also remove the generated Xcode project
	rm -rf $(XCODEPROJ)
