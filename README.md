# ftms-garmin-datafield

An open-source Garmin Connect IQ **data field** that connects to a fitness
machine over Bluetooth **FTMS** (Fitness Machine Service), shows live machine
data during a native Garmin activity, and records that data into the activity
FIT file as developer fields.

**Status: v0.2.x, in active hardware testing (living document, current
as of 2026-12-01).** Compiles with the Connect IQ SDK for FR970 / FR945 /
vivoactive4 and runs on a real FR970 against a NordicTrack X22i
(NordicFTMS) and a JetBlack Victory trainer. Not Store-ready yet. See
SPEC.md §10 for the verification ladder and what is still unproven.

## Why

Fitness machines that speak FTMS know their own truth — belt speed, incline,
machine distance, power — but a Garmin watch recording the activity does not.
This project bridges the two: an open-source data field that brings the
machine's own data into the native Garmin activity and its FIT file.

It is a contribution to the community — for anyone who owns a Garmin and an
FTMS machine (for example a NordicTrack X22i exposing FTMS via
NordicFTMS / PowerTread) and wants the machine's numbers in their training
record. Licensed Apache-2.0.

## Features

- **Two machine kinds over BLE FTMS** (service `0x1826`): treadmills
  (Treadmill Data `0x2ACD`) and indoor bikes / trainers (Indoor Bike Data
  `0x2AD2`) — scan, pair, subscribe, auto-reconnect.
- **Auto machine selection:** a `machineType` setting — treadmill, indoor
  bike, or **auto** (the default). Auto picks the kind from the activity's
  sport, so the same field added once adapts per activity; a machine of
  the wrong kind is rejected and scanning continues for the right one.
- **You always know what it connected to:** the field shows connection
  status plus the paired machine's advertised name and signal strength —
  it never pairs silently. An optional device-name filter setting can
  pin it to one machine (blank = first FTMS machine found).
- **Display:** pace front and center on a treadmill (speed on a bike),
  in the watch's own distance units; speed and incline % with a slope
  visual on a treadmill, cadence and a power bar on a bike; distance,
  power, and machine elapsed time on both.
- **FIT recording:** machine speed, incline (grade), distance, power,
  and cadence recorded as developer fields by default (elevation gain
  and heart rate available in settings). The default set is kept small
  on purpose: the activity's developer-field pool is shared with other
  data fields, and a lean default lets this field coexist with them.
- **Older devices welcome:** **minApiLevel 3.1.0**, the first Connect IQ
  level with `Toybox.BluetoothLowEnergy` — Forerunner 945 / fenix 6 /
  Edge 1030-era devices and everything newer, up to the Forerunner 970.
- **Recording only.** The field never writes to the FTMS Control Point —
  it does not drive the machine. (Hardware-tested on a Forerunner 970
  against a NordicTrack X22i treadmill and a JetBlack Victory trainer;
  see SPEC.md for the verification ladder and what is still unproven.)

## Getting started

1. Sideload the `.prg` (or install from the Store, once published) and
   add **FTMS Data Field** to a data screen of your activity.
2. Start the activity near your machine. With the default settings the
   field figures everything out itself:
   - **Machine type: Auto** — a Run/Treadmill activity binds the
     treadmill, an Indoor Bike activity binds the trainer, based on the
     activity's sport. A machine of the wrong kind is skipped, not
     stuck on. (Settings can pin Treadmill or Indoor bike instead.)
   - The field's header always shows **which machine it picked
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

For the Connect IQ Store package and the release pipeline (tag → CI builds
the signed `.iq` → maintainer uploads it to Garmin), see
[RELEASING.md](RELEASING.md).

## License

Apache License 2.0 — see [LICENSE](LICENSE).
