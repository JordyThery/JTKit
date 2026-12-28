#!/bin/zsh
# One UI test or release check at a time on this Mac, across all apps and
# sessions. Runs a command while holding the lock that release checks take
# themselves (rc_lock in release-check-lib.sh), and waits while another holds it.
#
#   Scripts/test-lock.sh "<who>" <command> [arguments…]
#   Scripts/test-lock.sh "Checkpoint UI test" xcodebuild test … -only-testing:…
#   Scripts/test-lock.sh --status      who holds the lock (exit status 0: free, 1: taken)
#
# Answers with the command’s own exit status (1 for a command’s 75), or 75
# when the lock didn’t come free in time: JTKIT_TEST_LOCK_WAIT seconds,
# 4 hours unless set; 0 doesn’t wait.
#
# A script under the lock may start another that takes it too: the inner one
# sees JTKIT_TEST_LOCK_HELD and runs at once. An app’s release-check.sh that
# loads release-check-lib.sh doesn’t belong in here: it takes the lock itself,
# and stops when it’s taken.
#
# The holder’s process ID and name are in release-check.lock.test-owner, not in
# .owner: that file tells the live gateway and the app under the live-check
# switch that a release check is running, which a UI test isn’t. The file is
# emptied afterwards; one left by a stopped run names a process that’s gone,
# which counts as no holder.

STATE="$HOME/Library/Application Support/JTKit Release Check/state"
LOCK="$STATE/release-check.lock"
OWNER="$LOCK.test-owner"

holder() {
    local file line
    for file in "$LOCK.owner" "$OWNER"; do
        line="$(cat "$file" 2>/dev/null)"
        [[ -n "$line" ]] && kill -0 "${line%% *}" 2>/dev/null \
            && { print -r -- "${line#* } (process ${line%% *})"; return }
    done
    print -r -- "another test"
}

case "$1" in
    --status)
        [[ -e "$LOCK" ]] || { print "free"; exit 0 }
        if /usr/bin/lockf -k -s -t 0 "$LOCK" /usr/bin/true; then print "free"; exit 0; fi
        print -r -- "taken by $(holder)"; exit 1 ;;
    --locked)
        # Started by lockf below, which holds the lock until this ends.
        who="$2"; shift 2
        print -r -- "$$ $who" > "$OWNER"
        export JTKIT_TEST_LOCK_HELD=$$
        "$@"
        result=$?
        : > "$OWNER"
        (( result == 75 )) && result=1
        exit $result ;;
esac
if (( $# < 2 )); then
    print -u2 "Usage: $0 \"<who>\" <command> [arguments…]   or   $0 --status"
    exit 2
fi

# Inside a command that already holds the lock.
if [[ -n "$JTKIT_TEST_LOCK_HELD" && "$(cat "$OWNER" 2>/dev/null)" == "$JTKIT_TEST_LOCK_HELD "* ]] \
    && kill -0 "$JTKIT_TEST_LOCK_HELD" 2>/dev/null; then
    shift
    exec "$@"
fi

mkdir -p "$STATE" && chmod 700 "$STATE" || exit 73
SELF="${0:A}"
/usr/bin/lockf -s -t 0 "$LOCK" "$SELF" --locked "$@"
result=$?
(( result == 75 )) || exit $result
limit="${JTKIT_TEST_LOCK_WAIT:-14400}"
(( limit > 0 )) || { print -u2 -r -- "The test lock is taken by $(holder)."; exit 75 }
print -u2 -r -- "Waiting for the test lock, taken by $(holder)."
/usr/bin/lockf -s -t "$limit" "$LOCK" "$SELF" --locked "$@"
result=$?
(( result == 75 )) && print -u2 -r -- "The test lock is still taken by $(holder); stopped waiting."
exit $result
