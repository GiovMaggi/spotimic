# spotimic

Play Spotify through your microphone on Linux.

spotimic creates a virtual microphone, **"&lt;your mic&gt; + Spotify"**, that carries your voice and Spotify mixed together. Select it in Discord, a game, OBS or any other app, and the people you talk to hear both. You keep hearing Spotify normally.

The only thing you do is pick your mic. The script handles the rest.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/GiovMaggi/spotimic/main/spotimic.sh | bash
```

or

```bash
git clone https://github.com/GiovMaggi/spotimic && cd spotimic && ./spotimic.sh
```

Run it as your normal user. It asks for `sudo` only if it has to install packages.

## What it does

1. Detects your distro (Arch, Fedora or Debian/Ubuntu based).
2. Installs any missing PipeWire components (`pipewire`, `pipewire-pulse`, `wireplumber`, and the `pactl`/`pw-*` tools). On Ubuntu 22.04 based systems it upgrades PipeWire from the [PipeWire upstream PPA](https://launchpad.net/~pipewire-debian), because the stock version routes audio unreliably.
3. Checks that Spotify is installed (native, Flatpak or Snap). **If it is not, spotimic stops.**
4. Switches your audio server from PulseAudio to PipeWire if needed.
5. Asks which microphone to use.
6. Creates two devices:
   - **Spotify (to Mic)**: Spotify plays here, and it is forwarded to your speakers as well.
   - **&lt;your mic&gt; + Spotify**: the virtual mic to select in your apps.
7. Sends Spotify there automatically, every time it starts.
8. Sets your mic and Spotify to 100% volume.
9. Installs two systemd user services, so it starts again after every reboot.

spotimic's own devices are never made the system default, so your normal sound is not affected.

## Audio quality

The mixing is done by PipeWire in 32-bit float at unity gain. Nothing is compressed, re-encoded or processed. A test tone sent through Spotify comes out of the virtual mic at exactly the level it went in.

Most quality loss happens in the app you send the mic to. In Discord, turn off **Noise Suppression**, **Echo Cancellation** and **Automatic Gain Control**, or the music will sound bad.

## Commands

| Command | What it does |
|---|---|
| `spotimic` | Set up, or switch to a different mic |
| `spotimic --mic <number\|name>` | Same, without the question |
| `spotimic status` | Show whether it is running |
| `spotimic uninstall` | Remove everything spotimic created |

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

- `~/.local/bin/spotimic`
- `~/.config/pipewire/spotimic.conf`
- `~/.config/systemd/user/spotimic.service`, `spotimic-router.service`
- `~/.config/spotimic/`

`spotimic uninstall` removes all of them.

## License

MIT
