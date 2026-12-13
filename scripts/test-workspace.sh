# Sourced from repository-root test runners. Only the terminal reads sources and
# exports artifacts; launched fixtures use an isolated, non-protected workspace.
hanq_test_stage() {
    mktemp -d "/private/tmp/hanq-$1.XXXXXX"
}

hanq_test_run() (
    cd "$stage"
    "$@"
)

# Only the compiler cache is shared. Every fixture still owns its own stage.
hanq_compiler_session() {
    local mode=$1 disposition=--keep
    shift
    # A fixture preparation or an interactive script may exit before the test ends.
    if [[ "$mode" == automatic ]]; then
        mode=test
        if [[ $# -eq 0 ]]; then disposition=--final; fi
    fi
    if [[ -n "${HANQ_TEST_SESSION+x}" ]]; then
        if [[ "$mode" != candidate ]]; then mode=child; fi
        HANQ_MODULE_CACHE=$(python3 -B scripts/compiler_session.py --check --mode "$mode") || return 1
    elif [[ "$mode" == development || "${HANQ_DEVELOPMENT_ROOT:-}" == "$PWD" ]]; then
        if [[ "$mode" != development ]]; then mode=child; fi
        python3 -B scripts/compiler_session.py --check --mode "$mode" >/dev/null || return 1
        export HANQ_DEVELOPMENT_ROOT="$PWD"
        HANQ_MODULE_CACHE="$PWD/.build/hanq/module-cache"
        mkdir -p "$HANQ_MODULE_CACHE"
    else
        if [[ "$mode" == candidate ]]; then disposition=--final; fi
        exec python3 -B scripts/compiler_session.py --mode "$mode" "$disposition" -- bash "scripts/${0##*/}" "$@"
    fi
    export HANQ_MODULE_CACHE
}
