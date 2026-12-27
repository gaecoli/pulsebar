.PHONY: all build build-exporter build-menubar test install-menubar restart-exporter clean

all: test build

build: build-exporter build-menubar

build-exporter:
	go build -trimpath -ldflags="-s -w" -o bin/mac-muse-exporter ./cmd/exporter

build-menubar:
	./menubar/build.sh

test:
	go vet ./...
	go test -race -v ./...

install-menubar: build-menubar
	launchctl bootout gui/$$(id -u)/com.peter.muse-monitor 2>/dev/null || true
	rm -f ~/Library/LaunchAgents/com.peter.muse-monitor.plist
	rm -rf /Applications/MuseMonitor.app /Applications/PulseBar.app
	cp -R menubar/build/PulseBar.app /Applications/PulseBar.app
	cp launchd/com.peter.pulsebar.plist ~/Library/LaunchAgents/com.peter.pulsebar.plist
	launchctl bootout gui/$$(id -u)/com.peter.pulsebar 2>/dev/null || true
	sleep 1
	launchctl bootstrap gui/$$(id -u) ~/Library/LaunchAgents/com.peter.pulsebar.plist

restart-exporter: build-exporter
	launchctl bootout gui/$$(id -u)/com.peter.muse-exporter 2>/dev/null || true
	sleep 1
	launchctl bootstrap gui/$$(id -u) ~/Library/LaunchAgents/com.peter.muse-exporter.plist

clean:
	rm -rf bin/ menubar/build/
