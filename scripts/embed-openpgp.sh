#!/bin/bash
set -euo pipefail

export PATH="$PATH:/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin"
if ! command -v go >/dev/null; then
    echo 'error: Go 1.26 or later is required to build the bundled OpenPGP engine.' >&2
    exit 1
fi

export GOWORK=off GOTOOLCHAIN=local CGO_ENABLED=0 GOOS=darwin
case "$(go env GOVERSION)" in
    go1.26|go1.26.[0-9]|go1.26.10|go1.26.11) export GOTOOLCHAIN=go1.26.12 ;;
    go1.27|go1.27.[0-4]) export GOTOOLCHAIN=go1.27.5 ;;
esac
cd "$SRCROOT/Vendor/OpenPGP"
helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
licenses="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/OpenPGP"
mkdir -p "$helpers" "$licenses"
staging="$(mktemp -d "$TARGET_TEMP_DIR/openpgp.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
binaries=()
for arch in ${ARCHS:-$(uname -m)}; do
    case "$arch" in
        arm64) go_arch=arm64 ;;
        x86_64) go_arch=amd64 ;;
        *) echo "error: Unsupported OpenPGP architecture $arch" >&2; exit 1 ;;
    esac
    GOARCH="$go_arch" go build -mod=readonly -trimpath -buildvcs=false -ldflags='-s -w' \
        -o "$staging/$arch" .
    binaries+=("$staging/$arch")
done
if [[ "${#binaries[@]}" -gt 1 ]]; then
    xcrun lipo -create "${binaries[@]}" -output "$staging/universal"
    binaries=("$staging/universal")
fi
install -m 755 "${binaries[0]}" "$helpers/oneclick-pgp"

go_root="$(go env GOROOT)"
go_license="$go_root/LICENSE"
if [[ ! -f "$go_license" ]]; then
    go_license="$(dirname "$go_root")/LICENSE"
fi
install -m 644 "$go_license" "$licenses/Go-LICENSE"
if [[ -f "$go_root/PATENTS" ]]; then
    install -m 644 "$go_root/PATENTS" "$licenses/Go-PATENTS"
fi
modules="$(go list -mod=readonly -m -f '{{.Path}} {{.Dir}}' all)"
while read -r module directory; do
    case "$module" in
        github.com/ProtonMail/go-crypto) label=go-crypto ;;
        github.com/cloudflare/circl) label=circl ;;
        golang.org/x/crypto) label=x-crypto ;;
        golang.org/x/sys) label=x-sys ;;
        *) continue ;;
    esac
    install -m 644 "$directory/LICENSE" "$licenses/$label-LICENSE"
    if [[ -f "$directory/PATENTS" ]]; then
        install -m 644 "$directory/PATENTS" "$licenses/$label-PATENTS"
    fi
done <<< "$modules"

if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
    codesign --force --options runtime --timestamp=none --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" \
        --entitlements "$SRCROOT/Vendor/7zip/7zz.entitlements" "$helpers/oneclick-pgp"
fi
