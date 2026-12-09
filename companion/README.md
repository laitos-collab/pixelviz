# Companion for Visualiseur pixel

On macOS, use the [native menu-bar companion](macos/README.md).

## Windows

The BUSY Bar has no microphone and cannot see what your computer plays. This small script, for Windows 10/11, does it for the bar:

- it listens to the sound your speakers play (WASAPI loopback: no microphone, nothing recorded or saved);
- it cuts it into 18 frequency bands, about 30 times a second;
- it reads the title and artist Windows shows in its media overlay (Spotify, a browser, VLC, Deezer...);
- it serves them at `http://<this PC>:8765/stream`, which the app reads.

Nothing to install: it runs on the Windows PowerShell that comes with Windows.

```powershell
powershell -ExecutionPolicy Bypass -File busybar-audio.ps1
```

- **Emulator:** run `busy-emulator allow-local 8765` once, so the app may reach this PC.
- **Real BUSY Bar:** add `-Lan` (Windows asks once to let it through its firewall), then in the app's settings on the BUSY Bar set *PC companion address* to this PC's IP, e.g. `192.168.1.20:8765`.

Without the companion, the app plays its built-in demo groove.
