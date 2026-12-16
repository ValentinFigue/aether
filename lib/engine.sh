# lib/engine.sh — the suite engine: paths and scopes, the manifest reader, the
# config-reader wiring, the install/uninstall primitives, hook wiring, and the
# per-plugin install and uninstall. Sourced by bin/aether at startup; never
# executed directly.

_config_get() {
  local file="$1" key="$2"
  [ -f "$file" ] && grep "^$key:" "$file" | sed "s/^$key: *//" | head -1 || true
}

_config_set() {
  local file="$1" key="$2" value="$3"
  if [ -f "$file" ] && grep -q "^$key:" "$file"; then
    awk -v k="$key" -v v="$value" '$0 ~ "^"k":" {print k": "v; next} {print}' \
      "$file" > "$file.tmp" && mv "$file.tmp" "$file"
  else
    mkdir -p "$(dirname "$file")"
    printf '%s: %s\n' "$key" "$value" >> "$file"
  fi
}

_hook_registered() {
  [ -f "$(_settings global)" ] && grep -q "enforce-suite" "$(_settings global)" 2>/dev/null
}

_manifest_get() {
  local key="$1"
  local manifest=""
  for m in "$LEGACY_GLOBAL_MANIFEST" "$(_manifest_for global)" \
           "$LEGACY_LOCAL_MANIFEST"  "$(_manifest_for local)"; do
    [ -f "$m" ] && manifest="$m"
  done
  [ -z "$manifest" ] && return 0
  grep "^$key=" "$manifest" | sed "s/^$key=//" | head -1 || true
}

# ═══════════════════════════════════════════════════════════════════════════
# ENGINE
#
# One implementation of install and uninstall, driven by plugins/<name>/
# aether.plugin. Replaces five installers and five uninstallers that expressed
# the same five operations — copy a file, copy a tree, symlink, upsert a JSON
# key, splice a sentinel block — over per-plugin data.
#
# Uninstall reads the same manifest in reverse, which is what makes the
# install/uninstall asymmetries structurally impossible rather than merely
# fixed. Four had drifted: temper's uninstaller never removed its commands,
# cairn's never removed its permissions.
# ═══════════════════════════════════════════════════════════════════════════

# ── Where the clone is ───────────────────────────────────────────────────────
# Running from the clone (install.sh execs us) the repo is two levels up.
# Running installed, the manifest recorded it.
_repo_root() {
  local here
  # An explicit override wins: it makes the engine testable without a real
  # install, and lets a shim name a clone it was not copied out of.
  [ -n "${AETHER_REPO:-}" ] && [ -d "$AETHER_REPO/plugins" ] \
    && { printf '%s' "$AETHER_REPO"; return 0; }
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
  if [ -d "$here/../plugins" ]; then
    (cd "$here/.." && pwd -P); return 0
  fi
  local recorded; recorded=$(_manifest_get "repo") || recorded=""
  [ -n "$recorded" ] && [ -d "$recorded/plugins" ] && { printf '%s' "$recorded"; return 0; }
  return 1
}

# ── Manifest reader ──────────────────────────────────────────────────────────
# Plain grep/sed, deliberately: no python3, node or jq is needed to work out
# what to install. Only the settings.json steps need an interpreter, which is
# the same degradation the hand-written installers had.
# Plain awk per lookup. A variant that loaded every manifest into one shell
# variable and answered with parameter expansion was tried and reverted: it cut
# awk invocations from 225 to 73 for `aether config show` and made it 2.5×
# SLOWER, because `${all#*"$needle"}` over a 400-line string, ~150 times, is
# quadratic in bash. Fewer processes is not the same as less work.
_mf() {
  local plugin="$1" key="$2" dump
  # A plugin name that is not an identifier cannot have a dump variable and
  # cannot have a manifest either; skip straight to the path check, which is
  # the behaviour the file-based reader had.
  case "$plugin" in ''|*[!a-zA-Z0-9_-]*) dump="" ;;
    *) eval "dump=\${_MFDUMP_$plugin-}" ;;
  esac
  # Warm, the manifest is already in memory and one awk answers from it; cold,
  # one awk reads the file itself — the same one spawn the file-based reader
  # cost, so an unwarmed caller is no heavier than before. Values go through
  # ENVIRON, not -v: `-v` rewrites backslashes in its argument, and manifest
  # values contain them.
  if [ -n "$dump" ]; then
    AETHER_MFK="$key" AETHER_MFD="$dump" awk 'BEGIN {
      d = ENVIRON["AETHER_MFD"]; k = ENVIRON["AETHER_MFK"]
      n = split(d, lines, "\n")
      for (i = 1; i <= n; i++)
        if (index(lines[i], k ":") == 1) {
          v = substr(lines[i], length(k) + 2)
          sub(/^[[:space:]]+/, "", v)
          print v; exit
        }
    }'
  else
    local repo f
    repo=$(_repo_root) || return 1
    f="$repo/plugins/$plugin/aether.plugin"
    [ -f "$f" ] || return 1
    AETHER_MFK="$key" AETHER_MFF="$f" awk 'BEGIN {
      k = ENVIRON["AETHER_MFK"]
      while ((getline l < ENVIRON["AETHER_MFF"]) > 0)
        if (index(l, k ":") == 1) {
          v = substr(l, length(k) + 2)
          sub(/^[[:space:]]+/, "", v)
          print v
          exit
        }
    }'
  fi
}

# _mf_warm — read every available manifest once per invocation. The commands
# that ask the schema per key (config, check, doctor) call this first so
# their per-key _mf calls answer from memory; one-off callers never pay for
# it and _mf loads lazily instead.
_mf_warm() {
  [ -n "${_MFWARM:-}" ] && return 0
  local repo plugin
  repo=$(_repo_root) || return 0
  for plugin in $(_plugins_available); do
    eval "_MFDUMP_$plugin=\$(cat \"$repo/plugins/$plugin/aether.plugin\" 2>/dev/null)"
  done
  _MFWARM=1
}


# Every plugin with a manifest in the clone. Replaces the hardcoded
# PLUGINS="bonsai whetstone temper cairn", so a new plugin appears in
# `aether status` by existing.
_plugins_available() {
  local repo; repo=$(_repo_root) || return 0
  local d
  for d in "$repo"/plugins/*/aether.plugin; do
    [ -f "$d" ] || continue
    basename "$(dirname "$d")"
  done
}

# ── Scope resolver ───────────────────────────────────────────────────────────
# The single place a scope becomes a path. Scope handling was got wrong twice
# in the previous release — `aether uninstall` and all three plugin `update`s —
# because every call site re-derived these by hand.
# ── Sectioned config ─────────────────────────────────────────────────────────
# The reader lives in hooks/aether-config.sh because the gates need it too, and
# they cannot source anything out of the clone. One parser, two callers.
for _lib in "$(dirname "${BASH_SOURCE[0]}")/../hooks/aether-config.sh" \
            "${AETHER_HOME:-$HOME/.aether}/hooks/aether-config.sh" \
            ".aether/hooks/aether-config.sh"; do
  # shellcheck source=/dev/null
  [ -f "$_lib" ] && { . "$_lib"; break; }
done
if ! command -v aether_cfg_get >/dev/null 2>&1; then
  # Degrade rather than die: an install can still place files, it just cannot
  # read anyone's settings. The paths must still resolve or nothing works.
  printf 'aether: cannot find aether-config.sh; config values fall back to defaults.\n' >&2
  aether_root()       { [ "$1" = global ] && printf '%s' "${AETHER_HOME:-$HOME/.aether}" || printf '.aether'; }
  aether_cfg_file()   { printf '%s/config' "$(aether_root "$1")"; }
  aether_rules_file() { printf '%s/rules.md' "$(aether_root "$1")"; }
  aether_cfg_read()   { :; }
  aether_cfg_get()    { :; }
fi
# Preload once, here, in the top-level shell. Every _cfg_get call site wraps it
# in $( ), which forks — so without this the dump was rebuilt for every key, and
# `aether config show` re-read both files ~36 times. Subshells inherit the
# variables, so one preload here serves all of them; a write invalidates it and
# the next read rebuilds.
command -v aether_cfg_preload >/dev/null 2>&1 && aether_cfg_preload

_cfg_read() { aether_cfg_read "$@"; }
_cfg_get()  { aether_cfg_get  "$@"; }

# Two roots, same name and same shape: ~/.aether globally, .aether in a project.
# $AETHER_HOME overrides the global one, for anyone who prefers ~/.config/aether.
#
# The split is deliberate. .claude/ holds what Claude Code itself reads —
# commands it globs, settings.json, skills, CLAUDE.md, and plan mode's plans/.
# .aether/ holds what aether owns. Hook *scripts* move here because settings.json
# references them by absolute path, so they can live anywhere; that also retires
# ~/.local/share/aether and fixes an asymmetry where the global hook and the
# local hook had different parents.
_root()         { aether_root "$1"; }
_hook_dir()     { printf '%s/hooks' "$(_root "$1")"; }
_gates_dir()    { printf '%s/hooks/gates' "$(_root "$1")"; }
_plugin_hooks() { printf '%s/hooks/plugin-hooks' "$(_root "$1")"; }
_cfg_file()     { aether_cfg_file "$1"; }
_rules_file()   { aether_rules_file "$1"; }
_out_dir()      { printf '%s/out' "$(_root "$1")"; }
_manifest_for() { printf '%s/manifest' "$(_root "$1")"; }
_trust_file()   { printf '%s/trusted' "$(_root global)"; }

# Claude Code's own directories, unchanged.
_claude_dir()   { [ "$1" = global ] && printf '%s' "$HOME/.claude"        || printf '.claude'; }
_commands_dir() { printf '%s/commands' "$(_claude_dir "$1")"; }
_settings()     { printf '%s/settings.json' "$(_claude_dir "$1")"; }
_claude_md()    { [ "$1" = global ] && printf '%s' "$HOME/.claude/CLAUDE.md" || printf './CLAUDE.md'; }
_cli_dir()      { [ "$1" = global ] && printf '%s' "$HOME/.local/bin"     || printf '.bin'; }
# ── Primitives ───────────────────────────────────────────────────────────────
# Non-fatal by design. These run under `set -e`, partway through an install; a
# single unwritable file must not abort and leave a half-configured machine.

# DRY_RUN is honoured in the primitives rather than at each call site: all
# mutation funnels through these five plus the JSON helpers, so one guard each
# covers the engine.
_dry() { [ "${DRY_RUN:-false}" = true ]; }

# Announce a completed step. Under --dry-run the same message is marked as not
# applied, because "✓ hook registered" in a dry run is simply untrue.
_ok() {
  if _dry; then printf '  · %s — not applied\n' "$*"
  else printf '  ✓ %s\n' "$*"; fi
}

# Replaces by rename, never in place.
#
# `cp` truncates and rewrites the destination, and bash reads a script
# incrementally as it executes. So `aether update` — which runs from
# ~/.local/bin/aether and copies a new bin/aether over it — shifted the byte
# offsets under the interpreter, and bash resumed mid-token:
# `syntax error near unexpected token ';;'`, from inside the dispatcher's case,
# after the install had otherwise finished successfully.
#
# A rename swaps the directory entry and leaves the original inode alone, so a
# process already executing the old file runs to completion on it. This is why
# every copy goes through a temp file in the destination directory — same
# filesystem, so the rename is atomic.
_op_copy() {
  local src="$1" dst="$2" tmp
  _dry && { printf '  [dry-run] copy %s\n' "$dst"; return 0; }
  mkdir -p "$(dirname "$dst")" 2>/dev/null || true
  tmp="$dst.aether-tmp.$$"
  if cp "$src" "$tmp" 2>/dev/null; then
    [ -x "$src" ] && chmod +x "$tmp" 2>/dev/null || true
    if mv -f "$tmp" "$dst" 2>/dev/null; then return 0; fi
  fi
  rm -f "$tmp" 2>/dev/null || true
  printf '  ! could not write %s\n' "$dst"; return 1
}

_op_copy_tree() {
  local src="$1" dst="$2"
  _dry && { printf '  [dry-run] copy tree %s\n' "$dst"; return 0; }
  mkdir -p "$dst" 2>/dev/null || true
  if command -v rsync >/dev/null 2>&1; then
    rsync -r "$src/" "$dst/" 2>/dev/null && return 0
  else
    cp -R "$src/." "$dst/" 2>/dev/null && return 0
  fi
  printf '  ! could not copy tree to %s\n' "$dst"; return 1
}

_op_link() {
  local src="$1" dst="$2"
  _dry && { printf '  [dry-run] link %s\n' "$dst"; return 0; }
  mkdir -p "$(dirname "$dst")" 2>/dev/null || true
  ln -sf "$src" "$dst" 2>/dev/null && return 0
  printf '  ! could not link %s\n' "$dst"; return 1
}

_op_rm() {
  local target="$1"
  [ -e "$target" ] || return 0
  _dry && { printf '  [dry-run] remove %s\n' "$target"; return 0; }
  rm -rf "$target" 2>/dev/null && { printf '  ✓ removed %s\n' "$target"; return 0; }
  printf '  ! could not remove %s\n' "$target"; return 1
}

# Splice a sentinel-delimited block into a markdown file, replacing any existing
# one. Replacing rather than skipping is what lets a template change reach an
# existing install — skipping froze the block at whatever version wrote it first.
_op_splice() {
  local file="$1" marker="$2" content_file="$3" wrap="$4"
  _dry && { printf '  [dry-run] write %s block into %s\n' "$marker" "$file"; return 0; }
  mkdir -p "$(dirname "$file")" 2>/dev/null || true
  [ -f "$file" ] || : > "$file"
  if grep -q "<!-- ${marker}:start -->" "$file" 2>/dev/null; then
    awk "/<!-- ${marker}:start -->/{skip=1} !skip{print} /<!-- ${marker}:end -->/{skip=0}" \
      "$file" > "$file.tmp" 2>/dev/null && mv "$file.tmp" "$file"
  fi
  # Drop trailing blank lines before re-appending. The removal above takes the
  # block but not the blank line that separated it, and the append below adds a
  # fresh one — so every re-install grew CLAUDE.md by exactly one line, forever.
  # Stripping first makes the whole operation idempotent.
  awk '{ l[NR] = $0 }
       END { last = NR
             while (last > 0 && l[last] ~ /^[[:space:]]*$/) last--
             for (i = 1; i <= last; i++) print l[i] }' \
    "$file" > "$file.tmp" 2>/dev/null && mv "$file.tmp" "$file"
  {
    # One separating blank line, and only when there is something to separate from.
    [ -s "$file" ] && printf '\n'
    if [ "$wrap" = wrap ]; then
      printf '<!-- %s:start -->\n' "$marker"
      cat "$content_file"
      printf '<!-- %s:end -->\n' "$marker"
    else
      cat "$content_file"
    fi
  } >> "$file"
}

_op_unsplice() {
  local file="$1" marker="$2"
  [ -f "$file" ] || return 0
  _dry && { printf '  [dry-run] remove %s block from %s\n' "$marker" "$file"; return 0; }
  grep -q "<!-- ${marker}:start -->" "$file" 2>/dev/null || return 0
  awk "/<!-- ${marker}:start -->/{skip=1} !skip{print} /<!-- ${marker}:end -->/{skip=0}" \
    "$file" > "$file.tmp" 2>/dev/null && mv "$file.tmp" "$file"
  printf '  ✓ removed %s block from %s\n' "$marker" "$file"
}

# Install and register every hook a manifest declares.
# A suite_owned hook is skipped under the suite: enforce-suite.sh sources that
# gate instead, so registering it too would double-fire every check.
_engine_hooks() {
  local plugin="$1" scope="$2" suite_mode="$3" proot="$4"
  local settings; settings=$(_settings "$scope")
  local hookdir;  hookdir="$(_plugin_hooks "$scope")"
  local strategy; strategy=$(_mf "$plugin" hooks.strategy); strategy="${strategy:-copy}"
  local n line
  for n in 1 2 3 4; do
    line=$(_mf "$plugin" "hook.$n") || true
    [ -n "$line" ] || continue
    # Split on " | ". The separator is a bracket expression, not \| — BSD awk
    # reads a backslash-escaped pipe in -F as alternation and returns five
    # fields instead of three. Spacing is variable in the manifests, so the
    # separator requires at least one space on each side: a matcher's escaped
    # pipes (Bash\|Write) have none, so they survive. The matcher keeps them until
    # the sed below unescapes them.
    local phase matcher script flags _fs=' +[|] +'
    phase=$(printf   '%s' "$line" | awk -v FS="$_fs" '{print $1}')
    matcher=$(printf '%s' "$line" | awk -v FS="$_fs" '{print $2}' | sed 's/\\|/|/g')
    script=$(printf  '%s' "$line" | awk -v FS="$_fs" '{print $3}')
    flags=$(printf   '%s' "$line" | awk -v FS="$_fs" '{print $4}')
    case " $flags " in *" suite_owned "*) [ "$suite_mode" = 1 ] && continue ;; esac
    local target
    if [ "$strategy" = link ]; then
      target="$proot/$script"
      chmod +x "$target" 2>/dev/null || true
    else
      target="$hookdir/$(basename "$script")"
      _op_copy "$proot/$script" "$target" || continue
    fi
    local prepend=""; case " $flags " in *" prepend "*) prepend=1 ;; esac
    _json_register_hook "$settings" "$phase" "$matcher" "$target" "$prepend" \
      && _ok "$(printf '%s %s hook registered' "$plugin" "$phase")"
  done
}

# ── Per-plugin install ───────────────────────────────────────────────────────
# suite_mode=1 means enforce-suite.sh will source this plugin's gate, so its own
# PreToolUse registration and its own CLAUDE.md block are both skipped.
_engine_install() {
  local plugin="$1" scope="$2" suite_mode="${3:-0}" repo
  repo=$(_repo_root) || { printf '  ✗ cannot locate the aether clone\n'; return 1; }
  local proot="$repo/plugins/$plugin"

  # Scope support — bonsai is global-only; every path it writes is $HOME-rooted.
  local scopes; scopes=$(_mf "$plugin" scopes)
  case " $scopes " in *" $scope "*) ;; *)
    printf '  %s: skipped — no %s scope\n' "$plugin" "$scope"; return 0 ;;
  esac

  # Prerequisites, before anything is written.
  local req; req=$(_mf "$plugin" requires)
  local missing=""
  for r in $req; do command -v "$r" >/dev/null 2>&1 || missing="$missing $r"; done
  if [ -n "$missing" ]; then
    printf '  %s: skipped — needs%s\n' "$plugin" "$missing"
    printf '          install them, then: aether install %s\n' "$plugin"
    return 2
  fi

  # Build.
  local build; build=$(_mf "$plugin" build)
  if [ -n "$build" ] && [ -f "$proot/$build" ]; then
    # The one escape hatch that runs arbitrary commands, so it needs its own
    # guard: --dry-run was invoking bonsai's `uv sync` and `npm run build` for
    # real, which writes to ~/.cache and ~/.npm. The five primitives are guarded
    # centrally; this is not one of them.
    if _dry; then
      printf '  [dry-run] would run %s\n' "$build"
    else
      printf '  %s: building, this takes a minute...\n' "$plugin"
      bash "$proot/$build" >/dev/null 2>&1 \
        || { printf '  ✗ %s build failed\n' "$plugin"; return 1; }
    fi
  fi

  local cdir; cdir=$(_commands_dir "$scope")
  local asset_failed=0

  # Commands, and the ones this plugin used to ship. An orphaned command file is
  # not inert: it stays in the palette and still runs the stale copy.
  local c
  for c in $(_mf "$plugin" legacy_commands); do
    [ -f "$cdir/$c" ] || continue
    cp "$cdir/$c" "$cdir/$c.bak" 2>/dev/null && _op_rm "$cdir/$c" >/dev/null \
      && printf '  ✓ removed superseded %s (kept a .bak)\n' "$cdir/$c" \
      || printf '  ! Could not remove superseded %s\n' "$cdir/$c"
  done
  for c in $(_mf "$plugin" commands); do
    _op_copy "$proot/.claude/commands/$c" "$cdir/$c" || asset_failed=1
  done

  # Skills.
  local s
  for s in $(_mf "$plugin" skills); do
    _op_copy_tree "$proot/skills/$s" "$(_claude_dir "$scope")/skills/$s" || true
  done

  # CLI.
  local cli; cli=$(_mf "$plugin" cli)
  if [ -n "$cli" ]; then
    local cli_scopes; cli_scopes=$(_mf "$plugin" cli.scopes); cli_scopes="${cli_scopes:-local global}"
    case " $cli_scopes " in *" $scope "*)
      if [ "$(_mf "$plugin" cli.strategy)" = link ]; then
        _op_link "$proot/bin/$cli" "$(_cli_dir "$scope")/$cli" || asset_failed=1
      else
        _op_copy "$proot/bin/$cli" "$(_cli_dir "$scope")/$cli" || asset_failed=1
      fi ;;
    esac
  fi

  # CLAUDE.md — skipped under the suite, whose unified block supersedes it.
  if [ "$suite_mode" = 0 ] && [ "${WITH_CLAUDE_MD:-false}" = true ]; then
    local tpl; tpl=$(_mf "$plugin" template)
    if [ -n "$tpl" ] && [ -f "$proot/$tpl" ]; then
      local wrap=nowrap
      [ "$(_mf "$plugin" template.has_own_sentinels)" = false ] && wrap=wrap
      _op_splice "$(_claude_md "$scope")" "$(_mf "$plugin" template.sentinel)" "$proot/$tpl" "$wrap"
      _ok "$(printf '%s CLAUDE.md block written' "$plugin")"
    fi
  fi

  _engine_hooks "$plugin" "$scope" "$suite_mode" "$proot"

  # A missing command file or CLI is a real failure, not a warning. The old
  # installers reported success unconditionally, which is how a total failure
  # still printed a green tick.
  if [ "$asset_failed" -ne 0 ]; then
    printf '  ✗ %s failed to install — an asset could not be written\n' "$plugin"
    return 1
  fi
  _ok "$(printf '%s installed' "$plugin")"
  return 0
}

# ── Per-plugin uninstall ─────────────────────────────────────────────────────
# Same manifest, read in reverse.
_engine_uninstall() {
  local plugin="$1" scope="$2" repo
  repo=$(_repo_root) || return 1
  local cdir; cdir=$(_commands_dir "$scope")
  local c

  for c in $(_mf "$plugin" commands) $(_mf "$plugin" legacy_commands); do
    _op_rm "$cdir/$c" >/dev/null 2>&1 && printf '  ✓ removed %s\n' "$cdir/$c"
  done
  for s in $(_mf "$plugin" skills); do
    _op_rm "$(_claude_dir "$scope")/skills/$s"
  done
  local cli; cli=$(_mf "$plugin" cli)
  [ -n "$cli" ] && _op_rm "$(_cli_dir "$scope")/$cli"
  _json_deregister_hook "$(_settings "$scope")" "enforce-$plugin.sh" 2>/dev/null || true
  _json_deregister_hook "$(_settings "$scope")" "post-$plugin.sh" 2>/dev/null || true
  _op_rm "$(_plugin_hooks "$scope")/enforce-$plugin.sh" >/dev/null 2>&1 || true
  _op_rm "$(_plugin_hooks "$scope")/post-$plugin.sh" >/dev/null 2>&1 || true

  local sentinel; sentinel=$(_mf "$plugin" template.sentinel)
  [ -n "$sentinel" ] && _op_unsplice "$(_claude_md "$scope")" "$sentinel"
  for sentinel in $(_mf "$plugin" template.legacy_sentinels); do
    _op_unsplice "$(_claude_md "$scope")" "$sentinel"
  done
  return 0
}

