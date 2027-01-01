# dismena

<img src="assets/icon/C.png" width="96" alt="dismena icon">

Disconnect a monitor from your Mac without unplugging the cable. One click in the menu bar and macOS stops seeing the display, another click brings it back with the same arrangement. It also arranges windows: with shortcuts, by dragging them to a screen edge, or automatically. No account, no analytics. The app only goes online to check for and download its own updates. The interface is available in English, German and Polish.

<img src="docs/panel.png" width="350" alt="dismena panel with a card for each monitor and window placement buttons">

## Features

- Disconnect and reconnect any display; the last active one is never turned off
- Brightness and volume of external monitors over DDC/CI, with software dimming below the monitor's minimum
- Brightness and volume keys control the monitor under the pointer
- Switch a monitor to a second computer and back, with your own shortcuts
- Resolution and refresh rate menu; an unconfirmed mode reverts after 15 seconds
- Blue light reduction per display
- Display arrangement restored after reconnecting. When you disconnect and reconnect a display in dismena, it also tries to restore window positions, if that option is on and the Accessibility permission is granted
- Place the front window with a shortcut or a panel button: halves, corners, thirds, maximize, center, next display
- Snap a dragged window to an edge or corner, with a preview; hold ⌥ to leave it where you drop it. On a desktop arranged automatically, dragging swaps windows instead
- Arrange up to 10 standard, resizable windows on a monitor's current desktop: equal, or two large and the rest smaller, on demand or automatically
- Drag the edge of a window dismena has placed and the windows next to it resize with it, horizontally and vertically

## Window shortcuts

| Move | Default shortcut |
| --- | --- |
| Left, right, top, bottom half | ⌃⌥ ← → ↑ ↓ |
| Corners | ⌃⌥ U I J K |
| Thirds | ⌃⌥ D F G |
| Two thirds | ⌃⌥ E R T |
| Maximize | ⌃⌥ ↩ |
| Maximum height | ⌃⌥⇧ ↑ |
| Larger, smaller | ⌃⌥ = and ⌃⌥ - |
| Center | ⌃⌥ C |
| Restore previous size and place | ⌃⌥ ⌫ |
| Next, previous display | ⌃⌥⌘ → ← |

Pressing ⌃⌥ ← or ⌃⌥ → again moves the window to the neighboring display. Every shortcut can be changed or turned off in Settings, where you will also find fourths, sixths and eighths. While Rectangle, Magnet, BetterSnapTool or Moom is running, dismena leaves window shortcuts and snapping to it.

macOS has its own tiling. When it is on, it takes over in the corners: the window fills a quarter without dismena's gap. Use ⌃⌥ U I J K to place it in a corner with the gap, or turn tiling off in System Settings > Desktop & Dock.

## Requirements

macOS 14 or later on Apple Silicon. Intel Macs are not supported. Brightness, volume and input switching need a monitor with DDC/CI, and some docks and adapters do not pass it through.

Accessibility permission is required since 0.9.1. dismena asks for it on first launch and uses it to place and restore windows, to notice that you are dragging one, and to handle the brightness and volume keys. In macOS 27 the screen is called System & App Protection Override. Without the permission the panel only lets you reconnect a disconnected display, switch the picture back to the Mac if its input is known, and open Settings. The monitor shortcuts work too.

dismena uses private macOS functions to disconnect displays and talk to monitors, so a macOS update can break them. Changes last for the current session: after a restart macOS sees all displays again.

## Download

A signed and notarized build: [dismena.gmerek.at](https://dismena.gmerek.at)

## Changes since 0.7.0

- 0.8.0: arrange up to 10 windows on a chosen monitor and desktop; drag a window onto another field to swap the two
- 0.9.0: place a single window with a shortcut, a panel button or by dragging it to an edge; adjustable gap between windows (6 points by default)
- 0.9.1: the Accessibility permission is the first step after launch
- 0.9.2: the panel fits again, its left edge was cut off in 0.9.0 and 0.9.1
- 0.9.3: a monitor left on the second computer can be switched back to the Mac before the permission is granted, if the Mac's input is known; turning off automatic updates also stops background checks
- 0.9.4: the app inside the disk image carries Apple's notarization ticket; without it, updating from within the app could stop
- 0.10.0: drag a window's edge and its neighbours adjust as you go (hold ⌥ to change only that one); automatic arranging settles within about half a second; choose the app's language in Settings

## Build

```bash
swift build -c release && swift test
build/make-app.sh
```

The app lands in `build/out/dismena.app` with an ad-hoc signature. Set `DISMENA_SIGN` to the name of your certificate to sign it properly; macOS ties the Accessibility permission to the signature.

If you distribute a fork, change the bundle identifier, the update feed and the team ID in `Sources/DismenaApp/Update.swift`, and the identifiers in `build/make-app.sh`. Otherwise your build will offer updates from dismena.gmerek.at.

Code comments are in Polish.

## Po polsku

dismena odłącza monitor od Maca bez wyciągania kabla, steruje jasnością i głośnością zewnętrznych ekranów i przełącza monitor na drugi komputer. Układa też okna: skrótem, przeciągnięciem do krawędzi albo automatycznie. Wymaga zgody Dostępność, o którą prosi przy pierwszym uruchomieniu. Działa z paska menu, bez konta i bez zbierania danych. Gotowa wersja do pobrania: [dismena.gmerek.at](https://dismena.gmerek.at).

## License

[MIT](LICENSE)
