# AGENTS.md — canonical instructions for coding agents working on this repo

This file is the **single source of truth** for any AI coding agent (and a useful
brief for humans) picking up this project cold. Other agent files in this repo
(`CLAUDE.md`, `GEMINI.md`, `.github/copilot-instructions.md`) are short stubs that
point here on purpose — do not fork or duplicate instructions into them. If
instructions need to change, change them here.

`SPEC.md` is the living product/technical specification and outranks this file on
*what* the software should do. This file governs *how* to work on it.

## Project purpose

An open-source (Apache-2.0) Garmin Connect IQ **data field** that connects
over Bluetooth Low Energy to a fitness machine speaking **FTMS** (Fitness Machine
Service), displays live machine data during a native Garmin activity, and records
that data into the activity **FIT file** as developer fields for later analysis.

Why it exists: fitness machines that speak FTMS know their own truth — belt
speed, incline, machine distance, power — but a Garmin watch recording the
activity does not. This project brings the machine's data into the native
Garmin activity and its FIT file. It is an open-source contribution to
the community of Garmin and FTMS machine owners. (Framing rule, maintainer-set 2026-12-01: state the
purpose on its own terms — no comparisons to other projects or their
business models, and no claims about what should or shouldn't cost
money. It is simply a contribution to the community.)

Primary use case (MVP): treadmill running — a NordicTrack X22i exposing FTMS via
NordicFTMS / PowerTread, recorded on the watch while the user runs a native
Treadmill / Indoor Run activity.

## Hard constraints — read before writing any code

1. **Recording only in the MVP. No FTMS control.** Never write to the Fitness
   Machine Control Point (0x2AD9) or any other FTMS characteristic. No setting
   speed/incline, no start/stop/pause commands. Control is a possible far-future
   roadmap item in `SPEC.md`, gated on a separate explicit decision by the
   maintainer.
2. **minApiLevel is 3.1.0 — do not raise it casually, and do not use newer APIs.**
   `Toybox.BluetoothLowEnergy` has been available since API 3.1.0 (Garmin API
   docs list its classes/methods "Since: API Level 3.1.0"; the original CIQ 3.1
   announcement covered Edge 1030, D2 Delta, fenix 5 Plus, FR245, FR645 Music,
   FR945, MARQ, vivoactive 3 Music). Targeting 3.1.0 is a deliberate product
   decision to support older watches. Therefore:
   - No APIs introduced in CIQ 3.2 / 4.x / 5.x (e.g. no `Toybox.Application.Properties`
     module — use `Application.getApp().getProperty()` / `setProperty()`; no
     connection-strategy / secure-bonding APIs from 5.1; no Communications in a
     foreground data field).
   - Write **classic, untyped Monkey C**: `using Toybox.X as Y;`, no `import`,
     no `as` type annotations, no typed signatures. The typed syntax requires a
     newer toolchain/API level than our floor.
   - If a feature genuinely needs a newer API, stop and document it in `SPEC.md`
     as a trade-off for the maintainer to decide — do not silently raise
     `minApiLevel`.
3. **Memory is tiny on older devices.** Data fields on the 3.1-era devices have
   very small memory budgets (order of 64–128 KB total for code + data; verify the
   exact figure per product in the SDK device reference before adding features).
   Keep the parser allocation-light, don't buffer packet history, don't add
   libraries/barrels without a memory justification in `SPEC.md`.
4. **BLE limits (platform facts, not bugs to "fix"):**
   - At most **3 registered BLE profiles** and effectively **one paired peripheral**
     at a time for this field; CIQ BLE pairing is exclusive — a machine paired to
     this data field cannot simultaneously be a native Garmin sensor.
   - Only characteristics/descriptors named in `registerProfile()` are visible.
   - A data field only runs while its activity page exists; there is no reliable
     background BLE when the field is not in the activity / not visible. Do not
     promise background reconnection.
   - `compute(info)` is called about once per second; FIT record messages are
     written at most once per second. Sub-second FTMS notifications must be
     reduced to "latest value wins".
5. **Do not change `LICENSE`.** It is Apache-2.0 and maintainer-set.
6. **Do not claim Store-ready, tested-on-hardware, or compiled status you have
   not actually verified.** State plainly in PRs/commits what was checked
   (compile, simulator, physical device, or only structural review).
7. **Git:** the maintainer approves pushes and store submissions. Commit in
   logical, cleanly separated chunks (scaffolding vs. implementation) with clear
   messages. Agents never force-push; a history rewrite / force-push happens
   only on the maintainer's explicit direction (as with the 2026-12-01 reframe
   of the initial public commit).

## Repo layout

```
manifest.xml            Connect IQ app manifest: datafield type, minApiLevel 3.1.0,
                        products, permissions (BluetoothLowEnergy, FitContributor)
monkey.jungle           Build entry point (manifest + source + resources)
source/                 Monkey C source (see SPEC.md §Architecture)
  FtmsApp.mc            AppBase: owns BLE delegate/manager, returns the data field
  FtmsDataField.mc      WatchUi.DataField: display + compute() + FIT writes
  FtmsBleManager.mc     BLE state machine: scan → pair → connect → subscribe → reconnect
  FtmsBleDelegate.mc    BleDelegate callbacks, forwards events to the manager
  TreadmillParser.mc    Pure FTMS Treadmill Data (0x2ACD) parser — Toybox.Lang only
  IndoorBikeParser.mc   Pure FTMS Indoor Bike Data (0x2AD2) parser — same contract
  FtmsFitWriter.mc      FitContributor wrapper: creates developer fields, setData()
resources/
  strings.xml           App name, FIT field labels, unit labels
  properties.xml        User settings (name filter, auto-reconnect, mph, machineType, FIT field selection)
  fitcontributions.xml  FIT contribution declarations for Garmin Connect charts
  drawables.xml         Launcher icon reference (placeholder — replace before store)
tests/
  sample_packets.md     Parser test vectors (treadmill + bike)
scripts/
  build-release.sh      Store package (.iq) export build — local + CI
.github/workflows/
  release.yml           Tag-triggered release pipeline (see RELEASING.md)
RELEASING.md            Release runbook: pipeline, secrets, store upload
SPEC.md                 Living specification — read it before changing behaviour
CONTRIBUTING.md         Human + agent contribution flow
```

## FTMS essentials (verify against SPEC.md §FTMS before coding)

- Service: **0x1826** Fitness Machine Service
  (`00001826-0000-1000-8000-00805f9b34fb`)
- Treadmill Data: **0x2ACD**, notify. Fitness Machine Feature 0x2ACC (read),
  Fitness Machine Status 0x2ADA (notify) — optional in MVP.
- Treadmill Data is **flag-ordered and variable length**: a uint16 little-endian
  Flags field, then *only* the fields whose bits are set, in flag order. Bit 0 is
  inverted: Instantaneous Speed is present when bit 0 is **0** ("More Data").
  Never parse at fixed offsets. Full table (types, resolutions — speed
  0.01 km/h, distance uint24 metres, incline sint16 0.1 %, elevation 0.1 m,
  power sint16 W, …) is in `SPEC.md`.
- All multi-byte values are little-endian. Signed values are two's complement.
- Parser contract: `TreadmillParser.parse(value)` takes a `Lang.ByteArray`,
  returns a `Lang.Dictionary` (or `null` for a malformed/too-short value), does
  bounds-checking per field, and imports nothing beyond `Toybox.Lang` so it can
  be unit-tested without a radio or a session.

## FIT developer-field conventions

- Create fields in the data field's `initialize()` via its own `createField()`
  (data fields do **not** create an `ActivityRecording.Session`).
- Field IDs and names are stable once shipped — renaming/re-id-ing breaks users'
  historical charts. Current IDs are listed in `SPEC.md` §FIT and in
  `FtmsFitWriter.mc`; change them only with a spec note.
- Names are prefixed `ftms_` (e.g. `ftms_speed`). Record fields are written with
  `field.setData(value)` from `compute()` — `setData` stages the value; the
  system writes at most one record per second.
- Default policy is **developer fields only, no `:nativeNum` override** (Garmin
  Connect ignores nativeNum overrides anyway; some third parties honour them).
  The override question is an open maintainer decision in `SPEC.md` — do not add
  `:nativeNum` until it is decided.
- Total developer-field count/bytes per activity is platform-limited and shared
  with other CIQ fields in the same activity. Keep the field set small.

## Build / test

Requires the Garmin Connect IQ SDK (SDK Manager + `monkeyc`). This project is
developed against a current SDK but **compiled for minApiLevel 3.1.0 products**.

```sh
# Build for a device (example: Forerunner 970, and an old-floor check: FR945)
monkeyc -d fr970  -f monkey.jungle -o bin/ftms-fr970.prg  -y <developer_key.der>
monkeyc -d fr945  -f monkey.jungle -o bin/ftms-fr945.prg  -y <developer_key.der>

# Simulator: run the Connect IQ simulator, load the .prg, add the field to a
# Treadmill activity. BLE in the simulator needs an nRF52 DK/dongle flashed with
# Garmin's connectivity firmware — without it, exercise the parser via unit tests.

# Sideload: copy the .prg to the device's GARMIN/APPS folder over USB.
```

Verification ladder (use the highest rung available, and say which you used):
1. XML well-formedness + file-structure review (no SDK needed).
2. `monkeyc` compile for at least one new (fr970) and one floor (fr945/fenix6)
   product.
3. Simulator run incl. parser unit tests with the sample packets in `SPEC.md`.
4. Physical device + a real FTMS treadmill (maintainer's X22i / FR970, plus an
   older device when available).

## Coding conventions (Monkey C)

- One class per file, file name = class name. Prefix project classes `Ftms*`
  (parser excepted: `TreadmillParser`).
- Classic syntax only (see constraint 2). No barrels, no external dependencies.
- Constants for UUIDs, field IDs, and state-machine states — no magic numbers in
  logic. State names: `STATE_IDLE/SCANNING/PAIRING/CONNECTED/SUBSCRIBED`.
- Every uncertain API call gets a `// TODO: verify against SDK <version>` comment
  rather than an invented alternative. Search Garmin's official API docs first.
- Handle `null` everywhere BLE/FIT hands you objects; BLE callbacks arrive
  asynchronously and devices/characteristics can be `null` after disconnects.
- Keep `compute()` and `onUpdate()` cheap: no scanning, pairing, or parsing of
  queued packets there — parsing happens in the BLE callback, display/compute
  only read the latest parsed values.

## Where things are decided

- Product/technical decisions, device matrix, open questions: `SPEC.md`
  (living document, dated — never mark it "locked" or "final").
- Process/agent rules: this file.
- If SPEC.md and code disagree, fix one of them in the same change and say which.
