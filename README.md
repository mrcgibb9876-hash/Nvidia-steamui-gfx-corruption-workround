# gamescope-nvidia-fix

Fixes display corruption in embedded gamescope (SteamOS Game Mode and similar sessions) on NVIDIA GPUs by pinning the session to a safe refresh rate — without touching a single system file.

## The problem

NVIDIA's driver corrupts embedded gamescope output when the display runs at high modes. The best-documented threshold is anything above 2560x1440@120 with HDR enabled ([NVIDIA forum report](https://forums.developer.nvidia.com/t/display-modes-above-2560x1440p-120hz-with-hdr-enabled-cause-flickering-corruption-within-gamescope-session/295314)), but on high-refresh panels it also shows up in SDR as artifacts and flicker around Steam UI elements — button glyphs, overlays, notifications.

Capping the session at 120 Hz fixes it. The catch: most high-refresh laptop panels only advertise two modes in their EDID (e.g. 165 and 60), so there is no 120 Hz option to pick — SteamOS's refresh UI only offers what the EDID lists, and Valve's session script uses `--generate-drm-mode fixed`, a mode-generation method built for the Steam Deck's own panel that produces nothing useful elsewhere.

## The fix

Two small pieces, both living entirely in your home directory:

1. **A PATH shim.** A script named `gamescope` in `~/.local/bin/gamescope-shim/` intercepts the session's launch, swaps `--generate-drm-mode fixed` for `cvt` (so a 120 Hz mode can be synthesized even though the EDID doesn't advertise one), pins the refresh rate with `-r 120`, and execs the real `/usr/bin/gamescope`.
2. **A systemd user drop-in.** It prepends the shim directory to the session service's `PATH`, so the stock session script launches the shim instead of the real binary.

Because nothing outside `/home` is modified, the fix survives SteamOS updates (the immutable `/usr` is never touched) and reverts completely with one command.

## Requirements

- NVIDIA GPU driving the display, embedded gamescope session (Game Mode)
- The session must run as a **systemd user unit**. Auto-detected:
  - `gamescope-session.service` — official SteamOS
  - `gamescope-session-plus@steam.service` — ChimeraOS-style `gamescope-session` setups on Arch, Fedora, etc.
- The session script must launch `gamescope` **via PATH** (SteamOS does). The installer checks this and refuses to install if the script uses an absolute path, rather than silently doing nothing.

Not applicable to nested gamescope (running gamescope inside a desktop session) — there you can simply add `-r 120` to your launch command yourself — or to sessions started manually from a TTY.

## Install

```bash
chmod +x gamescope-nvidia-fix.sh
./gamescope-nvidia-fix.sh install            # defaults to 120 Hz
./gamescope-nvidia-fix.sh install --rate 90  # pick a different cap
```

Then restart the gamescope session (reboot, or switch to desktop and back).

## Verify

```bash
./gamescope-nvidia-fix.sh status
```

Shows the detected session unit, whether the shim and drop-in are installed and loaded, and the shim's most recent journal entries. After one Game Mode start you should see a `shim active` line — that's proof the session went through the shim.

Note: the refresh selector in Steam's display settings will still list only the EDID modes (e.g. 165/60). That UI is cosmetic here — the session itself is running at the pinned rate. The performance overlay (Quick Access → Performance, detail level 2+) shows the real refresh rate.

## Uninstall

```bash
./gamescope-nvidia-fix.sh uninstall
```

Removes the shim and drop-in and reloads systemd. Restart the session and you're back to stock behavior.

## HDR (experimental, off by default)

```bash
./gamescope-nvidia-fix.sh install --hdr
```

Adds `--hdr-enabled` to gamescope plus the Deck-only Steam variables (`STEAM_GAMESCOPE_FORCE_HDR_DEFAULT`, `STEAM_GAMESCOPE_FORCE_OUTPUT_TO_HDR10PQ_DEFAULT`) that Valve's script withholds from non-Deck hardware.

Set your expectations correctly before filing an issue:

- **The Steam HDR toggle will NOT appear.** The Steam client gates that UI on Deck hardware; no environment variable reaches it.
- HDR **output** can still genuinely engage: on a working setup, `modetest -c` shows the panel connector with `Colorspace` set to BT2020 and a populated `HDR_OUTPUT_METADATA` blob, and HDR-capable games may detect an HDR display in their own video settings.
- Keep the rate cap when using HDR — HDR above 2560x1440@120 is exactly the corruption zone this tool exists to avoid.
- If SDR content looks dim or washed out with HDR forced on, that's gamescope's SDR-in-PQ mapping on NVIDIA, not a misconfiguration. Reinstall without `--hdr` if it bothers you.

## Troubleshooting

- **No `shim active` line after a session start** — the drop-in isn't being applied. Run `systemctl --user daemon-reload`, confirm `status` reports the drop-in as loaded, and check that your session unit matches one of the detected names.
- **Installer refuses with an absolute-path warning** — your distro's session script hardcodes `/usr/bin/gamescope`; the PATH shim can't intercept it. You'll need to patch the session script directly (distro-specific, and on immutable systems it may be reverted by updates).
- **Screen blanks or flickers at the pinned rate** — CVT-generated timings aren't guaranteed on every eDP panel at every rate. Try a different `--rate`, or uninstall and use Steam's per-game frame limiter instead, which needs no mode switching at all.

## How to know it worked

Before: artifacts and corruption around Steam UI elements (button prompts, overlays), or severe corruption with HDR. After: clean output at the pinned rate. If your corruption persists at 60 Hz too, your issue is likely the refresh-independent NVIDIA overlay bug ([gamescope#1964](https://github.com/ValveSoftware/gamescope/issues/1964)) and this tool won't help — that one needs gamescope/driver fixes upstream.

## License

MIT — do what you like, no warranty. This tool reconfigures your display pipeline; the `uninstall` command and a desktop-session fallback are your safety net.
