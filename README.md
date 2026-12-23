<p align="center"><img src="Resources/AppIcon.png" width="128" alt="DynamicMac icon"></p>

# DynamicMac

A Dynamic Island for the Mac notch, written in Swift. On Macs without a notch it sits at the top of the screen instead.

For people who don't want to pay for [Canopy](https://getcanopy.pro/) :)

*Not affiliated with Canopy.*

- **Now Playing:** whatever Control Center shows, from Music and Spotify to videos in Safari, Chrome, Arc or Firefox: cover art, play/pause/skip and a draggable progress bar, with bars colored from the cover
- **Lyrics (off by default):** the line being sung, in place of the artist in the open island, timed to the song. Turning it on sends the song's title, artist, album and length to [LRCLIB](https://lrclib.net), a free lyrics database, once per song and only while the island is open and the song plays. Ads and live streams are never looked up
- **Swipe to skip:** a two-finger sideways swipe on the trackpad over the open music row goes to the next or previous track
- **Haptics:** a light trackpad tap on play, pause, skip, when the timer ends and when the island opens. Both this and swipe to skip can be turned off
- **Keyboard shortcuts:** open or close the island, play or pause, skip, and start or pause a timer from any app. None are set at first; pick your own in Settings or use the suggested set. They need no permission, and macOS reports only those exact keys
- **Timer:** presets from 1 to 60 minutes, with the countdown beside the notch
- **Focus timer:** Pomodoro rounds with breaks, a longer break after every fourth round, and today's total. Breaks start by themselves, and the next round waits for you
- **Clipboard history (off by default):** the last 10 texts you copied, one click to copy again. They stay in memory until you quit and are never saved or sent. Copies that apps mark as private are skipped, which most password managers do, but a password copied from an ordinary app or web page is not. Newer macOS versions ask before apps may read the clipboard
- **Downloads (off by default):** a ring beside the notch and the file's name in the open island, for browsers that report their progress to macOS and save to the Downloads folder
- **Battery:** percentage, plus an alert when you connect or disconnect the charger
- **Calendar:** your next event with its time and a Join button for Zoom, Meet, Teams and FaceTime links, plus "in 5m" beside the notch shortly before it starts
- **AirDrop:** drag files onto the notch and drop them to open the AirDrop picker
- **Shelf:** drop files on the notch to keep them there, then drag them out later, one by one or all at once. It only remembers where the files are, so the originals stay put, dragging out makes a copy, and quitting empties it
- **Microphone and camera:** an orange microphone or green camera beside the notch while an app uses one, with the icon of the app that has the microphone. macOS doesn't tell apps who is using the camera. DynamicMac only asks whether they are on and never opens either one, so it needs no permission
- **Volume and brightness (off by default):** a bar in the notch instead of the macOS pop-up, with an icon for what is playing the sound: AirPods, AirPods Max, Beats, earbuds, headphones, HomePod or the speakers. This needs Accessibility access to take over those keys. DynamicMac asks macOS only for that kind of key event, so it never sees what you type. Without the access, volume still shows, next to macOS's own pop-up. Brightness uses a private macOS call, so an update could break it
- **Weather (off by default):** the sky and temperature next to the date in the open island, with the day's high and low on hover. When you turn it on, macOS asks for location access; DynamicMac rounds your location to about 10 km (one decimal of latitude and longitude) and sends only that to [Open-Meteo](https://open-meteo.com/), a free service with no account, about every 30 minutes while the Mac is awake. Nothing else is sent and the location is never saved
- **AirPods and headphones:** when Bluetooth headphones connect and become the sound output, the notch shows their icon, name and battery (each bud and the case for AirPods) for a few seconds, and "Disconnected" when they go. No Bluetooth permission needed
- **Claude Code:** while Claude Code works, the elapsed time beside the notch, plus the project, the tool it is running and a live token count in the open island. A hand shows when it needs your OK, and a check when it is done
- **Lock screen (off by default):** the player, weather, battery and headphones on the lock screen. With full-screen album art on, the cover fills the screen with a glass-style clock, and the lyrics light up word by word (most songs only have timings per line, so the words in between are estimated). With lyrics off, the cover fills the whole screen, and is see-through around the login area. The password field always shows, and typing always goes to macOS. This uses private macOS calls, so an update could break it
- **Equalizer (off by default):** five bands for each app, or one setting for all the others, with presets such as Bass Boost, Vocal and Night. Headphones can have their own settings. macOS asks for System Audio Recording, which it needs to change an app's sound; nothing is recorded or sent. Needs macOS 14.2
- **Update check:** about once a day DynamicMac asks GitHub for the latest version. A new one shows in the notch for a few seconds, once, and stays in the menu and Settings. The request says nothing about you, though GitHub sees your IP address, as with any web request. Nothing is downloaded or installed by itself, and you can turn it off
- **Black or Liquid Glass:** the island can be black or Liquid Glass, open or closed. A slider runs from frosted, through clear glass, to see-through, where the screen behind stays readable with only a light tint. With nothing to show, the island stays hidden behind the notch

Focus modes are not shown: macOS gives other apps no public way to tell which Focus is on.

Macs without a notch have not been tested on real setups yet. Reports are welcome.

## Install

Needs macOS 14 or later, on Apple silicon or Intel (Intel has only been tried under Rosetta). Paste this into Terminal, now and whenever you want to update:

    curl -fsSL https://raw.githubusercontent.com/gaelp1986/DynamicMac/main/install.sh | bash

It downloads the [latest release](https://github.com/gaelp1986/DynamicMac/releases/latest), checks that it was signed with DynamicMac's certificate, puts it in Applications and opens it. [The script](install.sh) is short, so have a look first if you like.

**Without Terminal:** download `DynamicMac.zip` from the [latest release](https://github.com/gaelp1986/DynamicMac/releases/latest), unzip it and move DynamicMac to Applications. macOS will block it the first time:

1. Open DynamicMac and click **Done** in the warning.
2. Go to System Settings > Privacy & Security, scroll down and click **Open Anyway**.
3. Confirm. On macOS 14 you can instead right-click the app and choose **Open**.

**Why the warning?** Apple only checks ("notarizes") apps from developers who pay $99 a year, and DynamicMac is free. It is signed with its own certificate instead, so Apple has not checked it, and the install command skips that check too. If you would rather not trust a download, build it yourself.

To uninstall, turn off **Claude Code activity** and **Launch at Login** in Settings if you use them, quit DynamicMac and move it to the Trash.

## Build and run

Needs Apple's command line tools (`xcode-select --install`). Xcode is not required.

    ./build.sh --run

For everyday use, run `./build.sh --install` instead. It copies the app to `/Applications`, where macOS stops other apps from changing what is inside it.

Hover over the notch to open it. The notch icon in the menu bar has Settings (⌘,) and Quit. In Settings you can:

- show or hide music and videos, the calendar, the timer, the battery, Claude Code, AirDrop, the shelf and the headphones popup
- turn on lyrics and weather (both off at first, since they ask a web service) and pick Celsius or Fahrenheit
- pick a black or Liquid Glass island, and set how clear the glass is
- show the player on the lock screen, with or without full-screen album art
- turn on the equalizer and tune each app, or pick a preset
- show volume and brightness in the notch
- turn the microphone and camera indicator, downloads and clipboard history on or off
- set how long focus rounds and breaks last
- set keyboard shortcuts
- turn haptics and swipe to skip on or off
- pick the display: the one with the notch, or the one with the menu bar
- check for updates, or turn the daily check off
- turn on Launch at Login, and add or remove the Claude Code hook

Changes apply at once. Hiding a part also stops the work behind it: with Music off the Now Playing helper isn't running, with Calendar off nothing is read, and with Claude Code off its sessions aren't followed. The only permission asked for at first launch is calendar access; if you decline, the island links to the right pane in System Settings. Location access is asked for only if you turn on weather, System Audio Recording only if you use the equalizer, and Accessibility only if you show volume and brightness.

### How Now Playing works

Since macOS 15.4, apps can no longer read what's playing from the private MediaRemote framework, but Apple's own `/usr/bin/perl` still can. So DynamicMac starts one `perl` process that loads a small library from the app (`Helper/NowPlaying.m`). It tells DynamicMac about each change as a line of JSON and takes play, pause, skip and seek commands back. It sleeps between changes, uses no CPU while idle and about 15 MB of memory, and quits with DynamicMac. The idea comes from [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter). If a macOS update closes this gap, the island says Now Playing is unavailable.

### How Claude Code activity works

Turn it on with **Claude Code activity** in Settings (the **Claude Code** switch under Island only shows or hides the row). That adds a hook to `~/.claude/settings.json` (a backup is saved next to it as `settings.json.dynamicmac-backup`), and turning it off takes the hook out again. On each Claude Code event the hook writes a few lines to `~/Library/Application Support/DynamicMac/claude/` and pings DynamicMac. It takes about 10 ms. While a session works, DynamicMac watches its transcript to count tokens, and it does nothing at all between events. Nothing leaves your Mac.

## Code

Everything is in `Sources/DynamicMac`:

- `IslandController.swift`: window position, hover, click-through
- `IslandModel.swift`: what is showing (following the settings), sizes and animations
- `IslandView.swift`: all the UI, including the black or glass background. Glass is drawn only while the island shows something
- `DropViews.swift`: the AirDrop and shelf drop zones
- `ShelfService.swift`, `ShelfViews.swift`: the shelf
- `LevelService.swift`, `LevelViews.swift`: volume and brightness, and the keys for them
- `CaptureService.swift`, `CaptureViews.swift`: the microphone and camera indicator
- `ClipboardService.swift`: the clipboard history. macOS has no notification for copies, so it reads a counter once a second, and not while the displays sleep
- `DownloadService.swift`: download progress, from the reports browsers give macOS
- `UpdateService.swift`: the daily update check
- `SoundOutput.swift`: tells headphones, earbuds and speakers apart
- `Cover.swift`: cover art and its colors
- `LyricsService.swift`, `LRC.swift` and `LyricsView.swift`: synced lyrics. The service asks LRCLIB over https with no cookies or cache, caps the answer's size and keeps results in memory; it sets one timer for the next line and stops while the island is closed
- `SwipeToSkip.swift`: tells sideways trackpad swipes from scrolling, one skip per swipe
- `Shortcuts.swift`: the keyboard shortcuts, registered with macOS so there is no key listening
- `Haptics.swift`: the trackpad taps, if turned on
- `CalendarViews.swift`: the calendar row and its closed "in 5m" state
- `WeatherService.swift`, `WeatherViews.swift`: the opt-in weather: one rough location fix and one Open-Meteo request every 30 minutes, on a timer with minutes of slack, skipped while the Mac or its displays sleep
- `AudioDeviceService.swift`, `AudioDeviceViews.swift`: the headphones popup. CoreAudio says when the output changes, and battery levels come from the same power-source list as the Mac's battery, so neither needs a permission
- `MusicService`, `CountdownService`, `BatteryService`, `CalendarService`, `AudioDeviceService`: data sources. Apart from the clipboard history, nothing polls: they wait for system notifications, and the calendar sets one timer for the next start or end
- `DropService.swift`: spots file drags near the notch and hands dropped files to AirDrop or the shelf
- `ClaudeService.swift`, `ClaudeViews.swift` and `Helper/claude-hook.sh`: the Claude Code activity
- `NowPlayingHelper.swift` and `Helper/NowPlaying.m`: the Now Playing helper
- `LockScreenController.swift`, `LockScreenViews.swift`: the lock screen. The windows exist only while the screen is locked and lit
- `EqualizerService.swift` and `Sources/EQCore`: the equalizer. CoreAudio taps an app, mutes it and plays the filtered sound instead. The filter is in C because it runs on the audio thread. Nothing runs while no tuned app is playing
- `Preferences.swift`: every setting, saved in UserDefaults
- `SettingsWindow.swift` and `SettingsView.swift`: the settings window, made when opened and freed when closed
- `Helper/make-icon.swift`: draws the app icon (`swift Helper/make-icon.swift` writes `Resources/AppIcon.icns`)

## Contributing

Issues and pull requests are welcome. To work on the UI with sample content, quit the running copy first:

    DYNAMICMAC_DEMO=expanded build/DynamicMac.app/Contents/MacOS/DynamicMac   # or =compact, =drop, =lyrics, =airpods

SwiftUI's `@State` needs a plugin that the command line tools may lack, so shared state lives in the services to keep the project building without Xcode.

### Releases

`./release.sh` packages `build/release/DynamicMac.zip` for both kinds of Mac, signed with the release certificate, which only the maintainer has. It doesn't publish anything. Raise the version in `Info.plist` first.

## License

[MIT](LICENSE)
