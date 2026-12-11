#!/bin/sh
# Tests for tools/xyzzy-wsl.  WSL-only: the path conversion assertions use
# wslpath(1), which is part of WSL rather than a portable Linux tool.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
script=$root/tools/xyzzy-wsl
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail() {
  echo "test-xyzzy-wsl: $*" >&2
  exit 1
}

mkdir -p "$tmp/fake dir"
fake="$tmp/fake dir/xyzzycli.exe"
cat >"$fake" <<'EOF'
#!/bin/sh
for arg do
  printf '%s\n' "$arg"
done
EOF
chmod +x "$fake"

home=$tmp/home
mkdir -p "$home/bin"
test_path=$home/bin:/usr/bin:/bin

echo "test: --install installs xyzzy into a PATH directory"
env HOME="$home" PATH="$test_path" XYZZY_EXE="$fake" "$script" --install >"$tmp/install.out" 2>"$tmp/install.err" ||
  fail "--install failed: $(cat "$tmp/install.err")"
[ -x "$home/bin/xyzzy" ] || fail "$home/bin/xyzzy is not executable"
resolved=$(env HOME="$home" PATH="$test_path" sh -c 'command -v xyzzy')
[ "$resolved" = "$home/bin/xyzzy" ] || fail "xyzzy resolved to $resolved"

echo "test: --install prefers .local/bin when both user bin directories are in PATH"
pref_home=$tmp/pref-home
mkdir -p "$pref_home/.local/bin" "$pref_home/bin"
env HOME="$pref_home" PATH="$pref_home/.local/bin:$pref_home/bin:/usr/bin:/bin" XYZZY_EXE="$fake" "$script" --install >/dev/null
[ -x "$pref_home/.local/bin/xyzzy" ] || fail ".local/bin/xyzzy is not executable"
[ ! -e "$pref_home/bin/xyzzy" ] || fail "xyzzy was also installed in bin"

echo "test: packaged xyzzy-wsl finds xyzzycli.exe next to itself"
package_dir="$tmp/package dir"
package_home=$tmp/package-home
mkdir -p "$package_dir" "$package_home/bin"
cp "$script" "$package_dir/xyzzy-wsl"
cp "$fake" "$package_dir/xyzzycli.exe"
chmod +x "$package_dir/xyzzy-wsl" "$package_dir/xyzzycli.exe"
env -u XYZZY_EXE HOME="$package_home" PATH="$package_home/bin:/usr/bin:/bin" \
  "$package_dir/xyzzy-wsl" --install >/dev/null
[ -x "$package_home/bin/xyzzy" ] || fail "packaged xyzzy-wsl did not install xyzzy"
package_output=$(env -u XYZZY_EXE HOME="$package_home" PATH="$package_home/bin:/usr/bin:/bin" xyzzy -n)
[ "$package_output" = "-n" ] || fail "packaged xyzzy output: $package_output"

echo "test: installed xyzzy can refresh itself"
env -u XYZZY_EXE HOME="$home" PATH="$test_path" xyzzy --install >/dev/null

echo "test: installed xyzzy converts existing paths with wslpath"
mkdir -p "$tmp/project dir"

cd "$tmp/project dir"
output=$(env -u XYZZY_EXE HOME="$home" PATH="$test_path" xyzzy . -n)
first=$(printf '%s\n' "$output" | sed -n '1p')
second=$(printf '%s\n' "$output" | sed -n '2p')
expected=$(wslpath -w "$tmp/project dir")
[ "$first" = "$expected" ] || fail "path conversion: got '$first', expected '$expected'"
[ "$second" = "-n" ] || fail "non-path argument changed: got '$second'"

echo "test: --install refuses to overwrite an unrelated xyzzy"
printf '#!/bin/sh\necho foreign\n' >"$home/bin/xyzzy"
chmod +x "$home/bin/xyzzy"
if env HOME="$home" PATH="$test_path" XYZZY_EXE="$fake" "$script" --install >/dev/null 2>"$tmp/foreign.err"; then
  fail "--install overwrote an unrelated xyzzy"
fi
grep -q 'refusing to overwrite' "$tmp/foreign.err" || fail "unexpected error: $(cat "$tmp/foreign.err")"

echo "test-xyzzy-wsl: ok"
