# Visualiseur pixel - companion for the PC (Windows 10/11, Windows PowerShell 5.1, nothing to install).
#
# It listens to what the PC plays (the default speakers, "loopback": no microphone),
# cuts the sound into 18 frequency bands and reads the title of the track that plays
# (Spotify, YouTube in a browser, Deezer, VLC... anything Windows shows in its media overlay).
# The BUSY Bar app reads it all from http://<this PC>:8765/stream.
#
# Run:   powershell -ExecutionPolicy Bypass -File busybar-audio.ps1
# For a real BUSY Bar on the network, add -Lan (Windows asks once to let it through the firewall).
# Stop:  Ctrl+C

param(
  [int]$Port = 8765,
  [switch]$Lan
)

$ErrorActionPreference = "Stop"

$source = @"
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace BusyViz {

  [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
  class MMDeviceEnumeratorCo {}

  [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
    [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
  }

  [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDevice {
    [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
  }

  [ComImport, Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAudioClient {
    [PreserveSig] int Initialize(int shareMode, int streamFlags, long bufferDuration, long periodicity, IntPtr format, IntPtr sessionGuid);
    [PreserveSig] int GetBufferSize(out uint size);
    [PreserveSig] int GetStreamLatency(out long latency);
    [PreserveSig] int GetCurrentPadding(out uint padding);
    [PreserveSig] int IsFormatSupported(int shareMode, IntPtr format, out IntPtr closest);
    [PreserveSig] int GetMixFormat(out IntPtr format);
    [PreserveSig] int GetDevicePeriod(out long def, out long min);
    [PreserveSig] int Start();
    [PreserveSig] int Stop();
    [PreserveSig] int Reset();
    [PreserveSig] int SetEventHandle(IntPtr handle);
    [PreserveSig] int GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
  }

  [ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAudioCaptureClient {
    [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, out ulong devicePosition, out ulong qpcPosition);
    [PreserveSig] int ReleaseBuffer(uint frames);
    [PreserveSig] int GetNextPacketSize(out uint frames);
  }

  public static class Companion {
    public const int Bands = 18;
    const int N = 2048;

    static readonly float[] ring = new float[N];
    static int ringPos = 0;
    static readonly object ringLock = new object();
    static int sampleRate = 48000;
    static long lastAudioTicks = 0;

    static readonly int[] levels = new int[Bands];
    static double reference = -30;
    static string track = "";
    static int trackVersion = 0;

    public static volatile bool Running = true;
    public static string Status = "starting";

    public static void SetTrack(string title, string artist, string state) {
      string line = Clean(title) + "\t" + Clean(artist) + "\t" + Clean(state);
      lock (ringLock) {
        if (line != track) { track = line; trackVersion++; }
      }
    }

    static string Clean(string s) {
      if (s == null) return "";
      s = s.Replace("\t", " ").Replace("\r", " ").Replace("\n", " ");
      return s.Length > 80 ? s.Substring(0, 80) : s;
    }

    // ---------- Capture (WASAPI loopback) ----------

    public static void StartCapture() {
      Thread t = new Thread(CaptureLoop);
      t.IsBackground = true;
      t.Start();
    }

    static void CaptureLoop() {
      while (Running) {
        try { CaptureOnce(); }
        catch (Exception e) { Status = "audio: " + e.Message; }
        Thread.Sleep(2000); // the speakers changed or vanished: start again
      }
    }

    static void Check(int hr, string what) {
      if (hr != 0) throw new Exception(what + " failed (0x" + hr.ToString("X8") + ")");
    }

    static void CaptureOnce() {
      IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCo();
      IMMDevice dev;
      Check(en.GetDefaultAudioEndpoint(0 /* render */, 1 /* multimedia */, out dev), "GetDefaultAudioEndpoint");
      Guid iidClient = typeof(IAudioClient).GUID;
      object o;
      Check(dev.Activate(ref iidClient, 23 /* CLSCTX_ALL */, IntPtr.Zero, out o), "Activate");
      IAudioClient client = (IAudioClient)o;
      IntPtr fmt;
      Check(client.GetMixFormat(out fmt), "GetMixFormat");
      int channels = Marshal.ReadInt16(fmt, 2);
      sampleRate = Marshal.ReadInt32(fmt, 4);
      int bits = Marshal.ReadInt16(fmt, 14);
      Check(client.Initialize(0 /* shared */, 0x00020000 /* loopback */, 10000000, 0, fmt, IntPtr.Zero), "Initialize");
      Guid iidCapture = typeof(IAudioCaptureClient).GUID;
      object c;
      Check(client.GetService(ref iidCapture, out c), "GetService");
      IAudioCaptureClient capture = (IAudioCaptureClient)c;
      Check(client.Start(), "Start");
      Status = "audio: " + sampleRate + " Hz, " + channels + " ch, " + bits + " bit";

      int bytesPerFrame = channels * bits / 8;
      byte[] buffer = new byte[0];
      try {
        while (Running) {
          uint packet;
          Check(capture.GetNextPacketSize(out packet), "GetNextPacketSize");
          if (packet == 0) { Thread.Sleep(8); continue; }
          IntPtr data; uint frames; uint flags; ulong p1; ulong p2;
          Check(capture.GetBuffer(out data, out frames, out flags, out p1, out p2), "GetBuffer");
          int size = (int)frames * bytesPerFrame;
          if (buffer.Length < size) buffer = new byte[size];
          bool silent = (flags & 2) != 0;
          if (!silent) Marshal.Copy(data, buffer, 0, size);
          capture.ReleaseBuffer(frames);
          lock (ringLock) {
            for (int f = 0; f < frames; f++) {
              float sum = 0;
              if (!silent) {
                for (int ch = 0; ch < channels; ch++) {
                  int at = f * bytesPerFrame + ch * bits / 8;
                  sum += bits == 32 ? BitConverter.ToSingle(buffer, at) : BitConverter.ToInt16(buffer, at) / 32768f;
                }
              }
              ring[ringPos] = sum / channels;
              ringPos = (ringPos + 1) % N;
            }
            lastAudioTicks = DateTime.UtcNow.Ticks;
          }
        }
      } finally {
        client.Stop();
        Marshal.FreeCoTaskMem(fmt);
      }
    }

    // ---------- Spectrum ----------

    static void Analyse() {
      double[] re = new double[N];
      double[] im = new double[N];
      bool fresh;
      lock (ringLock) {
        fresh = DateTime.UtcNow.Ticks - lastAudioTicks < 2000000; // 200 ms
        for (int i = 0; i < N; i++) {
          double w = 0.5 - 0.5 * Math.Cos(2 * Math.PI * i / (N - 1));
          re[i] = fresh ? ring[(ringPos + i) % N] * w : 0;
        }
      }
      Fft(re, im);

      double[] db = new double[Bands];
      double loudest = -120;
      for (int b = 0; b < Bands; b++) {
        double f0 = 40 * Math.Pow(16000.0 / 40, (double)b / Bands);
        double f1 = 40 * Math.Pow(16000.0 / 40, (double)(b + 1) / Bands);
        int k0 = Math.Max(1, (int)(f0 * N / sampleRate));
        int k1 = Math.Max(k0 + 1, (int)(f1 * N / sampleRate));
        double sum = 0;
        for (int k = k0; k < k1 && k < N / 2; k++) sum += re[k] * re[k] + im[k] * im[k];
        double power = sum / (k1 - k0);
        double centre = Math.Sqrt(f0 * f1);
        // Music has less energy up high: +3 dB per octave above 1 kHz keeps the right side alive.
        db[b] = 10 * Math.Log10(power + 1e-12) + 3 * Math.Log(centre / 1000, 2);
        if (db[b] > loudest) loudest = db[b];
      }

      // Slow automatic gain: the loudest band of the last seconds reaches the top.
      reference = Math.Max(loudest, reference - 0.15);
      if (reference < -40) reference = -40;
      const double range = 42;
      lock (levels) {
        for (int b = 0; b < Bands; b++) {
          double v = (db[b] - (reference - range)) / range * 16;
          levels[b] = fresh ? Math.Max(0, Math.Min(16, (int)Math.Round(v))) : 0;
        }
      }
    }

    static void Fft(double[] re, double[] im) {
      int n = re.Length;
      for (int i = 1, j = 0; i < n; i++) {
        int bit = n >> 1;
        for (; (j & bit) != 0; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) { double t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
      }
      for (int len = 2; len <= n; len <<= 1) {
        double ang = -2 * Math.PI / len;
        double wr = Math.Cos(ang), wi = Math.Sin(ang);
        for (int i = 0; i < n; i += len) {
          double cr = 1, ci = 0;
          for (int k = 0; k < len / 2; k++) {
            int a = i + k, b = i + k + len / 2;
            double xr = re[b] * cr - im[b] * ci;
            double xi = re[b] * ci + im[b] * cr;
            re[b] = re[a] - xr; im[b] = im[a] - xi;
            re[a] += xr; im[a] += xi;
            double t = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = t;
          }
        }
      }
    }

    public static void StartAnalysis() {
      Thread t = new Thread(delegate () {
        while (Running) {
          try { Analyse(); } catch (Exception e) { Status = "analyse: " + e.Message; }
          Thread.Sleep(30);
        }
      });
      t.IsBackground = true;
      t.Start();
    }

    public static string LevelsLine() {
      char[] c = new char[Bands + 1];
      c[0] = 'L';
      lock (levels) { for (int b = 0; b < Bands; b++) c[b + 1] = (char)('A' + levels[b]); }
      return new string(c);
    }

    public static string TrackLine() {
      lock (ringLock) { return "T" + track; }
    }

    // ---------- HTTP (no admin rights needed) ----------

    public static int Clients = 0;

    public static void StartServer(int port, bool lan) {
      TcpListener listener = new TcpListener(lan ? IPAddress.Any : IPAddress.Loopback, port);
      listener.Start();
      Thread t = new Thread(delegate () {
        while (Running) {
          TcpClient client = listener.AcceptTcpClient();
          Thread h = new Thread(delegate () { Serve(client); });
          h.IsBackground = true;
          h.Start();
        }
      });
      t.IsBackground = true;
      t.Start();
    }

    static void WriteChunk(Stream s, string text) {
      byte[] body = Encoding.ASCII.GetBytes(text);
      byte[] head = Encoding.ASCII.GetBytes(body.Length.ToString("X") + "\r\n");
      s.Write(head, 0, head.Length);
      s.Write(body, 0, body.Length);
      s.Write(new byte[] { 13, 10 }, 0, 2);
      s.Flush();
    }

    static void Serve(TcpClient client) {
      try {
        client.NoDelay = true;
        NetworkStream s = client.GetStream();
        StreamReader reader = new StreamReader(s, Encoding.ASCII);
        string request = reader.ReadLine() ?? "";
        string line;
        while (!string.IsNullOrEmpty(line = reader.ReadLine())) {}
        string path = request.Split(' ').Length > 1 ? request.Split(' ')[1] : "/";

        if (path.StartsWith("/stream")) {
          byte[] head = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-cache\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
          s.Write(head, 0, head.Length);
          Interlocked.Increment(ref Clients);
          try {
            int sentVersion = -1;
            int tick = 0;
            // /stream?s=3 ends after 3 s: the BUSY Bar reconnects at once, and can quit quickly when asked.
            int seconds = 0;
            int q = path.IndexOf("s=");
            if (q >= 0) int.TryParse(path.Substring(q + 2), out seconds);
            DateTime end = seconds > 0 ? DateTime.UtcNow.AddSeconds(seconds) : DateTime.MaxValue;
            while (Running && client.Connected && DateTime.UtcNow < end) {
              string text = LevelsLine() + "\n";
              if (sentVersion != trackVersion || tick % 30 == 0) { sentVersion = trackVersion; text += TrackLine() + "\n"; }
              WriteChunk(s, text);
              tick++;
              Thread.Sleep(66);
            }
            WriteChunk(s, "");
          } finally { Interlocked.Decrement(ref Clients); }
        } else {
          string body = LevelsLine() + "\n" + TrackLine() + "\n";
          byte[] bytes = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " + body.Length + "\r\nConnection: close\r\n\r\n" + body);
          s.Write(bytes, 0, bytes.Length);
        }
      } catch (Exception) {
        // the BUSY Bar left: nothing to do
      } finally {
        client.Close();
      }
    }
  }
}
"@

Add-Type -TypeDefinition $source -Language CSharp

# ---------- Now playing (Windows' media overlay) ----------

$mediaReady = $false
try {
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
  $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
  } | Select-Object -First 1
  function Wait-WinRT($operation, [Type]$resultType) {
    $task = $asTask.MakeGenericMethod($resultType).Invoke($null, @($operation))
    $null = $task.Wait(2000)
    return $task.Result
  }
  $manager = Wait-WinRT ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
  $mediaReady = $true
} catch {
  Write-Host "Titre en cours indisponible sur ce Windows : $($_.Exception.Message)"
}

# The BUSY Bar draws ASCII: "Édith Piaf" becomes "Edith Piaf".
function ConvertTo-Ascii([string]$text) {
  if (-not $text) { return "" }
  $text = $text.Replace([string][char]0x2019, "'").Replace([string][char]0x2013, "-").Replace([string][char]0x2014, "-")
  $decomposed = $text.Normalize([Text.NormalizationForm]::FormD)
  $out = New-Object Text.StringBuilder
  foreach ($ch in $decomposed.ToCharArray()) {
    $cat = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch)
    if ($cat -eq [Globalization.UnicodeCategory]::NonSpacingMark) { continue }
    if ([int]$ch -ge 32 -and [int]$ch -lt 127) { [void]$out.Append($ch) } else { [void]$out.Append('?') }
  }
  return $out.ToString().Trim()
}

function Update-NowPlaying {
  if (-not $mediaReady) { return }
  try {
    $session = $manager.GetCurrentSession()
    if ($null -eq $session) { [BusyViz.Companion]::SetTrack("", "", "none"); return }
    $props = Wait-WinRT ($session.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
    $state = $session.GetPlaybackInfo().PlaybackStatus.ToString().ToLower()
    $title = ConvertTo-Ascii $props.Title
    $artist = ConvertTo-Ascii $props.Artist
    [BusyViz.Companion]::SetTrack($title, $artist, $state)
  } catch {
    [BusyViz.Companion]::SetTrack("", "", "none")
  }
}

[BusyViz.Companion]::StartCapture()
[BusyViz.Companion]::StartAnalysis()
[BusyViz.Companion]::StartServer($Port, [bool]$Lan)

$where = if ($Lan) { "toutes les adresses de ce PC" } else { "127.0.0.1 (ce PC seulement)" }
Write-Host "Visualiseur pixel : compagnon pret sur le port $Port, $where."
Write-Host "Ctrl+C pour arreter."

try {
  while ($true) {
    Update-NowPlaying
    $track = [BusyViz.Companion]::TrackLine().Substring(1).Split("`t")
    $now = if ($track[0]) { "$($track[1]) - $($track[0]) ($($track[2]))" } else { "rien" }
    Write-Host -NoNewline ("`r{0} | Bar(s) : {1} | {2} | {3}          " -f ([BusyViz.Companion]::LevelsLine().Substring(1)), [BusyViz.Companion]::Clients, [BusyViz.Companion]::Status, $now)
    Start-Sleep -Milliseconds 1000
  }
} finally {
  [BusyViz.Companion]::Running = $false
}
