# dismena

<img src="assets/icon/C.png" width="96" alt="dismena icon">

Disconnect a monitor from your Mac without unplugging the cable. One click in the menu bar and macOS stops seeing the display, another click brings it back with the same arrangement. No account, no analytics. The app only goes online to check for its own updates. The interface is available in English, German and Polish.

<img src="docs/panel.png" width="350" alt="dismena panel with a card for each monitor">

## Features

- Disconnect and reconnect any display; the last active one is never turned off
- Brightness and volume of external monitors over DDC/CI, with software dimming below the monitor's minimum
- Brightness and volume keys control the monitor under the pointer
- Switch a monitor to a second computer and back, with your own shortcuts
- Resolution and refresh rate menu; an unconfirmed mode reverts after 15 seconds
- Blue light reduction per display
- Display arrangement and window positions restored after reconnecting

## Requirements

macOS 14 or later on Apple Silicon. Intel Macs are not supported. Brightness, volume and input switching need a monitor with DDC/CI, and some docks and adapters do not pass it through. Accessibility permission is optional: the media keys and window restoring use it.

dismena uses private macOS functions to disconnect displays and talk to monitors, so a macOS update can break them. Changes last for the current session: after a restart macOS sees all displays again.

## Download

A signed and notarized build: [dismena.gmerek.at](https://dismena.gmerek.at)

## Build

```bash
swift build -c release && swift test
build/make-app.sh
```

The app lands in `build/out/dismena.app` with an ad-hoc signature. Set `DISMENA_SIGN` to the name of your certificate to sign it properly; macOS ties the Accessibility permission to the signature.

If you distribute a fork, change the bundle identifier, the update feed and the team ID in `Sources/DismenaApp/Update.swift`. Otherwise your build will offer updates from dismena.gmerek.at.

Code comments are in Polish.

## Po polsku

dismena odłącza monitor od Maca bez wyciągania kabla, steruje jasnością i głośnością zewnętrznych ekranów i przełącza monitor na drugi komputer. Działa z paska menu, bez konta i bez zbierania danych. Gotowa wersja do pobrania: [dismena.gmerek.at](https://dismena.gmerek.at).

## License

[MIT](LICENSE)
