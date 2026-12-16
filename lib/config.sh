# lib/config.sh — sectioned config: the write primitives, the schema read
# from the manifests, show/explain/doctor, the config subcommand dispatcher
# and the starter config. Sourced by bin/aether; never executed directly.

# _cfg_set <file> <section> <key> <value> [doc]
# Rewrites only the line it targets, so comments, ordering and unrelated
# sections survive. Creates the section if absent. When creating a key (never
# when updating one) it writes the doc line above it, so a file explains itself
# to whoever opens it next.
_cfg_set() {
  command -v aether_cfg_invalidate >/dev/null 2>&1 && aether_cfg_invalidate
  local file="$1" section="$2" key="$3" value="$4" doc="${5:-}"
  _dry && { printf '    would set %s%s: %s in %s\n' \
    "${section:+[$section] }" "$key" "$value" "$file"; return 0; }
  mkdir -p "$(dirname "$file")"
  [ -f "$file" ] || : > "$file"
  # v and doc come through the environment, not -v. `awk -v` performs escape
  # processing on its argument, so a value containing a backslash was silently
  # rewritten: critical_paths lost the backslash from `\.sql` and `\.env`, and a
  # regex like `\d+` in [git] ticket became `d+`. That corrupted `config set` and,
  # worse, migration — which carries the pre-1.0 critical_paths across verbatim.
  AETHER_V="$value" AETHER_DOC="$doc" \
  awk -v sec="$section" -v k="$key" '
    BEGIN { v = ENVIRON["AETHER_V"]; doc = ENVIRON["AETHER_DOC"] }
    function emit() {
      if (doc != "") print "# " doc
      print k ": " v
      done = 1
    }
    # One line of lookahead. A comment is only a key\x27s documentation if it sits
    # directly above it, so it is held for exactly one line before being flushed.
    function flush() { if (prev != "") { print prev; prev = "" } }
    { sub(/\r$/, "") }            # normalise CRLF, as the reader does
    # Blank lines are held so an inserted key lands at the end of its section
    # rather than after the blank line that separates it from the next one.
    /^[[:space:]]*$/ { flush(); if (!done) { held = held $0 "\n"; next } }
    /^\[.*\]$/ {
      flush()
      if (cur == sec && !done) emit()
      printf "%s", held; held = ""
      cur = substr($0, 2, length($0) - 2)
      print; next
    }
    {
      printf "%s", held; held = ""
      line = $0; sub(/^[[:space:]]+/, "", line)
      if (line ~ /^#/) { flush(); prev = $0; next }
      if (!done && cur == sec && index(line, k ":") == 1) {
        # Replace the old doc line rather than stranding it above the next key.
        if (doc != "") { print "# " doc; prev = "" } else flush()
        print k ": " v; done = 1; next
      }
      flush()
      print
    }
    END {
      flush()
      if (!done && cur == sec) { emit(); printf "%s", held; held = "" }
      printf "%s", held
      if (!done) {
        if (sec != "") { if (NR > 0) print ""; print "[" sec "]" }
        emit()
      }
    }' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}

# _cfg_unset <file> <section> <key> — delete one line, leave the rest alone
_cfg_unset() {
  command -v aether_cfg_invalidate >/dev/null 2>&1 && aether_cfg_invalidate
  local file="$1" section="$2" key="$3"
  [ -f "$file" ] || return 0
  _dry && { printf '    would unset %s%s in %s\n' "${section:+[$section] }" "$key" "$file"; return 0; }
  awk -v sec="$section" -v k="$key" '
    { sub(/\r$/, "") }
    /^\[.*\]$/ { cur = substr($0, 2, length($0) - 2); print; next }
    {
      line = $0; sub(/^[[:space:]]+/, "", line)
      if (cur == sec && index(line, k ":") == 1 && line !~ /^#/) next
      print
    }' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
}
# ── aether install ───────────────────────────────────────────────────────────
# ═══════════════════════════════════════════════════════════════════════════
# CONFIG
#
# The schema lives in the manifests, beside the assets each plugin declares, so
# a key is documented by being declared and there is no map to keep in sync.
# Before this, the only list of keys in the suite was a hardcoded DEFAULTS map
# inside bin/cairn, and the other three plugins resolved their keys with
# hand-written one-liners.
# ═══════════════════════════════════════════════════════════════════════════

# One line per declared key: section|key|plugin|type — the type rides along
# because _cfg_is_command asks it per displayed key and the spawn was a
# quarter of `config show`.
_schema_all() {
  # Memoised per invocation: config show and check ask the schema per key
  # through _cfg_area, and re-deriving it reads every manifest each time.
  # _schema_warm populates the variable; a direct caller derives once here.
  if [ -n "${_SCHEMA_ALL+x}" ]; then printf '%s' "$_SCHEMA_ALL"; return 0; fi
  local repo plugin dump
  repo=$(_repo_root) || return 0
  for plugin in $(_plugins_available); do
    eval "dump=\${_MFDUMP_$plugin-}"
    if [ -z "$dump" ]; then
      local f="$repo/plugins/$plugin/aether.plugin"
      [ -f "$f" ] || continue
      dump=$(cat "$f")
    fi
    # One pass per manifest. The key set is the same greedy ".doc:" match the
    # per-line derivation used, and section and type take each key's first
    # declared line, exactly as a _mf lookup would.
    AETHER_SCHD="$dump" AETHER_SCHP="$plugin" awk '
      BEGIN {
        d = ENVIRON["AETHER_SCHD"]; p = ENVIRON["AETHER_SCHP"]
        n = split(d, lines, "\n")
        def = p
        nk = 0
        for (i = 1; i <= n; i++) {
          l = lines[i]
          if (index(l, "config_section:") == 1) {
            v = substr(l, 16); sub(/^[ \t]+/, "", v); def = v
          }
          if (index(l, "config.") != 1) continue
          rest = substr(l, 8)
          last = 0; off = 1
          while ((q = index(substr(rest, off), ".doc:")) > 0) {
            last = off + q - 1; off = off + q + 5
          }
          if (last == 0) continue
          nk++; keys[nk] = substr(rest, 1, last - 1)
        }
        for (i = 1; i <= n; i++) {
          l = lines[i]
          for (j = 1; j <= nk; j++) {
            pre = "config." keys[j] "."
            if (index(l, pre "section:") == 1 && !(j in secdone)) {
              secdone[j]; sec[j] = substr(l, length(pre "section:") + 1)
              sub(/^[ \t]+/, "", sec[j])
            }
            if (index(l, pre "type:") == 1 && !(j in typdone)) {
              typdone[j]; typ[j] = substr(l, length(pre "type:") + 1)
              sub(/^[ \t]+/, "", typ[j])
            }
          }
        }
        for (j = 1; j <= nk; j++) {
          s = (j in sec) ? sec[j] : def
          printf "%s|%s|%s|%s\n", s, keys[j], p, (j in typ) ? typ[j] : ""
        }
      }'
  done
}

# _schema_warm — one read per manifest (_mf_warm) and one schema derivation
# per invocation, shared by every per-key helper below. The commands that ask
# the schema per key call this first; one-off callers skip it and _schema_all
# derives on demand.
_schema_warm() {
  [ -n "${_SCHEMA_ALL+x}" ] && return 0
  _mf_warm
  _SCHEMA_ALL=$(_schema_all)
}

# No `exit` in the awk: it would close the pipe while _schema_all is still
# writing, and bash on Linux reports the resulting EPIPE as
# `printf: write error: Broken pipe` on stderr — which then lands in whatever the
# caller captured. macOS dies from SIGPIPE silently, so this passed locally and
# failed in CI on both platforms' terms.
# A `[project:<path>]` area declares the same keys as `[project]`, and `check.<name>`
# is a command by construction rather than something a manifest can enumerate. Both
# normalise here so `config show` and `config doctor` see one schema, not one per area.
_schema_section() { case "$1" in project:*) printf project ;; *) printf '%s' "$1" ;; esac; }

# The schema as displayed: every `project` row repeated once per declared area, plus
# the `check.<name>` keys an area actually sets. `_schema_all` reads manifests and
# cannot know about areas, which is why this is a layer on top rather than a change
# to it — the manifests stay the single source for what a key means.
_schema_expanded() {
  local areas a section key plugin f rows checks
  areas=$(_project_areas)
  rows=${_SCHEMA_ALL:-$(_schema_all)}
  checks=$( for f in "${AETHER_HOME:-$HOME/.aether}/config" .aether/config; do
      [ -f "$f" ] || continue
      aether_cfg_keys "$f" | awk -F'|' '$1 ~ /^project(:|$)/ && $2 ~ /^check\./ { print $1 "|" $2 }'
    done | sort -u )

  # Everything that is not a project section, unchanged.
  printf '%s\n' "$rows" | awk -F'|' '$1 != "project"'

  # Then one complete block per area, so the display groups by area rather than
  # interleaving areas within every key.
  [ -n "$areas" ] || { printf '%s\n' "$rows" | awk -F'|' '$1 == "project"'; return 0; }
  while IFS= read -r a; do
    [ -n "$a" ] || continue
    printf '%s\n' "$rows" | awk -F'|' -v a="$a" '$1 == "project" { print a "|" $2 "|" $3 }'
    printf '%s\n' "$checks" | awk -F'|' -v a="$a" '$1 == a { print a "|" $2 "|temper" }'
  done <<EOAREAS
$areas
EOAREAS
  return 0
}

_schema_plugin_for() {   # section|key -> owning plugin
  local sec rows; sec=$(_schema_section "$1")
  case "$sec|$2" in project\|check.*) printf temper; return 0 ;; esac
  rows=${_SCHEMA_ALL:-$(_schema_all)}
  awk -F'|' -v s="$sec" -v k="$2" '$1 == s && $2 == k && !f { print $3; f = 1 }' <<EOP
$rows
EOP
}

# Which layer supplied the live value: "layer|file|line", or "default||".
#
# aether_cfg_lineno answers one key per invocation of itself; config show
# needs every key, so each live file is dumped once as "section|key|line"
# and the per-key lookups below read the dump in memory. The pre-1.0 legacy
# files are per-section and almost never exist, so the existence check is
# memoised per section — every default-layer key used to pay two spawns to
# learn that.
_cfg_lines() { # <file> — every "section|key|line" a config file sets
  local file="$1"
  [ -f "$file" ] || return 0
  awk '
    { sub(/\r$/, "") }
    /^[[:space:]]*#/ { next }
    /^\[.*\]$/ { cur = substr($0, 2, length($0) - 2); next }
    {
      line = $0; sub(/^[[:space:]]+/, "", line)
      i = index(line, ":")
      if (i > 1) print cur "|" substr(line, 1, i - 1) "|" NR
    }' "$file"
}

_cfg_origin() {
  local section="$1" key="$2" f ln
  ln=""
  case "$_CFG_LINES_project" in *"$section|$key|"*)
    ln=${_CFG_LINES_project#*"$section|$key|"}; ln=${ln%%$'\n'*} ;; esac
  [ -n "$ln" ] && { printf 'project|%s|%s' "$(_cfg_file local)" "$ln"; return 0; }
  ln=""
  case "$_CFG_LINES_global" in *"$section|$key|"*)
    ln=${_CFG_LINES_global#*"$section|$key|"}; ln=${ln%%$'\n'*} ;; esac
  [ -n "$ln" ] && { printf 'global|%s|%s' "$(_cfg_file global)" "$ln"; return 0; }
  case " ${_CFG_LEGACY_SEEN:-} " in *" $section "*) ;; *)
    _CFG_LEGACY_SEEN="${_CFG_LEGACY_SEEN:-} $section"
    if [ -f "./$section.config" ] || [ -f "$HOME/.claude/$section.config" ]; then
      _CFG_LEGACY_HIT="${_CFG_LEGACY_HIT:-}$section "
    fi
  ;; esac
  case " ${_CFG_LEGACY_HIT:-} " in *" $section "*)
    for pair in "legacy project|./$section.config" "legacy global|$HOME/.claude/$section.config"; do
      f="${pair#*|}"
      [ -f "$f" ] || continue
      ln=$(aether_cfg_lineno "$f" "" "$key")
      [ -n "$ln" ] && { printf '%s|%s|%s' "${pair%%|*}" "$f" "$ln"; return 0; }
    done
  ;; esac
  printf 'default||'
}

# _plugin_section_for <plugin> <key> -> the [section] that plugin declares <key> under
#
# Not always the plugin's own section: cairn declares `trailers` under [git], because a
# house rule about commit text is not a cairn setting. The schema already records that
# (`config.<key>.section:`), so this is a lookup rather than a second place to encode it.
_plugin_section_for() {
  # No `exit` in the awk — see the note under _schema_plugin_for. Exiting early closes
  # the pipe while _schema_all is still writing, and bash on Linux reports the EPIPE as
  # `printf: write error: Broken pipe` into whatever the caller captured.
  local s rows
  rows=${_SCHEMA_ALL:-$(_schema_all)}
  s=$(awk -F'|' -v p="$1" -v k="$2" '$3 == p && $2 == k && !f { print $1; f = 1 }' <<EOPS
$rows
EOPS
)
  [ -n "$s" ] && { printf '%s' "$s"; return 0; }
  # Unknown key: fall back to the plugin's own section so `cmd_config set` reaches its
  # "no plugin declares this" warning instead of us inventing a section here.
  s=$(_mf "$1" config_section); printf '%s' "${s:-$1}"
}

# _is_known_section <name> -> 0 when some manifest declares keys under it
# The `exit` here is in END, after all input is read, so it cannot close the pipe early.
_is_known_section() {
  [ -n "$1" ] || return 1
  local rows; rows=${_SCHEMA_ALL:-$(_schema_all)}
  awk -F'|' -v s="$1" '$1 == s { found = 1 } END { exit !found }' <<EOK
$rows
EOK
}

_split_key() {           # temper.auto_nudge_lines -> "temper auto_nudge_lines"
  case "$1" in
    *.*) printf '%s %s' "${1%%.*}" "${1#*.}" ;;
    *)   printf ' %s' "$1" ;;
  esac
}

_cfg_scope_from_args() { case " $* " in *" global "*|*" --global "*) printf global ;; *) printf local ;; esac; }

# Is this section wanted? `project` selects every area in the human view, because
# asking about the section should show the whole picture — but not in --raw, where
# keys from two areas would collide in a flat key: value list.
_cfg_show_wanted() {
  local want="$1" section="$2" raw="$3"
  [ -z "$want" ] && return 0
  [ "$want" = "$section" ] && return 0
  if [ "$want" = project ] && [ "$raw" != true ]; then
    case "$section" in project:*) return 0 ;; esac
  fi
  return 1
}

# Three manifest values in one spawn: the config-show loop used to pay one
# awk per value per displayed key, which was most of the command's wall time.
# The per-field lookups take the key's first declared line, exactly as three
# _mf calls would.
_cfg_manifest_row() { # <plugin> <key> -> "default\x01doc\x01used_by"
  local plugin="$1" key="$2" dump
  eval "dump=\${_MFDUMP_$plugin-}"
  if [ -z "$dump" ]; then
    local repo f
    repo=$(_repo_root) || return 0
    f="$repo/plugins/$plugin/aether.plugin"
    [ -f "$f" ] || return 0
    dump=$(cat "$f")
  fi
  AETHER_ROWD="$dump" AETHER_ROWK="$key" awk 'BEGIN {
    d = ENVIRON["AETHER_ROWD"]; k = ENVIRON["AETHER_ROWK"]
    n = split(d, lines, "\n")
    dpre = "config." k ".default:"
    opre = "config." k ".doc:"
    upre = "config." k ".used_by:"
    for (i = 1; i <= n; i++) {
      l = lines[i]
      if (!ds && index(l, dpre) == 1) { ds = 1; def = substr(l, length(dpre) + 1); sub(/^[ \t]+/, "", def) }
      if (!os && index(l, opre) == 1) { os = 1; doc = substr(l, length(opre) + 1); sub(/^[ \t]+/, "", doc) }
      if (!us && index(l, upre) == 1) { us = 1; used = substr(l, length(upre) + 1); sub(/^[ \t]+/, "", used) }
    }
    printf "%s\001%s\001%s\n", def, doc, used
  }'
}

cmd_config_show() {
  local want="${1:-}" values=false raw=false
  case " $* " in *" --values "*) values=true ;; esac
  # --raw emits exactly the config file format, defaults applied, one key per
  # line and nothing else. The slash commands consume this: a value like
  # "red, yellow" contains spaces, so the aligned human output is ambiguous to
  # parse and this is not.
  case " $* " in *" --raw "*) raw=true; values=true ;; esac
  case "$want" in --*) want="" ;; esac

  # One pass per live config file: the per-key origin lookups below read these
  # dumps in memory instead of spawning an awk per key per file.
  [ -n "${_CFG_LINES_project+x}" ] || _CFG_LINES_project=$(_cfg_lines "$(_cfg_file local)")
  [ -n "${_CFG_LINES_global+x}" ]  || _CFG_LINES_global=$(_cfg_lines "$(_cfg_file global)")

  if [ "$raw" = true ]; then
    local section key plugin val row
    while IFS='|' read -r section key plugin _; do
      _cfg_show_wanted "$want" "$section" "$raw" || continue
      val=$(_cfg_area "$section" "$key")
      [ -z "$val" ] && { row=$(_cfg_manifest_row "$plugin" "$key"); val=${row%%$'\001'*}; }
      [ -n "$val" ] && printf '%s: %s\n' "$key" "$val"
    done <<EORAW
$(_schema_expanded)
EORAW
    return 0
  fi

  local last="" section key plugin val def origin layer file line doc used row
  while IFS='|' read -r section key plugin _; do
    _cfg_show_wanted "$want" "$section" "$raw" || continue
    if [ "$section" != "$last" ]; then
      printf '\n[%s]\n' "${section:-suite}"; last="$section"
    fi
    val=$(_cfg_area "$section" "$key")
    row=$(_cfg_manifest_row "$plugin" "$key")
    def=${row%%$'\001'*}
    doc=${row#*$'\001'}; doc=${doc%%$'\001'*}
    used=${row##*$'\001'}
    origin=$(_cfg_origin "$section" "$key")
    layer="${origin%%|*}"; file="${origin#*|}"; line="${file#*|}"; file="${file%%|*}"
    file="${file/#$HOME/~}"
    [ -z "$val" ] && { val="$def"; layer="default"; }
    [ -z "$val" ] && val="(unset)"
    if [ "$layer" = "default" ]; then
      printf '  %-20s %-22s %s\n' "$key" "$val" "default"
    else
      printf '  %-20s %-22s %s · %s:%s\n' "$key" "$val" "$layer" "$file" "$line"
    fi
    if [ "$values" = false ]; then
      [ -n "$doc" ] && printf '      %s\n' "$doc"
      [ -n "$used" ] && printf '      used by: %s\n' "$used"
    fi
  done <<EOSHOW
$(_schema_expanded)
EOSHOW
  printf '\n'
  [ "$values" = false ] && printf 'Edit with: aether config set <section>.<key> <value> [global]\n'
  return 0
}

cmd_config_explain() {
  local raw="$1"
  [ -n "$raw" ] || { printf 'Usage: aether config explain <section>.<key>\n'; return 1; }
  local parsed section key; parsed=$(_split_key "$raw")
  section="${parsed%% *}"; key="${parsed#* }"
  local plugin; plugin=$(_schema_plugin_for "$section" "$key")
  [ -n "$plugin" ] || { printf 'No such key: %s\n\nRun `aether config show` for the full list.\n' "$raw"; return 1; }

  printf '\n%s.%s\n\n' "$section" "$key"
  printf '  %s\n\n' "$(_mf "$plugin" "config.$key.doc")"
  printf '  %-12s %s\n' "declared by" "$plugin"
  printf '  %-12s %s\n' "type"        "$(_mf "$plugin" "config.$key.type"    || true)"
  printf '  %-12s %s\n' "default"     "$(_mf "$plugin" "config.$key.default" || true)"
  printf '  %-12s %s\n' "used by"     "$(_mf "$plugin" "config.$key.used_by" || true)"

  printf '\n  Layers, lowest priority first:\n'
  local f ln v
  for pair in "global|$(_cfg_file global)" "project|$(_cfg_file local)"; do
    f="${pair#*|}"; ln=$(aether_cfg_lineno "$f" "$section" "$key")
    if [ -n "$ln" ]; then
      v=$(aether_cfg_read "$f" "$section" "$key")
      printf '    %-8s %-20s %s:%s\n' "${pair%%|*}" "$v" "${f/#$HOME/~}" "$ln"
    else
      printf '    %-8s %-20s %s\n' "${pair%%|*}" "—" "not set"
    fi
  done
  printf '\n  Resolved: %s\n\n' "$(_cfg_get "$section" "$key")"
  return 0
}

# The mistakes hand-editing actually produces. A typo is the one worth catching
# most: today it is silently ignored, the default applies, and the setting
# simply appears to have no effect.
_doctor_config() {
  local schema resolved=0
  schema=$(_schema_all)
  _mf_warm   # the per-key checks below ask the manifests per declared key

  local f scope pair section key known suggestion
  for pair in "global|$(_cfg_file global)" "project|$(_cfg_file local)"; do
    scope="${pair%%|*}"; f="${pair#*|}"
    [ -f "$f" ] || continue
    while IFS='|' read -r section key; do
      [ -n "$key" ] || continue
      # Reads to EOF for the same reason as _schema_plugin_for.
      known=$(printf '%s\n' "$schema" | awk -F'|' -v s="$(_schema_section "$section")" -v k="$key" \
                '$1 == s && $2 == k && !f { print 1; f = 1 }')
      case "$(_schema_section "$section")|$key" in project\|check.*) known=1 ;; esac
      if [ -n "$known" ]; then
        resolved=$((resolved + 1))
      else
        _dr_bad "$(printf '[%s] %s — unknown key  (%s:%s)' "$section" "$key" \
          "$(_dr_tilde "$f")" "$(aether_cfg_lineno "$f" "$section" "$key")")"
        # Longest shared prefix within the same section, which is what a typo
        # in a long key like auto_nudge_lines actually looks like.
        suggestion=$(printf '%s\n' "$schema" | awk -F'|' -v s="$section" -v k="$key" '
          $1 == s {
            n = 0
            while (n < length(k) && n < length($2) && substr(k, n+1, 1) == substr($2, n+1, 1)) n++
            if (n > best && n >= 4) { best = n; cand = $2 }
          }
          END { if (cand != "") print cand }')
        [ -n "$suggestion" ] && _dr_note "did you mean $suggestion?"
      fi
    done <<EOKEYS
$(aether_cfg_keys "$f")
EOKEYS
  done

  # A [project] command whose binary is absent runs as nothing at all.
  #
  # Walks every area, not just the root: in a monorepo the missing binary is usually
  # one toolchain's — `bun` on a machine that only has node — and reporting it
  # against `[project]` would name the wrong place. `check.*` is covered too, since
  # those are commands by construction.
  #
  # Every command position is checked, not just the first word. `git ls-files … |
  # xargs shellcheck` starts with `git`, which is always present, so checking only
  # the first word reported "no problems" on a machine with no shellcheck — the
  # exact silent skip this is here to catch. Runner prefixes have the same shape
  # in reverse: `uv run pytest` needs `uv`, and that *is* the first word.
  local dsec cmdkey val bin seg missing
  while IFS= read -r dsec; do
    [ -n "$dsec" ] || continue
    while IFS= read -r cmdkey; do
      [ -n "$cmdkey" ] || continue
      val=$(_cfg_area "$dsec" "$cmdkey"); [ -n "$val" ] || continue
      missing=""
      # Split on pipeline and list separators; the first word of each is a command.
      while IFS= read -r seg; do
        seg="${seg#"${seg%%[![:space:]]*}"}"        # strip leading whitespace
        bin="${seg%% *}"
        # A few wrappers put the real command in argument position, so the first
        # word is never the thing that can be missing. Only wrappers whose next word
        # must already be an executable are unwrapped — `npx tsc` and `uv run pytest`
        # are deliberately not, since those fetch or resolve it.
        while :; do
          case "$bin" in
            xargs|env|nice|nohup|sudo|time)
              seg="${seg#"$bin"}"; seg="${seg#"${seg%%[![:space:]]*}"}"
              while :; do case "$seg" in -*) seg="${seg#* }"; seg="${seg#"${seg%%[![:space:]]*}"}" ;; *) break ;; esac; done
              bin="${seg%% *}"; [ -n "$bin" ] || break ;;
            *) break ;;
          esac
        done
        case "$bin" in ''|-*|*=*|'('*) continue ;; esac
        command -v "$bin" >/dev/null 2>&1 || missing="$missing $bin"
      done <<EOSEG
$(printf '%s' "$val" | tr '|;' '\n\n' | sed 's/&&/\n/g')
EOSEG
      [ -n "$missing" ] && {
        _dr_warn "[$dsec] $cmdkey: $val"
        _dr_note "not on PATH:$missing — that step will be skipped"
      }
    done <<EOKEYS
$(_check_keys "$dsec")
EOKEYS
    # An area pointing at a directory that no longer exists can never run.
    case "$dsec" in
      project:*) [ -d "${dsec#project:}" ] || {
        _dr_warn "[$dsec] ${dsec#project:}/ does not exist"
        _dr_note "aether check will skip it"; } ;;
    esac
  done <<EODSEC
$(_project_areas)
EODSEC

  command -v aether_cfg_get >/dev/null 2>&1 \
    || _dr_bad "aether-config.sh not found — every value is falling back to its default"

  if [ -f .aether/config ] || [ -f .aether/rules.md ]; then
    case "$(aether_trust_state)" in
      nohash)
        _dr_warn "no SHA-256 on this machine — nothing can be trusted"
        _dr_note "install shasum, sha256sum or openssl" ;;
      changed)
        _dr_warn ".aether/ changed since it was trusted"
        _dr_note "[project] commands and rules.md are being ignored"
        _dr_fix "aether trust, after reviewing the change" ;;
      none)
        _dr_warn ".aether/ is untrusted"
        _dr_note "[project] commands and rules.md are being ignored"
        _dr_fix "aether trust, after reviewing it" ;;
    esac
  fi

  _dr_ok "$resolved key(s) resolved"
  return 0
}

# `aether config doctor` predates `aether doctor` by one release and is documented,
# so it stays — as the config half plus its own summary, not a second copy.
cmd_config_doctor() {
  _DR_BAD=0; _DR_WARN=0
  _doctor_config
  _doctor_trust
  printf '\n'
  if [ "$_DR_BAD" -eq 0 ] && [ "$_DR_WARN" -eq 0 ]; then printf 'No problems found.\n'; return 0; fi
  printf '%s problem(s), %s warning(s).  `aether doctor` also checks the install.\n' \
    "$_DR_BAD" "$_DR_WARN"
  [ "$_DR_BAD" -gt 0 ] && return 1
  return 0
}
cmd_config() {
  local sub="${1:-show}"; shift 2>/dev/null || true
  _schema_warm   # every subcommand below asks the schema; read it once
  case "$sub" in
    show)    cmd_config_show "$@" ;;
    explain) cmd_config_explain "$@" ;;
    doctor)  cmd_config_doctor "$@" ;;
    path)    _cfg_file "$(_cfg_scope_from_args "$@")"; printf '\n' ;;
    edit)
      local f; f=$(_cfg_file "$(_cfg_scope_from_args "$@")")
      mkdir -p "$(dirname "$f")"; [ -f "$f" ] || _seed_config "$f"
      "${EDITOR:-vi}" "$f" ;;
    get)
      # Falls back to the schema default, so this prints the value that is
      # actually in effect rather than "" for anything left unset.
      local parsed section key val plugin
      parsed=$(_split_key "${1:-}"); section="${parsed%% *}"; key="${parsed#* }"
      case "$section" in project:*) val=$(_cfg_area "$section" "$key") ;;
                         *)         val=$(_cfg_get  "$section" "$key") ;; esac
      if [ -z "$val" ]; then
        plugin=$(_schema_plugin_for "$section" "$key")
        [ -n "$plugin" ] && val=$(_mf "$plugin" "config.$key.default")
      fi
      printf '%s\n' "$val" ;;
    set)
      local raw="${1:-}" value="${2:-}"
      [ -n "$raw" ] && [ -n "$value" ] || { printf 'Usage: aether config set <section>.<key> <value> [global]\n'; return 1; }
      shift 2
      local parsed section key scope plugin
      parsed=$(_split_key "$raw"); section="${parsed%% *}"; key="${parsed#* }"
      scope=$(_cfg_scope_from_args "$@")
      plugin=$(_schema_plugin_for "$section" "$key")
      # A key no plugin declares is usually a misspelled section ([flock]
      # for [murmuration], on the machine that reported it): the warning
      # said "it will be ignored" while the ✓ said the opposite, and the
      # key was indeed never read. Refuse instead; --force is the explicit
      # way through for genuinely custom keys.
      local force=0 _a
      for _a in "$@"; do [ "$_a" = --force ] && force=1; done
      if [ -z "$plugin" ] && [ "$force" -eq 0 ]; then
        printf 'refusing: no plugin declares %s.%s — nothing will read it. Run `aether config show` for the declared sections, or pass --force to write it anyway.\n' "$section" "$key"
        return 1
      fi
      _cfg_set "$(_cfg_file "$scope")" "$section" "$key" "$value" \
               "$([ -n "$plugin" ] && _mf "$plugin" "config.$key.doc")"
      printf '  ✓ %s.%s = %s  (%s)\n' "$section" "$key" "$value" "$(_cfg_file "$scope")"
      # You made this change through aether, so it does not cost a re-prompt.
      # Hand-editing does, which is the whole point of the hash.
      [ "$scope" = local ] && [ "$(aether_trust_state)" != none ] && _trust_record
      return 0 ;;
    unset)
      local raw="${1:-}"; [ -n "$raw" ] || { printf 'Usage: aether config unset <section>.<key> [global]\n'; return 1; }
      shift
      local parsed; parsed=$(_split_key "$raw")
      local uscope; uscope=$(_cfg_scope_from_args "$@")
      _cfg_unset "$(_cfg_file "$uscope")" "${parsed%% *}" "${parsed#* }"
      printf '  ✓ unset %s\n' "$raw"
      [ "$uscope" = local ] && [ "$(aether_trust_state)" != none ] && _trust_record
      return 0 ;;
    help|--help|-h)
      printf 'aether config <subcommand>\n\n'
      printf '  show [section] [--values|--raw]   Resolved values, and where each came from\n'
      printf '  explain <section>.<key>          One key in full\n'
      printf '  doctor                           Unknown keys, dead paths, trust state\n'
      printf '  get|set|unset <section>.<key>    Read or change one — set refuses a key no plugin declares unless --force\n'
      printf '  path|edit [global]               The file itself\n'
      return 0 ;;
    *) printf 'Unknown: aether config %s\n\nTry: show, explain, doctor, path, edit, get, set, unset\n' "$sub"; return 1 ;;
  esac
}
# A first config that answers "what can I put here?" without leaving the file.
# Every key is present but commented out at its default, so a commented line
# reads as a suggestion rather than a decision the user has to look up.
_seed_config() {
  local dest="$1"
  [ -f "$dest" ] && return 0
  _dry && { printf '  [dry-run] seed %s\n' "$dest"; return 0; }
  mkdir -p "$(dirname "$dest")"
  {
    printf '# aether config — every key below is commented out at its default.\n'
    printf '# Uncomment a line to change it.  `aether config show` prints what is live.\n'
    local last="" section key plugin doc def used
    while IFS='|' read -r section key plugin _; do
      [ "$section" = "$last" ] || { printf '\n[%s]\n' "$section"; last="$section"; }
      doc=$(_mf "$plugin" "config.$key.doc")
      def=$(_mf "$plugin" "config.$key.default")
      used=$(_mf "$plugin" "config.$key.used_by")
      [ -n "$doc" ] && printf '# %s%s\n' "$doc" "${used:+  → $used}"
      printf '# %s: %s\n' "$key" "$def"
    done <<EOSEED
$(_schema_all)
EOSEED
  } > "$dest"
}
