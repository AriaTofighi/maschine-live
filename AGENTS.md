# Agent Instructions

## Post-Change Rebuild, Reinstall, and Relaunch

After completing a significant set of changes to the host app (`mac/`), `vendor/MK3Kit`, or the Live Remote Script (`live/MK3Live`), rebuild, reinstall, and relaunch `MK3Live.app`:

```sh
./scripts/build-app.sh
python3 scripts/install.py install --library "$HOME/Music/Ableton/User Library"
osascript -e 'tell application id "local.maschinelive.host" to quit' 2>/dev/null || true
open "$HOME/Applications/MK3Live.app"
```

If changes also affect `live/MK3Live`, remind the user to restart Ableton Live so it reloads the updated Remote Script.
