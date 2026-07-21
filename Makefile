APP     = Claude Usage.app
BINARY  = ClaudeUsageBar

.PHONY: build app run clean dump limits

build:
	swift build -c release

app: build
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS"
	cp .build/release/$(BINARY) "$(APP)/Contents/MacOS/"
	cp Packaging/Info.plist "$(APP)/Contents/"
	codesign --force --sign - "$(APP)"
	@echo "Built $(APP)"

run: app
	-pkill -f "$(APP)" 2>/dev/null; sleep 1
	open "$(APP)"

# Print a summary of parsed local usage (no GUI)
dump: build
	.build/release/$(BINARY) --dump

# Print official plan-limit percentages (no GUI)
limits: build
	.build/release/$(BINARY) --limits

clean:
	rm -rf .build "$(APP)"
