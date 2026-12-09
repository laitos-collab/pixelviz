# PixelViz Companion for macOS

A native menu-bar companion for Visualiseur pixel. It uses system audio (not the microphone) and streams the same 18 frequency bands as the Windows companion. No firmware update, USB connection, Node.js, or virtual audio driver is needed to use the companion once PixelViz is installed on the BUSY Bar.

## Connect

1. Open **PixelViz Companion** on macOS 13 Ventura or later. Look for the waveform in the menu bar.
2. Choose **Start Test Pattern**. This starts the LAN stream without asking for recording permission or playing sound.
3. Copy your Mac's IPv4 address and port from the same menu, e.g. `192.168.1.20:8765`. Set it as **PC companion address (IP:port)** in the PixelViz app settings in your BUSY Bar's web interface. Put the Bar and Mac on the same local network, restart PixelViz on the Bar to apply settings, and use **Start** on the Bar if necessary to select its companion mode.
4. Once the test bars move, stop the test and choose **Start System Audio**. If macOS asks, give PixelViz Companion recording access in **System Settings → Privacy & Security → Screen & System Audio Recording** (called **Screen Recording** on older versions). Quit and reopen the app after granting access if macOS asks, then play audio on your Mac.
5. Choose **Stop** when you no longer want to capture and serve spectrum levels.

If macOS asks about local network or incoming connection access, allow it for the companion. If the Bar cannot connect, check the address, macOS firewall and whether the Wi-Fi network isolates clients. For the BUSY Bar Emulator, use `127.0.0.1:8765` and run `busy-emulator allow-local 8765`.

The Bar receives spectrum levels only, never PCM samples, microphone audio, or screen frames. The current Mac companion doesn't look up song titles or artists. The stream is unauthenticated to match PixelViz, so use it on a trusted local network and don't forward port 8765 to the internet. Capture is off on launch.

## Build and test

With Apple's Command Line Tools installed, run these from this directory:

```sh
./test.sh
./build.sh
open "build/PixelViz Companion.app"
```

The build produces a universal, locally ad-hoc-signed app. There are no third-party dependencies. Move the app to Applications before granting permissions if you want to keep using it. A downloaded ad-hoc-signed copy may be blocked by Gatekeeper. If so, you can build the app locally from this source.

For a quick protocol smoke test, start the test pattern then run:

```sh
curl --no-buffer 'http://127.0.0.1:8765/stream?s=3'
```

The request should exit successfully after roughly three seconds, with no curl timeout. At full speed it carries about 90 spectrum frames. Expect `L` lines with 18 characters in `A`–`Q`, plus an occasional `T` metadata line. Use System Audio with music, then pause it and confirm the bars return to silence.

Run `./test.sh --network` with port 8765 free to check the real loopback listener and stream completion.
