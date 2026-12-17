# lib/install.sh — the suite lifecycle: status, enable/disable, update,
# version, hook, uninstall, trust, migration, and install itself.
# Sourced by bin/aether; never executed directly.

# The nudges the hook's budget held back on the last tool call.
#
# The budget prints one nudge and names who else spoke; without somewhere to read
# the rest, "+ temper and cairn also had notes" would be a dead end. It also covers
# the case nothing announces: a block prints alone, and every nudge beside it is
# suppressed silently.
cmd_status_notes() {
  local f
  f=$(aether_notes_file 2>/dev/null)
  if [ -z "$f" ]; then
    printf 'No .aether/ in this project, so suppressed nudges are not recorded here.\n'
    printf '  Run `aether config set <key> <value>` or `trellis` to create one.\n'
    return 0
  fi
  if [ ! -s "$f" ]; then
    printf 'Nothing was suppressed on the last tool call.\n'
    return 0
  fi
  printf 'Suppressed on the last tool call:\n'
  # `## plugin` section headers, written by enforce-suite.sh.
  awk '/^## / { printf "%s%s\n", (n++ ? "\n" : ""), toupper(substr($0, 4)); next }
       { print "  " $0 }' "$f"
}

cmd_status() {
  printf 'aether v%s\n\n' "$VERSION"

  _mf_warm   # one read per manifest; the loop below asks several keys per plugin
  for plugin in $(_plugins_available); do
    local section enabled_val
    section=$(_mf "$plugin" config_section); section="${section:-$plugin}"
    enabled_val=$(_cfg_get "$section" "enabled")

    local state="enabled"
    [ "$enabled_val" = "false" ] && state="disabled"

    local extra=""
    if [ "$plugin" = "bonsai" ]; then
      local has_py has_ts
      has_py=$(grep -l "bonsai-py" "$HOME/.claude.json" 2>/dev/null | wc -l | tr -d ' ') || has_py=0
      has_ts=$(grep -l "bonsai-ts" "$HOME/.claude.json" 2>/dev/null | wc -l | tr -d ' ') || has_ts=0
      [ "$has_py" -gt 0 ] && extra="  MCP: bonsai-py"
      [ "$has_ts" -gt 0 ] && extra="${extra} bonsai-ts"
    fi

    printf '  %-12s %s%s\n' "$plugin" "$state" "$extra"
  done

  printf '\n'

  if _hook_registered; then
    local scope
    scope=$(_manifest_get "scope") || scope=""
    printf '  Suite hook: enforce-suite.sh registered (%s)\n' "${scope:-global}"
  else
    printf '  Suite hook: NOT registered — run install.sh to fix\n'
  fi

  # The gates are what enforce-suite.sh actually sources, so an empty directory
  # means the hook is registered but silent. The hook itself ignores a gate that
  # fails to parse — it must never block a tool call — so this is the only place
  # a corrupt gate is reported.
  local gates_dir gate_count bad_gates
  gates_dir=$(_manifest_get "gates") || gates_dir=""
  gates_dir="${gates_dir:-$(_gates_dir global)}"
  if [ -d "$gates_dir" ]; then
    gate_count=0; bad_gates=""
    for g in "$gates_dir"/enforce-*.sh; do
      [ -f "$g" ] || continue
      gate_count=$((gate_count + 1))
      bash -n "$g" 2>/dev/null || bad_gates="$bad_gates $(basename "$g")"
    done
    printf '  Gates:      %s loaded from %s\n' "$gate_count" "$gates_dir"
    if [ -n "$bad_gates" ]; then
      printf '              ✗ failed to parse and are being skipped:%s\n' "$bad_gates"
      printf '                re-run install.sh to restore them\n'
    fi
  else
    printf '  Gates:      none found at %s — run install.sh to fix\n' "$gates_dir"
  fi

  local repo
  repo=$(_manifest_get "repo") || repo=""
  if [ -n "$repo" ]; then
    if [ -d "$repo/.git" ]; then
      printf '  Clone:      %s\n' "$repo"
    else
      printf '  Clone:      %s (MISSING — aether update will not work)\n' "$repo"
    fi
  fi

  local manifest_version
  manifest_version=$(_manifest_get "version") || true
  [ -n "$manifest_version" ] && printf '  Installed version: %s\n' "$manifest_version"

  printf '\n'
}

# The value written is true/false — the word in the message is cosmetic. Keeping
# them one variable wrote `enabled: disable`, which is not `false`, so nothing
# was disabled and status still reported every plugin as on.
_set_enabled_all() {
  local scope="$1" value="$2" target plugin section
  target="$(_cfg_file "$scope")"
  for plugin in $(_plugins_available); do
    section=$(_mf "$plugin" config_section); section="${section:-$plugin}"
    _cfg_set "$target" "$section" "enabled" "$value" "$(_mf "$plugin" config.enabled.doc)"
    printf '  ✓ %s %s (%s)\n' "$plugin" \
      "$([ "$value" = true ] && printf enabled || printf disabled)" "$target"
  done
}

cmd_enable()  { _set_enabled_all "${1:-local}" true; }
cmd_disable() { _set_enabled_all "${1:-local}" false; }

# All four plugins now live in the aether clone, so updating is a git pull plus
# a re-run of the local installer — no per-plugin downloads, and the four
# plugins can never drift to different versions from each other.
cmd_update() {
  local repo scope scope_arg claude_md bonsai_arg
  repo=$(_manifest_get "repo") || repo=""

  if [ -z "$repo" ]; then
    printf 'Cannot locate the aether clone.\n'
    printf '  The install manifest has no repo= entry, so it predates aether 1.0.0.\n'
    printf '  Re-run install.sh from your clone once to record it.\n'
    return 1
  fi
  if [ ! -d "$repo/.git" ]; then
    printf 'The recorded clone is no longer there: %s\n' "$repo"
    printf '  Re-clone aether and run its install.sh.\n'
    return 1
  fi

  scope=$(_manifest_get "scope") || scope=""
  scope_arg=""; [ "$scope" = "global" ] && scope_arg="--global"
  claude_md=$(_manifest_get "claude_md") || claude_md=""
  [ "$claude_md" = "true" ] && claude_md="--claude-md" || claude_md=""
  bonsai_arg=""; [ "$(_manifest_get "bonsai")" = "false" ] && bonsai_arg="--no-bonsai"

  # install.sh refuses to guess an agent, and it is right — update has to know
  # what this install installed. The manifest records it since the fix; a
  # manifest without the line predates it, and the honest move is the same one
  # the missing-repo= path makes: one manual re-install records it.
  agents=$(_manifest_get "agents") || agents=""
  if [ -z "$agents" ]; then
    printf 'The install manifest does not record which agents it installed — it predates this fix.\n'
    printf '  Re-run install.sh from your clone once with your agents to record them,\n'
    printf '  and aether update will replay them from then on.\n'
    return 1
  fi
  agents_arg=""
  for _a in $agents; do agents_arg="$agents_arg --$_a"; done

  printf 'Updating aether from %s\n\n' "$repo"
  if ! git -C "$repo" pull --ff-only; then
    printf '\n  git pull failed. Resolve it in %s, then re-run aether update.\n' "$repo"
    return 1
  fi

  printf '\nRe-running the installer...\n\n'
  bash "$repo/install.sh" $agents_arg $scope_arg $claude_md $bonsai_arg
}

cmd_version() {
  local installed
  installed=$(_manifest_get "version") || installed=""
  printf 'aether %s (CLI)\n' "$VERSION"
  [ -n "$installed" ] && printf 'aether %s (installed)\n' "$installed"
  _version_staleness
  return 0
}

# The version string alone lies by omission after a git pull: the clone moves
# on and the installed CLI stays where install.sh put it. Hash both copies —
# the engine copies bin/aether to the CLI dir, so both paths are known — and
# say one line when they diverge. Silent whenever either side cannot be read
# (no install, no recorded clone, no hash tool): a false "differs" would be
# worse than the omission.
_version_staleness() {
  local scope repo inst clone sha_inst sha_clone
  command -v aether_sha >/dev/null 2>&1 || return 0
  scope=$(_manifest_get "scope") || scope=""
  scope="${scope:-global}"
  inst="$(_cli_dir "$scope")/aether"
  [ -f "$inst" ] || return 0
  repo=$(_repo_root 2>/dev/null) || return 0
  clone="$repo/bin/aether"
  [ -f "$clone" ] || return 0
  sha_inst=$(aether_sha < "$inst") || return 0
  sha_clone=$(aether_sha < "$clone") || return 0
  [ -n "$sha_inst" ] && [ -n "$sha_clone" ] || return 0
  [ "$sha_inst" = "$sha_clone" ] && return 0
  printf 'installed CLI differs from the clone — re-run install.sh or aether update\n'
  return 0
}

# ── aether hook enable|disable <plugin> ──────────────────────────────────────
# The suite had two disable models: `enable`/`disable` writes `enabled: false`
# to a config file the gate then reads, while bonsai's enable-hook/disable-hook
# deregistered the hook outright. Both are useful — one is a soft mute, the
# other stops the hook being invoked at all — so both exist, for every plugin.
cmd_hook() {
  local action="${1:-}" plugin="${2:-}" scope="${3:-global}"
  case "$action" in
    enable|disable) ;;
    *) printf 'Usage: aether hook enable|disable <plugin>\n'; return 1 ;;
  esac
  [ -n "$plugin" ] || { printf 'Which plugin?\n'; return 1; }
  local gates; gates=$(_gates_dir "$scope")
  local g="$gates/enforce-$plugin.sh"
  if [ "$action" = disable ]; then
    [ -f "$g" ] || { printf '  %s gate is already not installed\n' "$plugin"; return 0; }
    mv "$g" "$g.disabled" && printf '  ✓ %s gate disabled (enforce-suite.sh will skip it)\n' "$plugin"
  else
    if [ -f "$g.disabled" ]; then
      mv "$g.disabled" "$g" && printf '  ✓ %s gate re-enabled\n' "$plugin"
    else
      local repo; repo=$(_repo_root) || return 1
      _op_copy "$repo/plugins/$plugin/hooks/enforce-$plugin.sh" "$g" \
        && printf '  ✓ %s gate enabled\n' "$plugin"
    fi
  fi
}

cmd_uninstall() {
  local scope="local"
  local clean_claude_md=false
  local want=""

  for arg in "$@"; do
    case "$arg" in
      global|--global) scope="global" ;;
      --claude-md)     clean_claude_md=true ;;
      -*)              ;;
      *)               want="$want $arg" ;;
    esac
  done

  # Named plugins: remove just those, through the engine, leaving the suite in
  # place. `aether uninstall` with no plugin removes the suite itself, below.
  if [ -n "$want" ]; then
    local p
    for p in $want; do
      printf 'Removing %s (%s)...\n' "$p" "$scope"
      _engine_uninstall "$p" "$scope"
    done
    return 0
  fi

  # Every path below is derived from the scope. The hook, gates, CLI and
  # manifest paths used to be hardcoded to the global locations regardless of
  # it, so a local uninstall removed nothing it had installed — leaving
  # .claude/hooks/enforce-suite.sh, .claude/hooks/gates/ and .bin/aether behind
  # — while deleting the *global* manifest and breaking `aether update` for a
  # global install that had nothing to do with it.
  local settings_file claude_file manifest hook_file gates_dir cli_file
  if [ "$scope" = "global" ]; then
    settings_file="$(_settings global)"
    claude_file="$HOME/.claude/CLAUDE.md"
    manifest="$(_manifest_for global)"
    hook_file="$(_hook_dir global)/enforce-suite.sh"
    gates_dir="$(_gates_dir global)"
    cli_file="$HOME/.local/bin/aether"
  else
    settings_file=".claude/settings.json"
    claude_file="./CLAUDE.md"
    manifest="$(_manifest_for local)"
    hook_file="$(_hook_dir local)/enforce-suite.sh"
    gates_dir="$(_gates_dir local)"
    cli_file=".bin/aether"
  fi

  # The manifest records where the install actually put things, which beats
  # inferring it if a future install.sh changes its layout.
  if [ -f "$manifest" ]; then
    local recorded
    recorded=$(grep '^hook=' "$manifest" | sed 's/^hook=//' | head -1) || recorded=""
    [ -n "$recorded" ] && hook_file="$recorded"
    recorded=$(grep '^gates=' "$manifest" | sed 's/^gates=//' | head -1) || recorded=""
    [ -n "$recorded" ] && gates_dir="$recorded"
  fi

  # Remove the suite's own PreToolUse hook. The per-plugin PostToolUse hooks
  # (post-cairn, post-bonsai) belong to plugins that stay installed for
  # standalone use, so removing aether must not take them with it.
  if [ -f "$settings_file" ] && command -v python3 &>/dev/null; then
    cp "$settings_file" "$settings_file.bak"
    python3 - "$settings_file" <<'PYEOF' > "$settings_file.tmp" && mv "$settings_file.tmp" "$settings_file"
import json, sys
f = sys.argv[1]
with open(f) as fh: s = json.load(fh)
entries = s.get("hooks", {}).get("PreToolUse", [])
for entry in entries:
    entry["hooks"] = [
        h for h in entry.get("hooks", [])
        if "enforce-suite" not in h.get("command", "")
    ]
if "hooks" in s and "PreToolUse" in s["hooks"]:
    s["hooks"]["PreToolUse"] = [e for e in entries if e.get("hooks")]
print(json.dumps(s, indent=2))
PYEOF
    printf '  ✓ Removed enforce-suite.sh hook from %s\n' "$settings_file"
  fi

  # Remove aether CLI
  if [ -f "$cli_file" ]; then
    rm "$cli_file"
    printf '  ✓ Removed %s\n' "$cli_file"
  fi

  # The lib modules travel with the CLI: an installed copy without them is a
  # version skew that cannot run. A suite asset, like the gates and the config
  # reader — a named-plugin uninstall leaves it alone because the suite stays.
  local lib_dir; lib_dir="$(_root "$scope")/lib"
  if [ -d "$lib_dir" ]; then
    rm -rf "$lib_dir"
    printf '  ✓ Removed %s\n' "$lib_dir"
  fi

  # Remove enforce-suite.sh and the gates it sources
  if [ -d "$gates_dir" ]; then
    rm -rf "$gates_dir"
    printf '  ✓ Removed %s\n' "$gates_dir"
  fi
  # The shared config reader goes with the gates: the PostToolUse hooks that
  # survive a suite uninstall do not read config, and installing any plugin
  # reinstalls it.
  local cfg_lib; cfg_lib="$(dirname "$hook_file")/aether-config.sh"
  [ -f "$cfg_lib" ] && { rm "$cfg_lib"; printf '  ✓ Removed %s\n' "$cfg_lib"; }
  if [ -f "$hook_file" ]; then
    rm "$hook_file"
    printf '  ✓ Removed %s\n' "$hook_file"
  fi

  # Tidy up directories the install created, but only if nothing else is in
  # them — a local install shares .claude/hooks/ with anything the user put there.
  # plugin-hooks/ is created by the engine, so it is removed before its parent.
  rmdir "$(_plugin_hooks "$scope")" 2>/dev/null || true
  rmdir "$(dirname "$hook_file")" 2>/dev/null || true
  [ "$scope" = "global" ] || rmdir .bin 2>/dev/null || true

  # Remove CLAUDE.md block
  if [ "$clean_claude_md" = true ] && [ -f "$claude_file" ]; then
    for marker in "aether" "cairn" "temper" "whetstone" "bonsai"; do
      if grep -q "<!-- ${marker}:start -->" "$claude_file" 2>/dev/null; then
        awk "/<!-- ${marker}:start -->/{skip=1} !skip{print} /<!-- ${marker}:end -->/{skip=0}" \
          "$claude_file" > "$claude_file.tmp" && mv "$claude_file.tmp" "$claude_file"
        printf '  ✓ Removed %s section from %s\n' "$marker" "$claude_file"
      fi
    done
  fi

  # Remove the manifest for this scope only. Removing both meant a local
  # uninstall deleted the global install's record of its clone path, after
  # which `aether update` could no longer find the repository.
  if [ -f "$manifest" ]; then
    rm "$manifest"
    printf '  ✓ Removed %s\n' "$manifest"
  fi

  printf '\nPlugins (bonsai, whetstone, temper, cairn) remain installed for standalone use.\n'
  printf 'Restart Claude Code to apply changes.\n'
}
# ═══════════════════════════════════════════════════════════════════════════
# TRUST
# ═══════════════════════════════════════════════════════════════════════════

# _trust_record — write (or refresh) this project's hash
_trust_record() {
  local f here h tmp
  f=$(aether_trust_file); here=$(pwd -P); h=$(aether_hash_project)
  _dry && { printf '  [dry-run] would trust %s\n' "$here"; return 0; }
  mkdir -p "$(dirname "$f")"; [ -f "$f" ] || : > "$f"
  tmp="$f.tmp"
  awk -v p="$here" '{ i = index($0, " "); if (substr($0, i + 1) != p) print }' "$f" > "$tmp"
  printf '%s %s\n' "$h" "$here" >> "$tmp"
  mv "$tmp" "$f"
}

# Prints how many it removed, so the caller can stay quiet when there were none.
_trust_prune_dead() {
  local f tmp n=0 state path
  f=$(aether_trust_file); [ -f "$f" ] || { printf 0; return 0; }
  tmp="$f.tmp"; : > "$tmp"
  while IFS=$'\t' read -r state path; do
    [ -n "$path" ] || continue
    if [ "$state" = dead ]; then n=$((n + 1)); continue; fi
    grep -F -- " $path" "$f" >> "$tmp" 2>/dev/null || true
  done <<EOF
$(aether_trust_entries)
EOF
  if _dry; then rm -f "$tmp"; printf '%s' "$n"; return 0; fi
  mv "$tmp" "$f"
  printf '%s' "$n"
}

# <path> — drop one recorded project, wherever it is. _trust_forget is this for the
# current directory; the migration needs it for a subdirectory it just emptied.
_trust_forget_path() {
  local f tmp target="$1"
  [ -n "$target" ] || return 0
  f=$(aether_trust_file); [ -f "$f" ] || return 0
  _dry && return 0
  tmp="$f.tmp"
  awk -v p="$target" '{ i = index($0, " "); if (substr($0, i + 1) != p) print }' "$f" > "$tmp"
  mv "$tmp" "$f"
}

_trust_forget() {
  local f here tmp
  f=$(aether_trust_file); here=$(pwd -P)
  [ -f "$f" ] || return 0
  _dry && { printf '  [dry-run] would untrust %s\n' "$here"; return 0; }
  tmp="$f.tmp"
  awk -v p="$here" '{ i = index($0, " "); if (substr($0, i + 1) != p) print }' "$f" > "$tmp"
  mv "$tmp" "$f"
}

# What the user is consenting to, shown before they consent to it. Anything else
# would make `aether trust` a formality.
_trust_preview() {
  local any=0 v k sec
  if [ -f .aether/config ]; then
    # Every area, not just the root. In a monorepo all the commands live in
    # [project:<path>] sections, so reading only [project] showed nothing at all
    # while authorising a dozen — which turns the preview into a formality, the
    # exact thing it exists to prevent.
    while IFS= read -r sec; do
      [ -n "$sec" ] || continue
      # Keys come straight from the file, not from _check_keys — that resolves
      # through the trust gate, and during a preview the project is untrusted by
      # definition, so it would show almost nothing. Showing you the file is the point.
      while IFS= read -r k; do
        [ -n "$k" ] || continue
        _cfg_is_command "$k" || continue
        v=$(aether_cfg_read .aether/config "$sec" "$k")
        [ -n "$v" ] || continue
        [ "$any" -eq 0 ] && { printf '\n  Commands the critics would run:\n'; any=1; }
        if [ "$sec" = project ]; then printf '    %-24s %s\n' "$k" "$v"
        else printf '    %-24s %s\n' "${sec#project:}/$k" "$v"; fi
      done <<EOTK
$(aether_cfg_keys .aether/config | awk -F'|' -v s="$sec" '$1 == s { print $2 }')
EOTK
    done <<EOTS
$(_project_areas)
EOTS
  fi
  if [ -f .aether/rules.md ]; then
    printf '\n  Prose that would reach a critic (.aether/rules.md, %s line(s)):\n' \
      "$(awk 'END{print NR}' .aether/rules.md)"
    awk 'NR <= 12 { printf "    %s\n", $0 } END { if (NR > 12) printf "    … %d more line(s)\n", NR - 12 }' .aether/rules.md
    any=1
  fi
  [ "$any" -eq 0 ] && printf '\n  Nothing executable and no prose — this project only sets thresholds.\n'
  return 0
}
cmd_trust() {
  local sub="${1:-set}"
  case "$sub" in
    list)
      local state path any=""
      while IFS=$'\t' read -r state path; do
        [ -n "$path" ] || continue
        any=1; printf '  %-8s %s\n' "$state" "${path/#$HOME/~}"
      done <<EOF
$(aether_trust_entries)
EOF
      [ -n "$any" ] || printf '  no projects trusted yet\n'
      return 0 ;;
    prune)
      local n; n=$(_trust_prune_dead)
      [ "${n:-0}" -gt 0 ] && printf '  ✓ removed %s entry(ies) whose directory no longer exists\n' "$n" \
                          || printf '  nothing to prune\n'
      return 0 ;;
    --forget|forget|remove)
      _trust_forget; printf '  ✓ %s is no longer trusted\n' "$(pwd -P)" ;;
    status)
      local st; st=$(aether_trust_state)
      printf '  %s: %s\n' "$(pwd -P)" "$st"
      case "$st" in
        ok)      printf '  [project] commands and rules.md are in use.\n' ;;
        changed) printf '  Edited since it was trusted — both are being IGNORED.\n' ;;
        nohash)  printf '  No SHA-256 available (shasum, sha256sum or openssl).\n'
                 printf '  Trust cannot be verified, so nothing is trusted.\n' ;;
        *)       printf '  Untrusted — [project] commands and rules.md are being ignored.\n' ;;
      esac ;;
    *)
      [ -f .aether/config ] || [ -f .aether/rules.md ] || {
        printf 'Nothing to trust: this project has no .aether/config or .aether/rules.md.\n'; return 1; }
      [ "$(aether_trust_state)" = nohash ] && {
        printf 'Cannot trust: no SHA-256 available (shasum, sha256sum or openssl).\n'
        printf 'Trust is a content hash, and a weaker one would not be trust.\n'; return 1; }
      printf 'Trusting %s\n' "$(pwd -P)"
      _trust_preview
      printf '\n'
      _trust_record
      printf '  ✓ trusted. Re-run `aether trust` after editing either file by hand;\n'
      printf '    changes made with `aether config set` re-hash automatically.\n' ;;
  esac
}
# ═══════════════════════════════════════════════════════════════════════════
# MIGRATION  (pre-1.0 layout → <root>)
#
# Idempotent, so an interrupted run finishes on the next attempt, and running
# it on an already-migrated machine is a no-op. Where both old and new exist,
# NEW WINS — the old file is copied to .bak and removed, never merged over the
# top of a value the user has already set in the new place.
# ═══════════════════════════════════════════════════════════════════════════

_retire() {                       # back up, then remove
  local f="$1"
  [ -e "$f" ] || return 0
  _dry && { printf '    would retire %s (backup at %s.bak)\n' "$f" "$f"; return 0; }
  cp -R "$f" "$f.bak" 2>/dev/null || true
  rm -rf "$f"
}

# Old <plugin>.config → one [section] in <root>/config
_migrate_configs() {
  local scope="$1" dest old plugin section key val moved=0
  dest="$(_cfg_file "$scope")"
  for plugin in $(_plugins_available); do
    section=$(_mf "$plugin" config_section); section="${section:-$plugin}"
    [ "$scope" = global ] && old="$HOME/.claude/${section}.config" || old="./${section}.config"
    [ -f "$old" ] || continue
    while IFS= read -r line; do
      case "$line" in ''|'#'*) continue ;; esac
      key="${line%%:*}"; val="${line#*:}"
      # Strip surrounding whitespace without invoking sed per line.
      key="${key#"${key%%[![:space:]]*}"}"; key="${key%"${key##*[![:space:]]}"}"
      val="${val#"${val%%[![:space:]]*}"}"; val="${val%"${val##*[![:space:]]}"}"
      [ -n "$key" ] || continue
      # New wins: only carry a key the new file does not already define.
      [ -n "$(_cfg_read "$dest" "$section" "$key")" ] && continue
      _cfg_set "$dest" "$section" "$key" "$val" "$(_mf "$plugin" "config.$key.doc")"
    done < "$old"
    _retire "$old"; moved=$((moved + 1))
  done
  [ "$moved" -gt 0 ] && printf '    %s config file(s) → %s\n' "$moved" "$dest"
  return 0
}

# Append a section to rules.md unless it is already there. Prose concatenates
# rather than overriding, so re-running must not duplicate a block.
# Returns 1 when there was nothing to do, so the caller stays quiet on a
# re-run instead of reporting an import it did not perform.
_rules_append() {
  local dest="$1" section="$2" src="$3"
  [ -f "$src" ] || return 1
  if [ -f "$dest" ] && grep -q "^\[$section\]$" "$dest"; then return 1; fi
  _dry && { printf '    would import %s → %s [%s]\n' "$src" "$dest" "$section"; return 0; }
  mkdir -p "$(dirname "$dest")"
  [ -s "$dest" ] && printf '\n' >> "$dest"
  printf '[%s]\n' "$section" >> "$dest"
  cat "$src" >> "$dest"
}

# The two prose mechanisms that existed before rules.md, plus cairn's template
# pointer. cairn's pr.rules_file is why one user's rules ended up at
# ~/.cairn/pr-rules.md — a path the suite never defined but happily followed.
_migrate_rules() {
  local scope="$1" dest rules_src tmpl_src
  dest="$(_rules_file "$scope")"

  if [ "$scope" = local ] && [ -f "./whetstone.config.md" ]; then
    _rules_append "$dest" "critique-plan" "./whetstone.config.md"
    _retire "./whetstone.config.md"
    printf '    whetstone.config.md → %s [critique-plan]\n' "$dest"
  fi

  # Read from THIS scope only. Resolving normally would pull a global
  # pr.rules_file into every project's rules.md, turning one setting into a
  # copy in every repo the user migrates.
  rules_src=$(_scoped_cfg "$scope" cairn pr.rules_file)
  rules_src="${rules_src/#\~/$HOME}"
  if [ -n "$rules_src" ] && [ -f "$rules_src" ] \
     && _rules_append "$dest" "draft-pr" "$rules_src"; then
    printf '    %s → %s [draft-pr]\n' "$rules_src" "$dest"
  fi

  tmpl_src=$(_scoped_cfg "$scope" cairn pr.template_file)
  tmpl_src="${tmpl_src/#\~/$HOME}"
  if [ -n "$tmpl_src" ] && [ -f "$tmpl_src" ] \
     && [ ! -f "$(_root "$scope")/templates/pr.md" ]; then
    _op_copy "$tmpl_src" "$(_root "$scope")/templates/pr.md" >/dev/null 2>&1 || true
    printf '    %s → %s/templates/pr.md\n' "$tmpl_src" "$(_root "$scope")"
  fi
  return 0
}

# One scope, new file then old, with no cross-scope fallback.
_scoped_cfg() {
  local scope="$1" section="$2" key="$3" v old
  v=$(aether_cfg_read "$(_cfg_file "$scope")" "$section" "$key")
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  [ "$scope" = global ] && old="$HOME/.claude/$section.config" || old="./$section.config"
  aether_cfg_read "$old" "" "$key"
}

# Generated output leaves .claude/plans/, which is plan mode's directory, not
# ours. Plan files themselves stay — the user wrote those.
_migrate_out() {
  local scope="$1" out src
  [ "$scope" = local ] || return 0
  out="$(_out_dir "$scope")"
  for src in .claude/plans/CRITIQUE.md .claude/plans/TEMPER.md; do
    [ -f "$src" ] || continue
    [ -f "$out/$(basename "$src")" ] || _op_copy "$src" "$out/$(basename "$src")" >/dev/null 2>&1
    _retire "$src"
    printf '    %s → %s/\n' "$src" "$out"
  done
  if [ -f .claude/plans/.whetstone-nudged ]; then
    _dry || { mkdir -p "$out"; : > "$out/.nudged"; }
    _retire .claude/plans/.whetstone-nudged
  fi
  return 0
}

_migrate_manifest() {
  local scope="$1" old new
  [ "$scope" = global ] && old="$LEGACY_GLOBAL_MANIFEST" || old="$LEGACY_LOCAL_MANIFEST"
  new="$(_manifest_for "$scope")"
  [ -f "$old" ] || return 0
  [ -f "$new" ] || _op_copy "$old" "$new" >/dev/null 2>&1
  _retire "$old"
  printf '    %s → %s\n' "$old" "$new"
  return 0
}

# A nested install becomes an area of its parent.
#
# Before `[project:<path>]` existed, the only way to give a subfolder its own
# toolchain was to run `aether install` inside it — which is what pimento did for
# backend/. That leaves the rest of the repo unconfigured and makes the gates fire
# only when the shell happens to be in that directory.
#
# Conservative on two counts. It only touches a directory in the *same git work
# tree*, because a vendored repository in a subdirectory is not an area of a
# monorepo. And it moves `[project]` keys only: any other section is reported and
# left alone, because the parent may already set the same key differently and
# guessing which wins is worse than saying so.
_migrate_nested() {
  local parent_cfg top nested dir sub key val pval moved=0
  [ "$1" = local ] || return 0
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
  [ "$top" = "$(pwd -P)" ] || return 0
  parent_cfg=$(_cfg_file local)

  while IFS= read -r nested; do
    [ -n "$nested" ] || continue
    dir=$(dirname "$(dirname "$nested")")          # foo/.aether/config -> foo
    dir="${dir#./}"
    [ "$dir" = "." ] && continue
    [ "$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" = "$top" ] || {
      printf '    %s/.aether/ is a separate git work tree — left alone\n' "$dir"; continue; }
    sub="project:$dir"

    while IFS='|' read -r nsec nkey; do
      [ -n "$nkey" ] || continue
      val=$(aether_cfg_read "$nested" "$nsec" "$nkey")
      if [ "$nsec" = project ]; then
        if [ -n "$(aether_cfg_read "$parent_cfg" "$sub" "$nkey")" ]; then
          printf '    [%s] %s already set in the parent — nested value not used\n' "$sub" "$nkey"
        else
          _cfg_set "$parent_cfg" "$sub" "$nkey" "$val" \
                   "$(_mf temper "config.$nkey.doc")"
        fi
      else
        pval=$(aether_cfg_read "$parent_cfg" "$nsec" "$nkey")
        if [ -z "$pval" ]; then
          _cfg_set "$parent_cfg" "$nsec" "$nkey" "$val"
        elif [ "$pval" != "$val" ]; then
          printf '    [%s] %s differs — kept the parent\n' "$nsec" "$nkey"
          printf '      parent: %s\n      %s: %s\n' "$pval" "$dir" "$val"
        fi
      fi
    done <<EONK
$(aether_cfg_keys "$nested")
EONK

    if [ -f "$dir/.aether/rules.md" ] && [ ! -f "$(_rules_file local)" ]; then
      _op_copy "$dir/.aether/rules.md" "$(_rules_file local)" >/dev/null 2>&1 || true
      printf '    %s/.aether/rules.md → %s\n' "$dir" "$(_rules_file local)"
    fi
    _retire "$dir/.aether"
    # The nested path may have been trusted in its own right. Its config is gone now,
    # so the entry can never match again and `aether doctor` would report it as
    # `changed` for ever — a permanent warning in the one tool whose job is
    # signalling, which teaches people to ignore it.
    _trust_forget_path "$(cd "$dir" 2>/dev/null && pwd -P)"
    printf '    %s/.aether/ → [%s]  (backup at %s/.aether.bak)\n' "$dir" "$sub" "$dir"
    moved=$((moved + 1))
  done <<EONESTED
$(find . -mindepth 3 -maxdepth 4 -type f -path '*/.aether/config' 2>/dev/null | sort)
EONESTED
  [ "$moved" -gt 0 ] && printf '    %s nested install(s) folded in. Re-run `aether trust`.\n' "$moved"
  return 0
}

_migrate_layout() {
  local scope="$1" any=""
  # Cheap check first: say nothing at all on a machine with nothing to move.
  if [ "$scope" = global ]; then
    [ -e "$LEGACY_HOOK_DIR" ] || [ -f "$LEGACY_GLOBAL_MANIFEST" ] && any=1
  else
    [ -e "$LEGACY_LOCAL_HOOKS/enforce-suite.sh" ] || [ -f "$LEGACY_LOCAL_MANIFEST" ] && any=1
  fi
  for plugin in $(_plugins_available); do
    local sec; sec=$(_mf "$plugin" config_section); sec="${sec:-$plugin}"
    [ "$scope" = global ] && [ -f "$HOME/.claude/${sec}.config" ] && any=1
    [ "$scope" = local  ] && [ -f "./${sec}.config" ] && any=1
  done
  [ "$scope" = local ] && { [ -f ./whetstone.config.md ] || [ -f .claude/plans/CRITIQUE.md ] \
    || [ -f .claude/plans/TEMPER.md ]; } && any=1
  [ "$scope" = local ] && [ -n "$(find . -mindepth 3 -maxdepth 4 -type f -path '*/.aether/config' 2>/dev/null)" ] && any=1
  [ -n "$any" ] || return 0

  printf '  Migrating to %s/\n' "$(_root "$scope")"
  _migrate_rules    "$scope"   # before configs: it reads pr.rules_file from them
  _migrate_configs  "$scope"
  _migrate_out      "$scope"
  _migrate_nested   "$scope"
  _migrate_manifest "$scope"
  return 0
}

# Runs only once the new hook is registered, so an interrupted upgrade can
# never leave a machine with no gate at all.
_retire_legacy_hooks() {
  local scope="$1" newhook
  newhook="$(_hook_dir "$scope")/enforce-suite.sh"
  [ -f "$newhook" ] || return 0
  if [ "$scope" = global ]; then
    [ -e "$LEGACY_HOOK_DIR" ] && { _retire "$LEGACY_HOOK_DIR"
      printf '    retired %s\n' "$LEGACY_HOOK_DIR"; }
  else
    local f
    for f in "$LEGACY_LOCAL_HOOKS/enforce-suite.sh" "$LEGACY_LOCAL_HOOKS/gates" \
             "$LEGACY_LOCAL_HOOKS/plugin-hooks"; do
      [ -e "$f" ] && _retire "$f"
    done
    # Only if we are the last thing in it — a user may keep their own hooks here.
    rmdir "$LEGACY_LOCAL_HOOKS" 2>/dev/null || true
  fi
  return 0
}
cmd_install() {
  local scope="local" want=""
  WITH_CLAUDE_MD=false
  local no_bonsai=false
  _mf_warm   # one read per manifest; the engine asks the manifests per plugin
  for arg in "$@"; do
    case "$arg" in
      global|--global) scope="global" ;;
      --claude-md)     WITH_CLAUDE_MD=true ;;
      --no-bonsai)     no_bonsai=true ;;
      --dry-run)       DRY_RUN=true ;;
      -*)              printf 'Unknown option: %s\n' "$arg"; return 1 ;;
      *)               want="$want $arg" ;;
    esac
  done

  local repo; repo=$(_repo_root) || { printf 'Cannot locate the aether clone.\n'; return 1; }
  _dry && printf '\n[dry-run] nothing below is written.\n'
  local targets; targets=$(_plugins_available)
  [ -n "$want" ] && targets="$want"

  local settings; settings=$(_settings "$scope")
  if ! _dry; then
    mkdir -p "$(dirname "$settings")"
    [ -f "$settings" ] || printf '{}\n' > "$settings"
    _backup "$settings"
  fi

  # Per-plugin PreToolUse hooks are superseded by enforce-suite.sh.
  _json_remove_stale_hooks "$settings" || true

  # Before anything is written, so the install lands on the new layout rather
  # than beside a half-migrated old one.
  _migrate_layout "$scope"

  printf '\nInstalling from %s ...\n' "$repo"
  local installed="" failed=0 p
  for p in $targets; do
    [ "$p" = bonsai ] && [ "$no_bonsai" = true ] && { printf '  bonsai: skipped (--no-bonsai)\n'; continue; }
    if _engine_install "$p" "$scope" 1; then
      installed="$installed $p"
      [ -n "$(_mf "$p" mcp.bonsai-py.command)" ] && _json_mcp_sync "$p" "$repo/plugins/$p" add || true
    else
      # 2 means "prerequisites missing, skipped" — not a failure.
      [ $? -eq 2 ] || failed=1
    fi
  done
  _json_remove_stale_hooks "$settings" || true

  # Suite hook and the gates it sources.
  printf '\nInstalling suite hook...\n'
  local hookdir; hookdir=$(_hook_dir "$scope")
  local gates;   gates=$(_gates_dir "$scope")
  _dry || mkdir -p "$hookdir" "$gates"
  _op_copy "$repo/hooks/enforce-suite.sh" "$hookdir/enforce-suite.sh"
  rm -f "$gates"/enforce-*.sh 2>/dev/null || true
  for p in $installed; do
    local g="$repo/plugins/$p/hooks/enforce-$p.sh"
    [ -f "$g" ] && _op_copy "$g" "$gates/enforce-$p.sh"
  done
  local _n=0 _g
  for _g in "$gates"/enforce-*.sh; do [ -f "$_g" ] && _n=$((_n + 1)); done
  _ok "$(printf '%s gates installed' "$_n")"
  _json_register_suite_hook "$settings" "$hookdir/enforce-suite.sh" \
    && _ok 'PreToolUse hook registered'
  # Now, and only now, is it safe to delete the hook the old layout was using.
  _retire_legacy_hooks "$scope"
  # …and to deregister anything still pointing at it, in either phase.
  if [ "$scope" = global ]; then
    _json_drop_hooks_matching "$settings" "$LEGACY_HOOK_DIR/" || true
  else
    _json_drop_hooks_matching "$settings" "$LEGACY_LOCAL_HOOKS/" || true
  fi

  # The config reader the gates source. They run from <root>/hooks/gates/ and
  # cannot reach into the clone, so the reader is installed beside them —
  # the same reason the gates themselves are copied rather than sourced in place.
  _op_copy "$repo/hooks/aether-config.sh" "$hookdir/aether-config.sh"

  # Permissions, aggregated from the manifests of what actually installed.
  local add="Bash Read Write" drop=""
  for p in $installed; do add="$add $(_mf "$p" permissions)"; done
  # Cleanup is unconditional: a stale permission outlives the plugin that wrote
  # it, so scoping this to what installed *this run* would strand it forever.
  for p in $(_plugins_available); do drop="$drop $(_mf "$p" legacy_permissions)"; done
  _json_sync_perms "$settings" "$add" "$drop" && _ok 'permissions synced'

  _op_copy "$repo/bin/aether" "$(_cli_dir "$scope")/aether"
  _ok 'aether CLI installed'

  # The modules the CLI sources at startup, beside the config reader for the
  # same reason: an installed copy cannot reach into the clone. Silent on
  # success so the install transcript is unchanged; a CLI without its lib tree
  # is version skew that cannot run.
  _op_copy_tree "$repo/lib" "$(_root "$scope")/lib" \
    || { printf '  ✗ could not install the lib modules\n'; return 1; }

  # A first config with every key present but commented out at its default, so
  # "what can I put here?" is answered by the file itself. Never overwrites one.
  if [ ! -f "$(_cfg_file "$scope")" ]; then
    _seed_config "$(_cfg_file "$scope")"
    _dry || printf '  ✓ starter config written to %s\n' "$(_cfg_file "$scope")"
  fi

  if [ "$WITH_CLAUDE_MD" = true ]; then
    _backup "$(_claude_md "$scope")"
    for p in $(_plugins_available); do
      _op_unsplice "$(_claude_md "$scope")" "$(_mf "$p" template.sentinel)" >/dev/null 2>&1 || true
    done
    _op_splice "$(_claude_md "$scope")" aether "$repo/templates/CLAUDE.md" nowrap
    _ok 'aether CLAUDE.md block written'
  fi

  local shipped=""
  for p in $installed; do shipped="$shipped $(_mf "$p" commands)"; done
  local mf; mf=$(_manifest_for "$scope")
  if _dry; then
    printf '\n[dry-run] complete. Run without --dry-run to apply.\n'; return 0
  fi
  mkdir -p "$(dirname "$mf")"
  cat > "$mf" <<MEOF
version=$VERSION
scope=$scope
hook=$hookdir/enforce-suite.sh
gates=$gates
repo=$repo
claude_md=$WITH_CLAUDE_MD
agents=${AETHER_INSTALL_AGENTS:-claude}
plugins=$(echo $installed)
commands=$(echo $shipped)
MEOF
  printf '\n  ✓ manifest written to %s\n' "$mf"
  [ "$failed" -eq 0 ] || { printf '\naether installed with errors.\n'; return 1; }
  printf '\naether v%s installed (%s). Restart Claude Code to activate.\n' "$VERSION" "$scope"
}

# _forward_native <plugin> <args...> — exec a cli.native plugin's own CLI.
