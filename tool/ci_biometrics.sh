#!/usr/bin/env bash
# Simulated biometrics for the CI integration tests
# (crossvault/example/integration_test/biometrics.dart).
#
#   ci_biometrics.sh enroll ios <udid>      enroll Face ID on a simulator
#   ci_biometrics.sh enroll android         set a PIN and enroll finger 1
#   ci_biometrics.sh respond ios <udid> <log>
#   ci_biometrics.sh respond android <log>
#       Answer the prompts: follow the `crossvault-bio: <n> <command>` lines
#       the test prints into <log> (the `flutter test` output) until killed.
#       Run flutter test with --reporter expanded: the github reporter holds
#       a test's output until it ends, so the commands would come too late.
#   ci_biometrics.sh run android -- <command...>
#       enroll, then run <command> with its output in a log and a responder
#       on it (for android-emulator-runner, which runs one command line).
set -uo pipefail

log() { echo "ci_biometrics: $*" >&2; }

# --- iOS simulator ---------------------------------------------------------

ios_notify() { # ios_notify <udid> <name> [state]
  if [ $# -ge 3 ]; then
    xcrun simctl spawn "$1" notifyutil -s "$2" "$3" || true
  fi
  xcrun simctl spawn "$1" notifyutil -p "$2" || true
}

ios_enroll() { # ios_enroll <udid> <0|1>
  ios_notify "$1" com.apple.BiometricKit.enrollmentChanged "$2"
}

ios_act() { # ios_act <udid> <command> <new: true|false>
  case "$2" in
    match) ios_notify "$1" com.apple.BiometricKit_Sim.pearl.match ;;
    nomatch) ios_notify "$1" com.apple.BiometricKit_Sim.pearl.nomatch ;;
    unenroll) [ "$3" = true ] && ios_enroll "$1" 0 ;;
    enroll) [ "$3" = true ] && ios_enroll "$1" 1 ;;
  esac
}

# --- Android emulator ------------------------------------------------------

android_act() { # android_act <command> <new>
  case "$1" in
    match) adb -e emu finger touch 1 >/dev/null || true ;;
    nomatch) adb -e emu finger touch 2 >/dev/null || true ;;
  esac
}

android_enrolled() {
  # Settings shows this screen once the fingerprint is saved.
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  adb shell cat /sdcard/ui.xml 2>/dev/null
}

# Taps the centre of the first node whose text matches the regex $2 in the
# UI dump $1. Returns 1 when there is none.
android_tap() {
  local xy
  xy=$(printf '%s' "$1" | perl -ne '
    while (/<node [^>]*?text="('"$2"')"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/gi) {
      printf "%d %d\n", ($2 + $4) / 2, ($3 + $5) / 2; exit;
    }')
  [ -n "$xy" ] || return 1
  log "tap '$(printf '%s' "$1" | perl -ne '/text="('"$2"')"/i && print $1')' at $xy"
  # shellcheck disable=SC2086
  adb shell input tap $xy
}

android_enroll() {
  adb shell locksettings set-pin 1111 || true
  adb shell am start -a android.settings.FINGERPRINT_ENROLL >/dev/null
  local ui
  for _ in $(seq 1 60); do
    sleep 2
    ui=$(android_enrolled)
    if printf '%s' "$ui" | grep -qiE 'text="(Fingerprint added|Fingerprint is added)'; then
      android_tap "$ui" 'Done|DONE' || true
      log "fingerprint enrolled"
      adb shell input keyevent 3
      return 0
    fi
    if printf '%s' "$ui" | grep -q 'password="true"'; then
      log "confirm the PIN"
      adb shell input text 1111
      adb shell input keyevent 66
      continue
    fi
    android_tap "$ui" 'I agree|Agree|More|Next|Start|Continue|Got it|OK' && continue
    # On the "touch the sensor" screens.
    adb -e emu finger touch 1 >/dev/null || true
  done
  log "fingerprint enrollment did not finish; last screen:"
  printf '%s\n' "$ui" | grep -o 'text="[^"]*"' | sort -u >&2
  adb shell input keyevent 3
  return 1
}

# --- Responder ---------------------------------------------------------------

respond() { # respond <platform> <log> [udid]
  local platform=$1 file=$2 udid=${3:-} last="" line n command new
  while true; do
    line=$(grep -aoE 'crossvault-bio: [0-9]+ [a-z]+' "$file" 2>/dev/null | tail -n 1)
    if [ -n "$line" ]; then
      n=$(echo "$line" | awk '{print $2}')
      command=$(echo "$line" | awk '{print $3}')
      new=false
      if [ "$n" != "$last" ]; then
        new=true
        last=$n
        log "command $n: $command"
      fi
      if [ "$platform" = ios ]; then
        ios_act "$udid" "$command" "$new"
      else
        android_act "$command" "$new"
      fi
    fi
    sleep 1
  done
}

case "${1:-}/${2:-}" in
  enroll/ios) ios_enroll "$3" 1 ;;
  enroll/android) android_enroll ;;
  respond/ios) respond ios "$4" "$3" ;;
  respond/android) respond android "$3" ;;
  run/android)
    shift 3 # run android --
    android_enroll || exit 1
    out=$(mktemp)
    respond android "$out" &
    responder=$!
    "$@" 2>&1 | tee "$out"
    status=${PIPESTATUS[0]}
    kill "$responder" 2>/dev/null
    exit "$status"
    ;;
  *)
    sed -n '2,16p' "$0" >&2
    exit 2
    ;;
esac
