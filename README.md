<p align="center"><img src="Icon/AppIcon-1024.png" width="128" alt=""></p>

<h1 align="center">MicLock</h1>

<p align="center">
  Keep your AirPods in full-quality stereo on a Mac.<br>
  A small menu bar audio hub for macOS.
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/hub-dark.png">
    <img src="screenshots/hub-light.png" width="400" alt="MicLock's Audio Hub panel: HD Audio Mode on, AirPods Pro as output, MacBook Pro Microphone as input">
  </picture>
</p>

## The problem

When AirPods connect, macOS often makes them the microphone too. The moment any app listens, whether that's dictation, a browser tab or a meeting app, the AirPods switch to Bluetooth headset mode and music turns flat and muffled.

MicLock keeps the mic on your Mac, so your AirPods stay in HD stereo.

## Features

- **HD Audio Mode.** Moves the mic back to your Mac whenever a Bluetooth headset takes it, and shows whether you're in HD stereo or headset mode.
- **Calls still work.** Pick the AirPods mic for a call and HD mode pauses. It resumes on its own 30 seconds after the call ends.
- **One place for audio.** Switch output and input devices, set volume and mute.
- **Right-click the icon** for quick actions without opening the panel.
- **Tells you why.** If the sound drops, MicLock names the app that's using the AirPods mic.

## Install

Requires macOS 13 or later and the Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/Voraxi/MicLock.git
cd MicLock
./build.sh --install
```

This builds the app, copies it to Applications and opens it. After that, open it from Spotlight like any other app. To start it automatically, choose ⋯ › Open at Login in the panel.

If the menu bar icon is hidden behind the notch, open MicLock from Spotlight again and the panel appears.

## Good to know

Bluetooth can't do both at once: while the AirPods mic is in use, playback is limited to headset quality. That's a limit of Bluetooth itself, so no app can work around it. MicLock's answer is to use your Mac's microphone (or any USB mic) instead.
