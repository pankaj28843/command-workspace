SHELL := /bin/sh
.DEFAULT_GOAL := help

PROJECT := CommandWorkspace.xcodeproj
SCHEME := CommandWorkspace
BUNDLE_ID := dev.pankajsingh.commandworkspace
APP_DERIVED_DATA ?= $(CURDIR)/.build/AppDerivedData
DEVICE_DERIVED_DATA ?= $(CURDIR)/.build/DeviceDerivedData
# Keep screenshot/install targets deterministic when multiple simulators are booted.
# Override this on another machine or when reviewing the iPad layout.
SIMULATOR_UDID ?= CD6AD2C8-B0B3-4043-83FC-FB0B24CAB13D
SIMULATOR_NAME ?= iPhone 17 Pro
SIMULATOR_OS ?= 26.5
SIMULATOR_DESTINATION := platform=iOS Simulator,name=$(SIMULATOR_NAME),OS=$(SIMULATOR_OS)
SIMULATOR_APP := $(APP_DERIVED_DATA)/Build/Products/Debug-iphonesimulator/CommandWorkspace.app
SIMULATOR_SCREENSHOT ?= $(CURDIR)/.artifacts/screenshots/commandworkspace-iphone.png

IOS_DEVICE_UDID ?=
IOS_IPHONE_UDID ?= 0AE87057-61D2-5EEC-A4D2-D3CE174CB44D
IOS_IPAD_UDID ?= 9C5AB45F-29A3-526A-AAC6-1ADB27CCCF36
IOS_DEVELOPMENT_TEAM ?= 2ABZ8665LE

OSS_ROOT ?= $(HOME)/Personal/Code/OSS
OSS_MANIFEST ?= $(CURDIR)/docs/oss/embedded-sources.json
ALPINE_ROOTFS_RELATIVE := $(shell python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["components"]["alpine-rootfs"]["rootfsPath"])' '$(OSS_MANIFEST)')
ALPINE_PACKAGE_LOCK_RELATIVE := $(shell python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["components"]["alpine-rootfs"]["packageLockPath"])' '$(OSS_MANIFEST)')
ALPINE_ROOTFS ?= $(CURDIR)/$(ALPINE_ROOTFS_RELATIVE)
ALPINE_PACKAGE_LOCK ?= $(CURDIR)/$(ALPINE_PACKAGE_LOCK_RELATIVE)
ISH_ROOT ?= $(OSS_ROOT)/ish
RUNTIME_YTDLP_URL ?= https://www.youtube.com/watch?v=nTFEUsudhfs
YTDLP_VERSION := $(shell python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["components"]["yt-dlp"]["version"])' '$(OSS_MANIFEST)')
YTDLP_WHEEL_NAME := $(shell python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["components"]["yt-dlp"]["artifact"]["wheelFilename"])' '$(OSS_MANIFEST)')
YTDLP_WHEEL_SHA256 := $(shell python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["components"]["yt-dlp"]["artifact"]["wheelSha256"])' '$(OSS_MANIFEST)')
MANAGED_GUEST_TOOLS ?= $(CURDIR)/CommandWorkspace/Resources/ManagedGuestTools
CERTIFI_VERSION := $(shell python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["components"]["certifi"]["version"])' '$(OSS_MANIFEST)')
ISH_CONFIGURATION ?= Debug-ApplePleaseFixFB19282108
ISH_DERIVED_DATA ?= $(ISH_ROOT)/.build/XcodeDerivedData
ISH_APP := $(ISH_DERIVED_DATA)/Build/Products/$(ISH_CONFIGURATION)-iphonesimulator/iSH.app
ISH_PRODUCTS := $(ISH_DERIVED_DATA)/Build/Products/$(ISH_CONFIGURATION)-iphonesimulator
ISH_ARCHIVE_PRODUCTS := $(ISH_DERIVED_DATA)/Build/Products/Release-iphonesimulator

ASHELL_ROOT ?= $(OSS_ROOT)/a-shell
ASHELL_DERIVED_DATA ?= $(ASHELL_ROOT)/.build/DerivedData
ASHELL_MINI_DERIVED_DATA ?= $(ASHELL_ROOT)/.build/MiniDerivedData
ASHELL_APP := $(ASHELL_DERIVED_DATA)/Build/Products/Debug-iphonesimulator/a-Shell.app
ASHELL_MINI_APP := $(ASHELL_MINI_DERIVED_DATA)/Build/Products/Debug-iphonesimulator/a-Shell-mini.app

IOS_SYSTEM_ROOT ?= $(OSS_ROOT)/ios_system
IOS_SYSTEM_DERIVED_DATA ?= $(IOS_SYSTEM_ROOT)/.build/DerivedData
IOS_SYSTEM_COMMAND_TARGETS ?= files shell text tar awk
IOS_SYSTEM_SIMULATOR_ARCHS ?= arm64

NATIVE_CATALOG ?= $(CURDIR)/scripts/ios-system-native-catalog.json
NATIVE_GENERATED_SPEC ?= $(CURDIR)/project.generated.yml
NATIVE_DICTIONARY ?= $(CURDIR)/CommandWorkspace/Runtime/Native/Resources/commandDictionary.plist
NATIVE_PROVIDER_MANIFEST ?= $(NATIVE_CATALOG)
NATIVE_PROVIDER_UPSTREAM ?=
NATIVE_PROVIDER_METADATA ?= $(ASHELL_ROOT)/Resources/commandDictionary.plist

PYTHON_APPLE_SUPPORT_ROOT ?= $(OSS_ROOT)/Python-Apple-support
PYTHON_VERSION ?= 3.14
PYTHON_SUPPORT_ARTIFACT ?= $(PYTHON_APPLE_SUPPORT_ROOT)/support/$(PYTHON_VERSION)/iOS/Python.xcframework

VISUAL_REASONING_SCRIPT ?= $(HOME)/.agents/skills/ui-visual-reasoning/scripts/visual_reasoning_sheet.py
VISUAL_OUTPUT ?= $(CURDIR)/.artifacts/ui-visual-reasoning
PLAN_CAPSULE_CHECKER ?= $(HOME)/.agents/skills/plan-capsule/scripts/check_plan_capsule.py
CAPSULE ?=
PAPERKITE_ROOT ?=
VLC_PROOF_MEDIA ?= Downloads/native-yt-dlp-proof.mp4
VLC_PROOF_ARTIFACT_ROOT ?= $(CURDIR)/.artifacts/runtime-vlc-playback
VLC_PROOF_SAMPLE_SECONDS ?= 6

.PHONY: help generate format-check build test check \
  simulator-build simulator-install simulator-launch simulator-screenshot \
  device-build device-install device-launch device-console \
  deploy-iphone deploy-ipad debug-iphone debug-ipad \
  vendor-ish-core runtime-rootfs runtime-bootstrap runtime-aria2-proof runtime-yt-dlp-proof runtime-native-yt-dlp-proof \
  runtime-vlc-playback-proof runtime-yt-dlp-vlc-proof \
  oss-fetch oss-check oss-update oss-refresh-ish oss-refresh-ios-system oss-refresh-python \
  oss-refresh-guest oss-refresh-uv oss-refresh-yt-dlp oss-refresh-certifi oss-refresh-all \
  oss-record-guest-packages \
  oss-ish-host-build oss-ish-simulator-build oss-ish-simulator-install oss-ish-simulator-launch \
  oss-ashell-frameworks oss-ashell-simulator-build oss-ashell-simulator-install \
  oss-ios-system-simulator-build oss-ios-system-device-build oss-ios-system-command-build \
  native-provider-sync native-provider-check native-provider-build native-provider-refresh \
  embedded-python-build embedded-python-prepare \
  managed-guest-tools-check managed-guest-tools-refresh youtube-dl-wrapper-sync \
  visual-reasoning capsule-check

help:
	@echo 'CommandWorkspace targets:'
	@echo '  generate                         regenerate the Xcode project from project.yml'
	@echo '  build                            build the app for a generic iOS Simulator'
	@echo '  test                             run unit and UI tests on the selected simulator'
	@echo '  check                            run formatting checks, build, and tests'
	@echo '  simulator-{build,install,launch} build, install, or launch the app'
	@echo '  simulator-screenshot             capture the running app into .artifacts/'
	@echo '  device-{build,install,launch}    opt-in targets; require IOS_DEVICE_UDID'
	@echo '  device-console                  launch the installed app with an attached, unbounded console'
	@echo '  deploy-iphone                   build, sign, install, and launch on the paired iPhone'
	@echo '  deploy-ipad                     build, sign, install, and launch on the paired iPad'
	@echo '  debug-{iphone,ipad}             build/install, then attach the live device console'
	@echo '                                   override IOS_*_UDID or IOS_DEVELOPMENT_TEAM when needed'
	@echo '  vendor-ish-core                  sync pinned iSH source directories into the app'
	@echo '  runtime-rootfs                   build the reproducible Alpine guest filesystem'
	@echo '  runtime-bootstrap                sync iSH and build the Alpine guest filesystem'
	@echo '  runtime-aria2-proof              prove HTTPS progress, interrupt/resume, and persistence'
	@echo '  runtime-yt-dlp-proof             download a small live YouTube video in the guest'
	@echo '  runtime-native-yt-dlp-proof      install and run current yt-dlp in embedded ARM64 Python'
	@echo '  runtime-vlc-playback-proof       play the native proof download in source-built VLC'
	@echo '  runtime-yt-dlp-vlc-proof         download natively, then prove changing VLC frames'
	@echo '  oss-fetch                        clone every inspectable embedded OSS checkout under OSS_ROOT'
	@echo '  oss-check                        validate pins, licenses, vendor paths, package lock, and Make targets'
	@echo '  oss-update                       advance one pin: COMPONENT=... REF=... or VERSION=...'
	@echo '  oss-refresh-{ish,ios-system,python} refresh one embedded source family'
	@echo '  oss-refresh-{uv,yt-dlp,certifi}    validate and exercise one package artifact'
	@echo '  oss-refresh-{guest,uv,yt-dlp}    rebuild the guest artifact from the manifest pins'
	@echo '  oss-refresh-all                  refresh every embedded source family in dependency order'
	@echo '  oss-record-guest-packages        record the resolved Alpine apk dependency closure'
	@echo '  oss-ish-host-build               build the persistent iSH reference checkout'
	@echo '  oss-ish-simulator-{build,install,launch} build/install/launch reference iSH'
	@echo '  oss-ashell-frameworks            fetch a-Shell binary framework artifacts'
	@echo '  oss-ashell-simulator-{build,install} build/install a-Shell after dependencies exist'
	@echo '  oss-ios-system-simulator-build   build the native ARM64 core reference'
	@echo '  oss-ios-system-device-build      build the native ARM64 device core reference'
	@echo '  oss-ios-system-command-build     build selected native command families'
	@echo '  native-provider-sync             clone/fetch a pinned provider and import whitelisted folders'
	@echo '  native-provider-check            validate catalog, dictionary, and generated targets'
	@echo '  native-provider-build            validate and build the app with provider modules'
	@echo '  native-provider-refresh          sync, generate, validate, and build one provider'
	@echo '  embedded-python-build            build Python Apple support in the persistent OSS checkout if needed'
	@echo '  embedded-python-prepare          stage the selected ARM64 Python slice and pure-Python runtime'
	@echo '  managed-guest-tools-check        verify the read-only guest tools bundled with the app'
	@echo '  managed-guest-tools-refresh      refresh the pinned immutable yt-dlp fallback'
	@echo '  youtube-dl-wrapper-sync          refresh the shipped wrapper from YOUTUBE_DL_WRAPPER_SOURCE'
	@echo '  visual-reasoning                 analyze SCREENSHOT=... with the visual skill'
	@echo '  capsule-check                    validate CAPSULE=/absolute/path/to/capsule'
	@echo ''
	@echo 'Persistent OSS root: $(OSS_ROOT) (override with OSS_ROOT=...)'

embedded-python-build:
	@test -d '$(PYTHON_APPLE_SUPPORT_ROOT)' || { echo 'Missing Python Apple support checkout: $(PYTHON_APPLE_SUPPORT_ROOT)' >&2; exit 2; }
	@if [ ! -f '$(PYTHON_SUPPORT_ARTIFACT)/Info.plist' ]; then \
		$(MAKE) -C '$(PYTHON_APPLE_SUPPORT_ROOT)' iOS; \
	fi

embedded-python-prepare: embedded-python-build
	OSS_ROOT='$(OSS_ROOT)' \
	PYTHON_APPLE_SUPPORT_ROOT='$(PYTHON_APPLE_SUPPORT_ROOT)' \
	PYTHON_VERSION='$(PYTHON_VERSION)' \
	./scripts/prepare-embedded-python.sh

youtube-dl-wrapper-sync:
	YOUTUBE_DL_WRAPPER_SOURCE='$(YOUTUBE_DL_WRAPPER_SOURCE)' ./scripts/sync-youtube-dl-wrapper.sh

managed-guest-tools-check:
	PYTHONDONTWRITEBYTECODE=1 python3 scripts/check-managed-guest-tools.py \
		--root '$(MANAGED_GUEST_TOOLS)'
	PYTHONDONTWRITEBYTECODE=1 python3 -m unittest scripts.tests.test_uvx_tool_runner

managed-guest-tools-refresh:
	PYTHONDONTWRITEBYTECODE=1 python3 scripts/build-managed-tool-fallback.py \
		--catalog '$(MANAGED_GUEST_TOOLS)/catalog/youtube-dl.json' \
		--output '$(MANAGED_GUEST_TOOLS)/python-tools/yt-dlp/versions/$(YTDLP_VERSION)'
	$(MAKE) managed-guest-tools-check

generate: managed-guest-tools-check embedded-python-prepare
	python3 scripts/generate-native-command-dictionary.py \
		--upstream '$(IOS_SYSTEM_ROOT)' \
		--catalog '$(NATIVE_CATALOG)' \
		--metadata '$(NATIVE_PROVIDER_METADATA)' \
		--output '$(NATIVE_DICTIONARY)'
	python3 scripts/generate-native-xcodegen-spec.py \
		--base project.yml \
		--catalog '$(NATIVE_CATALOG)' \
		--output '$(NATIVE_GENERATED_SPEC)'
	xcodegen generate --spec '$(NATIVE_GENERATED_SPEC)'

native-provider-sync:
	@set -eu; \
	args="--manifest $(NATIVE_PROVIDER_MANIFEST)"; \
	if [ -n '$(NATIVE_PROVIDER_UPSTREAM)' ]; then args="$$args --upstream $(NATIVE_PROVIDER_UPSTREAM)"; fi; \
	if [ -n '$(NATIVE_PROVIDER_METADATA)' ]; then args="$$args --metadata $(NATIVE_PROVIDER_METADATA)"; fi; \
	./scripts/sync-native-provider.sh $$args

native-provider-check: generate
	python3 scripts/validate-native-provider-catalog.py \
		--catalog '$(NATIVE_PROVIDER_MANIFEST)' \
		--dictionary '$(NATIVE_DICTIONARY)' \
		--spec '$(NATIVE_GENERATED_SPEC)'
	python3 -m unittest discover -s scripts/tests -p 'test_*.py'

native-provider-build: native-provider-check
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-sdk iphonesimulator -configuration Debug \
		-destination 'generic/platform=iOS Simulator' \
		-derivedDataPath '$(APP_DERIVED_DATA)' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO build

native-provider-refresh: native-provider-sync native-provider-build

format-check:
	git diff --check

build: generate
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-sdk iphonesimulator -configuration Debug \
		-destination 'generic/platform=iOS Simulator' \
		-derivedDataPath '$(APP_DERIVED_DATA)' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO build

test: generate
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
		-destination '$(SIMULATOR_DESTINATION)' \
		-derivedDataPath '$(APP_DERIVED_DATA)' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO \
		-parallel-testing-enabled NO

check: format-check build test

vendor-ish-core:
	ISH_ROOT='$(ISH_ROOT)' ./scripts/sync-ish-core.sh

oss-fetch:
	python3 scripts/fetch-embedded-oss.py \
		--manifest '$(OSS_MANIFEST)' \
		--oss-root '$(OSS_ROOT)'

oss-check:
	python3 scripts/validate-embedded-oss.py \
		--manifest '$(OSS_MANIFEST)' \
		--root '$(CURDIR)' \
		--oss-root '$(OSS_ROOT)' \
		--check-checkouts
	python3 scripts/validate-alpine-package-lock.py \
		--manifest '$(OSS_MANIFEST)' \
		--root '$(CURDIR)' \
		--rootfs '$(ALPINE_ROOTFS)'

oss-update:
	@test -n '$(COMPONENT)' || { echo 'COMPONENT is required' >&2; exit 2; }
	python3 scripts/update-embedded-oss.py \
		--manifest '$(OSS_MANIFEST)' \
		--oss-root '$(OSS_ROOT)' \
		--component '$(COMPONENT)' \
		$(if $(REF),--ref '$(REF)') \
		$(if $(VERSION),--version '$(VERSION)') \
		$(if $(ARCHIVE_URL),--archive-url '$(ARCHIVE_URL)') \
		$(if $(SHA256),--sha256 '$(SHA256)') \
		$(if $(WHEEL_NAME),--wheel-name '$(WHEEL_NAME)') \
		$(if $(WHEEL_SHA256),--wheel-sha256 '$(WHEEL_SHA256)')

oss-refresh-ish: oss-check
	$(MAKE) vendor-ish-core ISH_ROOT='$(ISH_ROOT)'

oss-refresh-ios-system: oss-check
	$(MAKE) native-provider-refresh OSS_ROOT='$(OSS_ROOT)'

oss-refresh-python: oss-check
	$(MAKE) embedded-python-prepare OSS_ROOT='$(OSS_ROOT)'

oss-refresh-guest: oss-check
	$(MAKE) runtime-bootstrap OSS_ROOT='$(OSS_ROOT)' ROOTFS_REFRESH=1
	$(MAKE) oss-check OSS_ROOT='$(OSS_ROOT)'

oss-refresh-uv: oss-refresh-guest

oss-refresh-yt-dlp: oss-check managed-guest-tools-refresh

oss-refresh-certifi: oss-check
	$(MAKE) runtime-native-yt-dlp-proof OSS_ROOT='$(OSS_ROOT)'

oss-refresh-all: oss-fetch oss-check
	$(MAKE) vendor-ish-core runtime-bootstrap native-provider-refresh \
		embedded-python-prepare managed-guest-tools-refresh OSS_ROOT='$(OSS_ROOT)' ROOTFS_REFRESH=1
	$(MAKE) oss-check OSS_ROOT='$(OSS_ROOT)'

runtime-rootfs: oss-ish-host-build
	ISH_ROOT='$(ISH_ROOT)' ./scripts/bootstrap-alpine-rootfs.sh
	$(MAKE) oss-record-guest-packages

runtime-bootstrap: vendor-ish-core runtime-rootfs

runtime-aria2-proof: generate
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
		-destination '$(SIMULATOR_DESTINATION)' \
		-derivedDataPath '$(APP_DERIVED_DATA)' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO \
		SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG CW_LIVE_ARIA2_PROOF' \
		-only-testing:CommandWorkspaceUITests/Aria2LiveTests

oss-record-guest-packages:
	python3 scripts/record-alpine-packages.py \
		--rootfs '$(ALPINE_ROOTFS)' \
		--output '$(ALPINE_PACKAGE_LOCK)'

runtime-yt-dlp-proof: oss-ish-host-build
	@set -eu; \
	rootfs='$(ALPINE_ROOTFS)'; \
	url='$(RUNTIME_YTDLP_URL)'; \
	'$(ISH_ROOT)/build/ish' -f "$$rootfs" /bin/sh -c ' \
		set -eu; \
		rm -rf /tmp/cw-uvx-proof-home /tmp/cw-uvx-proof.*; \
		mkdir -p /tmp/cw-uvx-proof-home; \
		HOME=/tmp/cw-uvx-proof-home /usr/local/bin/uvx yt-dlp \
			--no-playlist -f 18 \
			-o "/tmp/cw-uvx-proof.%(ext)s" "$$1"; \
		find /tmp -name "cw-uvx-proof.*" -type f -size +0c -print; \
		rm -rf /tmp/cw-uvx-proof-home /tmp/cw-uvx-proof.* \
	' commandworkspace-yt-dlp-proof "$$url"

runtime-native-yt-dlp-proof: generate
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
		-destination '$(SIMULATOR_DESTINATION)' \
		-derivedDataPath '$(APP_DERIVED_DATA)' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO \
		SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG CW_LIVE_YTDLP_PROOF' \
		-only-testing:CommandWorkspaceUITests/NativeYTDLPLiveTests

runtime-vlc-playback-proof:
	COMMANDWORKSPACE_SIMULATOR_UDID='$(SIMULATOR_UDID)' \
		COMMANDWORKSPACE_PAPERKITE_ROOT='$(PAPERKITE_ROOT)' \
		COMMANDWORKSPACE_VLC_MEDIA='$(VLC_PROOF_MEDIA)' \
		COMMANDWORKSPACE_VLC_ARTIFACT_ROOT='$(abspath $(VLC_PROOF_ARTIFACT_ROOT))' \
		COMMANDWORKSPACE_VLC_SAMPLE_SECONDS='$(VLC_PROOF_SAMPLE_SECONDS)' \
		OSS_ROOT='$(OSS_ROOT)' \
		python3 scripts/prove-vlc-simulator-playback.py

runtime-yt-dlp-vlc-proof: runtime-native-yt-dlp-proof runtime-vlc-playback-proof

simulator-build: generate
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-sdk iphonesimulator -configuration Debug \
		-destination '$(SIMULATOR_DESTINATION)' \
		-derivedDataPath '$(APP_DERIVED_DATA)' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO build

simulator-install: simulator-build
	xcrun simctl install '$(SIMULATOR_UDID)' '$(SIMULATOR_APP)'

simulator-launch: simulator-install
	xcrun simctl launch '$(SIMULATOR_UDID)' '$(BUNDLE_ID)'

simulator-screenshot: simulator-launch
	mkdir -p '$(dir $(SIMULATOR_SCREENSHOT))'
	sleep 3
	xcrun simctl io '$(SIMULATOR_UDID)' screenshot '$(SIMULATOR_SCREENSHOT)'

device-build: generate
	@test -n '$(IOS_DEVICE_UDID)' || { echo 'IOS_DEVICE_UDID is required' >&2; exit 2; }
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-sdk iphoneos -configuration Debug \
		-destination 'id=$(IOS_DEVICE_UDID)' \
		-derivedDataPath '$(DEVICE_DERIVED_DATA)' \
		CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM='$(IOS_DEVELOPMENT_TEAM)' build

device-install: device-build
	xcrun devicectl device install app --device '$(IOS_DEVICE_UDID)' \
		'$(DEVICE_DERIVED_DATA)/Build/Products/Debug-iphoneos/CommandWorkspace.app'

device-launch: device-install
	xcrun devicectl device process launch --device '$(IOS_DEVICE_UDID)' '$(BUNDLE_ID)'

device-console:
	@test -n '$(IOS_DEVICE_UDID)' || { echo 'IOS_DEVICE_UDID is required' >&2; exit 2; }
	xcrun devicectl device process launch --device '$(IOS_DEVICE_UDID)' \
		--terminate-existing --console '$(BUNDLE_ID)'

deploy-iphone:
	$(MAKE) device-launch \
		IOS_DEVICE_UDID='$(or $(IOS_DEVICE_UDID),$(IOS_IPHONE_UDID))'

deploy-ipad:
	$(MAKE) device-launch \
		IOS_DEVICE_UDID='$(or $(IOS_DEVICE_UDID),$(IOS_IPAD_UDID))'

debug-iphone:
	$(MAKE) device-install \
		IOS_DEVICE_UDID='$(or $(IOS_DEVICE_UDID),$(IOS_IPHONE_UDID))'
	$(MAKE) device-console \
		IOS_DEVICE_UDID='$(or $(IOS_DEVICE_UDID),$(IOS_IPHONE_UDID))'

debug-ipad:
	$(MAKE) device-install \
		IOS_DEVICE_UDID='$(or $(IOS_DEVICE_UDID),$(IOS_IPAD_UDID))'
	$(MAKE) device-console \
		IOS_DEVICE_UDID='$(or $(IOS_DEVICE_UDID),$(IOS_IPAD_UDID))'

oss-ish-host-build:
	@test -d '$(ISH_ROOT)' || { echo 'Missing iSH checkout: $(ISH_ROOT)' >&2; exit 2; }
	meson setup --reconfigure '$(ISH_ROOT)/build' '$(ISH_ROOT)'
	ninja -C '$(ISH_ROOT)/build'

oss-ish-simulator-build:
	@test -d '$(ISH_ROOT)' || { echo 'Missing iSH checkout: $(ISH_ROOT)' >&2; exit 2; }
	xcodebuild -project '$(ISH_ROOT)/iSH.xcodeproj' -scheme iSH \
		-configuration '$(ISH_CONFIGURATION)' -sdk iphonesimulator \
		-destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- \
		-derivedDataPath '$(ISH_DERIVED_DATA)' build

oss-ish-simulator-install: oss-ish-simulator-build
	xcrun simctl install '$(SIMULATOR_UDID)' '$(ISH_APP)'

oss-ish-simulator-launch: oss-ish-simulator-install
	xcrun simctl launch '$(SIMULATOR_UDID)' app.ish.iSH

oss-ashell-frameworks:
	@test -x '$(ASHELL_ROOT)/downloadFrameworks.sh' || { echo 'Missing a-Shell checkout: $(ASHELL_ROOT)' >&2; exit 2; }
	cd '$(ASHELL_ROOT)' && ./downloadFrameworks.sh

oss-ashell-simulator-build:
	@test -d '$(ASHELL_ROOT)' || { echo 'Missing a-Shell checkout: $(ASHELL_ROOT)' >&2; exit 2; }
	xcodebuild -project '$(ASHELL_ROOT)/a-Shell.xcodeproj' -scheme a-Shell \
		-configuration Debug -sdk iphonesimulator \
		-destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO -derivedDataPath '$(ASHELL_DERIVED_DATA)' build

oss-ashell-simulator-install: oss-ashell-simulator-build
	xcrun simctl install '$(SIMULATOR_UDID)' '$(ASHELL_APP)'

oss-ios-system-simulator-build:
	@test -d '$(IOS_SYSTEM_ROOT)' || { echo 'Missing ios_system checkout: $(IOS_SYSTEM_ROOT)' >&2; exit 2; }
	xcodebuild -project '$(IOS_SYSTEM_ROOT)/ios_system.xcodeproj' -scheme ios_system \
		-sdk iphonesimulator -configuration Release \
		-derivedDataPath '$(IOS_SYSTEM_DERIVED_DATA)/Simulator' \
		ARCHS='$(IOS_SYSTEM_SIMULATOR_ARCHS)' ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- build

oss-ios-system-device-build:
	@test -d '$(IOS_SYSTEM_ROOT)' || { echo 'Missing ios_system checkout: $(IOS_SYSTEM_ROOT)' >&2; exit 2; }
	xcodebuild -project '$(IOS_SYSTEM_ROOT)/ios_system.xcodeproj' -scheme ios_system \
		-sdk iphoneos -configuration Release \
		-derivedDataPath '$(IOS_SYSTEM_DERIVED_DATA)/Device' \
		ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- build

oss-ios-system-command-build: oss-ios-system-simulator-build
	@test -d '$(IOS_SYSTEM_ROOT)' || { echo 'Missing ios_system checkout: $(IOS_SYSTEM_ROOT)' >&2; exit 2; }
	@set -eu; for target in $(IOS_SYSTEM_COMMAND_TARGETS); do \
		xcodebuild -project '$(IOS_SYSTEM_ROOT)/ios_system.xcodeproj' -scheme "$$target" \
			-sdk iphonesimulator -configuration Release \
			-derivedDataPath '$(IOS_SYSTEM_DERIVED_DATA)/Commands' \
			ARCHS='$(IOS_SYSTEM_SIMULATOR_ARCHS)' ONLY_ACTIVE_ARCH=YES \
			CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- build; \
	done

visual-reasoning:
	@test -n '$(SCREENSHOT)' || { echo 'SCREENSHOT=/path/to/screenshot.png is required' >&2; exit 2; }
	@test -f '$(VISUAL_REASONING_SCRIPT)' || { echo 'Missing visual reasoning skill: $(VISUAL_REASONING_SCRIPT)' >&2; exit 2; }
	uv run --with pillow '$(VISUAL_REASONING_SCRIPT)' '$(SCREENSHOT)' \
		--goal '$(or $(GOAL),reduce wasted space while keeping terminal actions obvious)' \
		--out-dir '$(VISUAL_OUTPUT)'

capsule-check:
	@test -n '$(CAPSULE)' || { echo 'CAPSULE=/absolute/path/to/capsule is required' >&2; exit 2; }
	python3 '$(PLAN_CAPSULE_CHECKER)' '$(CAPSULE)'
