#!/bin/sh
# Run the pure-Lua Bookshelf test suites and report a single pass/fail.
#
#   sh tests/run.sh          # uses `lua` from PATH
#   LUA=luajit sh tests/run.sh
#
# A few suites depend on KOReader's runtime (native ffi/lfs modules or live
# UI widgets) and cannot run under a standalone interpreter. They are skipped
# here with the reason noted; exercise those on-device / under KOReader.
#
# Most suites report failure by printing a count rather than exiting non-zero,
# so a suite is treated as FAILED when it exits non-zero, prints a "FAIL "
# marker line, or reports a non-zero "<n> fail" count.

cd "$(dirname "$0")/.." || exit 2
LUA="${LUA:-lua}"

# Suites that cannot run standalone, keyed by basename. Keep the reason short.
# (None currently: _test_tall_screen was skipped here for a long stretch, but
# its expectations were recalibrated to the shipped responsive layout and the
# widget now loads cleanly under the stub set, so it runs like the rest.)
skip_reason() {
    case "$1" in
        # Slow, not broken: these fake the filesystem with one shell process
        # per call (thousands of them; ~80s a run between them, most of the
        # whole suite's time). Skipped by default so the gate stays quick;
        # CI runs every file directly, and a release runs them with
        #   BOOKSHELF_SLOW_TESTS=1 sh tests/run.sh
        _test_editable_themes.lua|_test_colour_resolver.lua|_test_shelf_themes.lua|\
        _test_panel_parts.lua|_test_quote_files.lua|_test_theme_packs.lua|\
        _test_ornament_json.lua)
            if [ "${BOOKSHELF_SLOW_TESTS:-}" = "1" ]; then echo ""
            else echo "slow (shell-faked filesystem): BOOKSHELF_SLOW_TESTS=1 runs it"; fi;;
        *)                        echo "";;
    esac
}

# Suites that drive REAL SQLite or KOReader's lfs (stubbing a database would
# only assert my own assumptions back at me), so they need KOReader's luajit
# and its ffi/loadlib shim: the book facts, OPDS and ornament deck stores, the
# MangaDex stores and the MangaDex cache prune; and the leaning render
# against KOReader's own blitbuffer. They run under KOReader's
# luajit when it is installed ($KOREADER_LUAJIT, default the AUR/desktop
# path), so the local gate and a release run them; without it they are named
# as skipped out loud (each also self-skips, but a silent "ok" is worse than
# no test). CI has no KOReader tree, so these only run here. By hand:
#   /usr/lib/koreader/luajit tests/_test_mangadex_db.lua
KO_LUAJIT="${KOREADER_LUAJIT:-/usr/lib/koreader/luajit}"
needs_koreader() {
    case "$1" in
        _test_opds_db.lua|_test_book_facts_db.lua|_test_ornament_decks_db.lua|\
        _test_mangadex_db.lua|_test_mangadex_prune.lua|_test_reading_time_db.lua|\
        _test_lean_render_ko.lua|_test_scale_nearest.lua|_test_spine_row_doubling.lua) return 0;;
        *)                          return 1;;
    esac
}

# Suites that need LuaJIT specifically (ffi), but nothing else from KOReader.
# These are NOT skipped: they run under `luajit` from PATH while every other
# suite stays on $LUA. Running the whole suite under one interpreter would be
# the simpler change and the wrong one -- lua and luajit disagree on things
# the other suites pin (number formatting, integer division), so the default
# `lua` run is load-bearing coverage.
needs_luajit() {
    case "$1" in
        _test_cover_disk_cache.lua) return 0;;
        *)                          return 1;;
    esac
}

fail_total=0
run_total=0
skip_total=0

for f in tests/_test_*.lua; do
    base=$(basename "$f")
    reason=$(skip_reason "$base")
    if [ -n "$reason" ]; then
        printf "SKIP  %-32s (%s)\n" "$base" "$reason"
        skip_total=$((skip_total + 1))
        continue
    fi
    interp="$LUA"
    if needs_koreader "$base"; then
        if [ -x "$KO_LUAJIT" ]; then
            interp="$KO_LUAJIT"
        else
            printf "SKIP  %-32s (%s)\n" "$base" "needs KOReader luajit (KOREADER_LUAJIT) for sqlite/lfs"
            skip_total=$((skip_total + 1))
            continue
        fi
    elif needs_luajit "$base"; then
        if command -v luajit >/dev/null 2>&1; then
            interp=luajit
        else
            printf "SKIP  %-32s (%s)\n" "$base" "needs luajit for ffi"
            skip_total=$((skip_total + 1))
            continue
        fi
    fi
    run_total=$((run_total + 1))
    out=$("$interp" "$f" 2>&1)
    code=$?
    if [ "$code" -ne 0 ] \
        || printf '%s\n' "$out" | grep -q "^FAIL " \
        || printf '%s\n' "$out" | grep -q "[1-9][0-9]* fail"; then
        printf "FAIL  %s\n" "$base"
        printf '%s\n' "$out" | sed 's/^/      /'
        fail_total=$((fail_total + 1))
    else
        summary=$(printf '%s\n' "$out" | grep -i "pass" | tail -1)
        printf "ok    %-32s %s\n" "$base" "$summary"
    fi
done

# The vendored token-parity files must stay byte-identical with bookends
# (bookshelf #348). A drifted file shows up here as a failing line rather than
# as a bug report months later. Skips cleanly when the bookends checkout is not
# alongside this one, since contributors clone one repo.
if [ -f tools/check_token_parity.sh ]; then
    parity_out=$(sh tools/check_token_parity.sh 2>&1)
    parity_code=$?
    if [ "$parity_code" -ne 0 ]; then
        printf "FAIL  %s\n" "token parity vs bookends"
        printf '%s\n' "$parity_out" | sed 's/^/      /'
        fail_total=$((fail_total + 1))
    else
        printf "ok    %-32s %s\n" "token parity vs bookends" \
            "$(printf '%s\n' "$parity_out" | grep -c '^ok') files identical"
    fi
fi

# Same idea for the progress-bar painter copied out of bookends: the copied
# regions of lib/bookshelf_bar_paint.lua (and the pacman sprite file) must
# match bookends' source line for line.
if [ -f tools/check_bar_parity.sh ]; then
    bar_out=$(sh tools/check_bar_parity.sh 2>&1)
    bar_code=$?
    if [ "$bar_code" -ne 0 ]; then
        printf "FAIL  %s\n" "bar painter parity vs bookends"
        printf '%s\n' "$bar_out" | sed 's/^/      /'
        fail_total=$((fail_total + 1))
    else
        printf "ok    %-32s %s\n" "bar painter parity vs bookends" \
            "$(printf '%s\n' "$bar_out" | grep -c '^ok') regions identical"
    fi
fi

echo "------------------------------------------------------------"
echo "ran $run_total suites, $fail_total failed, $skip_total skipped"
[ "$fail_total" -eq 0 ] || exit 1
