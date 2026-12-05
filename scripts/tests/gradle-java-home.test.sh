#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/native-editor-gradle-java.XXXXXX")"
trap 'rm -rf "$fixture_root"' EXIT

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

make_locator() {
  local name="$1"
  local installed_versions="$2"
  local locator="$fixture_root/$name"
  cat > "$locator" <<SCRIPT
#!/usr/bin/env bash
[[ "\$1" == -F && "\$2" == -v ]] || { echo "unexpected locator arguments: \$*" >&2; exit 64; }
for version in $installed_versions; do
  if [[ "\$3" == "\$version" ]]; then
    printf '%s/jdk-%s\n' "$fixture_root" "\$version"
    exit 0
  fi
done
echo "Unable to locate a Java Runtime that supports \$3" >&2
exit 1
SCRIPT
  chmod +x "$locator"
  printf '%s\n' "$locator"
}

selected_java_home() {
  local ambient_java_home="$1"
  local locator="$2"
  (
    source "$repo_root/scripts/gradle-java-home.sh" || exit
    MACOS_JAVA_HOME_LOCATOR="$locator"
    unset JAVA_HOME
    [[ -z "$ambient_java_home" ]] || export JAVA_HOME="$ambient_java_home"
    select_gradle_compatible_java_home || exit
    printf '%s\n' "${JAVA_HOME:-}"
  )
}

assert_selected() {
  local name="$1"
  local expected="$2"
  local actual
  actual="$(selected_java_home "$3" "$4")" || fail "$name: selection exited with an error"
  echo "$name: JAVA_HOME='$actual'"
  [[ "$actual" == "$expected" ]] || fail "$name: expected JAVA_HOME='$expected'"
}

both_supported="$(make_locator both-supported "17 21 27")"
newer_default="$(make_locator newer-default "21 27")"
only_unsupported="$(make_locator only-unsupported "27")"

assert_selected "explicit JAVA_HOME is kept" "/explicit/jdk" "/explicit/jdk" "$both_supported"
assert_selected "the CI release is preferred" "$fixture_root/jdk-17" "" "$both_supported"
assert_selected "a supported release replaces a newer default" "$fixture_root/jdk-21" "" "$newer_default"
assert_selected "no supported release leaves the default" "" "" "$only_unsupported"
assert_selected "hosts without the macOS locator are left alone" "" "" "$fixture_root/missing-locator"

helper="$repo_root/scripts/gradle-java-home.sh"
report_invocation='printf "%s|%s|%s" "$JAVA_HOME" "$1" "$2"'
expected_invocation="/explicit/jdk|argument with spaces|last"

invocation="$(JAVA_HOME=/explicit/jdk bash "$helper" bash -c "$report_invocation" command "argument with spaces" last)" ||
  fail "direct invocation: the wrapped command did not run"
echo "direct invocation: '$invocation'"
[[ "$invocation" == "$expected_invocation" ]] || fail "direct invocation: expected '$expected_invocation'"

wrapped_exit_status=7
set +e
JAVA_HOME=/explicit/jdk bash "$helper" bash -c "exit $wrapped_exit_status"
propagated_exit_status=$?
bash "$helper" 2> "$fixture_root/usage.txt"
missing_command_status=$?
set -e
echo "wrapped command exit status: $propagated_exit_status"
[[ "$propagated_exit_status" == "$wrapped_exit_status" ]] || fail "the wrapped command exit status must propagate"
echo "missing command: status $missing_command_status, $(<"$fixture_root/usage.txt")"
[[ "$missing_command_status" != 0 ]] || fail "direct invocation without a command must fail"
grep -q '^usage: ' "$fixture_root/usage.txt" || fail "direct invocation without a command must print its usage"

echo "Gradle Java home selection fixture tests passed."
