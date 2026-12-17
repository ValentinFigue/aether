# lib/check.sh — project areas and aether check: which area a file
# belongs to, and the [project] commands each area runs. Sourced by
# bin/aether; never executed directly.

# ═══════════════════════════════════════════════════════════════════════════
# PROJECT AREAS
#
# `[project:<path>]` describes one area of a monorepo. Every real monorepo has more
# than one toolchain, and before this the only way to say so was to install aether
# inside a subfolder — which left the rest of the repo unconfigured and made the
# gates fire only when the shell happened to be in that directory.
#
# The area rules live here rather than in hooks/aether-config.sh on purpose: no gate
# needs them, and that library is sourced on every single tool call.
# ═══════════════════════════════════════════════════════════════════════════

# A key whose value is a shell command, per the schema — `config.<key>.type: command`
# is already declared for test, lint, format, typecheck, build and coverage, while
# coverage_min is `int`. Derived rather than listed, so the two cannot drift.
# The type rides along in the schema rows (a controlled vocabulary, never a
# value the user writes) because this runs once per displayed key and a spawn
# each way was a quarter of `config show`.
_cfg_is_command() {
  case "$1" in check.*) return 0 ;; esac
  local rows row plugin type
  # Warmed by the commands that ask per key; a cold caller (the trust preview
  # reaches this without cmd_config) derives once, at the original cost.
  if [ -n "${_SCHEMA_ALL+x}" ]; then rows="$_SCHEMA_ALL"; else rows=$(_schema_all); fi
  case "$rows" in
    *"project|$1|"*) row=${rows#*"project|$1|"}; row=${row%%$'\n'*} ;;
    *) return 1 ;;
  esac
  plugin=${row%%|*}; type=${row#*|}
  [ -n "$plugin" ] || return 1
  [ "$type" = command ]
}

# Resolve a key for one area. Command keys never inherit: a command in [project] is
# written relative to the repo root, so running it inside an area would be wrong and
# running it at the root would not be inheritance. Everything else falls back.
_cfg_area() {
  local section="$1" key="$2" v
  v=$(_cfg_get "$section" "$key")
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  case "$section" in project) return 0 ;; esac
  _cfg_is_command "$key" && return 0
  _cfg_get project "$key"
}

# Every project area the config actually declares, deepest path first so a
# longest-prefix search can stop at its first hit. `project` itself sorts last.
_project_areas() {
  local f
  { for f in "${AETHER_HOME:-$HOME/.aether}/config" .aether/config; do
      [ -f "$f" ] || continue
      aether_cfg_keys "$f" | awk -F'|' '$1 ~ /^project(:|$)/ { print $1 }'
    done; } | sort -u | awk '
      { n = gsub(/\//, "/", $0); print n "\t" $0 }' | sort -rn -k1,1 | cut -f2- | awk '
      $0 == "project" { root = $0; next } { print } END { if (root != "") print root }'
}

# Which areas do these files belong to? Longest matching path prefix, the way CI's
# paths filter works. A file under no declared area belongs to `project`.
_project_sections() {
  local file area hit out="" root=""
  local areas; areas=$(_project_areas)
  [ -n "$areas" ] || { printf 'project\n'; return 0; }
  for file in "$@"; do
    file="${file#./}"
    hit=""
    while IFS= read -r area; do
      [ -n "$area" ] || continue
      [ "$area" = project ] && continue
      case "$file/" in "${area#project:}"/*) hit="$area"; break ;; esac
    done <<EOAREAS
$areas
EOAREAS
    if [ -n "$hit" ]; then
      case " $out " in *" $hit "*) ;; *) out="$out $hit" ;; esac
    else
      root=project
    fi
  done
  # Deepest first, then the root area if anything fell through to it.
  while IFS= read -r area; do
    [ -n "$area" ] || continue
    case " $out " in *" $area "*) printf '%s\n' "$area" ;; esac
  done <<EOAREAS
$areas
EOAREAS
  [ -n "$root" ] && printf 'project\n'
  return 0
}

cmd_project() {
  case "${1:-}" in
    for) shift; _project_sections "$@" ;;
    areas) _project_areas ;;
    *) printf 'Usage: aether project for <file...> | aether project areas\n'; return 1 ;;
  esac
}

# ── aether check ─────────────────────────────────────────────────────────────

_check_keys() {   # every command key an area sets, in a stable order
  local section="$1" k f
  for k in test lint format typecheck build coverage; do
    [ -n "$(_cfg_get "$section" "$k")" ] && printf '%s\n' "$k"
  done
  for f in "${AETHER_HOME:-$HOME/.aether}/config" .aether/config; do
    [ -f "$f" ] || continue
    aether_cfg_keys "$f" | awk -F'|' -v s="$section" '$1 == s && $2 ~ /^check\./ { print $2 }'
  done | sort -u
}

cmd_check() {
  local raw=false all=false want="" a
  _schema_warm   # the per-area command resolution below asks the schema per key
  for a in "$@"; do
    case "$a" in
      --raw) raw=true ;;
      --all) all=true ;;
      -*)    printf 'Unknown option: %s\n' "$a"; return 1 ;;
      *)     want="$want $a" ;;
    esac
  done

  # [project] holds shell commands, so this is the one command in the suite that
  # executes what a repository told it to. It refuses outright rather than falling
  # back to global, because "ran nothing" and "ran the wrong thing" look identical
  # afterwards.
  if [ -f .aether/config ] || [ -f .aether/rules.md ]; then
    case "$(aether_trust_state)" in
      ok) ;;
      changed)
        printf 'This project is untrusted: .aether/ changed since you trusted it.\n'
        printf 'Review the change, then: aether trust\n'; return 1 ;;
      *)
        printf 'This project is untrusted, so aether check will not run its commands.\n'
        printf 'Review .aether/config, then: aether trust\n'; return 1 ;;
    esac
  fi

  local sections
  if [ "$all" = true ] || [ -z "$want" ] && [ "$all" = true ]; then
    sections=$(_project_areas)
  elif [ -n "$want" ]; then
    # An argument naming a declared area selects it; anything else is treated as a
    # changed path.
    local arg matched="" paths=""
    for arg in $want; do
      arg="${arg%/}"; arg="${arg#./}"
      if _project_areas | grep -qx "project:$arg"; then matched="$matched project:$arg"
      elif [ "$arg" = project ]; then matched="$matched project"
      else paths="$paths $arg"; fi
    done
    sections="$(printf '%s\n' $matched | grep -v '^$' || true)"
    [ -n "$paths" ] && sections="$sections
$(_project_sections $paths)"
    sections=$(printf '%s\n' "$sections" | grep -v '^$' | awk '!seen[$0]++')
  else
    local changed; changed=$(_check_changed_files)
    if [ -z "$changed" ]; then
      printf 'Nothing changed against the base branch. `aether check --all` runs everything.\n'
      return 0
    fi
    sections=$(_project_sections $changed)
  fi

  [ -n "$sections" ] || { printf 'No [project] configuration. `/draft-config` writes one.\n'; return 0; }

  local ran=0 failed=0 section key cmd dir rc out started elapsed
  local selected=" $(printf '%s' "$sections" | tr '\n' ' ') "
  while IFS= read -r section; do
    [ -n "$section" ] || continue
    dir="."; case "$section" in project:*) dir="${section#project:}" ;; esac
    if [ ! -d "$dir" ]; then
      failed=$((failed + 1))
      if [ "$raw" = true ]; then printf '%s\t-\tmissing\t\n' "$section"
      else printf '  %-24s directory %s does not exist\n' "$section" "$dir"; fi
      continue
    fi
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      cmd=$(_cfg_area "$section" "$key"); [ -n "$cmd" ] || continue
      started=$(date +%s)
      # `&& rc=0 || rc=$?`, not `; rc=$?`: an assignment from a failing command
      # substitution aborts the shell under `set -e`, so the first failing check
      # ended the run and every later one was never reported — on the primary path.
      out=$( cd "$dir" && eval "$cmd" 2>&1 ) && rc=0 || rc=$?
      elapsed=$(( $(date +%s) - started ))
      ran=$((ran + 1))
      [ "$rc" -eq 0 ] || failed=$((failed + 1))
      if [ "$raw" = true ]; then
        printf '%s\t%s\t%s\t%s\n' "$section" "$key" \
          "$([ "$rc" -eq 0 ] && printf ok || printf fail)" "$cmd"
      elif [ "$rc" -eq 0 ]; then
        printf '  %-24s %-16s ✓   %ss\n' "$section" "$key" "$elapsed"
      else
        printf '  %-24s %-16s ✗   %s\n' "$section" "$key" "$cmd"
        printf '%s\n' "$out" | sed -n '1,8p' | sed 's/^/        /'
      fi
    done <<EOKEYS
$(_check_keys "$section")
EOKEYS
  done <<EOSECTIONS
$sections
EOSECTIONS

  # Areas that exist but were not touched are reported, not omitted: "skipped"
  # and "absent" are different facts and a reader needs to tell them apart.
  while IFS= read -r section; do
    [ -n "$section" ] || continue
    case "$selected" in *" $section "*) continue ;; esac
    if [ "$raw" = true ]; then printf '%s\t-\tskipped\t\n' "$section"
    else printf '  %-24s not touched — skipped\n' "$section"; fi
  done <<EOALL
$(_project_areas)
EOALL

  [ "$raw" = true ] && { [ "$failed" -eq 0 ] || return 1; return 0; }
  printf '\n'
  if [ "$failed" -eq 0 ]; then printf '%s check(s) passed.\n' "$ran"; return 0; fi
  printf '%s of %s failed.\n' "$failed" "$ran"
  return 1
}

# Files changed against the base branch, for the default invocation. Reuses cairn's
# base resolution; on a detached HEAD or a repo with no base there is nothing to diff
# against, so the caller falls back to --all and says so.
# The base branch, resolved once. cairn's pr.base wins; otherwise ask the remote what
# its HEAD is, and fall back to the two names that cover almost everything.
_base_ref() {
  local base b; base=$(_cfg_get cairn pr.base)
  [ -n "$base" ] && [ "$base" != auto ] || {
    base=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')
    [ -n "$base" ] || { for b in main master; do
        git rev-parse --verify "origin/$b" >/dev/null 2>&1 && { base="$b"; break; }; done; }
  }
  [ -n "$base" ] || return 1
  printf '%s' "$base"
}

_check_changed_files() {
  local base; base=$(_base_ref) || return 0
  { git diff --name-only "origin/$base"...HEAD 2>/dev/null
    git diff --name-only 2>/dev/null
    git diff --name-only --staged 2>/dev/null; } | sort -u
}
