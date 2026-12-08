BUILD_DIR ?= .build
APP := $(BUILD_DIR)/Markfern.app
MIN_MACOS := 15.0
ARCH ?= $(shell uname -m)
JAVA_HOME ?= $(shell /usr/libexec/java_home -v 21 2>/dev/null)
SOURCES := $(wildcard Sources/*.swift)
RESOURCES := $(shell find Resources -type f)

.PHONY: build run check check-preview archive release
build: $(BUILD_DIR)/markfern-build.stamp

$(BUILD_DIR)/markfern-build.stamp: $(SOURCES) $(RESOURCES) Info.plist LICENSE Makefile $(BUILD_DIR)/Java/bin/java
	mkdir -p "$(BUILD_DIR)/ModuleCache" "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	xcrun swiftc -swift-version 5 -target $(ARCH)-apple-macosx$(MIN_MACOS) -module-cache-path "$(BUILD_DIR)/ModuleCache" $(SOURCES) -o "$(APP)/Contents/MacOS/ReadWrite"
	cp Info.plist "$(APP)/Contents/Info.plist"
	cp LICENSE "$(APP)/Contents/Resources/LICENSE"
	cp -R Resources/. "$(APP)/Contents/Resources/"
	mkdir -p "$(APP)/Contents/Resources/Java"
	cp -Rf "$(BUILD_DIR)/Java/." "$(APP)/Contents/Resources/Java/"
	codesign --force --sign - "$(APP)"
	touch $@

$(BUILD_DIR)/Java/bin/java:
	mkdir -p "$(BUILD_DIR)"
	"$(JAVA_HOME)/bin/jlink" --add-modules java.desktop,java.logging,java.scripting --strip-debug --no-header-files --no-man-pages --output "$(BUILD_DIR)/Java"

run: build
	open "$(APP)"

check: build
	plutil -lint "$(APP)/Contents/Info.plist"
	codesign --verify --strict "$(APP)"
	"$(APP)/Contents/MacOS/ReadWrite" --check

check-preview: build
	"$(APP)/Contents/MacOS/ReadWrite" --check-preview
	"$(APP)/Contents/MacOS/ReadWrite" --check-document
	"$(APP)/Contents/MacOS/ReadWrite" --check-editor-tools

archive: build
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" "$(BUILD_DIR)/Markfern-macOS-$(ARCH).zip"

release:
	/bin/bash Tools/Release.sh "$(VERSION)"
