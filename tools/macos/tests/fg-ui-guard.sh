#!/bin/sh
# Exercise the real gating function using synthetic inputs. No game files needed.
set -eu
cd "$(dirname "$0")/../../.."
fixture=$(mktemp -d "${TMPDIR:-/tmp}/macbox-ui.XXXXXX")
trap 'rm -f "$fixture/check"; rmdir "$fixture"' EXIT
bridge=tools/macos/metal-bridge.sh
test "$(grep -c 'fg_ui_can_interpolate(ui_mode, cur_kind)' "$bridge")" = 2
grep -Fq 'fg_ui_composite(cb_interp, out_c, fin_c, comp_c) ? comp_c : fin_c' "$bridge"
grep -Fq 'fg_ui_composite(cb_interp, out_c, src, comp_c) ? comp_c : src' "$bridge"
{
    printf '%s\n' '#include <assert.h>' '#include <stdlib.h>'
    sh tools/macos/metal-bridge-fg-auto.sh | sed -n \
        -e '/^static int fg_ui_env_int(/,/^}/p' \
        -e '/^static int fg_ui_can_interpolate(/,/^}/p'
    cat <<'C'
int main(int argc, char **argv)
{
    assert(argc == 2);
    for (int mode = 0; mode <= 2; ++mode) {
        for (int kind = 0; kind <= 2; ++kind) {
            int should_skip = atoi(argv[1]) && mode == 0 && kind == 0;
            assert(fg_ui_can_interpolate(mode, kind) == !should_skip);
        }
    }
    return 0;
}
C
} | cc -std=c11 -Wall -Wextra -Werror -x c - -o "$fixture/check"
unset MACBOX_FG_AUTO_UI_STRICT
"$fixture/check" 0
MACBOX_FG_AUTO_UI_STRICT=invalid "$fixture/check" 0
MACBOX_FG_AUTO_UI_STRICT=0 "$fixture/check" 0
MACBOX_FG_AUTO_UI_STRICT=1 "$fixture/check" 1
