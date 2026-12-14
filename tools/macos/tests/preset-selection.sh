#!/bin/sh
# Verify the RAM bands used by macbox.sh's automatic preset selection.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/macbox-preset.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir -p "$tmp/bin"
cat > "$tmp/bin/sysctl" <<'EOF'
#!/bin/sh
case "${MACBOX_TEST_MEM_GIB:-}" in
    bad-output) printf '%s\n' invalid ;;
    ''|*[!0-9]*) exit 1 ;;
    *) printf '%s\n' "$((MACBOX_TEST_MEM_GIB * 1073741824))" ;;
esac
EOF
chmod +x "$tmp/bin/sysctl"
: > "$tmp/title.exe"

run_for() {
    MACBOX_TEST_MEM_GIB="$1" PATH="$tmp/bin:$PATH" \
        sh "$root/macbox.sh" --dry-run "$tmp/title.exe"
}

assert_preset() {
    gib=$1
    expected=$2
    output=$(run_for "$gib")
    printf '%s\n' "$output" | grep -F "auto preset '$expected'" >/dev/null || {
        echo "${gib} GiB selected the wrong preset (wanted ${expected})" >&2
        printf '%s\n' "$output" >&2
        exit 1
    }
}

assert_preset 16 low-ram
assert_preset 24 balanced
assert_preset 0 balanced
assert_preset bad-output balanced
assert_preset 32 balanced
assert_preset 36 balanced
assert_preset 37 high
assert_preset 48 high
assert_preset 49 quality
assert_preset 64 quality

# The automatic policy must not override an explicit user choice.
explicit=$(MACBOX_TEST_MEM_GIB=36 PATH="$tmp/bin:$PATH" \
    sh "$root/macbox.sh" --dry-run --preset quality "$tmp/title.exe")
printf '%s\n' "$explicit" | grep -F "using preset 'quality'" >/dev/null

# --one-pad and --fg-auto; --fg-auto turns frame generation on over a
# preset's default, and --no-fg or MACBOX_METALFX_FG in the environment win.
# `fg_env`: extra environment assignments for `flags`.
fg_env=
flags() {
    env -u MACBOX_METALFX_FG -u MACBOX_FG_AUTO -u MACBOX_ONE_PAD MACBOX_TEST_MEM_GIB=16 PATH="$tmp/bin:$PATH" \
        $fg_env sh "$root/macbox.sh" --dry-run --preset low-ram "$@" "$tmp/title.exe" 2>&1
}
expect() {
    printf '%s\n' "$out" | grep -F -- "$1" >/dev/null || {
        echo "launcher flags: missing '$1'" >&2
        printf '%s\n' "$out" >&2
        exit 1
    }
}
reject() {
    if printf '%s\n' "$out" | grep -F -- "$1" >/dev/null; then
        echo "launcher flags: unexpected '$1'" >&2
        printf '%s\n' "$out" >&2
        exit 1
    fi
}
out=$(flags)
expect '  MACBOX_METALFX_FG=0'
reject 'MACBOX_FG_AUTO='
reject 'MACBOX_ONE_PAD='
out=$(flags --one-pad)
expect '  MACBOX_ONE_PAD=1'
out=$(flags --fg-auto)
expect '  MACBOX_METALFX_FG=1'
expect '  MACBOX_FG_AUTO=1'
out=$(flags --fg-auto --no-fg)
expect '  MACBOX_METALFX_FG=0'
expect 'macbox: --fg-auto ignored: frame generation is off (--no-fg)'
reject 'MACBOX_FG_AUTO='
fg_env=MACBOX_METALFX_FG=0
out=$(flags --fg-auto)
expect '  MACBOX_METALFX_FG=0'
expect 'macbox: --fg-auto ignored: frame generation is off (MACBOX_METALFX_FG=0)'
reject 'MACBOX_FG_AUTO='
out=$(flags --fg-auto --fg)
expect '  MACBOX_METALFX_FG=1'
expect '  MACBOX_FG_AUTO=1'

echo 'preset-selection: ok'
