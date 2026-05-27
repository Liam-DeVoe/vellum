# Convenience recipes that wrap xcodebuild. Run `just` to list.

project   := "unnamed-editor.xcodeproj"
scheme    := "unnamed-editor"
config    := "Debug"
ddata     := "build"
app       := ddata / "Build/Products" / config / (scheme + ".app")

# Build the app (Debug). Filters output to errors/warnings/result.
build:
    @set -o pipefail; xcodebuild \
        -project {{project}} \
        -scheme  {{scheme}} \
        -configuration {{config}} \
        -derivedDataPath {{ddata}} \
        build 2>&1 \
        | grep -E "(error|warning):|BUILD (SUCCEEDED|FAILED)" \
        || echo "✓ build succeeded (no errors or warnings)"

# Build (Release).
build-release:
    xcodebuild \
        -project {{project}} \
        -scheme  {{scheme}} \
        -configuration Release \
        -derivedDataPath {{ddata}} \
        build

# Print the full build log instead of filtering. Useful when the build itself
# is misbehaving (link errors, missing frameworks, etc.).
build-verbose:
    xcodebuild \
        -project {{project}} \
        -scheme  {{scheme}} \
        -configuration {{config}} \
        -derivedDataPath {{ddata}} \
        build

# Build then launch the .app.
run: build
    open "{{app}}"

# Launch the most recently built .app without rebuilding.
launch:
    open "{{app}}"

# Run unit + UI tests.
test:
    xcodebuild test \
        -project {{project}} \
        -scheme  {{scheme}} \
        -destination "platform=macOS" \
        -derivedDataPath {{ddata}}

# Wipe local build outputs (does not touch ~/Library/Developer/Xcode/DerivedData).
clean:
    rm -rf {{ddata}}

# Open the project in Xcode.
xcode:
    open {{project}}

# Lint sources (requires `brew install swift-format`).
lint:
    @if command -v swift-format >/dev/null; then \
        swift-format lint --recursive unnamed-editor; \
    else \
        echo "swift-format not installed: brew install swift-format"; exit 1; \
    fi

# Format sources in place (requires `brew install swift-format`).
format:
    @if command -v swift-format >/dev/null; then \
        swift-format format --in-place --recursive unnamed-editor; \
    else \
        echo "swift-format not installed: brew install swift-format"; exit 1; \
    fi
