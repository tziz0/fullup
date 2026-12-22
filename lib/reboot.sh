# shellcheck shell=bash
# Reboot detection and hooks for fullup.

fullup_detect_reboot_needed() {
  # Kernel modules vs running
  local running installed_match=0 kdir
  running=$(uname -r)
  for kdir in /usr/lib/modules/*/vmlinuz; do
    [[ -f $kdir ]] || continue
    if [[ $(basename "$(dirname "$kdir")") == "$running" ]]; then
      installed_match=1
      break
    fi
  done
  if (( installed_match == 0 )); then
    need_reboot "running kernel ($running) != installed modules"
  fi

  if [[ -f $HOME/.local/state/omarchy/reboot-required ]]; then
    need_reboot "Omarchy reboot-required flag"
  fi

  local hypr_pid hypr
  hypr_pid=$(pgrep -x Hyprland | head -1 || true)
  if [[ -n $hypr_pid ]]; then
    hypr=$(readlink "/proc/$hypr_pid/exe" 2>/dev/null || true)
    if [[ $hypr == *"(deleted)"* ]]; then
      need_reboot "Hyprland binary replaced while running"
    fi
  fi

  # Critical packages upgraded this boot/session window (pacman.log since start)
  if [[ -n ${STARTED_AT:-} && -r /var/log/pacman.log ]]; then
    local since crit
    since=$(date -d "@$STARTED_AT" '+%Y-%m-%dT%H:%M' 2>/dev/null || date -d "@$STARTED_AT" '+%Y-%m-%d' 2>/dev/null || true)
    if [[ -n $since ]]; then
      crit=$(fullup_critical_upgrades_since "$since" /var/log/pacman.log | tail -5 || true)
      if [[ -n $crit ]]; then
        need_reboot "critical packages upgraded (kernel/systemd/glibc/nvidia)"
        info "pacman.log hints:"
        printf '%s\n' "$crit" | sed 's/^/    /'
      fi
    fi
  fi

  # Processes holding deleted libraries (real "stale libs" signal)
  if command -v lsof >/dev/null 2>&1; then
    local del_libs
    local warn_n=${LSOF_DELETED_WARN:-80}
    local reboot_n=${LSOF_DELETED_REBOOT:-400}
    del_libs=$(sudo -n lsof -n +c 0 2>/dev/null | grep -c 'DEL.*lib' || true)
    if [[ $del_libs =~ ^[0-9]+$ ]]; then
      if (( del_libs >= reboot_n )); then
        need_reboot "processes hold deleted libraries (DEL lib count=$del_libs)"
      elif (( del_libs >= warn_n )); then
        warn "$del_libs processes reference deleted libs — reboot later clears them"
      fi
    fi
  fi
}

fullup_critical_upgrades_since() {
  # pacman.log upgrades at/after SINCE (YYYY-MM-DDTHH:MM) of packages that want
  # a reboot. Lines start with "[", so the time is compared from column 2 (a
  # whole-line compare let every line through). Exact names: no headers,
  # firmware blobs or api-headers.
  local since=$1 log=$2
  awk -v s="$since" '
    $2 == "[ALPM]" && $3 == "upgraded" && substr($1, 2, 16) >= s {
      p = $4
      if (p ~ /-(headers|docs)$/ || p ~ /^linux-(firmware|api-headers|tools)/) next
      if (p ~ /^linux(-[a-z0-9]+)*$/ || p ~ /^(systemd|systemd-libs|glibc)$/ \
          || p ~ /^(lib32-)?nvidia(-open)?(-dkms|-utils)?$/) print
    }' "$log" 2>/dev/null
}

fullup_reboot_needed_exit() {
  local flag=${FULLUP_STATE:-$HOME/.local/state/fullup}/reboot-needed boot_epoch
  # A flag written before the current boot was already satisfied by that boot.
  boot_epoch=$(awk '/^btime /{print $2}' /proc/stat 2>/dev/null || echo 0)
  if [[ -f $flag && $boot_epoch =~ ^[0-9]+$ ]] && (( $(stat -c %Y "$flag") < boot_epoch )); then
    echo "no reboot required (last flag predates this boot)"
    return 1
  fi
  if [[ -f $flag ]]; then
    echo "reboot recommended"
    [[ -f ${FULLUP_STATE:-$HOME/.local/state/fullup}/reboot-reasons.log ]] && \
      tail -5 "${FULLUP_STATE:-$HOME/.local/state/fullup}/reboot-reasons.log"
    return 0
  fi
  echo "no reboot required"
  return 1
}

fullup_run_hooks() {
  local hook=$1
  local base="${XDG_CONFIG_HOME:-$HOME/.config}/fullup/hooks"
  local f
  [[ -f $base/$hook ]] && bash "$base/$hook" || true
  if [[ -d $base/$hook.d ]]; then
    for f in "$base/$hook.d"/*; do
      [[ -f $f && -x $f ]] || [[ -f $f && $f == *.sh ]] || continue
      bash "$f" || warn "hook failed: $f"
    done
  fi
}
