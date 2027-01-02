.PHONY: all build build-menubar install-menubar setup-signing test soak clean

all: build

build: build-menubar

test:
	@mkdir -p menubar/build
	swiftc -parse-as-library -DPULSEBAR_TESTING \
		-lsqlite3 \
		-framework IOKit \
		-framework CoreAudio \
		menubar/Sources/Models/PolicyConstants.swift \
		menubar/Sources/Models/TelemetryModels.swift \
		menubar/Sources/Theme/Localization.swift \
		menubar/Sources/Theme/DesignSystem.swift \
		menubar/Sources/Models/AlertPolicy.swift \
		menubar/Sources/Models/ProcessCatalog.swift \
		menubar/Sources/Services/SelfCheckService.swift \
		menubar/Sources/Services/SystemMaintenanceService.swift \
		menubar/Sources/Services/DiskAnalyzerService.swift \
		menubar/Sources/Services/AppUninstallerService.swift \
		menubar/Sources/Services/EgressGeoService.swift \
		menubar/Sources/Services/ChromeShieldService.swift \
		menubar/Sources/Services/MachMetricsService.swift \
		menubar/Sources/Services/SystemProcessSampler.swift \
		menubar/Sources/Services/PrivacyMonitorService.swift \
		menubar/Sources/Services/AITokenLedgerService.swift \
		menubar/Sources/Services/AITokenLedgerService+Scanner.swift \
		menubar/Sources/Services/AITokenLedgerService+Reports.swift \
		menubar/Sources/Services/AIProjectAttributionService.swift \
		tests/run_tests.swift \
		-o menubar/build/pulsebar-tests
	@TMP_HOME=$$(mktemp -d /tmp/pulsebar-test-home.XXXXXX); \
		trap 'rm -rf "$$TMP_HOME"' EXIT; \
		HOME="$$TMP_HOME" CFFIXED_USER_HOME="$$TMP_HOME" ./menubar/build/pulsebar-tests

soak:
	./scripts/soak.sh

setup-signing:
	chmod +x ./scripts/setup-signing.sh
	./scripts/setup-signing.sh

build-menubar:
	chmod +x ./menubar/build.sh
	./menubar/build.sh

install-menubar: build-menubar
	launchctl bootout gui/$$(id -u)/com.peter.muse-monitor 2>/dev/null || true
	launchctl bootout gui/$$(id -u)/com.peter.muse-exporter 2>/dev/null || true
	launchctl bootout gui/$$(id -u)/com.peter.pulsebar 2>/dev/null || true
	launchctl bootout gui/$$(id -u)/dev.gaecoli.pulsebar 2>/dev/null || true
	rm -f ~/Library/LaunchAgents/com.peter.muse-monitor.plist ~/Library/LaunchAgents/com.peter.muse-exporter.plist ~/Library/LaunchAgents/com.peter.pulsebar.plist ~/Library/LaunchAgents/dev.gaecoli.pulsebar.plist
	pkill -x pulsebar-daemon 2>/dev/null || true
	pkill -x PulseBarUI 2>/dev/null || true
	pkill -x PulseBar 2>/dev/null || true
	sleep 0.5
	rm -rf /Applications/MuseMonitor.app /Applications/PulseBar.app
	cp -R menubar/build/PulseBar.app /Applications/PulseBar.app
	@if [ -d "/opt/homebrew/bin" ] && [ -w "/opt/homebrew/bin" ]; then ln -sf /Applications/PulseBar.app/Contents/MacOS/PulseBar /opt/homebrew/bin/pulsebar; fi
	@if [ -d "/usr/local/bin" ] && [ -w "/usr/local/bin" ]; then ln -sf /Applications/PulseBar.app/Contents/MacOS/PulseBar /usr/local/bin/pulsebar; fi
	open -g /Applications/PulseBar.app

clean:
	rm -rf dist/ menubar/build/
