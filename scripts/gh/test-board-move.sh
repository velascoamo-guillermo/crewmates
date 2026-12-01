#!/usr/bin/env bash
# Offline tests for board-move.sh with a fake gh on PATH. Run: ./scripts/gh/test-board-move.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${BOARD_MOVE_SCRIPT:-$HERE/board-move.sh}"
run_script() { if [[ -n "${TEST_BASH:-}" ]]; then "$TEST_BASH" "$SCRIPT" "$@"; else "$SCRIPT" "$@"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
cat >"$TMP/bin/gh" <<'FAKE'
#!/usr/bin/env bash
# fake gh: item-list prints $FAKE_ITEMS; item-edit records its args to $FAKE_EDIT_LOG
case "$1 $2" in
  "project item-list") printf '%s\n' "$FAKE_ITEMS" ;;
  "project field-list") echo '{"fields":[{"id":"F1","name":"Status","options":[{"id":"O1","name":"Todo"},{"id":"O2","name":"In Progress"}]}]}' ;;
  "project view") echo '{"id":"P1"}' ;;
  "project item-edit") echo "$*" >>"$FAKE_EDIT_LOG" ;;
esac
exit 0
FAKE
chmod +x "$TMP/bin/gh"
export FAKE_EDIT_LOG="$TMP/edit.log"

fails=0
ok() { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }

ITEMS_TWO='{"items":[
 {"id":"ITEM_SHIPYARD","content":{"number":17,"repository":"acme/shipyard","type":"Issue"}},
 {"id":"ITEM_CREW","content":{"number":17,"repository":"acme/crewmates","type":"Issue"}}]}'
ITEMS_DUP='{"items":[
 {"id":"A","content":{"number":17,"repository":"acme/crewmates","type":"Issue"}},
 {"id":"B","content":{"number":17,"repository":"acme/crewmates","type":"Issue"}}]}'

# run <items-json> <args...>; sets rc, out, edits
run() {
  FAKE_ITEMS="$1"; export FAKE_ITEMS
  shift
  : >"$FAKE_EDIT_LOG"
  out=$(PATH="$TMP/bin:$PATH" run_script "$@" 2>&1)
  rc=$?
  edits=$(cat "$FAKE_EDIT_LOG")
}
BASE=(--owner acme --project 4 --status "In Progress")

run "$ITEMS_TWO" "${BASE[@]}" --issue 17 --repo acme/crewmates
[[ $rc -eq 0 ]] && ok "match exits 0" || bad "match exit $rc: $out"
[[ "$edits" == *"--id ITEM_CREW "* ]] && ok "edits the requested repo's card" || bad "wrong card edited: $edits"
[[ "$edits" != *ITEM_SHIPYARD* && $(wc -l <<<"$edits") -eq 1 ]] && ok "edits exactly one card" || bad "extra edits: $edits"

run "$ITEMS_TWO" "${BASE[@]}" --issue 17 --repo acme/shipyard
[[ "$edits" == *"--id ITEM_SHIPYARD "* ]] && ok "other repo selects other card" || bad "wrong card: $edits"

run "$ITEMS_TWO" "${BASE[@]}" --issue 17
[[ $rc -eq 2 ]] && ok "missing --repo exits 2" || bad "missing --repo exit $rc"
[[ -z "$edits" ]] && ok "missing --repo: no edit" || bad "edit called without --repo"

run "$ITEMS_TWO" "${BASE[@]}" --issue 99 --repo acme/crewmates
[[ $rc -eq 1 ]] && ok "not on board exits 1" || bad "not-found exit $rc"
[[ -z "$edits" ]] && ok "not found: no edit" || bad "edit called when not found"
[[ "$out" == *"not found"* ]] && ok "not-found message" || bad "no not-found message: $out"

run "$ITEMS_TWO" "${BASE[@]}" --issue 17 --repo acme/other
[[ $rc -eq 1 && -z "$edits" ]] && ok "same number, other repo: exit 1, no edit" || bad "other repo: rc=$rc edits=$edits"

run "$ITEMS_DUP" "${BASE[@]}" --issue 17 --repo acme/crewmates
[[ $rc -eq 1 ]] && ok "ambiguous exits 1" || bad "ambiguous exit $rc"
[[ -z "$edits" ]] && ok "ambiguous: no edit" || bad "edit called when ambiguous: $edits"
[[ "$out" == *"ambiguous"* ]] && ok "ambiguous message" || bad "no ambiguous message: $out"

[[ $fails -eq 0 ]] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
