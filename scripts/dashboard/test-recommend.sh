#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

cat > "$tmp/data.json" <<'J'
{"decisions":[
 {"kind":"pr","repo":"a","ref":"1","title":"T1","context":"c1"},
 {"kind":"issue","repo":"b","ref":"2","title":"T2","context":"c2"}]}
J

# Independent validator mirroring recommend.schema.json (incl. preferred < options.length)
valid() { jq -e '
  (.byRef|type=="object") and
  ([.byRef[] | (.options|type=="array" and length>=2 and length<=3 and all(.[]; type=="string" and length>0))
     and (.preferred|type=="number" and .==floor and .>=0)
     and (.preferred < (.options|length))
     and (.why|type=="string" and length>0)] | all)' "$1" >/dev/null; }

mkfake() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$tmp/fake"; chmod +x "$tmp/fake"; }

# (a) valid output for every decision, keyed <repo>#<ref>
mkfake 'echo "{\"options\":[\"x\",\"y\",\"z\"],\"preferred\":2,\"why\":\"because\"}"'
CLAUDE_BIN="$tmp/fake" bash "$here/recommend.sh" "$tmp/data.json" > "$tmp/a.json"
if valid "$tmp/a.json" && jq -e '(.byRef|keys)==["a#1","b#2"] and .byRef["b#2"].preferred==2' "$tmp/a.json" >/dev/null; then ok a; else bad a; fi

# (b) non-zero exit -> {"byRef":{}} and exit 0
mkfake 'exit 3'
set +e; CLAUDE_BIN="$tmp/fake" bash "$here/recommend.sh" "$tmp/data.json" > "$tmp/b.json"; rc=$?; set -e
if [ "$rc" = 0 ] && [ "$(jq -c . "$tmp/b.json")" = '{"byRef":{}}' ]; then ok b; else bad b; fi

# (c1) one option dropped, valid sibling kept
mkfake 'if [[ "$*" == *"T1"* ]]; then echo "{\"options\":[\"only\"],\"preferred\":0,\"why\":\"w\"}"; else echo "{\"options\":[\"x\",\"y\"],\"preferred\":1,\"why\":\"w\"}"; fi'
CLAUDE_BIN="$tmp/fake" bash "$here/recommend.sh" "$tmp/data.json" > "$tmp/c.json"
if valid "$tmp/c.json" && [ "$(jq -c '.byRef|keys' "$tmp/c.json")" = '["b#2"]' ]; then ok c1; else bad c1; fi

# (c2) preferred out of range dropped, valid sibling kept
mkfake 'if [[ "$*" == *"T1"* ]]; then echo "{\"options\":[\"x\",\"y\"],\"preferred\":2,\"why\":\"w\"}"; else echo "{\"options\":[\"x\",\"y\"],\"preferred\":0,\"why\":\"w\"}"; fi'
CLAUDE_BIN="$tmp/fake" bash "$here/recommend.sh" "$tmp/data.json" > "$tmp/c.json"
if valid "$tmp/c.json" && [ "$(jq -c '.byRef|keys' "$tmp/c.json")" = '["b#2"]' ]; then ok c2; else bad c2; fi

# (d) all malformed -> exactly {"byRef":{}}
mkfake 'echo "not json"'
CLAUDE_BIN="$tmp/fake" bash "$here/recommend.sh" "$tmp/data.json" > "$tmp/d.json"
if [ "$(jq -c . "$tmp/d.json")" = '{"byRef":{}}' ]; then ok d; else bad d; fi

# (e) claude runs from RECOMMEND_CWD (created if missing), not the caller's cwd (launchd: /)
mkfake 'echo "{\"options\":[\"x\",\"y\"],\"preferred\":0,\"why\":\"$PWD\"}"'
rcwd="$tmp/state/projects-dashboard"
(cd / && RECOMMEND_CWD="$rcwd" CLAUDE_BIN="$tmp/fake" bash "$here/recommend.sh" "$tmp/data.json") > "$tmp/e.json"
if [ "$(jq -r '.byRef["a#1"].why' "$tmp/e.json")" = "$(cd "$rcwd" 2>/dev/null && pwd)" ]; then ok e; else bad e; fi

exit $fail
