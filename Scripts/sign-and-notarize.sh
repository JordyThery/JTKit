#!/bin/zsh
# Archives a Mac app from its own project, exports it with Developer ID,
# notarizes and staples it, checks it and makes the zip for the GitHub release.
#
# Run it only when Jordy asked for this app by name in this conversation, after
# his hand check (~/Developer/_rules/release-steps.md). It uploads the app to Apple’s
# notary service and nothing else: no tag, no GitHub release, no App Store.
#
# From the app’s folder:
#   …/JTKit/Scripts/sign-and-notarize.sh --app "<name>" --version X.Y.Z --zip <name>.zip
#
#   --app <name>       the app Jordy named; must be the built app’s name (“Checkpoint”)
#   --version X.Y.Z    must be the built app’s CFBundleShortVersionString
#   --zip <file name>  the zip’s name from the app’s CLAUDE.md or its file in
#                      ~/Developer/_rules/apps/
#   --project <path>   the app’s .xcodeproj (default: the only one in this folder)
#   --scheme <name>    default: the project’s name
#   --archs <list>     the architectures the app must have, for example arm64 (optional)
#   --sequester        make the zip with ditto’s --sequesterRsrc
#   --check            only check what signing needs on this Mac; signs and uploads nothing
#
# Everything lands in a new folder, ~/Developer/_releases/<name>-<version>-<time>:
# the archive, the exported app, the logs and the zip. Passwords: none are asked
# for or printed. notarytool reads the Keychain profile “jordy-notary”, which
# Jordy saved himself, and codesign uses his Developer ID certificate.
#
# Every program inside the app is checked, also inside its zip archives (Jamf
# Deployer’s provider plugins): signed with the team’s Developer ID, hardened
# runtime, secure timestamp. That runs before the upload.

set -u
setopt pipe_fail null_glob

TEAM="K3LQ9NPBMG"
PROFILE="jordy-notary"
RELEASES="${JTKIT_RELEASES:-$HOME/Developer/_releases}"

fail() { print -u2 -r -- "STOPPED: $*"; exit 1 }
step() { print -r -- "==> $*" }

APP="" VERSION="" ZIP="" PROJECT="" SCHEME="" ARCHS="" SEQUESTER=0 CHECK=0
while (( $# )); do
    case "$1" in
        --app|--version|--zip|--project|--scheme|--archs)
            (( $# >= 2 )) || fail "$1 needs a value"
            case "$1" in
                --app) APP="$2" ;;
                --version) VERSION="$2" ;;
                --zip) ZIP="$2" ;;
                --project) PROJECT="$2" ;;
                --scheme) SCHEME="$2" ;;
                --archs) ARCHS="$2" ;;
            esac
            shift 2 ;;
        --sequester) SEQUESTER=1; shift ;;
        --check) CHECK=1; shift ;;
        *) fail "Unknown option $1" ;;
    esac
done

# MARK: What signing needs

step "Checking the certificate and the notary profile"
missing=()
security find-identity -v -p codesigning | grep "Developer ID Application" | grep -q "($TEAM)" \
    || missing+=("no Developer ID Application certificate for team $TEAM in the Keychain")
xcrun notarytool history --keychain-profile "$PROFILE" > /dev/null 2>&1 \
    || missing+=("the notary profile “$PROFILE” doesn’t answer (not saved yet, or no connection)")
if (( ${#missing} )); then
    for line in "${missing[@]}"; do print -u2 -r -- "  - $line"; done
    fail "this Mac can’t sign and notarize yet"
fi
if (( CHECK )); then print "This Mac can sign and notarize."; exit 0; fi

[[ -n "$APP" && -n "$VERSION" && -n "$ZIP" ]] || fail "--app, --version and --zip are needed"
[[ "$ZIP" == *.zip && "$ZIP" != */* ]] || fail "--zip is a file name that ends in .zip"
if [[ -z "$PROJECT" ]]; then
    projects=(*.xcodeproj)
    (( ${#projects} == 1 )) || fail "${#projects} projects in this folder; name one with --project"
    PROJECT="${projects[1]}"
fi
[[ -d "$PROJECT" ]] || fail "no project at $PROJECT"
SCHEME="${SCHEME:-${PROJECT:t:r}}"
SOURCE="${PROJECT:A:h}"
changes="$(git -C "$SOURCE" status --porcelain)" || fail "$SOURCE isn’t a git repository"
[[ -z "$changes" ]] || fail "uncommitted changes in $SOURCE; a release is built from a commit"
COMMIT="$(git -C "$SOURCE" rev-parse --short HEAD)"

OUT="$RELEASES/${APP// /-}-$VERSION-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RELEASES" && mkdir "$OUT" && mkdir "$OUT/logs" "$OUT/inside" "$OUT/copy" || fail "can’t make $OUT"
OUT="${OUT:A}"
print -r -- "$APP $VERSION, commit $COMMIT, in $OUT"

# MARK: Checks

version_of() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist" }

# One program: Developer ID of the team, hardened runtime, secure timestamp.
check_program() {
    local details
    codesign --verify --strict "$1" 2>/dev/null || { print -u2 -r -- "  - no valid signature: $2"; return 1 }
    details="$(codesign -dvvv "$1" 2>&1)"
    [[ "$details" == *"Authority=Developer ID Application: "* && "$details" == *"TeamIdentifier=$TEAM"* ]] \
        || { print -u2 -r -- "  - not signed with the team’s Developer ID: $2"; return 1 }
    [[ "$details" == *flags=*runtime* ]] || { print -u2 -r -- "  - no hardened runtime: $2"; return 1 }
    [[ "$details" == *"Timestamp="* ]] || { print -u2 -r -- "  - no secure timestamp: $2"; return 1 }
}

# Every program under $1, and in the zip archives there; $2 names it in messages.
# Counts in PROGRAMS and BAD.
check_programs_in() {
    local file dir
    while IFS= read -r -d '' file; do
        if [[ "$file" == *.zip ]]; then
            dir="$(mktemp -d "$OUT/inside/zip.XXXXXX")" && ditto -x -k "$file" "$dir" \
                || { print -u2 -r -- "  - can’t open $2${file#$1}"; (( BAD++ )); continue }
            check_programs_in "$dir" "$2${file#$1} › "
        elif [[ "$(file -b "$file")" == *Mach-O* ]]; then
            (( PROGRAMS++ ))
            check_program "$file" "$2${file#$1}" || (( BAD++ ))
        fi
    done < <(find "$1" -type f -print0)
}

# The finished app: version, signature, Gatekeeper, the stapled ticket.
check_app() {
    [[ "$(version_of "$1")" == "$VERSION" ]] || fail "the app says version $(version_of "$1"), not $VERSION"
    codesign --verify --deep --strict "$1" || fail "codesign doesn’t accept $1"
    spctl -a -vv -t exec "$1" || fail "Gatekeeper (spctl) doesn’t accept $1"
    xcrun stapler validate "$1" || fail "no valid stapled ticket on $1"
}

# MARK: Archive and export

step "Archiving ($SCHEME, against the published packages)"
xcodebuild archive -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination "generic/platform=macOS" -archivePath "$OUT/App.xcarchive" > "$OUT/logs/archive.log" 2>&1 \
    || { grep "error:" "$OUT/logs/archive.log" | head -20 >&2; fail "the archive failed ($OUT/logs/archive.log)" }

step "Exporting with Developer ID"
OPTIONS="$OUT/exportOptions.plist"
plutil -create xml1 "$OPTIONS" \
    && plutil -insert method -string developer-id "$OPTIONS" \
    && plutil -insert teamID -string "$TEAM" "$OPTIONS" \
    && plutil -insert signingStyle -string automatic "$OPTIONS" || fail "can’t write $OPTIONS"
xcodebuild -exportArchive -archivePath "$OUT/App.xcarchive" -exportOptionsPlist "$OPTIONS" \
    -exportPath "$OUT/export" -allowProvisioningUpdates > "$OUT/logs/export.log" 2>&1 \
    || { grep "error:" "$OUT/logs/export.log" | head -20 >&2; fail "the export failed ($OUT/logs/export.log)" }

BUILT="$OUT/export/$APP.app"
[[ -d "$BUILT" ]] || fail "the export has no $APP.app; was this the app Jordy named?"
[[ "$(version_of "$BUILT")" == "$VERSION" ]] || fail "the app says version $(version_of "$BUILT"), not $VERSION"
if [[ -n "$ARCHS" ]]; then
    found="$(lipo -archs "$BUILT/Contents/MacOS/$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$BUILT/Contents/Info.plist")")"
    [[ "$found" == "$ARCHS" ]] || fail "the app is built for $found, not $ARCHS"
fi

step "Checking every program inside the app"
codesign --verify --deep --strict "$BUILT" || fail "codesign doesn’t accept the exported app"
PROGRAMS=0 BAD=0
check_programs_in "$BUILT" "$APP.app"
(( PROGRAMS > 0 )) || fail "no programs found in the app"
(( BAD == 0 )) || fail "$BAD of the app’s programs aren’t signed as a release needs; nothing was sent to Apple"
print -r -- "$PROGRAMS programs, all signed with the team’s Developer ID"

# MARK: Notarize and staple

step "Notarizing (usually a few minutes)"
ditto -c -k --keepParent "$BUILT" "$OUT/upload.zip" || fail "can’t make the upload"
xcrun notarytool submit "$OUT/upload.zip" --keychain-profile "$PROFILE" --wait \
    --output-format json > "$OUT/logs/notary.json" 2> "$OUT/logs/notary.err"
sent=$?
id="$(plutil -extract id raw -o - "$OUT/logs/notary.json" 2>/dev/null)" || id=""
answer="$(plutil -extract status raw -o - "$OUT/logs/notary.json" 2>/dev/null)" || answer=""
if (( sent )) || [[ "$answer" != Accepted ]]; then
    [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" "$OUT/logs/notary-log.json"
    fail "Apple didn’t accept the app (${answer:-no answer}); see $OUT/logs"
fi
print -r -- "Accepted ($id)"
xcrun stapler staple "$BUILT" || fail "stapling failed"

# MARK: Check and zip

step "Checking the app"
check_app "$BUILT"
step "Making $ZIP and checking a copy from it"
flags=(-c -k --keepParent)
(( SEQUESTER )) && flags=(-c -k --sequesterRsrc --keepParent)
ditto "${flags[@]}" "$BUILT" "$OUT/$ZIP" || fail "can’t make $ZIP"
ditto -x -k "$OUT/$ZIP" "$OUT/copy" || fail "can’t open $ZIP"
check_app "$OUT/copy/$APP.app"

step "Done: signed, notarized and stapled. Nothing is published."
print -r -- "App:     $APP $VERSION ($(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$BUILT/Contents/Info.plist")), commit $COMMIT"
print -r -- "Zip:     $OUT/$ZIP"
print -r -- "SHA-256: $(shasum -a 256 "$OUT/$ZIP" | cut -d' ' -f1)"
