<p align="center">
  <img src="docs/icon.png" width="96" alt="">
</p>

<h1 align="center">HelixHost</h1>

<p align="center">A tiny standalone host for Line 6 Helix Native on macOS.</p>

<p align="center">
  <img src="docs/screenshot.png" width="820" alt="HelixHost running Helix Native">
</p>

Helix Native only ships as a plugin, so playing through it normally means opening a DAW.
HelixHost is a small native app that loads Helix Native and wires it straight to your
audio interface. Open it and play.

## What it does

- Loads Helix Native and shows its editor in a window sized to fit it
- Lets you pick the input device and guitar channel (mono or a stereo pair), plus the output device and channel pair
- Sample rate and buffer size controls, with an estimated round-trip latency
- Input and output meters with clip indicators
- Remembers everything: devices, routing, buffer size and the full Helix Native state, including the current preset
- Input and output can be different devices (it creates a private aggregate device for you)
- If your interface is unplugged it falls back to the system devices, and switches back when the interface returns

`⌘⇧P` switches between audio on and standby.

## Requirements

- macOS 14 or later
- [Helix Native](https://line6.com/helix/helix-native.html) installed (Audio Unit)
- Xcode command line tools (`xcode-select --install`)

## Build

```sh
./build.sh            # builds build/HelixHost.app
./build.sh --install  # also copies it to /Applications
```

On first launch macOS asks for microphone access. HelixHost needs it to read your interface's inputs.
