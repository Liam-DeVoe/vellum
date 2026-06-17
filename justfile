set shell := ["bash", "-cu"]

project   := "vellum.xcodeproj"
scheme    := "vellum"
config    := "Debug"
ddata     := "build"
app       := ddata / "Build/Products" / config / (scheme + ".app")
rel_app   := ddata / "Build/Products/Release" / (scheme + ".app")
installed := "/Applications" / (scheme + ".app")

xcb       := "xcodebuild -project " + project + " -scheme " + scheme + " -derivedDataPath " + ddata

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

deploy: (build "--config" "release")
    rm -rf "{{installed}}"
    cp -R "{{rel_app}}" "{{installed}}"

test:
    {{xcb}} -destination "platform=macOS" test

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
