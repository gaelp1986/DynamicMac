# DynamicMac

A Dynamic Island for the Mac notch, written in Swift. On Macs without a notch it sits at the top of the screen instead.

For people who don't want to pay for [Canopy](https://getcanopy.pro/) :)

*Not affiliated with Canopy.*

- **Music:** cover art, play/pause/skip and a draggable progress bar for Apple Music and Spotify, with bars colored from the cover
- **Timer:** presets from 1 to 60 minutes, with the countdown beside the notch
- **Battery:** percentage, plus an alert when you connect or disconnect the charger
- **Calendar:** your next event with its time and a Join button for Zoom, Meet, Teams and FaceTime links, plus "in 5m" beside the notch shortly before it starts
- **AirDrop:** drag files onto the notch and drop them to open the AirDrop picker

Spotify support and Macs without a notch have not been tested on real setups yet. Reports are welcome.

## Build and run

Needs macOS 14 or later and Apple's command line tools (`xcode-select --install`). Xcode is not required.

    ./build.sh --run

Hover over the notch to open it. Quit and Launch at Login are in the capsule icon in the menu bar. The first time a player is open, macOS asks whether DynamicMac may control it; music needs that permission. Calendar access is asked for at first launch; if you decline, the island links to the right pane in System Settings.

## Code

Everything is in `Sources/DynamicMac`:

- `IslandController.swift`: window position, hover, click-through
- `IslandModel.swift`: what is showing, sizes and animations
- `IslandView.swift`: all the UI
- `DropViews.swift`: the AirDrop drop zone
- `Cover.swift`: cover art and its colors
- `CalendarViews.swift`: the calendar row and its closed "in 5m" state
- `MusicService`, `CountdownService`, `BatteryService`, `CalendarService`: data sources. None of them poll: they wait for system notifications, and the calendar sets one timer for the next start or end
- `DropService.swift`: spots file drags near the notch and hands dropped files to AirDrop

## Contributing

Issues and pull requests are welcome. To work on the UI with sample content, quit the running copy first:

    DYNAMICMAC_DEMO=expanded build/DynamicMac.app/Contents/MacOS/DynamicMac   # or =compact, =drop

SwiftUI's `@State` needs a plugin that the command line tools may lack, so shared state lives in the services to keep the project building without Xcode.

## License

[MIT](LICENSE)
