#!/usr/bin/env bash
# Run only on a fresh, account-free GitHub-hosted AOSP emulator. No Play
# installation, production data, accounting fixtures or engagement simulation.
set -euo pipefail
apk="${1:?APK required}"
package="${2:?package required}"
expected="${3:?expected onboarding text required}"
out="${4:?evidence directory required}"
: "${ANDROID_HOME:?Android SDK required}"
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || {
  echo "This check is restricted to ephemeral GitHub-hosted runners."
  exit 1
}
mkdir -p "$out"
out="$(realpath "$out")"
apk="$(realpath "$apk")"
adb=(adb -s emulator-5554)
avd=optimized-release-smoke
image='system-images;android-35;default;x86_64'
emulator_pid=''
cleanup() {
  result=$?
  trap - EXIT
  if [[ -n "$emulator_pid" ]]; then
    "${adb[@]}" logcat -b crash -d > "$out/crash.log" 2>&1 || true
    "${adb[@]}" emu kill >/dev/null 2>&1 || true
    kill "$emulator_pid" 2>/dev/null || true
  fi
  printf '%s\n' "$result" > "$out/exit-code.txt"
  exit "$result"
}
trap cleanup EXIT
sha256sum "$apk" | tee "$out/apk-sha256.txt"
git rev-parse HEAD > "$out/source-sha.txt"
badging="$("$ANDROID_HOME/build-tools/36.0.0/aapt" dump badging "$apk")"
grep -Fq "package: name='$package'" <<< "$badging"
grep -q "'x86_64'" <<< "$badging"
# KVM access is limited to the current user on this disposable runner.
test -c /dev/kvm
if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
  sudo setfacl -m "u:$(id -un):rw" /dev/kvm
fi
"$ANDROID_HOME/emulator/emulator" -accel-check
printf 'no\n' | avdmanager create avd --force --name "$avd" --package "$image"
adb start-server
if adb devices | awk 'NR > 1 && NF { print $1 }' | grep -q .; then
  echo 'Unexpected existing Android device; refusing to run.'
  exit 1
fi
"$ANDROID_HOME/emulator/emulator" -avd "$avd" -port 5554 -no-window -no-audio \
  -no-boot-anim -no-snapshot -gpu swiftshader -accel on > "$out/emulator.log" 2>&1 &
emulator_pid=$!
timeout 180 "${adb[@]}" wait-for-device
for attempt in $(seq 1 90); do
  boot="$("${adb[@]}" shell getprop sys.boot_completed | tr -d '\r')"
  [[ "$boot" == 1 ]] && break
  sleep 2
done
[[ "$boot" == 1 ]]
"${adb[@]}" shell input keyevent KEYCODE_WAKEUP
"${adb[@]}" shell wm dismiss-keyguard
"${adb[@]}" shell settings put global window_animation_scale 0
"${adb[@]}" shell settings put global transition_animation_scale 0
"${adb[@]}" shell settings put global animator_duration_scale 0
"${adb[@]}" shell cmd connectivity airplane-mode enable
"${adb[@]}" shell svc wifi disable
"${adb[@]}" shell svc data disable
[[ "$("${adb[@]}" shell settings get global airplane_mode_on | tr -d '\r')" == 1 ]]
# Grant runtime permissions only on this disposable QA AVD; permission UX is
# a separate regression gate. Never sign in or connect to live KSeF.
"${adb[@]}" install -g "$apk"
activity="$("${adb[@]}" shell cmd package resolve-activity --brief -a android.intent.action.MAIN \
  -c android.intent.category.LAUNCHER "$package" | tr -d '\r' | tail -n 1)"
[[ "$activity" == "$package/"* ]]
"${adb[@]}" logcat -c
for launch in 1 2; do
  "${adb[@]}" shell am force-stop "$package"
  "${adb[@]}" shell am start -W -n "$activity" | tee "$out/launch-$launch.txt"
  grep -Fq 'Status: ok' "$out/launch-$launch.txt"
  visible=false
  for attempt in $(seq 1 8); do
    if timeout 20 "${adb[@]}" shell uiautomator dump /sdcard/qa-window.xml >/dev/null 2>&1 &&
      "${adb[@]}" pull /sdcard/qa-window.xml "$out/window-$launch.xml" >/dev/null 2>&1 &&
      python3 - "$out/window-$launch.xml" "$package" "$expected" <<'PY'
import sys
import xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
package, expected = sys.argv[2:]
nodes = [node for node in root.iter("node") if node.get("package") == package]
assert any(expected in (node.get("text", "") + " " + node.get("content-desc", "")) for node in nodes), "Expected initial UI not visible"
PY
    then
      visible=true
      break
    fi
    sleep 3
  done
  [[ "$visible" == true ]]
  "${adb[@]}" shell pidof "$package" >/dev/null
  "${adb[@]}" exec-out screencap -p > "$out/launch-$launch.png"
done
"${adb[@]}" logcat -b crash -d > "$out/crash.log"
if grep -Fq "Process: $package," "$out/crash.log"; then
  echo 'App crash detected'
  exit 1
fi
printf 'PASS: cold launch and process restart on offline Android 15 (not Play testing)\n' | tee "$out/result.txt"
