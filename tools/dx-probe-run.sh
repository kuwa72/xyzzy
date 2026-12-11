#!/bin/bash
# Run the DX probe (misc/dx-probe.l) on real Windows, in two contexts:
#
#   windows  sample projects on a Windows drive path (%USERPROFILE%\xyzzy-verify)
#   wsl      sample projects inside the WSL filesystem, opened by the Windows
#            xyzzy through //wsl.localhost/<distro>/...
#
#   tools/dx-probe-run.sh            run both contexts, save evidence
#   tools/dx-probe-run.sh windows    one context only
#
# Evidence lands in misc/dx-probe/evidence/<ctx>.txt (DXPROBE lines only,
# machine-diffable) plus the full log next to it as <ctx>.log.
#
# XYZZY_DX_LIVE=1 also runs the real compilers when the context has them
# (evidence rows are then tagged "live" instead of "fixture").
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

[ -d /mnt/c ] || { echo "dx-probe-run.sh: no /mnt/c -- needs WSL interop" >&2; exit 2; }

up=$(cd /mnt/c && cmd.exe /c 'echo %USERPROFILE%' | tr -d '\r\n')
case $up in
  [A-Za-z]:*) ;;
  *) echo "dx-probe-run.sh: cannot resolve %USERPROFILE% (got '$up')" >&2; exit 2 ;;
esac
verify_win="$up\\xyzzy-verify"
p=${verify_win//\\//}
verify_wsl="/mnt/$(printf '%s' "${p%%:*}" | tr 'A-Z' 'a-z')${p#*:}"
verify_win_fwd="${verify_win//\\//}"
distro=${WSL_DISTRO_NAME:-Ubuntu}

echo "### staging xyzzy on Windows ($verify_win)"
tools/win-xyzzy.sh --stage >/dev/null

evidence=$root/misc/dx-probe/evidence
mkdir -p "$evidence"

write_cmd() {
  # $1=ctx $2=DX_PROBE_ROOT $3=linux-root(or empty).  printf %s does not
  # interpret backslashes in arguments, so paths can be written verbatim.
  local ctx=$1 probe_root=$2 linux_root=$3
  {
    printf '@echo off\r\n'
    printf 'set DX_PROBE_CTX=%s\r\n' "$ctx"
    printf 'set DX_PROBE_ROOT=%s\r\n' "$probe_root"
    [ -n "$linux_root" ] && printf 'set DX_PROBE_LINUX_ROOT=%s\r\n' "$linux_root"
    printf 'set DX_PROBE_DISTRO=%s\r\n' "$distro"
    [ -n "${XYZZY_DX_LIVE:-}" ] && printf 'set DX_PROBE_LIVE=%s\r\n' "$XYZZY_DX_LIVE"
    printf 'cd /d %s\r\n' "$verify_win"
    printf 'xyzzy-batch.exe -q -load misc/dx-probe.l\r\n'
    printf 'exit /b %%ERRORLEVEL%%\r\n'
  } > "$verify_wsl/dx-probe.cmd"
}

run_ctx() {
  local ctx=$1
  echo "### context: $ctx"
  case $ctx in
    windows)
      # サンプルは stage でコピー済み (misc/ は毎回 cp -ru される)。
      write_cmd windows "$verify_win_fwd/misc/dx-probe/samples" ""
      ;;
    wsl)
      # サンプルを WSL ファイルシステム側に置き、Windows xyzzy には UNC で渡す。
      # fixtures は samples の隣に無いと probe が見つけられない (../fixtures
      # を引く) ので、repo と同じ layout でコピーする。
      local linux_base="$HOME/dx-probe-run"
      local linux_root="$linux_base/samples"
      rm -rf "$linux_base"
      mkdir -p "$linux_root" "$linux_base/fixtures"
      cp -r "$root/misc/dx-probe/samples/." "$linux_root/"
      cp -r "$root/misc/dx-probe/fixtures/." "$linux_base/fixtures/"
      write_cmd wsl "//wsl.localhost/$distro$linux_root" "$linux_root"
      ;;
    *) echo "unknown context $ctx" >&2; exit 2 ;;
  esac

  set +e
  (cd "$verify_wsl" && cmd.exe /c dx-probe.cmd) > "$evidence/$ctx.log" 2>&1
  rc=$?
  set -e
  cat "$evidence/$ctx.log"
  grep -a '^DXPROBE|' "$evidence/$ctx.log" > "$evidence/$ctx.txt" || true
  echo "### $ctx exit $rc, $(wc -l < "$evidence/$ctx.txt") probe rows -> $evidence/$ctx.txt"
  return 0
}

contexts=${@:-windows wsl}
for c in $contexts; do
  run_ctx "$c"
done

echo "### summary"
for c in $contexts; do
  [ -f "$evidence/$c.txt" ] || continue
  echo "--- $c: pass=$(grep -ac 'status=pass' "$evidence/$c.txt") fail=$(grep -ac 'status=fail' "$evidence/$c.txt") skip=$(grep -ac 'status=skip' "$evidence/$c.txt")"
done
