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
adb=(timeout --kill-after=5s 45s adb -s emulator-5554)
avd=optimized-release-smoke
image='system-images;android-35;default;x86_64'
emulator_pid=''
boot_complete=false
# All SDK tools must use the same unique AVD home, independent of runner defaults.
: "${RUNNER_TEMP:?Runner temp required}"
avd_root="$(mktemp -d "$RUNNER_TEMP/optimized-avd.XXXXXX")"
export ANDROID_SDK_HOME="$avd_root"
export ANDROID_USER_HOME="$avd_root/.android"
export ANDROID_EMULATOR_HOME="$ANDROID_USER_HOME"
export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
emulator="$ANDROID_HOME/emulator/emulator"
cleanup() {
  result=$?
  trap - EXIT
  if [[ -n "$emulator_pid" ]]; then
    if [[ "$boot_complete" == true ]]; then
      timeout --kill-after=2s 10s adb -s emulator-5554 logcat -b crash -d > "$out/crash.log" 2>&1 || true
      timeout --kill-after=2s 10s adb -s emulator-5554 emu kill >/dev/null 2>&1 || true
    fi
    kill "$emulator_pid" 2>/dev/null || true
  fi
  if [[ "$result" != 0 && -f "$out/emulator.log" ]]; then
    tail -n 50 "$out/emulator.log" >&2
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
"$emulator" -accel-check
printf 'no\n' | timeout --kill-after=5s 60s avdmanager create avd --force --name "$avd" --package "$image" --path "$ANDROID_AVD_HOME/$avd.avd" 2>&1 | tee "$out/avd-create.log"
# Validate the actual generated config and discovery before ever starting ADB.
test -s "$ANDROID_AVD_HOME/$avd.ini"
test -s "$ANDROID_AVD_HOME/$avd.avd/config.ini"
"$emulator" -list-avds | tee "$out/avd-list.txt"
grep -Fxq "$avd" "$out/avd-list.txt"
timeout --kill-after=5s 30s adb start-server
devices="$(timeout --kill-after=5s 15s adb devices)"
if awk 'NR > 1 && NF { print $1 }' <<< "$devices" | grep -q .; then
  echo 'Unexpected existing Android device; refusing to run.'
  exit 1
fi
"$emulator" -avd "$avd" -port 5554 -no-window -no-audio \
  -no-boot-anim -no-snapshot -gpu swiftshader -accel on > "$out/emulator.log" 2>&1 &
emulator_pid=$!
echo "Waiting for emulator process $emulator_pid to finish booting"
# Never block in adb wait-for-device. Poll the process and bounded ADB commands.
deadline=$((SECONDS + 240))
while (( SECONDS < deadline )); do
  if ! kill -0 "$emulator_pid" 2>/dev/null; then
    echo "Emulator exited before Android completed boot" >&2
    exit 1
  fi
  boot="$(timeout --kill-after=2s 8s adb -s emulator-5554 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
  if [[ "$boot" == 1 ]]; then
    boot_complete=true
    break
  fi
  sleep 2
done
[[ "$boot_complete" == true ]] || { echo "Android boot timed out" >&2; exit 1; }
echo "Android boot completed"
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
    if timeout --kill-after=2s 20s adb -s emulator-5554 shell uiautomator dump /sdcard/qa-window.xml >/dev/null 2>&1 &&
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
