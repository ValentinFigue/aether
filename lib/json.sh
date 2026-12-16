# lib/json.sh — settings.json and ~/.claude.json mutation: the backend probe,
# hook registration and deregistration, stale-hook cleanup, the suite hook,
# permission and MCP sync. Sourced by bin/aether; never executed directly.

# ── Hook registration ────────────────────────────────────────────────────────
# Generalised from _json_register_suite_hook: any phase, any matcher. The old
# installers each had their own variant with the phase and matcher hardcoded,
# which is how cairn ended up with a python3-only _json_add_post_hook that
# silently never fired on a node-or-jq-only machine.
_json_register_hook() {
  local file="$1" phase="$2" matcher="$3" path="$4" prepend="${5:-}"
  _dry && return 0
  # Deregister any other registration of a script with this basename first.
  # A hook that moved leaves its old entry behind, and both then fire: a machine
  # that once had cairn installed standalone ended up running post-cairn.sh
  # twice, from ~/.local/share/cairn/ and from the new location. Keying on the
  # basename makes registration idempotent across every relocation, rather than
  # needing a list of the places a script has ever lived.
  _json_drop_hooks_matching "$file" "/$(basename "$path")" 2>/dev/null || true
  command -v python3 >/dev/null 2>&1 || { command -v node >/dev/null 2>&1 || return 1; }
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$file" "$phase" "$matcher" "$path" "$prepend" <<'PYEOF' > "$file.tmp" && mv "$file.tmp" "$file"
import json, sys
f, phase, matcher, path, prepend = sys.argv[1:6]
with open(f) as fh: s = json.load(fh)
lst = s.setdefault("hooks", {}).setdefault(phase, [])
# Drop any previous registration of this exact script, whatever its matcher —
# a plugin that changes its matcher must not leave the old entry behind.
for e in lst:
    e["hooks"] = [h for h in e.get("hooks", []) if h.get("command") != path]
lst[:] = [e for e in lst if e.get("hooks")]
entry = next((e for e in lst if e.get("matcher") == matcher), None)
if entry is None:
    entry = {"matcher": matcher, "hooks": []}
    lst.insert(0, entry) if prepend else lst.append(entry)
entry["hooks"].append({"type": "command", "command": path})
print(json.dumps(s, indent=2))
PYEOF
  else
    node - "$file" "$phase" "$matcher" "$path" "$prepend" <<'JSEOF' > "$file.tmp" && mv "$file.tmp" "$file"
const [f, phase, matcher, path, prepend] = process.argv.slice(2);
const s = JSON.parse(require("fs").readFileSync(f, "utf8"));
s.hooks = s.hooks || {}; const lst = s.hooks[phase] = s.hooks[phase] || [];
for (const e of lst) e.hooks = (e.hooks || []).filter(h => h.command !== path);
s.hooks[phase] = lst.filter(e => e.hooks.length);
let entry = s.hooks[phase].find(e => e.matcher === matcher);
if (!entry) { entry = { matcher, hooks: [] }; prepend ? s.hooks[phase].unshift(entry) : s.hooks[phase].push(entry); }
entry.hooks.push({ type: "command", command: path });
process.stdout.write(JSON.stringify(s, null, 2) + "\n");
JSEOF
  fi
}

_json_deregister_hook() {
  local file="$1" needle="$2"
  _dry && return 0
  [ -f "$file" ] || return 0
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "$file" "$needle" <<'PYEOF' > "$file.tmp" && mv "$file.tmp" "$file"
import json, sys
f, needle = sys.argv[1], sys.argv[2]
with open(f) as fh: s = json.load(fh)
for phase in ("PreToolUse", "PostToolUse"):
    lst = s.get("hooks", {}).get(phase, [])
    for e in lst:
        e["hooks"] = [h for h in e.get("hooks", []) if needle not in h.get("command", "")]
    if phase in s.get("hooks", {}):
        s["hooks"][phase] = [e for e in lst if e.get("hooks")]
print(json.dumps(s, indent=2))
PYEOF
}

# ── settings.json helpers ────────────────────────────────────────────────────
# Ported verbatim from install.sh. _json_backend / AETHER_JSON_BACKEND is the
# only 3-interpreter chain in the suite with test coverage — the per-plugin
# installers each had their own, and cairn's was python3-only, so its
# PostToolUse hook silently never registered on a node-or-jq-only machine.

_backup() {
  local file="$1"
  [ -f "$file" ] || return 0
  cp "$file" "$file.bak"
}

_json_backend() {
  if [ -n "${AETHER_JSON_BACKEND:-}" ]; then printf '%s' "$AETHER_JSON_BACKEND"; return 0; fi
  if   command -v python3 &>/dev/null; then printf 'python3'
  elif command -v node    &>/dev/null; then printf 'node'
  elif command -v jq      &>/dev/null; then printf 'jq'
  else printf 'none'; fi
}

# _json_drop_hooks_matching <settings> <substring>
#
# Removes any hook, in EITHER phase, whose command contains the substring, and
# drops entries left with no hooks. _json_remove_stale_hooks only ever cleaned
# PreToolUse, so upgrading left a PostToolUse entry pointing into the retired
# ~/.local/share/aether/ — a script Claude Code would then try to run on every
# Bash, Write and Edit call.
# _json_probe <settings.json> <claude.json>
#
# Everything the doctor needs out of both files, in one pass per backend, as
# tab-separated lines:
#
#   hook<TAB>phase<TAB>matcher<TAB>command
#   perm<TAB>value
#   mcp<TAB>name<TAB>command<TAB>arg arg …
#
# One reader rather than three, because three would mean nine backend branches
# for the same traversal. With no interpreter the doctor says so and skips the
# checks that need it, which is the same degradation the installer has.
_json_probe() {
  local settings="$1" claudejson="$2"
  case "$(_json_backend)" in
   python3)
    python3 - "$settings" "$claudejson" <<'PYEOF'
import json, sys
def load(p):
    try:
        with open(p) as fh: return json.load(fh)
    except Exception: return {}
s, c = load(sys.argv[1]), load(sys.argv[2])
for phase, entries in (s.get("hooks") or {}).items():
    for e in entries or []:
        for h in e.get("hooks") or []:
            print("hook\t%s\t%s\t%s" % (phase, e.get("matcher", ""), h.get("command", "")))
for v in ((s.get("permissions") or {}).get("allow") or []):
    print("perm\t%s" % v)
for name, cfg in (c.get("mcpServers") or {}).items():
    print("mcp\t%s\t%s\t%s" % (name, cfg.get("command", ""), " ".join(cfg.get("args") or [])))
PYEOF
    ;;
   node)
    node - "$settings" "$claudejson" <<'JSEOF'
const fs = require("fs");
const load = p => { try { return JSON.parse(fs.readFileSync(p, "utf8")); } catch (e) { return {}; } };
const [s, c] = [load(process.argv[2]), load(process.argv[3])];
for (const [phase, entries] of Object.entries(s.hooks || {}))
  for (const e of entries || [])
    for (const h of e.hooks || [])
      console.log(`hook\t${phase}\t${e.matcher || ""}\t${h.command || ""}`);
for (const v of (s.permissions || {}).allow || []) console.log(`perm\t${v}`);
for (const [name, cfg] of Object.entries(c.mcpServers || {}))
  console.log(`mcp\t${name}\t${cfg.command || ""}\t${(cfg.args || []).join(" ")}`);
JSEOF
    ;;
   jq)
    # Each `|| true`, and an explicit `return 0`: ~/.claude.json does not exist
    # until bonsai installs, and jq exits non-zero on a missing file. Without this
    # the caller read that as "cannot inspect settings.json" and skipped every hook
    # check — so on a jq-only machine the doctor quietly checked nothing. python3
    # and node swallow the missing file in their loaders.
    jq -r '(.hooks // {}) | to_entries[] as $p | $p.value[]? as $e | $e.hooks[]? |
           "hook\t" + $p.key + "\t" + ($e.matcher // "") + "\t" + (.command // "")' \
       "$settings" 2>/dev/null || true
    jq -r '((.permissions // {}).allow // [])[] | "perm\t" + .' "$settings" 2>/dev/null || true
    jq -r '((.mcpServers // {}) | to_entries[]) |
           "mcp\t" + .key + "\t" + (.value.command // "") + "\t" + ((.value.args // []) | join(" "))' \
       "$claudejson" 2>/dev/null || true
    return 0
    ;;
   *) return 1 ;;
  esac
}

_json_drop_hooks_matching() {
  local file="$1" needle="$2"
  _dry && return 0
  [ -f "$file" ] || return 0
  case "$(_json_backend)" in
   python3)
    python3 - "$file" "$needle" <<'PYEOF' > "$file.tmp" && mv "$file.tmp" "$file"
import json, sys
f, needle = sys.argv[1], sys.argv[2]
with open(f) as fh: s = json.load(fh)
for phase in ("PreToolUse", "PostToolUse"):
    entries = s.get("hooks", {}).get(phase)
    if not entries: continue
    for e in entries:
        e["hooks"] = [h for h in e.get("hooks", []) if needle not in h.get("command", "")]
    s["hooks"][phase] = [e for e in entries if e.get("hooks")]
print(json.dumps(s, indent=2))
PYEOF
    ;;
   node)
    node - "$file" "$needle" <<'JSEOF' > "$file.tmp" && mv "$file.tmp" "$file"
const [f, needle] = process.argv.slice(2);
const s = JSON.parse(require("fs").readFileSync(f, "utf8"));
for (const phase of ["PreToolUse", "PostToolUse"]) {
  const entries = (s.hooks || {})[phase];
  if (!entries) continue;
  for (const e of entries) e.hooks = (e.hooks || []).filter(h => !(h.command || "").includes(needle));
  s.hooks[phase] = entries.filter(e => e.hooks && e.hooks.length);
}
console.log(JSON.stringify(s, null, 2));
JSEOF
    ;;
   jq)
    # `.hooks` is absent in a settings.json that has only permissions, and
    # with_entries on null is an error, not a no-op — so guard on the type and
    # rewrite the two phases in place rather than rebuilding the object.
    jq --arg n "$needle" '
      if (.hooks | type) == "object" then
        .hooks |= with_entries(
          if (.key == "PreToolUse" or .key == "PostToolUse")
          then .value |= ([ .[] | .hooks |= [ .[] | select((.command // "") | contains($n) | not) ] ]
                          | map(select((.hooks | length) > 0)))
          else . end)
      else . end' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    ;;
   *) return 1 ;;
  esac
}

_json_remove_stale_hooks() {
  local file="$1"
  _dry && return 0
  case "$(_json_backend)" in
   python3)
    python3 - "$file" <<'PYEOF' > "$file.tmp" && mv "$file.tmp" "$file"
import json, sys
f = sys.argv[1]
with open(f) as fh: s = json.load(fh)
STALE = ["enforce-cairn", "enforce-temper", "enforce-whetstone",
         "enforce-bonsai", "enforce-suite"]
entries = s.get("hooks", {}).get("PreToolUse", [])
for entry in entries:
    entry["hooks"] = [
        h for h in entry.get("hooks", [])
        if not any(kw in h.get("command", "") for kw in STALE)
    ]
if "hooks" in s and "PreToolUse" in s["hooks"]:
    s["hooks"]["PreToolUse"] = [e for e in entries if e.get("hooks")]
print(json.dumps(s, indent=2))
PYEOF
    ;;
   node)
    node - "$file" <<'JSEOF' > "$file.tmp" && mv "$file.tmp" "$file"
const f = process.argv[2];
const s = JSON.parse(require("fs").readFileSync(f, "utf8"));
const STALE = ["enforce-cairn", "enforce-temper", "enforce-whetstone",
               "enforce-bonsai", "enforce-suite"];
if (s.hooks && s.hooks.PreToolUse) {
  s.hooks.PreToolUse = s.hooks.PreToolUse
    .map(e => ({ ...e, hooks: (e.hooks || []).filter(
      h => !STALE.some(kw => (h.command || "").includes(kw))) }))
    .filter(e => e.hooks.length);
}
process.stdout.write(JSON.stringify(s, null, 2) + "\n");
JSEOF
    ;;
   jq)
    jq '
      def stale: ["enforce-cairn","enforce-temper","enforce-whetstone","enforce-bonsai","enforce-suite"];
      if (.hooks.PreToolUse | type) == "array" then
        .hooks.PreToolUse |= (
          map(.hooks |= (map(select(.command as $c | (stale | any(. as $k | $c | contains($k))) | not))))
          | map(select((.hooks | length) > 0))
        )
      else . end
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    ;;
   *)
    printf '  Could not clean stale hooks (install python3, node, or jq).\n'
    return 1
    ;;
  esac
}

# The union of every suite_owned PreToolUse matcher the manifests declare.
#
# It was hardcoded here, which meant widening a plugin's matcher in its manifest did
# nothing: `suite_owned` hooks are replaced by the suite hook, and the suite hook used
# this string. whetstone adding ExitPlanMode is the case that exposed it. Derived now,
# for the same reason PLUGINS= and the config schema are — one place to be correct.
#
# The order is fixed rather than first-seen, so the string is stable across a change to
# the plugin set and a test can assert it. Unknown tools are appended alphabetically.
_suite_matcher() {
  local repo plugin f line seen="" tool known="Bash Write Edit MultiEdit ExitPlanMode" out=""
  repo=$(_repo_root) || { printf 'Bash|Write|Edit|MultiEdit'; return 0; }
  for plugin in $(_plugins_available); do
    f="$repo/plugins/$plugin/aether.plugin"; [ -f "$f" ] || continue
    while IFS= read -r line; do
      case "$line" in *suite_owned*) ;; *) continue ;; esac
      case "$line" in *PreToolUse*) ;; *) continue ;; esac
      # field 2 of "hook.N: PreToolUse | <matcher> | script | flags"
      line=$(printf '%s' "$line" | awk -F' +[|] +' '{print $2}')
      seen="$seen $(printf '%s' "$line" | tr -d '\\' | tr '|' ' ')"
    done <<EOHK
$(grep '^hook\.' "$f" 2>/dev/null)
EOHK
  done
  for tool in $known; do
    case " $seen " in *" $tool "*) out="$out|$tool" ;; esac
  done
  for tool in $(printf '%s\n' $seen | sort -u); do
    case " $known " in *" $tool "*) continue ;; esac
    [ -n "$tool" ] && out="$out|$tool"
  done
  [ -n "$out" ] && printf '%s' "${out#|}" || printf 'Bash|Write|Edit|MultiEdit'
}

_json_register_suite_hook() {
  local file="$1" hook_path="$2"
  _dry && return 0
  local matcher; matcher=$(_suite_matcher)
  case "$(_json_backend)" in
   python3)
    python3 - "$file" "$hook_path" "$matcher" <<'PYEOF' > "$file.tmp" && mv "$file.tmp" "$file"
import json, sys
f, hook_path, matcher = sys.argv[1], sys.argv[2], sys.argv[3]
with open(f) as fh: s = json.load(fh)
hooks = s.setdefault("hooks", {})
pre = hooks.setdefault("PreToolUse", [])
entry = next((e for e in pre if e.get("matcher") == matcher), None)
if entry is None:
    entry = {"matcher": matcher, "hooks": []}
    pre.append(entry)
if not any(h.get("command") == hook_path for h in entry["hooks"]):
    entry["hooks"].append({"type": "command", "command": hook_path})
print(json.dumps(s, indent=2))
PYEOF
    ;;
   node)
    node - "$file" "$hook_path" "$matcher" <<'JSEOF' > "$file.tmp" && mv "$file.tmp" "$file"
const [f, hookPath, matcher] = process.argv.slice(2);
const s = JSON.parse(require("fs").readFileSync(f, "utf8"));
s.hooks = s.hooks || {};
s.hooks.PreToolUse = s.hooks.PreToolUse || [];
let entry = s.hooks.PreToolUse.find(e => e.matcher === matcher);
if (!entry) { entry = { matcher, hooks: [] }; s.hooks.PreToolUse.push(entry); }
entry.hooks = entry.hooks || [];
if (!entry.hooks.some(h => h.command === hookPath)) {
    entry.hooks.push({ type: "command", command: hookPath });
}
process.stdout.write(JSON.stringify(s, null, 2) + "\n");
JSEOF
    ;;
   jq)
    jq --arg p "$hook_path" --arg m "$matcher" '
      .hooks.PreToolUse |= (
        if . == null then [{"matcher":$m,"hooks":[{"type":"command","command":$p}]}]
        else
          if any(.[]; .matcher == $m) then
            map(if .matcher == $m then
              .hooks |= if any(.[]; .command == $p) then . else . + [{"type":"command","command":$p}] end
            else . end)
          else . + [{"matcher":$m,"hooks":[{"type":"command","command":$p}]}]
          end
        end
      )' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    ;;
   *)
    printf '  Could not register hook (install python3, node, or jq).\n'
    printf '  Add a PreToolUse hook pointing to %s manually.\n' "$hook_path"
    return 1
    ;;
  esac
}

# Permissions, aggregated from the manifests of the plugins actually installed,
# plus the suite's own. legacy_permissions are removed — bonsai's underscore
# spelling matched no tool, so the permission it granted was inert.
_json_sync_perms() {
  local file="$1" add="$2" drop="$3"
  _dry && return 0
  case "$(_json_backend)" in
   python3)
    python3 - "$file" "$add" "$drop" <<'PYEOF' > "$file.tmp" && mv "$file.tmp" "$file"
import json, sys
f, add, drop = sys.argv[1], sys.argv[2].split(), sys.argv[3].split()
with open(f) as fh: s = json.load(fh)
allow = s.setdefault("permissions", {}).setdefault("allow", [])
for p in add:
    if p not in allow: allow.append(p)
for d in drop:
    while d in allow: allow.remove(d)
print(json.dumps(s, indent=2))
PYEOF
    ;;
   node)
    node - "$file" "$add" "$drop" <<'JSEOF' > "$file.tmp" && mv "$file.tmp" "$file"
const [f, add, drop] = process.argv.slice(2);
const s = JSON.parse(require("fs").readFileSync(f, "utf8"));
s.permissions = s.permissions || {};
s.permissions.allow = s.permissions.allow || [];
for (const p of add.split(/\s+/).filter(Boolean))
  if (!s.permissions.allow.includes(p)) s.permissions.allow.push(p);
const dead = new Set(drop.split(/\s+/).filter(Boolean));
s.permissions.allow = s.permissions.allow.filter(p => !dead.has(p));
process.stdout.write(JSON.stringify(s, null, 2) + "\n");
JSEOF
    ;;
   jq)
    jq --arg a "$add" --arg d "$drop" '
      .permissions.allow = (
        ((.permissions.allow // []) + ($a | split(" ") | map(select(. != ""))))
        | map(select(. as $p | ($d | split(" ") | index($p)) | not))
        | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)
      )' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    ;;
   *)
    printf '  Could not update permissions (install python3, node, or jq).\n'
    return 1 ;;
  esac
}

# MCP servers go in ~/.claude.json, not settings.json. Declared flat in the
# manifest as mcp.<name>.command / .args, with ${PLUGIN_ROOT} expanded here —
# which is why moving the clone breaks bonsai and nothing else.
_json_mcp_sync() {
  local plugin="$1" proot="$2" action="$3"
  # ~/.claude.json is Claude Code's own file and is created if absent, so this
  # needs the guard even though it only ever adds keys.
  _dry && { printf '  [dry-run] would %s %s MCP servers in ~/.claude.json\n' "$action" "$plugin"; return 0; }
  command -v python3 >/dev/null 2>&1 || { printf '  ! MCP registration needs python3\n'; return 1; }
  local names spec=""
  names=$(grep -oE '^mcp\.[a-z-]+\.command:' "$proot/aether.plugin" 2>/dev/null \
          | sed 's/^mcp\.//;s/\.command:$//' | sort -u)
  [ -n "$names" ] || return 0
  local n cmd cargs
  for n in $names; do
    # `|| true`: _mf returns 1 when the clone cannot be located, and a bare
    # assignment from a failing substitution aborts the whole shell under set -e.
    # The explicit check below should be what handles this, not an exit.
    cmd=$(_mf "$plugin" "mcp.$n.command" || true)
    cargs=$(_mf "$plugin" "mcp.$n.args" 2>/dev/null | sed "s|\${PLUGIN_ROOT}|$proot|g" || true)
    # An entry with an empty command is worse in ~/.claude.json than no entry:
    # Claude Code would try to launch it. Refuse rather than write a broken one.
    if [ "$action" = add ] && [ -z "$cmd" ]; then
      printf '  ! could not resolve the command for MCP server %s — not registered\n' "$n"
      continue
    fi
    spec="$spec$n"$'\t'"$cmd"$'\t'"$cargs"$'\n'
  done
  [ -n "$spec" ] || return 0
  # The spec goes through argv, not a pipe. `python3 -` reads its program from
  # stdin, so a heredoc here claims stdin and sys.stdin.read() returns nothing —
  # which is how this silently wrote an empty mcpServers map and reported success.
  python3 - "$action" "$spec" <<'PYEOF'
import json, os, sys
action, spec = sys.argv[1], sys.argv[2]
path = os.path.expanduser("~/.claude.json")
data = {}
if os.path.exists(path):
    try:
        with open(path) as f: data = json.load(f)
    except json.JSONDecodeError:
        pass
servers = data.setdefault("mcpServers", {})
for line in spec.splitlines():
    if not line.strip(): continue
    name, cmd, args = line.split("\t", 2)
    if action == "remove":
        servers.pop(name, None)
    else:
        servers[name] = {"type": "stdio", "command": cmd, "args": args.split()}
os.makedirs(os.path.dirname(path), exist_ok=True)
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2); f.write("\n")
os.replace(tmp, path)
PYEOF
}
