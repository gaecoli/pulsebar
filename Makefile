.PHONY: all build build-daemon build-menubar test install-menubar clean

all: test build

build: build-daemon build-menubar

build-daemon:
	go build -trimpath -ldflags="-s -w" -o bin/pulsebar ./cmd/exporter

build-menubar:
	./menubar/build.sh

test:
	go vet ./...
	go test -race -v ./...

install-menubar: build-menubar
	launchctl bootout gui/$$(id -u)/com.peter.muse-monitor 2>/dev/null || true
	launchctl bootout gui/$$(id -u)/com.peter.muse-exporter 2>/dev/null || true
	launchctl bootout gui/$$(id -u)/com.peter.pulsebar 2>/dev/null || true
	rm -f ~/Library/LaunchAgents/com.peter.muse-monitor.plist ~/Library/LaunchAgents/com.peter.muse-exporter.plist ~/Library/LaunchAgents/com.peter.pulsebar.plist
	rm -rf /Applications/MuseMonitor.app /Applications/PulseBar.app
	cp -R menubar/build/PulseBar.app /Applications/PulseBar.app
	cp launchd/dev.gaecoli.pulsebar.plist ~/Library/LaunchAgents/dev.gaecoli.pulsebar.plist
	launchctl bootout gui/$$(id -u)/dev.gaecoli.pulsebar 2>/dev/null || true
	sleep 1
	launchctl bootstrap gui/$$(id -u) ~/Library/LaunchAgents/dev.gaecoli.pulsebar.plist

clean:
	rm -rf bin/ menubar/build/
