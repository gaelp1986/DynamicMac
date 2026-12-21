# DynamicMac

A Dynamic Island for the Mac notch, written in Swift. On Macs without a notch it sits at the top of the screen instead.

For people who don't want to pay for [Canopy](https://getcanopy.pro/) :)

*Not affiliated with Canopy.*

- **Now Playing:** whatever Control Center shows, from Music and Spotify to videos in Safari, Chrome, Arc or Firefox: cover art, play/pause/skip and a draggable progress bar, with bars colored from the cover
- **Lyrics (off by default):** the line being sung, in place of the artist in the open island, timed to the song. Turning it on sends the song's title, artist, album and length to [LRCLIB](https://lrclib.net), a free lyrics database, once per song and only while the island is open and the song plays. Ads and live streams are never looked up
- **Swipe to skip:** a two-finger sideways swipe on the trackpad over the open music row goes to the next or previous track
- **Haptics:** a light trackpad tap on play, pause, skip, when the timer ends and when the island opens. Both this and swipe to skip can be turned off
- **Timer:** presets from 1 to 60 minutes, with the countdown beside the notch
- **Battery:** percentage, plus an alert when you connect or disconnect the charger
- **Calendar:** your next event with its time and a Join button for Zoom, Meet, Teams and FaceTime links, plus "in 5m" beside the notch shortly before it starts
- **AirDrop:** drag files onto the notch and drop them to open the AirDrop picker
- **Claude Code:** while Claude Code works, the elapsed time beside the notch, plus the project, the tool it is running and a live token count in the open island. A hand shows when it needs your OK, and a check when it is done

Macs without a notch have not been tested on real setups yet. Reports are welcome.

## Build and run

Needs macOS 14 or later and Apple's command line tools (`xcode-select --install`). Xcode is not required.

    ./build.sh --run

For everyday use, run `./build.sh --install` instead. It copies the app to `/Applications`, where macOS stops other apps from changing what is inside it.

Hover over the notch to open it. Quit and Launch at Login are in the capsule icon in the menu bar. The only permission is calendar access, asked for at first launch; if you decline, the island links to the right pane in System Settings.

### How Now Playing works

Since macOS 15.4, apps can no longer read what's playing from the private MediaRemote framework, but Apple's own `/usr/bin/perl` still can. So DynamicMac starts one `perl` process that loads a small library from the app (`Helper/NowPlaying.m`). It tells DynamicMac about each change as a line of JSON and takes play, pause, skip and seek commands back. It sleeps between changes, uses no CPU while idle and about 15 MB of memory, and quits with DynamicMac. The idea comes from [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter). If a macOS update closes this gap, the island says Now Playing is unavailable.

### How Claude Code activity works

Turn it on with **Show Claude Code Activity** in the menu bar icon. That adds a hook to `~/.claude/settings.json` (a backup is saved next to it as `settings.json.dynamicmac-backup`), and turning it off takes the hook out again. On each Claude Code event the hook writes a few lines to `~/Library/Application Support/DynamicMac/claude/` and pings DynamicMac. It takes about 10 ms. While a session works, DynamicMac watches its transcript to count tokens, and it does nothing at all between events. Nothing leaves your Mac.

## Code

Everything is in `Sources/DynamicMac`:

- `IslandController.swift`: window position, hover, click-through
- `IslandModel.swift`: what is showing, sizes and animations
- `IslandView.swift`: all the UI
- `DropViews.swift`: the AirDrop drop zone
- `Cover.swift`: cover art and its colors
- `LyricsService.swift`, `LRC.swift` and `LyricsView.swift`: synced lyrics. The service asks LRCLIB over https with no cookies or cache, caps the answer's size and keeps results in memory; it sets one timer for the next line and stops while the island is closed
- `SwipeToSkip.swift`: tells sideways trackpad swipes from scrolling, one skip per swipe
- `Haptics.swift`: the trackpad taps, if turned on
- `CalendarViews.swift`: the calendar row and its closed "in 5m" state
- `MusicService`, `CountdownService`, `BatteryService`, `CalendarService`: data sources. None of them poll: they wait for system notifications, and the calendar sets one timer for the next start or end
- `DropService.swift`: spots file drags near the notch and hands dropped files to AirDrop
- `ClaudeService.swift`, `ClaudeViews.swift` and `Helper/claude-hook.sh`: the Claude Code activity
- `NowPlayingHelper.swift` and `Helper/NowPlaying.m`: the Now Playing helper

## Contributing

Issues and pull requests are welcome. To work on the UI with sample content, quit the running copy first:

    DYNAMICMAC_DEMO=expanded build/DynamicMac.app/Contents/MacOS/DynamicMac   # or =compact, =drop, =lyrics

SwiftUI's `@State` needs a plugin that the command line tools may lack, so shared state lives in the services to keep the project building without Xcode.

## License

[MIT](LICENSE)
