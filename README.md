# Fanboy

A lightweight macOS system-level fan controller built in native Swift + SwiftUI for all Apple Silicon Macs (M1, M2, M3, M4, M5+).

## Install (1 Step)

1. Open **`dist/Fanboy-1.0.0.dmg`** and drag **Fanboy.app** into **Applications**.
2. Open **Fanboy**, pick **`CPU ∨ GPU Balanced`** (or click **Custom…** to set your own sensors), and click **Enable & Apply**.
3. Approve the macOS admin prompt once — Fanboy installs its boot-time root service (`fanboyd`) and immediately starts controlling your fans.

That's it! From then on, `fanboyd` runs automatically from boot (even before login and when the GUI window is closed).

## Features

- **Multi-Sensor OR Fan Control**: Monitor multiple sensors per fan (e.g. **CPU Core Average** 55–85°C **OR** **GPU Core Average** 50–80°C). The fan uses the **highest RPM needed** across all active rules and highlights which sensor is currently driving it.
- **Works on Any Apple Silicon Mac**: Supports M1/M2/M3/M4/M5+ across Mac Studio, MacBook Pro (13"/14"/16"), Mac mini, iMac, Mac Pro, and fanless MacBook Air (monitoring mode), including `Ftst` + `F{i}md` SMC handling and IOHID sensor fallbacks.
- **Smoothing & Hysteresis**: EMA temperature smoothing, cool-down hysteresis deadband, and asymmetric ramp-up / ramp-down RPM limits to eliminate fan hunting.
- **Built-in Failsafes**: Automatically reverts all fans to macOS Auto if the daemon stops or sensor reads fail, plus an emergency max-RPM override if any CPU/GPU core hits the ceiling temperature.
- **Menu Bar Readout**: Shows live fan RPM and your pinned sensors (default: CPU & GPU).

## Build From Source

```bash
# Build signed Fanboy.app + Fanboy-1.0.0.dmg + Fanboy-1.0.0.pkg
./Packaging/build_and_install.sh --release
```

To uninstall the background daemon anytime, open **Settings → System Daemon → Uninstall Daemon** (automatically reverts fans to macOS Auto).
