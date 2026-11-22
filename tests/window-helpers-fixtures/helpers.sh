# Assertion helpers for window-helpers.test.sh.
# Sourced by the test; POSIX sh, no external state beyond $B4_WORK.
# Only counts failures; the caller decides the final exit status.

b4_passed=0
b4_failed=0

b4_pass() {
    b4_passed=$((b4_passed + 1))
}

b4_fail() {
    b4_failed=$((b4_failed + 1))
    printf 'FAIL: %s\n' "$1" >&2
}

b4_assert_eq() { # name expected actual
    if [ "$2" = "$3" ]; then
        b4_pass
    else
        b4_fail "$1: expected [$2], got [$3]"
    fi
}

b4_assert_zero() { # name status
    b4_assert_eq "$1" 0 "$2"
}

b4_assert_nonzero() { # name status
    if [ "$2" -ne 0 ] 2>/dev/null; then
        b4_pass
    else
        b4_fail "$1: expected a nonzero status, got [$2]"
    fi
}

b4_expected_line() { # tool argv...
    printf '%s' "$1"
    shift
    for _b4_arg in "$@"; do printf '\t%s' "$_b4_arg"; done
}

b4_assert_call() { # name logfile index tool argv...
    _b4_name=$1
    _b4_file=$2
    _b4_index=$3
    _b4_tool=$4
    shift 4
    _b4_actual=$(sed -n "${_b4_index}p" "$_b4_file")
    _b4_want=$(b4_expected_line "$_b4_tool" "$@")
    if [ "$_b4_actual" = "$_b4_want" ]; then
        b4_pass
    else
        b4_fail "$_b4_name: argv line $_b4_index of ${_b4_file##*/}: expected [$_b4_want], got [$_b4_actual]"
    fi
}

b4_assert_call_count() { # name logfile expected-count
    _b4_count=$(wc -l <"$2" | tr -d ' ')
    b4_assert_eq "$1" "$3" "$_b4_count"
}

b4_assert_no_calls() { # name logfile
    b4_assert_call_count "$1" "$2" 0
}

b4_assert_state() { # name path value-without-newline
    printf '%s\n' "$3" >"$B4_WORK/expected"
    if cmp -s "$B4_WORK/expected" "$2"; then
        b4_pass
    else
        b4_fail "$1: bytes in $2 differ from [$3\\n]: $(od -An -c "$2" 2>/dev/null)"
    fi
}

b4_assert_text() { # name single-line-expected path
    printf '%s\n' "$2" >"$B4_WORK/expected"
    if cmp -s "$B4_WORK/expected" "$3"; then
        b4_pass
    else
        b4_fail "$1: bytes in $3 differ from [$2\\n]: $(od -An -c "$3" 2>/dev/null)"
    fi
}

b4_assert_empty_file() { # name path
    if [ -f "$2" ] && [ ! -s "$2" ]; then
        b4_pass
    else
        b4_fail "$1: expected an empty $2: $(od -An -c "$2" 2>/dev/null)"
    fi
}

b4_assert_absent() { # name path
    if [ ! -e "$2" ]; then
        b4_pass
    else
        b4_fail "$1: $2 exists but should not"
    fi
}

b4_assert_present() { # name path
    if [ -e "$2" ]; then
        b4_pass
    else
        b4_fail "$1: $2 is missing"
    fi
}

b4_assert_dir() { # name path
    if [ -d "$2" ]; then
        b4_pass
    else
        b4_fail "$1: $2 is not a directory"
    fi
}

b4_assert_no_match() { # name extended-regex path
    if grep -Eq "$2" "$3"; then
        b4_fail "$1: $3 unexpectedly matches /$2/: $(cat "$3")"
    else
        b4_pass
    fi
}
