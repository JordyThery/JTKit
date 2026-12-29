#!/bin/zsh
# Keeps UI tests and release checks on this Mac out of each other’s way, across
# all apps and sessions. Runs a command while holding a lock, and waits while
# another run holds it. There are two kinds:
#
# - A Mac app’s UI test uses the screen, so one runs at a time. It takes the
#   lock that release checks take themselves (rc_lock in release-check-lib.sh).
# - An iOS app’s UI test runs on the app’s own simulators (--simulator <app>):
#   one run per app, and at most two simulator runs at once. It doesn’t use the
#   screen, so it doesn’t wait for a Mac app’s test, or the other way around.
#
#   Scripts/test-lock.sh "<who>" <command> [arguments…]
#   Scripts/test-lock.sh "Checkpoint UI test" xcodebuild test … -only-testing:…
#   Scripts/test-lock.sh --simulator Muster "Muster UI test" xcodebuild test …
#   Scripts/test-lock.sh [--simulator <app>] --status   who is running; exit status 0: this kind can start, 1: it can’t
#   Scripts/test-lock.sh [--simulator <app>] --held     exit status 0: the caller runs under this lock, 1: it doesn’t
#
# Answers with the command’s own exit status, or 75 when the lock didn’t come
# free in time: JTKIT_TEST_LOCK_WAIT seconds, 4 hours unless set; 0 doesn’t wait.
#
# The command takes this script’s place and holds the lock itself, as an open
# file that everything it starts inherits. So a run that is stopped, also with
# kill -9, keeps the lock for as long as any part of it still runs, and there’s
# never a stale lock to remove. The other side of that: a helper that outlives
# its run keeps the lock too, until it ends.
#
# A script that takes the lock itself starts with this (with --simulator <app>
# on both lines for an iOS app). --held looks at the lock, not only at a
# variable; any other answer than 0 or 1 stops the script. Start it straight from
# a shell: a launcher that closes open files (Python, sudo, env -i) loses the
# lock, and a script inside then waits for its own run.
#
#   if [ -x "$TEST_LOCK" ]; then
#       "$TEST_LOCK" --held && held=0 || held=$?
#       case $held in 0) ;; 1) exec "$TEST_LOCK" "<who>" "$0" "$@" ;; *) exit "$held" ;; esac
#   fi
#
# An app’s release-check.sh that loads release-check-lib.sh doesn’t belong in
# here: it takes the lock itself, and stops when it’s taken.
#
# The holder’s process ID and name are in <lock>.test-owner, not in .owner: that
# file tells the live gateway and the app under the live-check switch that a
# release check is running, which a UI test isn’t. One left by an earlier run
# names a process that’s gone, which counts as no holder.

zmodload -F zsh/stat b:zstat || exit 70
STATE="$HOME/Library/Application Support/JTKit Release Check/state"
SCREEN="release-check.lock"
SLOTS=(simulator-1.lock simulator-2.lock)   # one for each simulator run at once

usage() {
    print -u2 -r -- "Usage: $ZSH_ARGZERO [--simulator <app>] \"<who>\" <command> [arguments…]   or   $ZSH_ARGZERO [--simulator <app>] --status | --held"
    exit 2
}

# Whether file descriptor $2 is open on the lock file $1 as it is now: a release
# check removes the file when it ends, and a lock on a removed file is worth nothing.
is_open_on() {
    local -a path_id fd_id
    zstat -A path_id +inode "$STATE/$1" 2>/dev/null && zstat -f "$2" -A fd_id +inode 2>/dev/null \
        && [[ "$path_id" == "$fd_id" ]]
}

# Takes the lock file $1 if it’s free and leaves it open, in $REPLY.
take() {
    local fd
    while exec {fd}>>"$STATE/$1"; do
        /usr/bin/lockf -s -t 0 "$fd" || { exec {fd}>&-; return 1 }
        is_open_on "$1" "$fd" && { REPLY=$fd; return 0 }
        exec {fd}>&-
    done
    exit 73
}

# Whether the lock file $1 is free; doesn’t keep it.
is_free() {
    [[ -e "$STATE/$1" ]] || return 0
    /usr/bin/lockf -k -s -t 0 "$STATE/$1" /usr/bin/true || return 1
}

# Whether this process inherited the lock $1 from the run it belongs to.
is_held() {
    local entry fd
    for entry in ${=JTKIT_TEST_LOCK_FDS}; do
        fd="${entry##*:}"
        [[ "${entry%:*}" == "$1" && "$fd" == <-> ]] && is_open_on "$1" "$fd" \
            && /usr/bin/lockf -s -t 0 "$fd" 2>/dev/null && return 0
    done
    return 1
}

holder() {
    local file line pid
    for file in "$STATE/$1.owner" "$STATE/$1.test-owner"; do
        line="$(cat "$file" 2>/dev/null)"
        [[ -n "$line" ]] && kill -0 "${line%% *}" 2>/dev/null \
            && { print -r -- "${line#* } (process ${line%% *})"; return }
    done
    # Its first process is gone, but something it started still runs.
    pid="$(/usr/sbin/lsof -t -- "$STATE/$1" 2>/dev/null | head -1)"
    [[ -n "$pid" ]] && { print -r -- "what’s left of a stopped run (process $pid, $(ps -o comm= -p "$pid"))"; return }
    print -r -- "another test"
}

status() {
    local slot running=()
    if is_free "$SCREEN"; then print "Mac apps: free"; else print -r -- "Mac apps: taken by $(holder "$SCREEN")"; fi
    for slot in $SLOTS; do is_free "$slot" || running+=("$(holder "$slot")"); done
    print -r -- "Simulators: $#running of $#SLOTS runs${running:+: ${(j:, :)running}}"
    [[ -n "$APP" ]] || { is_free "$SCREEN"; return }
    is_free "$LOCK" || { print -r -- "$APP: taken by $(holder "$LOCK")"; return 1 }
    (( $#running < $#SLOTS ))
}

# Takes every lock this run needs that it doesn’t have yet; $BLOCKED says what is in the way.
typeset -A HAVE
take_all() {
    local slot
    if [[ -z "${HAVE[$LOCK]}" ]]; then
        take "$LOCK" || { BLOCKED="$(holder "$LOCK")"; return 1 }
        HAVE[$LOCK]=$REPLY
    fi
    [[ -n "$APP" ]] || return 0
    for slot in $SLOTS; do take "$slot" && { HAVE[$slot]=$REPLY; return 0 }; done
    BLOCKED="$(holder $SLOTS[1]) and $(holder $SLOTS[2])"
    return 1
}

APP="" LOCK="$SCREEN"
if [[ "$1" == --simulator ]]; then
    APP="$2"
    [[ "$APP" == [[:alnum:]]* ]] || usage
    LOCK="simulator-app-${${(L)APP}//[^a-z0-9]/-}.lock"
    shift 2
fi
case "$1" in
    --status) (( $# == 1 )) || usage; status; exit ;;
    --held) (( $# == 1 )) || usage; is_held "$LOCK"; exit ;;
    -*) usage ;;
esac
(( $# >= 2 )) || usage

# Inside a run that already holds the lock.
if is_held "$LOCK"; then shift; exec "$@"; fi

mkdir -p "$STATE" && chmod 700 "$STATE" || exit 73
limit="${JTKIT_TEST_LOCK_WAIT:-14400}" SECONDS=0 tries=0 told=0
until take_all; do
    # Once more before giving up: --status in another session takes the lock for a moment.
    (( tries++ )) || { sleep 0.5; continue }
    if (( SECONDS >= limit )); then
        print -u2 -r -- "The test lock is ${${told:#0}:+still }taken by $BLOCKED."
        exit 75
    fi
    (( told )) || print -u2 -r -- "Waiting for the test lock, taken by $BLOCKED."
    told=1
    sleep 1
done

who="$1"; shift
for lock fd in ${(kv)HAVE}; do
    print -r -- "$$ $who" > "$STATE/$lock.test-owner"
    JTKIT_TEST_LOCK_FDS+=" $lock:$fd"
done
export JTKIT_TEST_LOCK_FDS
# Only for scripts from before --held: they look whether this is empty.
export JTKIT_TEST_LOCK_HELD=$$
exec "$@"
