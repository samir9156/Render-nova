#!/bin/bash
# Nova Editor headless render. Runs INSIDE android-emulator-runner.
# Flow (from your screenshots): Projects -> import -> Nova package -> pick file
# -> editor -> 3-dot menu -> Export video -> Export -> wait for Movies/NovaEditor/*.mp4
set -u
PKG="com.novavision.editor.apk"
DL="/sdcard/Download"
OUTDIR="/sdcard/Movies/NovaEditor"
MAX_POLLS="${MAX_POLLS:-300}"      # ~10s each => ~50 min wait for export
mkdir -p output debug
N=0

shot() { N=$((N+1)); adb exec-out screencap -p > "debug/$(printf %02d $N)_$1.png" 2>/dev/null; }
ui()   { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml ui.xml >/dev/null 2>&1; }
tap_xy() { adb shell input tap "$1" "$2"; }

find_xy() {
python3 - "$1" <<'PY'
import sys, re, xml.etree.ElementTree as ET
t = sys.argv[1].lower()
try:
    root = ET.parse('ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    s = (n.get('text', '') + ' ' + n.get('content-desc', '')).lower()
    b = n.get('bounds')
    if t in s and b:
        a = list(map(int, re.findall(r'\d+', b)))
        print((a[0] + a[2]) // 2, (a[1] + a[3]) // 2)
        sys.exit(0)
sys.exit(1)
PY
}

tap_text() {   # tap_text "text" [tries]
  for _ in $(seq 1 "${2:-10}"); do
    ui
    if XY=$(find_xy "$1"); then adb shell input tap $XY; return 0; fi
    sleep 2
  done
  return 1
}
has_text() { ui; find_xy "$1" >/dev/null; }
wait_editor() { for _ in $(seq 1 "${1:-30}"); do has_text "AE scripts" && return 0; sleep 3; done; return 1; }

open_via_picker() {
  tap_xy 210 1415; sleep 2                 # bottom nav: Projects
  tap_xy 380 287;  sleep 2                 # import icon
  shot import_menu
  tap_text "Nova package" 5 || tap_xy 410 386
  sleep 3; shot picker
  if has_text "Complete action using"; then tap_text "Files" 3; sleep 2; fi
  tap_text "edit.nova" 3 && return 0
  tap_text "Show roots" 2 || tap_text "Navigate up" 2
  sleep 1; tap_text "Downloads" 4; sleep 2
  shot picker_downloads
  tap_text "edit.nova" 6
}

# ---------- setup ----------
adb wait-for-device
adb shell wm size 720x1600
adb shell wm density "${DENSITY:-320}"
adb install -r -g assets/nova.apk || { echo "APK install fail"; exit 1; }
echo "APK ABIs:"; unzip -l assets/nova.apk | grep -o 'lib/[^/]*' | sort -u
adb shell appops set "$PKG" MANAGE_EXTERNAL_STORAGE allow >/dev/null 2>&1 || true
adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
adb push assets/edit.nova "$DL/edit.nova"
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$DL/edit.nova" >/dev/null 2>&1

# ---------- launch + open project ----------
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 12; shot launch
adb shell am start -a android.intent.action.VIEW -d "file://$DL/edit.nova" -t "application/x-nova" "$PKG" >/dev/null 2>&1
if ! wait_editor 25; then
  echo "intent se nahi khula, picker route try kar raha hoon"
  shot intent_fail
  open_via_picker
  wait_editor 40 || { shot open_fail; echo "project open nahi hua"; exit 1; }
fi
sleep "${LOAD_WAIT:-25}"; shot editor

# ---------- export ----------
tap_xy 665 105; sleep 2; shot menu                       # 3-dot menu
tap_text "Export video" 5 || tap_xy 342 482
sleep 4; shot export_screen
tap_xy 555 1386                                          # Export button
sleep 6; shot export_started

# ---------- wait for output ----------
FOUND=""
for i in $(seq 1 "$MAX_POLLS"); do
  F=$(adb shell "ls -t $OUTDIR 2>/dev/null" | tr -d '\r' | grep -i '\.mp4$' | head -1)
  if [ -n "$F" ]; then
    S1=$(adb shell "stat -c %s '$OUTDIR/$F'" | tr -d '\r'); sleep 10
    S2=$(adb shell "stat -c %s '$OUTDIR/$F'" | tr -d '\r')
    if [ "$S1" = "$S2" ] && [ "${S2:-0}" -gt 0 ]; then FOUND="$F"; break; fi
  else
    sleep 10
  fi
  [ $((i % 6)) -eq 0 ] && shot "progress_$i"
done

if [ -z "$FOUND" ]; then shot timeout; echo "render output nahi mila"; exit 1; fi
adb pull "$OUTDIR/$FOUND" output/ && ls -lh output
