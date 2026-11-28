set shell := ["bash", "-cu"]

project   := "vellum.xcodeproj"
scheme    := "vellum"
config    := "Debug"
installed := "/Applications" / (scheme + ".app")

# Every xcodebuild goes through scripts/ddata-slot, which hands the invocation
# an exclusive derived-data directory as $DDATA from a slot pool under $TMPDIR
# (`ddata-slot --root` prints its location). Concurrent builds sharing one
# derived-data dir serialize or deadlock on xcodebuild's build database lock,
# and this must hold even when the caller doesn't know that (parallel agents,
# a test run next to a build).
xcb       := 'xcodebuild -project ' + project + ' -scheme ' + scheme + ' -derivedDataPath "$DDATA"'
slot      := "scripts/ddata-slot"
lsregister     := "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
# Canonical bundle id for the installed app. Release builds use a distinct
# `.release` id (see pbxproj) so a bare `just build --config release` can never
# collide with /Applications for file associations; deploy overrides it back to
# this canonical id so the installed copy is the sole owner of the association.
production_id   := "tybug.vellum"

# Debug build, output filtered to errors/warnings. `--config release` builds Release; `--verbose` shows the full xcodebuild log.
build *args:
    @cfg="{{config}}"; verbose=""; want_cfg=""; \
    for a in {{args}}; do \
        if [ -n "$want_cfg" ]; then cfg="$a"; want_cfg=""; continue; fi; \
        case "$a" in \
            --verbose) verbose=1 ;; \
            --config) want_cfg=1 ;; \
            *) cfg="$a" ;; \
        esac; \
    done; \
    case "$cfg" in debug) cfg=Debug ;; release) cfg=Release ;; esac; \
    if [ -n "$verbose" ]; then \
        cfg="$cfg" {{slot}} '{{xcb}} -configuration "$cfg" build'; \
    else \
        cfg="$cfg" {{slot}} '{{xcb}} -configuration "$cfg" build 2>&1 | grep -E "(error|warning):"; exit ${PIPESTATUS[0]}'; \
    fi

# Build and open must happen under one slot hold so `open` targets the app the
# build just produced, wherever the pool placed it.
# Build and open the app.
run:
    @{{slot}} '{{xcb}} -configuration {{config}} build 2>&1 | grep -E "(error|warning):"; test ${PIPESTATUS[0]} -eq 0 && open "$DDATA/Build/Products/{{config}}/{{scheme}}.app"'

# Release build installed to /Applications under the canonical bundle id.
deploy:
    @{{slot}} '{{xcb}} -configuration Release PRODUCT_BUNDLE_IDENTIFIER={{production_id}} build 2>&1 | grep -E "(error|warning):"; test ${PIPESTATUS[0]} -eq 0 || exit 1; release_app="$DDATA/Build/Products/Release/{{scheme}}.app"; rm -rf "{{installed}}"; cp -R "$release_app" "{{installed}}"; {{lsregister}} -u "$release_app" || true; rm -rf "$release_app"; {{lsregister}} -f "{{installed}}"'

# Run vellumTests.
test:
    {{slot}} '{{xcb}} -destination "platform=macOS" test'

# Runs against a Release build — Debug numbers are dominated by -Onone
# overhead. ENABLE_TESTABILITY keeps `@testable import VellumCore` working under
# Release. No checked-in baselines; compare against a previous run.
# Whole-workload CPU numbers (typing burst, scrolling, find-as-you-type).
perf:
    @{{slot}} '{{xcb}} -configuration Release ENABLE_TESTABILITY=YES -destination "platform=macOS" build-for-testing 2>&1 | grep -E "(error|warning):"; test ${PIPESTATUS[0]} -eq 0 || exit 1; rm -rf "$DDATA/perf.xcresult"; run=$(ls -t "$DDATA"/Build/Products/*.xctestrun | head -1); xcodebuild test-without-building -xctestrun "$run" -destination "platform=macOS" -only-testing:vellumTests/EditorPerformanceTests -resultBundlePath "$DDATA/perf.xcresult" 2>&1 | grep -iE "test (suite|case)|error:"; test ${PIPESTATUS[0]} -eq 0 || exit 1; python3 Benchmarks/perf_report.py "$DDATA/perf.xcresult"'

# Compiled straight from the VellumCore sources so it cannot drift from what ships.
# Single-operation timings. `--huge` adds million-line corpora; `--file <path>` measures a real document.
bench *args:
    @{{slot}} 'mkdir -p "$DDATA/bench"; srcs=$(ls VellumCore/Sources/VellumCore/*.swift); swiftc -O -whole-module-optimization -o "$DDATA/bench/vellum-bench" $srcs Benchmarks/main.swift -framework AppKit -framework CoreText && "$DDATA/bench/vellum-bench" {{args}}'

# Wipe this checkout's derived-data slots.
clean:
    rm -rf "$({{slot}} --root)" build build.lock build-* build-agents

# swift-format + swiftlint (`brew install swift-format swiftlint`).
lint:
    swift-format lint --recursive vellum VellumCore/Sources
    swiftlint lint

# lint, plus `swiftlint analyze` for analyzer-only rules.
lint-full: lint
    @{{slot}} '{{xcb}} -configuration {{config}} build > build.log 2>&1'
    swiftlint analyze --compiler-log-path build.log

# Rewrite sources in place with swift-format.
format:
    swift-format format --in-place --recursive vellum VellumCore/Sources

# Open the project in Xcode.
xcode:
    open {{project}}
