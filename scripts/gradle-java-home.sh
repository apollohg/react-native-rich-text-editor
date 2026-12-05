#!/usr/bin/env bash

GRADLE_COMPATIBLE_JAVA_VERSIONS=(17 21)
MACOS_JAVA_HOME_LOCATOR=/usr/libexec/java_home

select_gradle_compatible_java_home() {
  [[ -z "${JAVA_HOME:-}" && -x "$MACOS_JAVA_HOME_LOCATOR" ]] || return 0

  local version java_home
  for version in "${GRADLE_COMPATIBLE_JAVA_VERSIONS[@]}"; do
    if java_home="$("$MACOS_JAVA_HOME_LOCATOR" -F -v "$version" 2>/dev/null)"; then
      export JAVA_HOME="$java_home"
      echo "Gradle will use JDK $version at $JAVA_HOME" >&2
      return 0
    fi
  done
}
