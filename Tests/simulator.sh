#!/bin/bash
# Runs SnoopEdit's self-test in an iPhone simulator and collects results and screenshots in ./report.
set -u
APP=build/Build/Products/Release-iphonesimulator/SnoopEdit.app
ID=com.snoopytools.snoopedit
mkdir -p report
DEV=$(xcrun simctl list devices available | grep -E "iPhone 1[5-7] Pro Max" | head -1 | grep -oE "[0-9A-F-]{36}")
echo "simulator $DEV"; xcrun simctl list devices | grep -B30 "$DEV" | grep -- "-- iOS" | tail -1
xcrun simctl boot "$DEV"; xcrun simctl bootstatus "$DEV" -b >/dev/null
xcrun simctl install "$DEV" "$APP"
DOCS="$(xcrun simctl get_app_container "$DEV" $ID data)/Documents"
xcrun simctl launch "$DEV" $ID --selftest
for i in $(seq 1 1500); do
  grep -q "^DONE" "$DOCS/selftest.txt" 2>/dev/null && break
  if [ $((i % 20)) = 0 ]; then tail -1 "$DOCS/selftest.txt" 2>/dev/null; pgrep -f "SnoopEdit.app/SnoopEdit" >/dev/null || { echo "APP CRASHED"; break; }; fi
  sleep 1
done
for i in $(seq 1 400); do
  if [ -f "$DOCS/shot.txt" ]; then
    n=$(cat "$DOCS/shot.txt"); [ "$n" = end ] && break
    xcrun simctl io "$DEV" screenshot --type=jpeg "report/$n.jpg" >/dev/null 2>&1
    rm "$DOCS/shot.txt"
  fi
  sleep 0.5
done
cp "$DOCS"/selftest.txt "$DOCS"/contact.jpg "$DOCS"/export-h264.mp4 report/ 2>/dev/null
cp ~/Library/Logs/DiagnosticReports/SnoopEdit* report/ 2>/dev/null
cat "$DOCS/selftest.txt"
grep -q "^DONE 0 failures" "$DOCS/selftest.txt"
