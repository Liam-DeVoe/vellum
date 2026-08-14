set shell := ["bash", "-cu"]

project   := "vellum.xcodeproj"
scheme    := "vellum"
config    := "Debug"
ddata     := "build"
app       := ddata / "Build/Products" / config / (scheme + ".app")
release_app   := ddata / "Build/Products/Release" / (scheme + ".app")
installed := "/Applications" / (scheme + ".app")

xcb       := "xcodebuild -project " + project + " -scheme " + scheme + " -derivedDataPath " + ddata
lsregister     := "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
# Canonical bundle id for the installed app. Release builds use a distinct
# `.release` id (see pbxproj) so a bare `just build --config release` can never
# collide with /Applications for file associations; deploy overrides it back to
# this canonical id so the installed copy is the sole owner of the association.
production_id   := "playground.vellum"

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
        {{xcb}} -configuration "$cfg" build; \
    else \
        {{xcb}} -configuration "$cfg" build 2>&1 | grep -E "(error|warning):"; exit ${PIPESTATUS[0]}; \
    fi

run: build
    open "{{app}}"

deploy:
    @{{xcb}} -configuration Release PRODUCT_BUNDLE_IDENTIFIER={{production_id}} build 2>&1 | grep -E "(error|warning):"; exit ${PIPESTATUS[0]}
    rm -rf "{{installed}}"
    cp -R "{{release_app}}" "{{installed}}"
    -{{lsregister}} -u "{{release_app}}"
    rm -rf "{{release_app}}"
    {{lsregister}} -f "{{installed}}"

test:
    {{xcb}} -destination "platform=macOS" test

# Performance harness. Compiled straight from the app sources so it cannot drift
# from what ships. `just bench --huge` adds million-line corpora;
# `just bench --file path/to/file.txt` measures a real document.
bench *args:
    @mkdir -p {{ddata}}/bench
    @srcs=$(ls vellum/*.swift | grep -v '/main\.swift$'); \
    swiftc -O -whole-module-optimization -o {{ddata}}/bench/vellum-bench \
        $srcs Benchmarks/main.swift \
        -framework AppKit -framework CoreText
    @{{ddata}}/bench/vellum-bench {{args}}

clean:
    rm -rf {{ddata}}

lint:
    swift-format lint --recursive vellum
    swiftlint lint

lint-full: lint
    @{{xcb}} -configuration {{config}} build > build.log 2>&1
    swiftlint analyze --compiler-log-path build.log

format:
    swift-format format --in-place --recursive vellum
