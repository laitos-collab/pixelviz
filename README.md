<!-- Made by BUSY Bar Emulator from catalog.json. Edit it freely: once you change it, it is yours and is not made again. -->

# Visualiseur pixel

Visualiseur pixel turns the BUSY Bar into a retro spectrum analyser. A small companion script on a Windows PC listens to what the PC plays and sends the sound levels and the track name; the bars dance in five styles: Retro LED, Solid, Mirror, Fire and Rainbow. Without the companion, a demo plays four made-up grooves in turn.

## Try it in 30 seconds

No setup needed: without the PC companion, the app plays a demo of four grooves in turn (24 s each), with their name and tempo.
1. Open the app and watch the bars dance; the back screen names the groove and its BPM.
2. **Turn the wheel** to change the style (retro, solid, mirror, fire, rainbow).
3. **Start** switches between the demo and the PC. For real music, run `companion/busybar-audio.ps1` on a Windows PC on the same network (it serves the sound levels and the track name).

<img src="screenshots/front-2@8x.png" width="576" alt="Visualiseur pixel, the front display">
<img src="screenshots/front-3@8x.png" width="576" alt="Visualiseur pixel, the front display">
<img src="screenshots/front-4@8x.png" width="576" alt="Visualiseur pixel, the front display">
<img src="screenshots/front-5@8x.png" width="576" alt="Visualiseur pixel, the front display">
<img src="screenshots/front-6@8x.png" width="576" alt="Visualiseur pixel, the front display">
<img src="screenshots/front-7@8x.png" width="576" alt="Visualiseur pixel, the front display">
<img src="screenshots/front-8@8x.png" width="576" alt="Visualiseur pixel, the front display">
<img src="screenshots/back-4@8x.png" width="480" alt="Visualiseur pixel, the back display">

## How to use

- **Start**: Switches between the PC and the demo
- **Wheel turn**: Changes the style
- **Wheel press**: Shows the track name again
- **Back**: Quits

For live music, run companion/busybar-audio.ps1 on a Windows PC on the same network (PowerShell, nothing to install) and put its address in the app's settings.

## Settings

Change them in the BUSY Bar's local web interface.

- **PC companion address (IP:port)**: Default: 127.0.0.1:8765.
- **Style at start**: Default: Retro LED.

## Build and install

```sh
npm ci
npm run build         # dist/io.github.laitos-collab.pixelviz.tgz
npm run app:install   # on a BUSY Bar connected over USB
```

Or open the folder in BUSY Bar Emulator and press Refresh.

## License

MIT: see [LICENSE](LICENSE).

Made for [BUSY Bar](https://busy.app).
