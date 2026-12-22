# shellcheck shell=bash
# End-of-run health checks for fullup. Each one warns only about something new
# or actionable, so a healthy system prints ok lines.

# Package-file drift: files that differ from what their package installed. The
# first run records a baseline; later runs warn only about additions, until
# fullup --accept-drift takes them in.
package_drift_update() {
  # Input is the current warning list, not a command requiring elevation.
  local current=$1 mode=${2:-check} drift=$FULLUP_STATE/pkg-drift.txt new temp baseline
  current=$(printf '%s\n' "$current" | sed '/^$/d' | LC_ALL=C sort -u)
  temp=$(mktemp "$FULLUP_STATE/pkg-drift.XXXXXX") || return 1
  if [[ -f $drift ]]; then
    baseline=$(sed '/^$/d' "$drift" | LC_ALL=C sort -u)
    new=$(LC_ALL=C comm -13 <(printf '%s\n' "$baseline" | sed '/^$/d') <(printf '%s\n' "$current" | sed '/^$/d'))
    if [[ $mode == accept ]]; then
      printf '%s\n' "$current" | sed '/^$/d' >"$temp"
      info "package-file drift: accepted $(grep -c . <<<"$new" || true) added entries:"
      [[ -z $new ]] || printf '%s\n' "$new"
    else
      # Removal only. New warnings stay new until explicitly accepted.
      LC_ALL=C comm -12 <(printf '%s\n' "$baseline" | sed '/^$/d') <(printf '%s\n' "$current" | sed '/^$/d') >"$temp"
      if [[ -n $new ]]; then
        warn "$(grep -c . <<<"$new") package file(s) have unaccepted drift (fullup --accept-drift; baseline $drift):"
        printf '%s\n' "$new" | sed -n '1,20{s/^/    /;p;}'
      else
        ok "no unaccepted package-file drift ($(grep -c . <<<"$current" || true) known entries)"
      fi
    fi
  else
    printf '%s\n' "$current" | sed '/^$/d' >"$temp"
    info "package-file drift: recorded $(grep -c . <<<"$current" || true) entries as the baseline"
    if [[ $mode == accept && -n $current ]]; then printf '%s\n' "$current"; fi
  fi
  mv "$temp" "$drift"
}

package_drift_current() (
  local report diagnostics rc=0
  diagnostics=$(mktemp "${TMPDIR:-/tmp}/fullup-qkk.XXXXXX") || return 1
  trap 'rm -f -- "$diagnostics"' EXIT
  report=$(LC_ALL=C nice -n 19 ionice -c3 sudo -n pacman -Qkk 2>"$diagnostics") || rc=$?
  # Qkk may return 1 for altered files; errors or missing summaries are failure.
  if (( rc > 1 )) || ! grep -qE '^.+: [0-9]+ total files?, [0-9]+ altered files?$' <<<"$report" \
     || grep -qEv '^(warning:.*)?$' "$diagnostics"; then
    printf '%s\n' "$report" >&2
    cat "$diagnostics" >&2
    return 1
  fi
  grep '^warning: ' "$diagnostics" | grep -v 'Modification time mismatch' | LC_ALL=C sort -u || true
)

accept_package_drift() {
  # The explicit option is the only path that accepts new baseline entries.
  sudo -n /usr/bin/true 2>/dev/null || sudo -v || return 1
  local current
  info "checking package files (pacman -Qkk, about 2 min)"
  if current=$(package_drift_current 2>&1); then
    package_drift_update "$current" accept
  else
    warn "package-file drift acceptance failed; baseline retained"
    printf '%s\n' "$current"
    return 1
  fi
}

health_checks() {
  local running line
  running=$(uname -r)

  # DKMS trees for kernels that are neither installed nor running. "installed"
  # trees with archived originals get restored into a recreated
  # /usr/lib/modules/<kernel> by dkms remove, so the hint says to delete that.
  if command -v dkms >/dev/null 2>&1; then
    local stale=() dkms_report
    if ! dkms_report=$(dkms status 2>&1); then
      warn "DKMS inventory failed: $dkms_report"
    else
    while IFS= read -r line; do
      [[ -n $line ]] && stale+=("$line")
    done < <(printf '%s\n' "$dkms_report" | awk -F', ' 'NF >= 3 { print $1, $2 }' | sort -u | while read -r mod kernel; do
      [[ $kernel == "$running" || -f /usr/lib/modules/$kernel/vmlinuz ]] || echo "$mod $kernel"
    done || true)
    if ((${#stale[@]} > 0)); then
      warn "${#stale[@]} DKMS tree(s) for kernels that are gone:"
      for line in "${stale[@]}"; do
        info "sudo dkms remove ${line% *} -k ${line#* } --no-depmod   # then delete /usr/lib/modules/${line#* } if dkms recreated it"
      done
    else
      ok "no stale DKMS trees"
    fi
    fi
  fi

  # The fullup PATH pacman must answer foreign-package queries, or
  # omarchy-update-aur-pkgs silently skips every AUR update.
  if [[ -x $FULLUP_BIN/pacman ]] && ! "$FULLUP_BIN/pacman" -Qm >/dev/null 2>&1; then
    warn "pacman -Qm fails under fullup's PATH shim — AUR updates are being skipped"
  fi

  # Tool updaters topgrade let fail quietly (ignore_failures shows IGNORED).
  local tg=()
  mapfile -t tg < <(sed 's/\x1b\[[0-9;]*m//g' "$LOG" 2>/dev/null | grep -E '^[[:alnum:] ._/()-]+: (FAILED|IGNORED)$' | sort -u || true)
  if ((${#tg[@]} > 0)); then
    warn "topgrade step(s) failed this run: ${tg[*]}"
  fi

  # Package drift stays loud until fullup --accept-drift accepts it.
  local cur new
  if sudo -n /usr/bin/true 2>/dev/null; then
    info "checking package files (pacman -Qkk, about 2 min)"
    if cur=$(package_drift_current 2>&1); then
      package_drift_update "$cur"
    else
      warn "package-file drift check failed; baseline retained"
      printf '%s\n' "$cur"
    fi
  else
    info "package-file drift check skipped (no non-interactive sudo)"
  fi

  # Executables that dumped core for the first time since the baseline.
  local known=$FULLUP_STATE/coredump-sources.txt
  if cur=$(coredumpctl list --json=short -q --no-pager 2>/dev/null | jq -r '.[].exe // empty' 2>/dev/null | LC_ALL=C sort -u); then
  if [[ -f $known ]]; then
    new=$(LC_ALL=C comm -13 "$known" <(printf '%s\n' "$cur") | grep . || true)
    if [[ -n $new ]]; then
      warn "new coredump source(s): $(tr '\n' ' ' <<<"$new")(coredumpctl list <exe>)"
    else
      ok "no new coredump sources"
    fi
  else
    info "coredump sources: recorded $(grep -c . <<<"$cur" || true) as the baseline"
  fi
  { cat "$known" 2>/dev/null; printf '%s\n' "$cur"; } | sed '/^$/d' | LC_ALL=C sort -u >"$known.tmp" && mv "$known.tmp" "$known"
  else
    warn "coredump inventory failed; baseline retained"
  fi

  # mise tools the global config requests whose install dir is
  # empty: mise lists them as installed, but the command fails. A signature
  # check that could not reach its server can leave one like this.
  if command -v mise >/dev/null 2>&1; then
    local empty=() mise_report
    if mise_report=$(mise ls --global --installed --json 2>/dev/null | jq -ce 'select(type == "object")' 2>/dev/null); then
    mapfile -t empty < <(printf '%s\n' "$mise_report" |
      jq -r 'to_entries[] | .key as $t | .value[] | "\($t)@\(.version)\t\(.install_path)"' |
      while IFS=$'\t' read -r tv path; do [[ -n $(ls -A "$path" 2>/dev/null) ]] || echo "$tv"; done || true)
    if ((${#empty[@]} > 0)); then
      warn "mise install(s) registered but empty: ${empty[*]} (mise install --force <tool>@<version>)"
    else
      ok "no empty mise installs"
    fi
    else
      warn "mise inventory unavailable; cannot check install directories"
    fi
  fi

  # Hosts that updates need but a filtering DNS resolver answers with 0.0.0.0:
  # version lookups and signature checks then fail quietly.
  local h ip blocked=() unresolved=()
  for h in $UPDATE_HOSTS; do
    if ip=$(getent ahostsv4 "$h" 2>/dev/null | awk 'NR == 1 { print $1 }') && [[ -n $ip ]]; then
      [[ $ip != 0.0.0.0 ]] || blocked+=("$h")
    else
      unresolved+=("$h")
    fi
  done
  if ((${#blocked[@]} > 0)); then
    warn "DNS filter blocks update host(s): ${blocked[*]} (allow them, or edit UPDATE_HOSTS in config.env)"
  elif ((${#unresolved[@]} == 0)); then
    ok "update hosts resolve"
  fi
  if ((${#unresolved[@]} > 0)); then
    warn "update host(s) did not resolve: ${unresolved[*]}"
  fi

  # Flatpak GL must match the running NVIDIA driver. fullup updates
  # only user flatpaks, so a driver update can leave the system extension
  # missing (flatpak apps lose NVIDIA GL) or the old one behind (over 1 GiB).
  # Reading /sys/module does not wake a suspended GPU.
  if command -v flatpak >/dev/null 2>&1 && [[ -r /sys/module/nvidia/version ]]; then
    local drv ext gl_missing=() gl_stale=() gl_exts=()
    drv=$(tr . - </sys/module/nvidia/version)
    mapfile -t gl_exts < <(flatpak list --system --runtime --columns=application 2>/dev/null |
      grep -E '^org\.freedesktop\.Platform\.GL(32)?\.nvidia-' || true)
    for ext in GL GL32; do
      printf '%s\n' "${gl_exts[@]}" | grep -qxF "org.freedesktop.Platform.$ext.nvidia-$drv" || gl_missing+=("$ext")
    done
    for ext in "${gl_exts[@]}"; do [[ $ext == *".nvidia-$drv" ]] || gl_stale+=("$ext"); done
    if ((${#gl_missing[@]} > 0)); then
      warn "flatpak NVIDIA ${gl_missing[*]} for driver $drv missing (sudo flatpak install --system flathub org.freedesktop.Platform.{GL,GL32}.nvidia-$drv//1.4)"
    fi
    if ((${#gl_stale[@]} > 0)); then
      warn "stale flatpak NVIDIA GL: ${gl_stale[*]} (sudo flatpak uninstall --system <ref>//1.4)"
    fi
    ((${#gl_missing[@]} + ${#gl_stale[@]} > 0)) || ok "flatpak NVIDIA GL matches driver $drv"
  fi

  # Root-run helpers must not execute code from a user-writable home
  # path (a root unit that execs ~/.local/bin/x runs whatever that file holds).
  local uw_helpers=()
  mapfile -t uw_helpers < <(grep -lE '/home/[^/[:space:]]+/\.local/bin/' \
    /usr/local/bin/* /usr/local/libexec/* /usr/local/libexec/*/* 2>/dev/null | grep -v '\.bak\.' || true)
  if ((${#uw_helpers[@]} > 0)); then
    warn "root helper(s) reference ~/.local/bin code: ${uw_helpers[*]} (move that code to a root-owned path)"
  else
    ok "root helpers reference no ~/.local/bin code"
  fi

  # File types with no default handler open nothing from a file manager.
  local mt unhandled=()
  if command -v xdg-mime >/dev/null 2>&1; then
    for mt in application/zip application/x-compressed-tar application/x-7z-compressed application/pdf \
      inode/directory text/plain image/png image/jpeg video/mp4 audio/mpeg x-scheme-handler/https x-scheme-handler/mailto; do
      [[ -n $(xdg-mime query default "$mt" 2>/dev/null) ]] || unhandled+=("$mt")
    done
    if ((${#unhandled[@]} > 0)); then
      warn "no default app for: ${unhandled[*]} (xdg-mime default <app>.desktop <type>)"
    else
      ok "common file types have a default app"
    fi
  fi

  # Root must not run files the user account can rewrite. This scans
  # system unit files and udev RUN rules for a /home path on the command line.
  # It does not resolve symlinks or read a unit's User=, so a hit needs a look.
  local home_exec=()
  mapfile -t home_exec < <( { grep -lE '^Exec[A-Za-z]*=([^#]*[[:space:]])?[-+!@:|]*/home/' /etc/systemd/system/*.service /etc/systemd/system/*.d/*.conf 2>/dev/null
    grep -lE 'RUN\+="([^"]*[[:space:]])?/home/[^"]*/(bin|libexec)/' /etc/udev/rules.d/*.rules 2>/dev/null; } | sort -u || true)
  if ((${#home_exec[@]} > 0)); then
    warn "system unit or udev rule has a /home path on its command line: ${home_exec[*]} (if it runs as root and executes that file, use a root-owned copy)"
  else
    ok "no /home path on the command line of a system unit or udev RUN rule"
  fi

  sentinel_checks
}
