#!/bin/bash
# Run misc/cockpit-probe.l on real Windows in the two cockpit contexts:
#
#   windows  a native Windows shell/project, driven by Windows xyzzy-batch
#   wsl      a WSL shell/project, reached through wsl.exe and UNC paths
#
#   tools/cockpit-probe-run.sh            run both contexts, save evidence
#   tools/cockpit-probe-run.sh windows    one context only
#
# Evidence lands in misc/cockpit-probe/evidence/<ctx>.txt (CPPROBE rows only,
# machine-diffable) plus launch output/metadata next to it as <ctx>.log.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

[ -d /mnt/c ] || { echo "cockpit-probe-run.sh: no /mnt/c -- needs WSL interop" >&2; exit 2; }

up=$(cd /mnt/c && cmd.exe /c 'echo %USERPROFILE%' | tr -d '\r\n')
case $up in
  [A-Za-z]:*) ;;
  *) echo "cockpit-probe-run.sh: cannot resolve %USERPROFILE% (got '$up')" >&2; exit 2 ;;
esac
verify_win="$up\\xyzzy-verify"
p=${verify_win//\\//}
verify_wsl="/mnt/$(printf '%s' "${p%%:*}" | tr 'A-Z' 'a-z')${p#*:}"
verify_win_fwd="${verify_win//\\//}"
distro=${WSL_DISTRO_NAME:-Ubuntu}

# detached is the default because a xyzzy-batch whose own stdin/stdout are
# redirected contaminates ConPTY children with those handles.  CP_PROBE_LAUNCH=
# redirected keeps the old measurement of that failure mode.
launch=${CP_PROBE_LAUNCH:-detached}
case $launch in
  detached) suffix="" ;;
  redirected) suffix="-redirected" ;;
  *) echo "cockpit-probe-run.sh: CP_PROBE_LAUNCH must be detached or redirected" >&2; exit 2 ;;
esac

evidence=$root/misc/cockpit-probe/evidence
mkdir -p "$evidence"

echo "### staging xyzzy on Windows ($verify_win)"
tools/win-xyzzy.sh --stage >/dev/null

prep_git_repo() {
  # A tiny fixture repository.  file.txt has an uncommitted change for
  # agent-diff; watched.txt is clean until the probe modifies it externally.
  local repo=$1
  rm -rf "$repo"
  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.email cockpit-probe@example.invalid
  git -C "$repo" config user.name cockpit-probe
  printf 'base\n' > "$repo/file.txt"
  printf 'watch-base\n' > "$repo/watched.txt"
  git -C "$repo" add file.txt watched.txt
  git -C "$repo" commit -qm initial
  printf 'cockpit-change\n' >> "$repo/file.txt"
}

write_start_ps1() {
  cat > "$verify_wsl/cockpit-probe-start.ps1" <<EOF
\$arglist = @('-q','-load','misc/cockpit-probe.l')
\$p = Start-Process -FilePath '$verify_win\xyzzy-batch.exe' -WorkingDirectory '$verify_win' -ArgumentList \$arglist -Wait -PassThru
exit \$p.ExitCode
EOF
}

write_cmd() {
  # $1 ctx, then the probe paths.  Write a .cmd because nested quoting on a
  # WSL -> cmd.exe command line is lossy in exactly the ways this probe is
  # not meant to measure.
  local ctx=$1 pty_helper=$2 write_helper=$3 repo=$4 watch=$5 watch_external=$6 gitok=$7 row_file=$8
  {
    printf '@echo off\r\n'
    printf 'set CP_PROBE_CTX=%s\r\n' "$ctx"
    printf 'set CP_PROBE_DISTRO=%s\r\n' "$distro"
    printf 'set CP_PROBE_PTY_HELPER=%s\r\n' "$pty_helper"
    printf 'set CP_PROBE_WRITE_HELPER=%s\r\n' "$write_helper"
    printf 'set CP_PROBE_REPO=%s\r\n' "$repo"
    printf 'set CP_PROBE_WATCH=%s\r\n' "$watch"
    printf 'set CP_PROBE_WATCH_EXTERNAL=%s\r\n' "$watch_external"
    printf 'set CP_PROBE_GIT=%s\r\n' "$gitok"
    printf 'set CP_PROBE_ROW_FILE=%s\r\n' "$row_file"
    printf 'cd /d %s\r\n' "$verify_win"
    if [ "$launch" = detached ]; then
      printf 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%s\\cockpit-probe-start.ps1"\r\n' "$verify_win"
    else
      printf 'xyzzy-batch.exe -q -load misc/cockpit-probe.l\r\n'
    fi
    printf 'exit /b %%ERRORLEVEL%%\r\n'
  } > "$verify_wsl/cockpit-probe.cmd"
}

run_ctx() {
  local ctx=$1 gitok=0
  local rows_name="cockpit-probe-$ctx$suffix.rows"
  local rows_win="$verify_win_fwd/$rows_name"
  local rows_wsl="$verify_wsl/$rows_name"
  echo "### context: $ctx ($launch launch)"
  rm -f "$rows_wsl"
  case $ctx in
    windows)
      local repo_wsl="$verify_wsl/cockpit-probe-repo-windows"
      local repo_win="$verify_win_fwd/cockpit-probe-repo-windows"
      prep_git_repo "$repo_wsl"
      if (cd /mnt/c && cmd.exe /c 'where git' >/dev/null 2>&1); then gitok=1; fi
      write_cmd windows \
        "$verify_win_fwd/misc/cockpit-probe/native-pty.ps1" \
        "$verify_win_fwd/misc/cockpit-probe/write-external.ps1" \
        "$repo_win" "$repo_win/watched.txt" "$repo_win/watched.txt" "$gitok" "$rows_win"
      ;;
    wsl)
      local linux_base="$HOME/cockpit-probe-run"
      local repo_linux="$linux_base/repo-wsl"
      rm -rf "$linux_base"
      mkdir -p "$linux_base"
      cp "$root/misc/cockpit-probe/wsl-pty.sh" "$linux_base/wsl-pty.sh"
      cp "$root/misc/cockpit-probe/write-external.sh" "$linux_base/write-external.sh"
      chmod +x "$linux_base/wsl-pty.sh" "$linux_base/write-external.sh"
      prep_git_repo "$repo_linux"
      if wsl.exe -e git --version >/dev/null 2>&1; then gitok=1; fi
      write_cmd wsl \
        "$linux_base/wsl-pty.sh" \
        "$linux_base/write-external.sh" \
        "//wsl.localhost/$distro$repo_linux" \
        "//wsl.localhost/$distro$repo_linux/watched.txt" \
        "$repo_linux/watched.txt" "$gitok" "$rows_win"
      ;;
    *) echo "unknown context $ctx" >&2; exit 2 ;;
  esac

  set +e
  (cd "$verify_wsl" && cmd.exe /c cockpit-probe.cmd) > "$evidence/$ctx$suffix.log" 2>&1
  rc=$?
  set -e
  if [ "$launch" = detached ] && [ ! -s "$evidence/$ctx$suffix.log" ]; then
    printf '%s\n' "detached launch: xyzzy stdio intentionally not captured; rows collected from CP_PROBE_ROW_FILE" \
      > "$evidence/$ctx$suffix.log"
  fi
  cat "$evidence/$ctx$suffix.log"
  if [ -f "$rows_wsl" ]; then
    grep -a '^CPPROBE|' "$rows_wsl" > "$evidence/$ctx$suffix.txt" || true
  else
    : > "$evidence/$ctx$suffix.txt"
  fi
  echo "### $ctx exit $rc, $(wc -l < "$evidence/$ctx$suffix.txt") probe rows -> $evidence/$ctx$suffix.txt"
  return 0
}

if [ "$launch" = detached ]; then
  write_start_ps1
fi

contexts=${@:-windows wsl}
for c in $contexts; do
  run_ctx "$c"
done

echo "### summary"
for c in $contexts; do
  [ -f "$evidence/$c$suffix.txt" ] || continue
  echo "--- $c: pass=$(grep -ac 'status=pass' "$evidence/$c$suffix.txt") fail=$(grep -ac 'status=fail' "$evidence/$c$suffix.txt") skip=$(grep -ac 'status=skip' "$evidence/$c$suffix.txt")"
done
