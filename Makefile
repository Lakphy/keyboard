SHELL := /bin/sh
BUILD := build
SETUP := $(BUILD)/keyboard.app
APP := $(SETUP)/Contents/Helpers/keyboard.app
RES := $(APP)/Contents/Resources
BIN := .build/release

.PHONY: all app compile test check check-mixed verify package release preview install bench qwen-assets
all: app

qwen-assets:
	Tools/Language/LocalQwen/prepare.sh --fetch --assets-only

compile:
	swift build $(KEYBOARD_SWIFT_FLAGS) --configuration release

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/KeyboardMenu.tiff: Tools/Icons.swift | $(BUILD)
	xcrun swift -swift-version 6 Tools/Icons.swift "$@"

app: compile $(BUILD)/KeyboardMenu.tiff | $(BUILD)
	cat Data/pinyin.tsv Data/Language/conversation.tsv Data/Language/spoken.tsv > "$(BUILD)/dictionary.tsv"
	$(BIN)/keyboard-tool build "$(BUILD)/dictionary.tsv" "$(BUILD)/pinyin.kbd"
	rm -rf "$(SETUP)"
	mkdir -p "$(RES)" "$(APP)/Contents/MacOS"
	cp "$(BIN)/keyboard" "$(APP)/Contents/MacOS/"
	cp Packaging/Info.plist "$(APP)/Contents/"
	cp -R Packaging/*.lproj "$(RES)/"
	rm -f "$(RES)/keyboard.tiff"
	xcrun actool --compile "$(abspath $(RES))" --platform macosx --minimum-deployment-target 27.0 \
		--target-device mac --app-icon keyboard --output-partial-info-plist "$(abspath $(BUILD))/icons.plist" \
		"$(abspath Packaging/keyboard.icon)"
	cp Sources/KeyboardPinyin/Resources/emoji.kbi "$(RES)/"
	cp Data/Language/contexts.kbl Data/Language/next.kbw Data/Language/links.kbt Data/Language/written.kbt Data/Language/topics.kbs Data/Language/initials.kbr Data/Language/context.kbc Data/Language/neural.kbn Data/Language/fusion.kbf Data/Language/recall.kby Data/Language/domains.kba Data/Language/memory.kbm Data/Language/expanded.kbx Data/Language/expert.kbe Data/Language/mix.kbj $(BUILD)/
	cp $(BUILD)/contexts.kbl $(BUILD)/next.kbw $(BUILD)/links.kbt $(BUILD)/written.kbt $(BUILD)/topics.kbs $(BUILD)/initials.kbr $(BUILD)/context.kbc $(BUILD)/neural.kbn $(BUILD)/fusion.kbf $(BUILD)/recall.kby $(BUILD)/domains.kba $(BUILD)/memory.kbm $(BUILD)/expanded.kbx $(BUILD)/expert.kbe $(BUILD)/mix.kbj Data/characters.tsv Data/strokes.tsv Data/english.txt $(BUILD)/pinyin.kbd $(BUILD)/KeyboardMenu.tiff THIRD_PARTY_NOTICES.md "$(RES)/"
	rm -rf "$(BUILD)/Context.mlmodelc" "$(RES)/Context.mlmodelc"
	xcrun coremlcompiler compile Data/Language/Context.mlmodel "$(BUILD)"
	cp -R "$(BUILD)/Context.mlmodelc" "$(RES)/"
	Tools/Language/LocalQwen/prepare.sh --bundle "$(APP)"
	plutil -lint "$(APP)/Contents/Info.plist"
	codesign --force --sign - "$(APP)"
	mkdir -p "$(SETUP)/Contents/MacOS" "$(SETUP)/Contents/Resources"
	cp "$(BIN)/keyboard" "$(SETUP)/Contents/MacOS/"
	cp "$(RES)/Assets.car" "$(RES)/keyboard.icns" "$(RES)/emoji.kbi" "$(SETUP)/Contents/Resources/"
	python3 -B Scripts/setup_info.py "$(SETUP)/Contents/Info.plist"
	codesign --force --sign - "$(SETUP)"
	codesign --verify --deep --strict --verbose=2 "$(SETUP)"

test:
	python3 -B Tools/Emoji/train.py --check
	python3 -B -m unittest discover -s Tests/Release
	# AppKit animation tests need main-thread display ticks during their deadlines.
	swift test $(KEYBOARD_SWIFT_FLAGS) --no-parallel

check: app
	./Scripts/check.sh

check-mixed: app
	cp Sources/KeyboardPinyin/Resources/emoji.kbi "$(BUILD)/"
	xcrun swiftc -swift-version 6 -O -I $(BIN) $(BIN)/KeyboardCore.o $(BIN)/KeyboardPinyin.o $(BIN)/KeyboardEnglish.o Tools/Lexicon/Mixed.swift -o $(BUILD)/check-mixed
	$(BUILD)/check-mixed

verify: test check check-mixed
	python3 -B Tests/Regression/replay_check.py $(BIN)/keyboard-tool $(BUILD)/pinyin.kbd $(BUILD)/contexts.kbl
	python3 Tests/Regression/compare.py
	python3 -B Tests/Regression/association.py --model "$(BUILD)/contexts.kbl"

package: verify
	./Scripts/release.sh --package --skip-build

release: verify
	./Scripts/release.sh --skip-build

preview: app
	open -n "$(SETUP)" --args --preview

install: app
	./Scripts/install.sh

bench: app
	$(BIN)/keyboard-tool bench $(BUILD)/pinyin.kbd
	$(BIN)/keyboard-tool bench-context $(BUILD)/pinyin.kbd
	$(BIN)/keyboard-tool bench-next $(BUILD)/pinyin.kbd
	$(BIN)/keyboard-tool bench-personal $(BUILD)/pinyin.kbd

.PHONY: enable status
enable: app
	./Scripts/install.sh --enable

status:
	xcrun swift Tools/Register.swift --status

.PHONY: offline-check offline-restore offline-stage offline-verify offline-models offline-export
offline-check:
	python3 -B Tools/Offline/archive.py verify

offline-restore:
	python3 -B Tools/Offline/archive.py restore

offline-stage:
	python3 -B Tools/Offline/archive.py stage

offline-verify:
	Tools/Offline/run.sh python3 -B -m unittest discover -s Tests/Offline
	Tools/Offline/run.sh $(MAKE) verify

offline-models: offline-restore
	Tools/Offline/run.sh build/offline-env/train/bin/python -B Tools/Offline/lexicon_check.py
	Tools/Offline/run.sh build/offline-env/train/bin/python -B Tools/Offline/tables_check.py
	Tools/Offline/run.sh build/offline-env/train/bin/python -B Tools/Offline/model_check.py
	Tools/Offline/run.sh Tools/Offline/retrieval_check.sh
	Tools/Offline/run.sh Tools/Offline/neural_check.sh

offline-export:
	python3 -B Tools/Offline/archive.py export --output "$(or $(OUTPUT),OfflineData/keyboard.bundle)"
