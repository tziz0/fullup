# shellcheck shell=bash
# Regression sentinel: re-checks fixes you made by hand, so an update that
# quietly undoes one gets reported. The checks live in
# ~/.config/fullup/sentinel.tsv, one per line, tab separated:
#
#   id   ref   gate   check   hint
#
# check is a bash snippet that must exit 0 while the fix holds. Its first line
# of output becomes the reason in the warning. The helpers below are available.

file_has() {
  # file_has FILE TEXT: the file contains this exact text
  grep -Fq -- "$2" "$1" 2>/dev/null || { echo "$1 no longer contains: $2"; return 1; }
}

file_lacks() {
  # file_lacks FILE TEXT: the file exists and does not contain this text
  [[ -r $1 ]] || { echo "$1 is missing"; return 1; }
  ! grep -Fq -- "$2" "$1" || { echo "$1 contains again: $2"; return 1; }
}

unit_enabled() {
  # unit_enabled UNIT [--user]
  systemctl ${2:+"$2"} -q is-enabled "$1" 2>/dev/null || { echo "$1 is not enabled"; return 1; }
}

mode_is() {
  # mode_is FILE OCTAL
  local mode
  mode=$(stat -c %a "$1" 2>/dev/null) || { echo "$1 is missing"; return 1; }
  [[ $mode == "$2" ]] || { echo "$1 has mode $mode, expected $2"; return 1; }
}

# A gate says whether a check applies right now: 0 = yes, 77 = skip.
sentinel_gate() {
  case $1 in
    always) return 0 ;;
    cmd:*) command -v "${1#cmd:}" >/dev/null 2>&1 || return 77 ;;
    pkg:*) pacman -Q "${1#pkg:}" >/dev/null 2>&1 || return 77 ;;
    file:*) [[ -e ${1#file:} ]] || return 77 ;;
    *) echo "unknown gate: $1"; return 1 ;;
  esac
}

sentinel_checks() {
  local library=$FULLUP_ROOT/lib/sentinel.sh
  local id ref gate check hint detail rc held=0 skipped=0
  REGRESSIONS=()
  if [[ ! -r $SENTINEL_FILE ]]; then
    info "regression sentinel: no $SENTINEL_FILE, skipped"
    return 0
  fi
  while IFS=$'\t' read -r id ref gate check hint || [[ -n $id ]]; do
    [[ -z $id || $id == \#* ]] && continue
    if [[ -z $hint ]]; then
      REGRESSIONS+=("$id")
      warn "sentinel $id: malformed row (needs 5 tab-separated fields)"
      continue
    fi
    rc=0
    # Its own process with a time limit: a broken snippet cannot hang or stop the run.
    # shellcheck disable=SC2016  # expanded by the inner bash
    detail=$(timeout --kill-after=2s 10 bash -c \
      'set -uo pipefail; source "$1"; sentinel_gate "$2" || exit; eval "$3"' \
      sentinel "$library" "$gate" "$check" 2>&1 </dev/null) || rc=$?
    case $rc in
      0) held=$((held + 1)) ;;
      77) skipped=$((skipped + 1)) ;;
      *)
        detail=${detail%%$'\n'*}
        REGRESSIONS+=("$id")
        warn "regression $id ($ref): ${detail:-check exited $rc} — $hint"
        ;;
    esac
  done <"$SENTINEL_FILE"
  info "regression sentinel: $held hold, $skipped skipped, ${#REGRESSIONS[@]} regressed"
}
