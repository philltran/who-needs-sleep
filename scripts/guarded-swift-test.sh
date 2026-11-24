#!/bin/bash
# Runs `swift test` with a wall-clock limit and a memory cap, so a test that
# never ends, such as a RED step against a loop with no way out, can't take
# the Mac down with it.
#
# swift test runs the tests in a separate swiftpm-testing-helper process, and
# killing swift test alone leaves that helper running with nothing to stop it.
# So this script starts swift test in its own process group and watches that
# group and every descendant. When a limit is hit, it kills all of them. When
# the run ends on its own, it kills anything of the run's still left over.
#
#   scripts/guarded-swift-test.sh [swift test arguments...]
#
# Limits come from the environment:
#   WNS_TEST_TIME_LIMIT    seconds before the run is killed (default 300)
#   WNS_TEST_MEMORY_LIMIT  MB of resident memory the run may use (default 8192)
#
# Exits with swift test's own status, or 124 when a limit killed the run.

set -u

time_limit=${WNS_TEST_TIME_LIMIT:-300}
memory_limit=${WNS_TEST_MEMORY_LIMIT:-8192}
memory_limit_kb=$((memory_limit * 1024))

say() { echo "guarded-swift-test: $*" >&2; }

leftovers=$(pgrep -fl swiftpm-testing-helper)
if [ -n "$leftovers" ]; then
    say "swiftpm-testing-helper processes are already running:"
    echo "$leftovers" >&2
    say "if one was left by an earlier run that was killed, end it before trusting this run."
fi

# Job control puts the background job in a process group of its own, whose id
# is the job's pid.
set -m
swift test "$@" &
group=$!
set +m

# Prints the run's total resident memory in KB, then the pid of every process
# in the run: the process group plus all descendants, even any that left the
# group.
run_processes() {
    ps -A -o pid=,ppid=,pgid=,rss= | awk -v group="$group" '
        {
            pid[NR] = $1; ppid[NR] = $2; rss[NR] = $4
            if ($3 == group || $1 == group) member[$1] = 1
        }
        END {
            do {
                added = 0
                for (i = 1; i <= NR; i++)
                    if (!(pid[i] in member) && (ppid[i] in member)) { member[pid[i]] = 1; added = 1 }
            } while (added)
            total = 0; pids = ""
            for (i = 1; i <= NR; i++)
                if (pid[i] in member) { total += rss[i]; pids = pids " " pid[i] }
            print total pids
        }'
}

kill_run() {
    # Word splitting is wanted: the first word is the memory total.
    # shellcheck disable=SC2046
    set -- $(run_processes)
    shift
    if [ $# -gt 0 ]; then
        kill -KILL "$@" 2>/dev/null
    fi
    kill -KILL -- "-$group" 2>/dev/null
}

trap 'say "interrupted; killing the run"; kill_run; exit 130' INT TERM HUP

started=$SECONDS
breach=""
while kill -0 "$group" 2>/dev/null; do
    if [ $((SECONDS - started)) -ge "$time_limit" ]; then
        breach="the run passed its ${time_limit}s time limit (WNS_TEST_TIME_LIMIT)"
        break
    fi
    read -r memory_kb _ <<<"$(run_processes)"
    if [ "${memory_kb:-0}" -ge "$memory_limit_kb" ]; then
        breach="the run used $((memory_kb / 1024)) MB, over its ${memory_limit} MB cap (WNS_TEST_MEMORY_LIMIT)"
        break
    fi
    sleep 1
done

if [ -n "$breach" ]; then
    say "$breach; killing swift test and its swiftpm-testing-helper"
    kill_run
    wait "$group" 2>/dev/null
    exit 124
fi

wait "$group"
status=$?

# swift test has ended. Anything of its process group still running was left
# behind, so end it too.
read -r _ stragglers <<<"$(run_processes)"
if [ -n "$stragglers" ]; then
    say "swift test left processes running ($stragglers); killing them"
    kill_run
fi

exit "$status"
