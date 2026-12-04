# ftms-garmin-datafield

A free, open-source Garmin Connect IQ **data field** that connects to a fitness
machine over Bluetooth **FTMS** (Fitness Machine Service), shows live machine
data during a native Garmin activity, and records that data into the activity
FIT file as developer fields.

**Status: v0.2.x, in active hardware testing (living document, current
as of 2026-11-30).** Compiles with the Connect IQ SDK for FR970 / FR945 /
vivoactive4 and runs on a real FR970 against a NordicTrack X22i
(NordicFTMS) and a JetBlack Victory trainer. Not Store-ready yet. See
SPEC.md §10 for the verification ladder and what is still unproven.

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

## Getting started

1. Sideload the `.prg` (or install from the Store, once published) and
   add **FTMS Data Field** to a data screen of your activity.
2. Start the activity near your machine. With the default settings the
   field figures everything out itself:
   - **Machine type: Auto** — a Run/Treadmill activity binds the
     treadmill, an Indoor Bike activity binds the trainer, based on the
     activity's sport. A machine of the wrong kind is skipped, not
     stuck on. (Settings can pin Treadmill or Indoor bike instead.)
   - The field's second line always shows **which machine it picked
     up** (advertised name + signal) — no black box.
3. Defaults record this prioritized FIT field set, when the machine
   sends the data: **speed, distance, incline/grade (%), power,
   machine heart rate, elevation gain**, and **cadence** on a bike.
   Yes — grade is recorded, as the `ftms_incline` developer field.
4. Want a leaner file, or more FIT budget for other fields (Stryd
   etc.)? In the field's settings, turn on **Customize recorded FIT
   fields** and switch individual fields off. Leaving the master
   switch off always means the default set above.
   Note: devices cap developer fields (8 max on an FR970 — verified
   the hard way), so "everything on" is already the ceiling, not a
   starting point for adding more.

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
