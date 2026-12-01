# ftms-garmin-datafield

A free, open-source Garmin Connect IQ **data field** that connects to a fitness
machine over Bluetooth **FTMS** (Fitness Machine Service), shows live machine
data during a native Garmin activity, and records that data into the activity
FIT file as developer fields.

**Status: early scaffold / work in progress.** The repo has just been
bootstrapped: project structure, specification, and a first implementation are
landing in stages. It is **not** Store-ready and has not yet been verified on
physical hardware. See [SPEC.md](SPEC.md) for the living specification and the
current verification status.

## Why

As of late 2026 there is effectively only one data field in the Garmin Connect
IQ Store that collects FTMS data as a data field, and it is a 10-minute trial
with full use behind an annual subscription. People who own both a Garmin and
an FTMS treadmill (for example a NordicTrack X22i exposing FTMS via
NordicFTMS / PowerTread) should have a free way to record speed, incline, and
distance from the machine itself into their activity file. That's this project.

## Planned (MVP)

- Connect over BLE to an FTMS treadmill (service `0x1826`, Treadmill Data
  `0x2ACD`) — scan, pair, subscribe, auto-reconnect.
- Display speed, incline, and distance, plus connection status, in one data
  field inside a native Treadmill / Indoor Run activity.
- Record FTMS speed / incline / distance (and power / elevation / machine heart
  rate when the machine provides them) into the FIT file as developer fields.
- Support older devices: **minApiLevel 3.1.0**, the first Connect IQ level with
  `Toybox.BluetoothLowEnergy` — Forerunner 945 / fenix 6 / Edge 1030-era
  devices and everything newer, up to the Forerunner 970.
- Recording only. No driving the machine (no FTMS Control Point writes) in the
  MVP — see the roadmap in [SPEC.md](SPEC.md).

## Docs

- [SPEC.md](SPEC.md) — living specification (scope, FTMS parsing, FIT plan,
  device matrix, open questions).
- [AGENTS.md](AGENTS.md) — canonical instructions for coding agents working on
  this repo (other agent files point here).
- [CONTRIBUTING.md](CONTRIBUTING.md) — how to contribute, human or agent.

## Building

Requires the Garmin Connect IQ SDK (SDK Manager) and a developer key:

```sh
monkeyc -d fr970 -f monkey.jungle -o bin/ftms-fr970.prg -y <developer_key.der>
monkeyc -d fr945 -f monkey.jungle -o bin/ftms-fr945.prg -y <developer_key.der>
```

Sideload by copying the `.prg` to the device's `GARMIN/APPS` folder, then add
the field to a Treadmill activity's data screen.

## License

Apache License 2.0 — see [LICENSE](LICENSE).
