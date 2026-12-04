# spotimic

Send any app's audio through your microphone on Linux: Spotify, a browser, a game, a soundboard…

spotimic creates a virtual microphone, **"&lt;your mic&gt; + Apps"**, that carries your voice plus the apps you choose. Select it in Discord, a game, OBS or any other app, and the people you talk to hear both. You keep hearing the apps normally.

- **The install script** sets up the wiring and installs the Spotimic app. Its only question is which microphone to use.
- **The Spotimic app** shows every running app with an on/off switch, so you choose which ones go to your mic.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/GiovMaggi/spotimic/main/spotimic.sh | bash
```

or

```bash
git clone https://github.com/GiovMaggi/spotimic && cd spotimic && ./spotimic.sh
```

Run it as your normal user. It asks for `sudo` only if it has to install packages. When it finishes, the Spotimic app opens; later you can find it in your app menu.

## The Spotimic app

- **Running apps**: every app that is open, including ones not making sound yet. Apps playing sound are listed first. Flip a switch to send that app to your mic.
- **Saved apps**: apps you switched on that are not running right now. They go to your mic automatically the next time they play.
- **Your microphone**: switch to a different physical mic.

Each row tells you its state: *Sent to your mic*, *Playing · only you hear it*, or *Not playing sound*. Voice chat apps such as Discord are marked, because sending them to your mic makes the people you talk to hear an echo.

## What the script does

1. Detects your distro (Arch, Fedora or Debian/Ubuntu based).
2. Installs any missing components: PipeWire (`pipewire`, `pipewire-pulse`, `wireplumber`, the `pactl`/`pw-*` tools) and, for the app, Python 3 with GTK 4. On Ubuntu 22.04 based systems it upgrades PipeWire from the [PipeWire upstream PPA](https://launchpad.net/~pipewire-debian), because the stock version routes audio unreliably.
3. Switches your audio server from PulseAudio to PipeWire if needed.
4. Asks which microphone to use.
5. Creates two devices:
   - **Spotimic: send to mic**: the apps you switch on play here, and it is forwarded to your speakers as well.
   - **&lt;your mic&gt; + Apps**: the virtual mic to select in your apps.
6. Installs a background service that sends the chosen apps there every time they start, at 100% volume.
7. Sets your mic to 100% volume.
8. Installs two systemd user services, so everything starts again after every reboot.

spotimic's own devices are never made the system default, so your normal sound is not affected.

## Audio quality

The mixing is done by PipeWire in 32-bit float at unity gain. Nothing is compressed, re-encoded or processed. A test tone sent through comes out of the virtual mic at exactly the level it went in.

Most quality loss happens in the app you send the mic to. In Discord, turn off **Noise Suppression**, **Echo Cancellation** and **Automatic Gain Control**, or music will sound bad.

## Commands

| Command | What it does |
|---|---|
| `spotimic` | Set up again, or switch to a different mic |
| `spotimic --mic <number\|name>` | Same, without the question |
| `spotimic status` | Show whether it is running |
| `spotimic uninstall` | Remove everything spotimic created |
| `spotimic-gui` | Open the Spotimic app |

## Supported systems

Needs a systemd user session and PipeWire **0.3.65 or newer**. On Ubuntu 22.04 the script installs a newer one for you.

| Distro | Status |
|---|---|
| Arch Linux and derivatives (CachyOS, EndeavourOS, Manjaro…) | ✅ tested |
| Fedora 38+ and derivatives (Nobara…) | ✅ tested |
| Debian 12, 13 | ✅ tested |
| Ubuntu 24.04+ and derivatives (Mint 22, Pop!_OS 24.04…) | ✅ tested |
| Ubuntu 22.04 and derivatives (Mint 21, Pop!_OS 22.04…) | ✅ tested (PipeWire upgraded from the PPA) |

On PipeWire 1.4+ the mic is made with `module-combine-stream` (one single device). Older versions use an internal mixer device, named "Spotimic mixer (internal, do not select)".

## Files

- `~/.local/bin/spotimic`, `~/.local/bin/spotimic-gui`
- `~/.local/share/applications/io.github.giovmaggi.spotimic.desktop`
- `~/.config/pipewire/spotimic.conf`
- `~/.config/systemd/user/spotimic.service`, `spotimic-router.service`
- `~/.config/spotimic/` (your mic and the list of chosen apps)

`spotimic uninstall` removes all of them.

## License

MIT
