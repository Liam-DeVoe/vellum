project   := "unnamed-editor.xcodeproj"
scheme    := "unnamed-editor"
config    := "Debug"
ddata     := "build"
app       := ddata / "Build/Products" / config / (scheme + ".app")

build:
    @set -o pipefail; xcodebuild \
        -project {{project}} \
        -scheme  {{scheme}} \
        -configuration {{config}} \
        -derivedDataPath {{ddata}} \
        build 2>&1 \
        | grep -E "(error|warning):|BUILD (SUCCEEDED|FAILED)" \
        || echo "✓ build succeeded (no errors or warnings)"

build-release:
    xcodebuild \
        -project {{project}} \
        -scheme  {{scheme}} \
        -configuration Release \
        -derivedDataPath {{ddata}} \
        build

build-verbose:
    xcodebuild \
        -project {{project}} \
        -scheme  {{scheme}} \
        -configuration {{config}} \
        -derivedDataPath {{ddata}} \
        build

run: build
    open "{{app}}"

test:
    xcodebuild test \
        -project {{project}} \
        -scheme  {{scheme}} \
        -destination "platform=macOS" \
        -derivedDataPath {{ddata}}

clean:
    rm -rf {{ddata}}

lint:
    swift-format lint --recursive unnamed-editor
    swiftlint lint

lint-full: lint
    @set -o pipefail; xcodebuild \
        -project {{project}} \
        -scheme  {{scheme}} \
        -configuration {{config}} \
        -derivedDataPath {{ddata}} \
        build > build.log 2>&1
    swiftlint analyze --compiler-log-path build.log

format:
    swift-format format --in-place --recursive unnamed-editor
