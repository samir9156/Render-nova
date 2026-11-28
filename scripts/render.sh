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

gh_up() {   # gh_up <file> -> GitHub repo ki debug-shots branch pe upload, link print karta hai
  [ -z "${GH_TOKEN:-}" ] && return 1
  local f="$1" path code
  path="shots/${RUN_TAG:-0}/$(basename "$f")"
  python3 - "$f" "$path" <<'PY'
import sys, base64, json
f, path = sys.argv[1], sys.argv[2]
body = {"message": "shot " + path, "branch": "debug-shots",
        "content": base64.b64encode(open(f, 'rb').read()).decode()}
json.dump(body, open('/tmp/gh_body.json', 'w'))
PY
  code=$(curl -sS -o /tmp/gh_resp.json -w '%{http_code}' -X PUT \
    -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
    --data @/tmp/gh_body.json "https://api.github.com/repos/$GITHUB_REPOSITORY/contents/$path")
  [ "$code" = "201" ] || { echo "shot upload fail ($code): $(head -c 150 /tmp/gh_resp.json)" >&2; return 1; }
  echo "https://github.com/$GITHUB_REPOSITORY/blob/debug-shots/$path"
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
  local L; if L=$(gh_up "$p.png"); then echo "[SS $1] $L"; echo "$1 $L" >> "$LINKS"; gh_up "$p.xml" >/dev/null 2>&1; fi
  return 0
}
tap_xy() { adb shell input tap "$1" "$2"; }

find_xy() {   # EXACT=1 => poora text match; LAST=1 => sabse neeche wala match
python3 - "$1" <<'PY'
import sys, os, re, xml.etree.ElementTree as ET
t = sys.argv[1].lower()
exact = os.environ.get('EXACT') == '1'
try:
    root = ET.parse('ui.xml').getroot()
except Exception:
    sys.exit(1)
hits = []
for n in root.iter('node'):
    tx = n.get('text', '').strip().lower()
    cd = n.get('content-desc', '').strip().lower()
    b = n.get('bounds')
    ok = (t in (tx, cd)) if exact else (t in (tx + ' ' + cd))
    if ok and b:
        a = list(map(int, re.findall(r'\d+', b)))
        hits.append(((a[0] + a[2]) // 2, (a[1] + a[3]) // 2))
if not hits:
    sys.exit(1)
h = max(hits, key=lambda p: p[1]) if os.environ.get('LAST') == '1' else hits[0]
print(h[0], h[1])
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
wait_editor() { for _ in $(seq 1 "${1:-30}"); do dismiss; has_text "Export and layer actions" && return 0; sleep 3; done; return 1; }

open_via_picker() {
  dismiss
  EXACT=1 tap_text "Projects" 3 || tap_xy 216 1471      # bottom nav / Projects card
  sleep 3; shot projects_screen
  tap_text "import" 2 || tap_xy 380 320                  # import icon (top, next to New project)
  sleep 2; shot import_menu
  tap_text "Nova package" 5 || tap_xy 410 420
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
tap_text "Export and layer actions" 3 || tap_xy 679 137; sleep 2; shot menu     # 3-dot menu
tap_text "Export video" 5 || tap_xy 342 515
sleep 4; shot export_screen
LAST=1 EXACT=1 tap_text "Export" 3 || tap_xy 555 1500    # Export button (sabse neeche wala)
sleep 6; shot export_started

# ---------- wait for output ----------
FOUND=""
for i in $(seq 1 "$MAX_POLLS"); do
  F=$(adb shell "ls -t $OUTDIR 2>/dev/null" | tr -d '\r' | grep -i '\.mp4$' | head -1)
  if [ $((i % 3)) -eq 0 ]; then
    dismiss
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
