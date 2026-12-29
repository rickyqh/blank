#!/bin/zsh
# Double-click this to build Blank and put it in your Applications folder (the one in your home folder).
# While its window stays open, it builds again each time a file in Sources or Resources changes. Close the window to stop.
cd "$(dirname "$0")" || exit 1
mkdir -p build
app="$HOME/Applications/Blank.app"
echo $$ > build/running
# The ad rules are big, so they come packed.
[[ -f Resources/ads.json ]] || unzip -oq Resources/rules.zip -d Resources || exit 1

make_app() {
  echo "Building Blank. The first time takes a few minutes."
  { date; sw_vers; xcodebuild -version; swift --version; } > build/log.txt 2>&1
  if ! swift build -c release >> build/log.txt 2>&1; then
    echo failed > build/status
    echo; grep -E "error" build/log.txt | head -20
    echo; echo "That didn't build yet. Leave this window open: Claude can read the log and fix it."
    return
  fi
  rm -rf build/Blank.app
  mkdir -p build/Blank.app/Contents/{MacOS,Resources}
  cp "$(swift build -c release --show-bin-path)/Blank" build/Blank.app/Contents/MacOS/Blank
  cp Resources/Info.plist build/Blank.app/Contents/
  cp Resources/*.json Resources/*.js Resources/icon.icns build/Blank.app/Contents/Resources/
  codesign --force --sign - build/Blank.app >> build/log.txt 2>&1
  echo "Built. Checking that it works."
  build/Blank.app/Contents/MacOS/Blank --check > build/check.txt 2>&1
  grep CHECK build/check.txt
  pkill -x Blank; sleep 1
  mkdir -p "$HOME/Applications"
  rm -rf "$app"
  ditto build/Blank.app "$app"
  # With two copies around, macOS may open links in the wrong one.
  rm -rf build/Blank.app
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
  open --stdout "$PWD/build/app.txt" --stderr "$PWD/build/app.txt" "$app"
  echo done > build/status
  echo; echo "Blank is in your Applications folder and open now."
}
mark() { find Package.swift Sources Resources -type f -exec stat -f '%m %z %N' {} + | sort | shasum; }

last=""
while true; do
  now="$(mark)"
  if [[ "$now" != "$last" ]]; then
    sleep 1; last="$(mark)"
    make_app
    echo "Watching for changes. Close this window to stop."
  fi
  sleep 2
done
