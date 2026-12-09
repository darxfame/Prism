BUILD_DIR ?= .build
APP := $(BUILD_DIR)/Prism.app
MIN_MACOS := 15.0
ARCH ?= $(shell uname -m)
JAVA_HOME ?= $(shell /usr/libexec/java_home -v 21 2>/dev/null)
SOURCES := $(wildcard Sources/*.swift)
RESOURCES := $(shell find Resources -type f)
CHECK_APP := $(BUILD_DIR)/Checks/Prism.app
CHECK_EXECUTABLE := $(CHECK_APP)/Contents/MacOS/ReadWrite
SWIFTC = xcrun swiftc -swift-version 5 -target $(ARCH)-apple-macosx$(MIN_MACOS) -module-cache-path "$(BUILD_DIR)/ModuleCache"

.PHONY: build run check check-preview benchmark lint archive release
build: $(BUILD_DIR)/prism-build.stamp

$(BUILD_DIR)/prism-build.stamp: $(SOURCES) $(RESOURCES) Info.plist LICENSE Makefile Tools/PrismClassicPluginHost.cpp $(BUILD_DIR)/Java/bin/java
	mkdir -p "$(BUILD_DIR)/ModuleCache" "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	$(SWIFTC) $(SOURCES) -o "$(APP)/Contents/MacOS/ReadWrite"
	xcrun clang++ -std=c++20 -Wall -Wextra -target $(ARCH)-apple-macosx$(MIN_MACOS) Tools/PrismClassicPluginHost.cpp -lsandbox -o "$(APP)/Contents/MacOS/PrismClassicPluginHost"
	codesign --force --sign - "$(APP)/Contents/MacOS/PrismClassicPluginHost"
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

$(CHECK_EXECUTABLE): $(BUILD_DIR)/prism-build.stamp $(wildcard Tests/*.swift)
	mkdir -p "$(CHECK_APP)/Contents/MacOS"
	cp Info.plist "$(CHECK_APP)/Contents/Info.plist"
	ln -sfn ../../../Prism.app/Contents/Resources "$(CHECK_APP)/Contents/Resources"
	$(SWIFTC) -D PRISM_CHECKS $(SOURCES) Tests/*.swift -o "$@"

check: $(CHECK_EXECUTABLE)
	Tools/update-vendor.sh check
	plutil -lint "$(APP)/Contents/Info.plist"
	codesign --verify --strict "$(APP)"
	"$(CHECK_EXECUTABLE)"

check-preview: $(CHECK_EXECUTABLE)
	"$(CHECK_EXECUTABLE)" --check-preview
	"$(CHECK_EXECUTABLE)" --check-document
	"$(CHECK_EXECUTABLE)" --check-editor-tools

benchmark: $(CHECK_EXECUTABLE)
	Tools/benchmark.sh "$(CHECK_EXECUTABLE)"

lint:
	xcrun swift-format lint --recursive Sources Tests

archive: build
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" "$(BUILD_DIR)/Prism-macOS-$(ARCH).zip"

release:
	/bin/bash Tools/Release.sh "$(VERSION)"
