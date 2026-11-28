#!/bin/bash
# Nova Editor headless render. Runs INSIDE android-emulator-runner.
set -u
PKG="com.novavision.editor.apk"
DL="/sdcard/Download"
OUTDIR="/sdcard/Movies/NovaEditor"
MAX_POLLS="${MAX_POLLS:-300}"      # ~10-20s each => ~50 min wait for export
mkdir -p output debug
N=0
LINKS=output/links.txt
: > "$LINKS"

pd_up() {   # pd_up <file>  -> link print karta hai
  [ -z "${PIXELDRAIN_KEY:-}" ] && return 1
  local f="$1" name enc resp id
  name="$(date +%H%M%S)_$(basename "$f")"
  enc=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$name")
  resp=$(curl -sS --retry 3 --max-time 1800 -u ":$PIXELDRAIN_KEY" -T "$f" "https://pixeldrain.com/api/file/$enc")
  id=$(printf '%s' "$resp" | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin); print(d.get("id","") if d.get("success") else "")
except Exception:
    print("")')
  [ -n "$id" ] || { echo "pixeldrain upload fail: ${resp:0:200}" >&2; return 1; }
  echo "https://pixeldrain.com/u/$id"
}

progress() {   # ui.xml se "Frame X of Y" padh ke bar banata hai
python3 - <<'PY'
import re
try:
    x = open('ui.xml', encoding='utf-8').read()
except Exception:
    x = ''
m = re.search(r'Frame\s+(\d+)\s+of\s+(\d+)', x)
p = re.search(r'text="(\d{1,3})%"', x)
if m:
    a, b = int(m.group(1)), int(m.group(2)); pct = 100 * a // max(b, 1); txt = f"frame {a}/{b}"
elif p:
    pct = int(p.group(1)); txt = ""
else:
    print("(progress text nahi mila)"); raise SystemExit
bar = '#' * (pct // 5) + '-' * (20 - pct // 5)
print(f"[{bar}] {pct}% {txt}")
PY
}

ui()   { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml ui.xml >/dev/null 2>&1; }
shot() {
  N=$((N+1)); local p; p="debug/$(printf %02d $N)_$1"
  adb exec-out screencap -p > "$p.png" 2>/dev/null; ui; cp ui.xml "$p.xml" 2>/dev/null
  local L; if L=$(pd_up "$p.png"); then echo "[SS $1] $L"; echo "SS_$1 $L" >> "$LINKS"; fi
  return 0
}
tap_xy() { adb shell input tap "$1" "$2"; }

find_xy() {   # EXACT=1 => poora text match, warna substring
python3 - "$1" <<'PY'
import sys, os, re, xml.etree.ElementTree as ET
t = sys.argv[1].lower()
exact = os.environ.get('EXACT') == '1'
try:
    root = ET.parse('ui.xml').getroot()
except Exception:
    sys.exit(1)
for n in root.iter('node'):
    tx = n.get('text', '').strip().lower()
    cd = n.get('content-desc', '').strip().lower()
    b = n.get('bounds')
    ok = (t in (tx, cd)) if exact else (t in (tx + ' ' + cd))
    if ok and b:
        a = list(map(int, re.findall(r'\d+', b)))
        print((a[0] + a[2]) // 2, (a[1] + a[3]) // 2)
        sys.exit(0)
sys.exit(1)
PY
}

dismiss() {   # ANR "Wait" aur "Help improve Nova" -> "Not now" band karo
  ui
  for t in "Wait" "Not now"; do
    if XY=$(EXACT=1 find_xy "$t"); then adb shell input tap $XY; sleep 1; ui; fi
  done
}

tap_text() {   # tap_text "text" [tries]
  for _ in $(seq 1 "${2:-10}"); do
    ui
    if XY=$(find_xy "$1"); then adb shell input tap $XY; return 0; fi
    dismiss
    sleep 2
  done
  return 1
}
has_text() { ui; find_xy "$1" >/dev/null; }
wait_editor() { for _ in $(seq 1 "${1:-30}"); do dismiss; has_text "AE scripts" && return 0; sleep 3; done; return 1; }

open_via_picker() {
  dismiss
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
[ -n "${PIXELDRAIN_KEY:-}" ] && echo "pixeldrain upload: ON" || echo "pixeldrain upload: OFF (secret nahi mila)"
adb wait-for-device
adb shell settings put global hide_error_dialogs 1      # ANR/crash dialog hide
adb shell wm size 720x1600
adb shell wm density "${DENSITY:-320}"
adb install -r -g assets/nova.apk || { echo "APK install fail"; exit 1; }
echo "APK ABIs:"; unzip -l assets/nova.apk | grep -o 'lib/[^/]*' | sort -u
adb shell appops set "$PKG" MANAGE_EXTERNAL_STORAGE allow >/dev/null 2>&1 || true
adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
adb push assets/edit.nova "$DL/edit.nova"
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$DL/edit.nova" >/dev/null 2>&1

# ---------- launch + popups hatao ----------
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 15
for _ in 1 2 3; do dismiss; sleep 3; done
shot launch

# ---------- project open ----------
adb shell am start -a android.intent.action.VIEW -d "file://$DL/edit.nova" -t "application/x-nova" "$PKG" >/dev/null 2>&1
if ! wait_editor 25; then
  echo "intent se nahi khula, picker route try kar raha hoon"
  shot intent_fail
  open_via_picker
  wait_editor 40 || { shot open_fail; echo "project open nahi hua"; exit 1; }
fi
sleep "${LOAD_WAIT:-25}"; dismiss; shot editor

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
  if [ $((i % 3)) -eq 0 ]; then
    ui
    echo "[$(date +%T)] t=${SECONDS}s poll $i/$MAX_POLLS $(progress) file=${F:-none}"
  fi
  if [ -n "$F" ]; then
    S1=$(adb shell "stat -c %s '$OUTDIR/$F'" | tr -d '\r'); sleep 10
    S2=$(adb shell "stat -c %s '$OUTDIR/$F'" | tr -d '\r')
    if [ "$S1" = "$S2" ] && [ "${S2:-0}" -gt 0 ]; then FOUND="$F"; break; fi
  else
    sleep 10
  fi
  [ $((i % 12)) -eq 0 ] && shot "progress_$i"
done

if [ -z "$FOUND" ]; then shot timeout; echo "render output nahi mila"; exit 1; fi
adb pull "$OUTDIR/$FOUND" output/ && ls -lh output
for f in output/*.mp4; do
  if V=$(pd_up "$f"); then echo "VIDEO: $V"; echo "VIDEO $V" >> "$LINKS"; else echo "video pixeldrain pe upload nahi hua (artifact me milega)"; fi
done
