# SPEC — FTMS Garmin Data Field

**Current state / living document — last updated 2026-12-03 (America/Chicago).**
This spec is a work in progress by design; it is never "locked" or "final".
When behaviour changes, update this file in the same change. Process rules for
contributors and coding agents live in `AGENTS.md`, which also summarises the
hard constraints — this document is the detailed source of truth.

## 1. Purpose

A runner on an FTMS treadmill already has a Garmin watch recording the activity,
but the watch does not know the machine's own truth: belt speed, incline, and
machine distance. Footpods and wrist estimates drift, and incline is otherwise
invisible indoors.

**Purpose:** an open-source, record-only FTMS *data field* that lives
inside a native Garmin activity and writes the machine's own data into the
FIT file — a contribution to the community of Garmin and FTMS machine owners,
stated on its own terms.

## 2. Goals / non-goals

### Goals (MVP, v0.1)
- Pair from within a data field to one FTMS treadmill over BLE, subscribe to
  Treadmill Data notifications, survive disconnect/reconnect during an activity.
- Display: connection status, instantaneous speed, incline, machine distance.
- Record into FIT as developer fields: FTMS speed, incline, distance, and —
  when the machine sends them — power, elevation gain, machine heart rate.
- Run on a **broad device range**: minApiLevel **3.1.0** (see §4), from
  FR945/fenix 6-era devices to FR970.
- Parser correctness against the Bluetooth FTMS spec, unit-testable off-device.

### Non-goals (MVP)
- **No control.** No Fitness Machine Control Point (0x2AD9) writes, ever, in
  the MVP line: no set-speed/set-incline, no workout-driven machine control.
  **Clarified 2026-12-03:** this stands for control of a fitness machine *by
  the field directly*. Bridge-mediated control — the field sending target
  requests to a bridge device, which alone talks to the machine — is a
  separate, maintainer-decided scope specified in §12.
- No replacing the native activity (this is a data field, not a device app).
- No phone companion app, no cloud, no accounts.
- No Indoor Bike / Cross Trainer / Rower recording in v0.1 (roadmap §10).
  **Superseded 2026-11-30 (v0.2):** Indoor Bike is in — see below.
- No native-field replacement by default (open question §9).

### v0.2 — machine-type setting + Indoor Bike (added 2026-11-30)

Maintainer direction: this field is an **all-FTMS** field, not a
treadmill-only one. A `machineType` setting chooses the binding:
`0 = treadmill`, `1 = indoor bike`, `2 = auto` (**default** — flipped
from treadmill to auto 2026-11-30 at the maintainer's direction).
Auto follows the activity's sport: running/walking/fitness-equipment
→ treadmill; cycling/e-biking (or indoor-cycling sub-sport) → bike;
anything else → treadmill. **Where sport actually lives — corrected
twice on hardware 2026-11-30:** the `Activity.Info` object handed to
`compute()` has **no `sport` and no `subSport` member at all** (the
full attribute list in Garmin's API docs contains neither, any API
level). Touching either throws `Symbol Not Found` — uncatchable, and
not guarded by null checks — which crash-looped `compute()` every
second and hung the watch (CIQ_LOG 2026-12-01T04:59Z and 05:50Z).
The correct source is **`Activity.getProfileInfo()`** →
`ProfileInfo.sport/.subSport` (API 3.2.0+; docs-verified). Access is
gated by an `Activity has :getProfileInfo` existence check (devices
below 3.2 keep the treadmill default in auto mode), resolved once
per activity, and comparisons use raw FIT sport numbers rather than
enum symbols so no lookup can throw on old firmware. In auto, the
cross-kind fallback (bind the other kind when the preferred data
characteristic is absent) applies **only while the sport is
unknown**; once the sport is known, a device lacking the wanted
characteristic is rejected exactly as in a fixed mode (ignore list,
§8), and if the sport resolves late against an existing fallback
binding, the field unbinds and rescans. Hardware lesson 2026-12-01:
an unconditional fallback let a Treadmill activity bind a bike
trainer and show the bike layout, because the trainer won the
pairing race — "adapt" must never override a known sport.
Indoor Bike Data (0x2AD2) is parsed by `IndoorBikeParser` (same
contract as the treadmill parser; shared keys where the quantity
matches) and recorded to the **shared** FIT developer fields —
speed/distance/power/heart rate use the same ids as the treadmill;
only cadence is bike-specific (id 6). See §6 for the field-budget
history behind sharing. Display adapts: cadence line + power bar
instead of incline line + slope. Cross Trainer / Rower remain
roadmap.

## 3. Architecture

```
FtmsApp (AppBase)
 └─ owns FtmsBleManager + FtmsBleDelegate, registers the FTMS profile
 └─ getInitialView() → FtmsDataField (WatchUi.DataField)
       ├─ compute(info)  ~1 Hz: stage latest values into FtmsFitWriter
       ├─ onUpdate(dc):  draw status / speed / incline / distance
       └─ FtmsFitWriter: createField() in initialize(), setData() in compute()
FtmsBleManager   state machine + latest parsed sample (Dictionary)
FtmsBleDelegate  BleDelegate callbacks → manager
TreadmillParser  pure parser: ByteArray → Dictionary (Toybox.Lang only)
IndoorBikeParser same contract, for Indoor Bike Data (0x2AD2)
```

Data flow: machine notifies (up to ~4 Hz) → delegate → manager parses via
`TreadmillParser` or `IndoorBikeParser` (per bound kind) → manager keeps
**only the latest sample** → data field reads it in `compute()`/`onUpdate()`.
No queues, no history buffers (memory, §4).

## 4. Device / API support

### minApiLevel decision: **3.1.0**

Evidence (Garmin official API docs, checked 2026-11-30):

- `Toybox.BluetoothLowEnergy` classes, constants, and methods used here —
  `registerProfile()`, `setDelegate()`, `setScanState()`, `pairDevice()`,
  `BleDelegate`, `ScanResult`, `Characteristic`, `Descriptor` — are documented
  **"Since: API Level 3.1.0"**.
- Garmin's CIQ 3.1 announcement listed BLE availability for: Edge 1030,
  D2 Delta series, fenix 5 Plus series, Forerunner 245 series, Forerunner 645
  Music, Forerunner 945, MARQ series, vivoactive 3 Music. Every later generation
  (fenix 6/7, FR955/965/970, Edge 530→1040, Venu, Epix) inherits it.
- FitContributor `createField()` on a data field predates 3.1 (MoxyField sample
  era), so FIT is not the floor-setter; BLE is.

Consequences (binding, see `AGENTS.md`): classic untyped Monkey C; no
`Toybox.Application.Properties` (use `AppBase.getProperty()`); no 5.1
connection-strategy/bonding APIs; no `Communications` in a foreground field.

### Support matrix (manifest products)

| Generation | Products in manifest | Notes |
|---|---|---|
| CIQ 3.1 originals | fenix5plus/5splus/5xplus, fr245/245m, fr645m, fr945, edge1030, vivoactive3m | Smallest data-field memory; the floor test targets |
| CIQ 3.2–3.4 era | fenix6 family, fr945lte, fr745, venu, vivoactive4/4s, edge530/830/1030plus | fenix6/FR945 are the practical "older device" test class |
| CIQ 4.x | fenix7 family, epix2, fr955, venu2/2plus, edge1040 | |
| CIQ 5.x | fr965, fr970, fenix7pro family, epix2pro*mm | Maintainer's primary device: **FR970** |

**Product IDs verified 2026-12-01** against the SDK Manager device list
(180 devices; six bootstrap-era IDs corrected — see manifest.xml header).
**Still TODO before store submission:** confirm each product appears in
BluetoothLowEnergy's *supported devices for data fields* — inclusion in the
manifest is a statement of intent, not yet a per-device verification. Per-device
data-field memory limits also differ (older ≈64 KB class, newer up to
≈128 KB+ class — verify per product in the SDK device reference); the code must
fit the smallest class we ship to.

### Platform constraints (documented, accepted)

- Max **3 registered BLE profiles**; this app registers exactly **1** (FTMS).
- CIQ BLE pairing is **exclusive**: a machine paired here can't also be paired
  as a native Garmin sensor at the same time, and the field keeps the
  connection for the activity's lifetime.
- Data fields run only inside an activity; BLE work happens while the field
  exists. When the field isn't visible the system may throttle updates —
  recording relies on `compute()`, which the activity (not screen visibility)
  drives, but reconnect aggressiveness off-screen is a known unknown to test.
- `compute()` ≈ 1 Hz; FIT record writes ≤ 1 Hz regardless of notify rate.
- **Garmin CIQ scan filtering on Android RPAs (hardware-verified 2026-12-03):**
  nRF Connect captures of `NordicFTMS` on an Android 8+/9 X22i console
  (`MKA2_20230329`) confirmed a valid 19-byte Legacy `ADV_IND` carrying both
  Complete Local Name `"NordicFTMS"` (`0x09`) and 16-bit Service UUID `0x1826`
  (`0x03`), with the 30-byte identity token (`0x21`) in `SCAN_RSP` —
  disproving the earlier passive-scan (`SCAN_RSP`-only) hypothesis. However,
  every `NordicFTMS` broadcast originates from an Android-managed rotating
  Resolvable Private Address (RPA, MSB `01`), which newer Garmin firmware
  (FR970, and Epix Gen 2 per NordicFTMS's own RSC docs) silently filters out
  before `onScanResults()` fires. Static/public-MAC FTMS peripherals (e.g.,
  JetBlack Victory, ESP32 FTMS bridges/controllers) are discovered normally.

## 5. FTMS parsing — Treadmill Data (0x2ACD)

Service **0x1826**; characteristics: Treadmill Data **0x2ACD** (notify),
Fitness Machine Feature **0x2ACC** (read, optional in MVP), Fitness Machine
Status **0x2ADA** (notify, optional). Control Point 0x2AD9: **not registered,
not written** in MVP.

Value layout: `Flags` (uint16 LE), then fields **in flag order, present only
when their bit says so**. Bit 0 is inverted ("More Data": speed present when
bit 0 = 0). All values little-endian.

| Order | Field | Type | Present when | Resolution / unit |
|---|---|---|---|---|
| 1 | Instantaneous Speed | uint16 | bit 0 == 0 | 0.01 km/h |
| 2 | Average Speed | uint16 | bit 1 | 0.01 km/h |
| 3 | Total Distance | uint24 | bit 2 | 1 m |
| 4 | Inclination | sint16 | bit 3 | 0.1 % |
| 5 | Ramp Angle Setting | sint16 | bit 3 | 0.1 ° |
| 6 | Positive Elevation Gain | uint16 | bit 4 | 0.1 m |
| 7 | Negative Elevation Gain | uint16 | bit 4 | 0.1 m |
| 8 | Instantaneous Pace | uint16 | bit 5 | seconds per 500 m *(TODO: verify unit basis against FTMS spec text)* |
| 9 | Average Pace | uint16 | bit 6 | seconds per 500 m *(TODO: same)* |
| 10 | Total Energy | uint16 | bit 7 | 1 kcal |
| 11 | Energy Per Hour | uint16 | bit 7 | 1 kcal |
| 12 | Energy Per Minute | uint8 | bit 7 | 1 kcal |
| 13 | Heart Rate | uint8 | bit 8 | 1 bpm |
| 14 | Metabolic Equivalent | uint8 | bit 9 | 0.1 MET *(TODO: verify resolution)* |
| 15 | Elapsed Time | uint16 | bit 10 | 1 s |
| 16 | Remaining Time | uint16 | bit 11 | 1 s |
| 17 | Force On Belt | sint16 | bit 12 | 1 N |
| 18 | Power Output | sint16 | bit 12 | 1 W |

Bits 13–15 reserved. Parser rules: bounds-check before every field (a truncated
packet yields the fields decoded so far, not a crash); unknown/reserved bits
ignored; a packet shorter than 2 bytes is malformed → `null`.

Worked example (from the Bluetooth SIG structure, good unit-test vector):
`0C 04 1A 04 D2 04 00 0F 00 09 00 58 02` → flags 0x040C; speed 10.50 km/h;
distance 1234 m; incline 1.5 %; ramp 0.9 °; elapsed 600 s.

Reality note: machines vary. The maintainer's X22i via NordicFTMS/PowerTread is
the reference implementation to capture real packets from; expect some machines
to omit distance or to send incline only — the display and FIT layers must
handle absent fields as "— / don't write", never as 0.

## 6. FIT developer-field plan

Created in the data field via `createField()` (data fields never create a
recording session), declared for Garmin Connect charts in
`resources/fitcontributions.xml`, written via `setData()` in `compute()`.

| ID | Name | Type | Mesg | Units | Written when |
|---|---|---|---|---|---|
| 0 | `ftms_speed` | FLOAT | record | km/h | speed present |
| 1 | `ftms_incline` | FLOAT | record | % | incline present |
| 2 | `ftms_distance` | FLOAT | record | m | distance present (machine cumulative) |
| 3 | `ftms_power` | SINT16 | record | W | power present (bit 12) |
| 4 | `ftms_elevation_gain` | FLOAT | record | m | positive elevation present |
| 5 | `ftms_heart_rate` | UINT8 | record | bpm | machine HR present |
| 6 | `ftms_cadence` | FLOAT | record | rpm | bike cadence present (v0.2) |

Rationale: FLOAT for speed/incline (resolution finer than integers), machine
distance kept as the machine's cumulative counter (analysis can diff it;
session/lap aggregates are post-processing, not v0.1). Field budget: 7 record
fields is deliberately small — per-activity developer-data limits are shared
with any other CIQ fields the user runs (e.g. Stryd), and exceeding them makes
fields silently fail to record.

**Field budget — HARDWARE-VERIFIED 2026-11-30 (FR970, CIQ 6.0.4):** the
v0.2 build's 10 fields crashed the field on load — creating the **9th**
field threw `New Field out of memory for FIT data` in `FtmsFitWriter`
`initialize()` (CIQ_LOG, 2026-12-01T04:33Z). Eight is the ceiling on
that device. **Correction 2026-12-03 (maintainer question, docs
rechecked):** "8 fields" is an observation, not a documented limit, and
the count is not the mechanism. Two distinct limits actually govern:
(1) **Documented — bytes per message:** Garmin's `createField` API docs
cap a data field at **32 total bytes per message type** (apps: 256);
exceeding it throws exactly the `New Field out of memory for FIT data`
error we hit. The v0.2 field sizes (mostly FLOAT) put the crossing at
the 9th create. Budget in bytes: the current 7-field set is **23 B**
of 32 B (FLOAT 4 B ×5, SINT16 2 B, UINT8 1 B). (2) **Undocumented but
well-established — fields per activity:** ~**16 developer fields per
activity across all CIQ data fields combined** (long-standing forum
consensus, incl. other FIT-writing field developers; not in Garmin's
docs). This is the limit that binds when other recording fields (e.g.
Stryd) run in the same activity — whoever creates past it crashes.
Design rule: keep this field's set small in **both** currencies —
bytes ≤ 32 per message, and a modest field count so co-resident fields
keep their share of the 16. Consequences, implemented in v0.2.1: the writer holds
**7 fields total**; bike speed/power/distance **share** ids 0/3/2 with
the treadmill (one activity = one machine kind, so series stay pure
per activity); the separate bike ids 6–9 from v0.2 are abandoned (that
build never recorded an activity, so id 6 is safely reused for
cadence); optional fields (elevation gain, cadence) are created in
try/catch so a smaller budget degrades recording instead of crashing
the field. Do not add FIT fields casually — count them against 8.

**Field selection (v0.2.2, maintainer request 2026-11-30):** which
fields get created is a setting. Master switch `customFields` OFF
(default) = the default prioritized set (all 7, created in priority
order: speed, distance, incline, power, heart rate, elevation gain,
cadence). ON = individual `record*` toggles decide. Every create is
try/catch and every write null-guarded, so config and budget failures
degrade recording, never crash the field. The default set and this
behavior are documented for users in README "Getting started".

### Native override — recommendation: **developer-only for v0.1** (open, §9)

`createField()` supports `:nativeNum`, which asks consumers to treat a
developer field as a native one (record speed #13 / distance #3 / etc.).
Known facts: **Garmin Connect and the watch ignore nativeNum overrides**;
some third parties (notably for running power) honour them. Risks of turning it
on now: double-counting distance in tools that *do* honour it while the native
activity also has footpod/GPS distance, and quietly changing users' totals.
Recommendation: ship developer-only, gather real-world data, decide per-field
(speed is the safest candidate; distance the riskiest) with the maintainer.

## 7. Display

One data-field cell (works on every screen size/memory class). As
implemented (v0.2.x):

```
● FTMS: Connected        <- status dot (green subscribed / yellow
                            scanning-pairing-connected / red dropped /
                            grey starting) + status text
NordicFTMS  -62          <- paired machine: advertised name + RSSI;
                            before pairing: "auto (any FTMS)" or
                            "looking for: <filter>"; a rejected
                            machine's identity is cleared, a dropped
                            machine's is kept
12.34 km/h               <- big speed (or mph if displayMph is on)
5.0 %   3.21 km          <- treadmill: incline % + machine distance,
   ╱                     <-   with a slope line (blue up / orange down)
                            bike: cadence rpm + distance, power bar
245 W   32:10            <- power + machine elapsed time (mm:ss)
```

Absent values render as `--`. Status text is the pre-activity lifeline: most
pairing failures will be diagnosed from this line, so keep it honest and
specific (distinguish "not found" from "found but pairing failed" in the
manager's status string where the platform lets us).

## 8. BLE state machine

States: `IDLE → SCANNING → PAIRING → CONNECTED → SUBSCRIBED`, plus
`DISCONNECTED` (transient) → `SCANNING` if auto-reconnect is on.

1. **IDLE→SCANNING:** app start registers the FTMS profile; on
   `onProfileRegister` success (`STATE_IDLE`), `cleanupStalePairings()`
   unpairs any leftover devices from `Ble.getPairedDevices()` (so crashed
   sessions do not exhaust CIQ's pairing slot), then `setScanState(SCANNING)`.
   `onScanStateChange` surfaces scan-start failures (`status != SUCCESS`).
2. **SCANNING→PAIRING:** first scan result advertising service `0x1826` (via
   `getServiceUuids()`, `getServiceData(0x1826)` for AD `0x16`, or a
   `has :getRawData`-guarded TLV scan of raw AD bytes for `0x02`/`0x03`/`0x16`)
   that passes `deviceNameFilter` / the session ignore list → store the
   candidate, `setScanState(SCAN_STATE_OFF)`, and wait for
   `onScanStateChange(SCAN_STATE_OFF)` before calling `pairDevice(result)`.
   `pairDevice()` returning `null` or throwing immediately falls back through
   disconnect handling; a 12 s pairing timeout in `compute()` unpairs and
   rescans if `onConnectedStateChanged` never arrives.
3. **PAIRING→CONNECTED:** `onConnectedStateChanged(CONNECTED)` (also stopping
   the scanner if an already-paired device auto-connected while `STATE_SCANNING`).
   A 15 s subscribe timeout rejects stalled connections.
4. **CONNECTED→SUBSCRIBED:** get service 0x1826 → the data characteristic
   for the wanted kind (0x2ACD treadmill / 0x2AD2 bike; kind selection and
   the auto fallback rules are §2) → CCCD descriptor (0x2902) → write
   notify-enable `[0x01, 0x00]` → `onDescriptorWrite` success = SUBSCRIBED.
   Notifications arrive in `onCharacteristicChanged` and are parsed
   immediately.
5. **Any→DISCONNECTED:** `onConnectedStateChanged(DISCONNECTED)` (guarded so
   stale disconnect callbacks from a previously unpaired device cannot
   clobber a newer pairing) → clear device/characteristic refs, mark sample
   stale; if `autoReconnect`, back to SCANNING. Unpairing is **not** done on
   disconnect (the system keeps the pairing; re-scan finds it again), but is
   done on `onStop()` so CIQ's pairing slot is released cleanly at app exit.

Edge cases: profile registration failure (status ≠ SUCCESS → status text +
no scan); multiple FTMS machines nearby (first match wins; the name
filter is the escape hatch); **wrong-kind FTMS device wins the race**
(found on hardware 2026-11-30: a JetBlack Victory trainer — FTMS service
0x1826 but Indoor Bike Data 0x2AD2, no 0x2ACD — paired first and the field
sat bound to it): if the paired device has no FTMS service or lacks the
wanted kind's data characteristic (subject to the §2 auto rules), the
manager adds its advertised name to a session ignore list, unpairs, and
resumes scanning so the right machine can be picked
up; the ignore list is per-session (clears when the field restarts); machine already natively paired (CIQ pairing may
fail — status text should hint to unpair natively); treadmill sleeps mid-run
(distance counter may reset — parser/FIT treat distance as opaque cumulative,
display shows raw value); activity paused (keep connection; don't write stale
FIT values as new — `compute()` checks sample freshness, §FtmsDataField);
Bluetooth off on watch (callbacks simply never fire → "Scanning…" persists;
acceptable for v0.1, note in README FAQ later).

## 9. Open questions for the maintainer

1. **Native override:** developer-only (recommended for v0.1) vs. `:nativeNum`
   on speed/distance for third-party tools? Decide per field after first real
   FIT files are inspected.
2. ~~**v0.1 scope:** treadmill-only vs. bike too~~ — **Resolved 2026-11-30:**
   maintainer directed all-FTMS; Indoor Bike shipped in v0.2 with the
   machineType setting (§2). Kept here as history.
3. Session/lap summary fields (avg incline, FTMS distance total) in v0.1, or
   record-only? Currently record-only to keep the field budget small.
4. Exact pace-field unit basis and MET resolution (§5 TODOs) — verify against
   the FTMS specification document before relying on either field.

## 10. Testing plan

**No hardware / no SDK:**
- XML well-formedness of manifest/resources; jungle/manifest cross-references;
  parser logic review against §5, including the worked example by hand.

**With SDK, no hardware:**
- `monkeyc` compile for fr970 (new) **and** fr945 or fenix6 (floor) — both
  must pass; a floor-only failure is a release blocker, not a warning.
- Parser unit tests (Monkey C `(:test)` or an off-device port) with vectors:
  the §5 worked example; speed-only packet (flags 0x0000); all-bits packet;
  truncated packets at every field boundary; incline-negative packet
  (X22i goes to −6 %: sint16 handling is the highest-risk line in the parser).
- Simulator: field renders in a Treadmill activity layout; settings changes
  apply; FIT file from a simulated activity inspected for developer fields
  (monkeygraph / FIT SDK) — note simulator BLE needs an nRF52 dongle, so
  end-to-end BLE in sim is optional, not assumed.

**With hardware:**
- Maintainer: FR970 + X22i (NordicFTMS/PowerTread): full run, incline sweep
  −6 % → +40 %, pause/resume, treadmill sleep/wake, FIT inspection in Garmin
  Connect + raw FIT decode naming both the developer fields and native fields.
- Older device: a fenix 6 / FR945-class watch on the same treadmill — pairing,
  memory headroom (no OOM over a 1 h activity), reconnect after walking out of
  range.
- Interference: phone also connected to the treadmill (does the machine allow
  two centrals?), Stryd fields active in the same activity (FIT field budget).

## 11. Roadmap

- **v0.1** — this spec: treadmill record-only data field, broad devices.
- **v0.2** — Indoor Bike Data (0x2AD2) + machineType setting incl. auto-by-sport
  (**implemented 2026-11-30**, ahead of the original plan, at the maintainer's
  direction; default flipped to auto the same evening, also his call).
  Also landed in the v0.2.x line: configurable recorded FIT fields
  (master switch + per-field toggles, §6) and the device-identity display
  (paired machine name + RSSI, §7).
  Still open from the original v0.2 sketch: revisit §6 override question for
  bike power (cadence/power are native-adjacent), Cross Trainer (0x2ACE) if
  demand appears; Fitness Machine Feature/Status reads for better status
  display.
- **v0.3 (future, gated)** — control: Control Point writes to follow Garmin
  workout targets / GPX grade. Requires an explicit maintainer decision,
  safety review (a field that can set belt speed is a different risk class),
  and probably a separate app type. Not implied by anything in v0.1/v0.2.
  **Reframed 2026-12-03:** the maintainer decision has been taken in a
  narrower form — control arrives only bridge-mediated, per §12. Direct
  Control Point writes by the field remain out of scope; the original
  sketch above is kept as history.

## 12. Bridge mode — the iFit trainer project interface (added 2026-12-03)

**Status: design, maintainer-directed 2026-12-03. No bridge-mode code
exists yet. This section is the interface contract between this field and
the bridge; the bridge itself is specified by the trainer project.**

### Why a bridge exists

§4 documents the wall: current-generation Garmin watches silently drop
advertisements from unbonded Resolvable Private Addresses, and the X22i
console's Android stack advertises NordicFTMS from a rotating RPA. The
console is therefore undiscoverable to any Connect IQ field — verified
with two independent fields (§4) — and no app-side workaround exists: a
peripheral whose advertisements never arrive cannot be paired or bonded.
The bridge routes around the wall: an intermediary the watch *can*
discover, which reaches the console over a channel that works.

### Architecture

The bridge is an **ESP32** device belonging to the maintainer's separate
**iFit trainer project** (not this repo). Three legs:

- **Console leg — WiFi.** NordicFTMS exposes a network channel; the
  bridge consumes the console's advertised data (speed, incline,
  distance, …) and issues control over WiFi. Bluetooth is not used on
  this leg, so the console's single BLE connection stays free for
  phone apps.
- **Measurement leg — the trainer project itself.** The trainer project
  independently knows the treadmill's *measured* speed and incline
  (ground truth), as distinct from the values the console *advertises*.
  How it measures them is the trainer project's own concern, specified
  there.
- **Watch leg — BLE peripheral.** The bridge advertises the FTMS
  service (0x1826, Treadmill Data 0x2ACD) from a **static random or
  public address** — the address classes Garmin's scan layer delivers
  (§4) — carrying the console's advertised stream in standard FTMS
  format, so the field's existing pairing/parsing path works unchanged.
  A second, project-defined **bridge service** carries the measured
  stream and the control channel (below).

### Two modes of this field

- **Standalone (default, unchanged):** the free, open-source,
  recording-only FTMS field described by §§1–11. Any FTMS machine, no
  bridge required, the §6 default field set.
- **Bridge mode:** entered when the paired device is the bridge,
  detected by its advertised identity (bridge device name and/or the
  bridge service UUID — concrete identifiers TBD with the protocol
  layout below). In bridge mode the field additionally displays and
  records the **measured** speed/incline alongside the advertised
  values, and the control path below becomes available.

### FIT budget in bridge mode

§6's budgets bind: a data field gets **32 bytes per message**
(documented) and the activity shares **~16 developer fields across all
CIQ fields** (undocumented, well-established). The standalone set
already uses 7 fields / 23 B; naively adding both measured fields
(9 fields / 31 B) would fit the byte cap but leave only 7 of the
activity's ~16 field slots for every other recording field in the
activity (Stryd and friends) — the shared pool, not the byte cap, is
the binding constraint. Bridge mode therefore allocates a **different
set of 7** (26 B), chosen at `initialize()` — field creation precedes
any BLE connection, and the bridge's configured name/filter identifies
the mode at startup:

| ID | Name | Stream |
|---|---|---|
| 0 | `ftms_speed` | advertised (shared ids, as today) |
| 1 | `ftms_incline` | advertised |
| 2 | `ftms_distance` | advertised |
| 3 | `ftms_power` | advertised |
| 6 | `ftms_cadence` | advertised |
| 7 | `ftms_measured_speed` | measured (new) |
| 8 | `ftms_measured_incline` | measured (new) |

Not created in bridge mode: `ftms_heart_rate` (id 5 — a pass-through
that duplicates the watch's native HR recording) and
`ftms_elevation_gain` (id 4 — derived from incline × distance,
recomputable in post). Ids 7 and 8 are new: ids are append-only per
§6 convention, and neither budget cares about id values — the bridge
set totals 7 fields / 26 B, inside both limits with margin. The two
new names are proposed; they freeze once first shipped.

### Control — maintainer decision (2026-12-03)

This section is the explicit maintainer decision that `AGENTS.md`
constraint 1 and §11's v0.3 gate require, scoped as follows:

- The field **never** writes the FTMS Control Point (0x2AD9) or any
  other characteristic of a fitness machine, in any mode. §2's non-goal
  stands for direct machine control.
- In **bridge mode only**, the field may send **target requests**
  (e.g. desired speed/incline) to the bridge over the bridge service.
  The bridge — the trainer project's own hardware, on the maintainer's
  own treadmill — validates and clamps requests against its own limits
  and issues the actual control to NordicFTMS over WiFi.
- Rationale: the standalone field's risk class is unchanged; the bridge
  is the safety boundary (the single component that talks to the
  machine, with its own limits and its own fail-safe on link loss —
  specifics are the trainer project's to specify); workout-following
  logic lives in the trainer project, not in a data field.
- Control UI/UX in the field is **TBD** with implementation: a data
  field's interaction surface is minimal, and it may be that the field
  only *displays* trainer state while targets originate in the trainer
  project. The protocol must not assume a watch-originated target until
  that is decided.

### The bridge protocol is public

The maintainer intends to publish the iFit trainer project as open
source once it is proven, linking to this field as its **Garmin
gateway**. The bridge interface is therefore specified here as a
**public, versioned protocol**, not a private arrangement: the bridge
service UUID(s), the measured-data characteristic format, the control
message format, and the bridge's advertised identity are to be fixed in
this section before implementation, and changed afterwards only with a
dated spec note. Any conforming bridge — not only the maintainer's —
should be able to put this field into bridge mode.

### Open items for the protocol layout (TBD)

- Bridge service + characteristic UUIDs (128-bit, project namespace).
- Measured-data characteristic: exact fields and resolutions
  (proposed: mirror the Treadmill Data flag layout for the
  speed/incline subset, so existing parser patterns apply) and update
  rate.
- Control messages: target speed/incline encoding, trainer-state
  readback, link-loss semantics on the watch side.
- Advertised identity: bridge name, and whether the bridge service
  UUID is in the advertisement (affects discovery via §8's
  `advertisesFtms` path).
- Whether bridge mode is selected purely by identity match, or also
  needs an explicit user setting as an override.

## Sources checked for this version (2026-11-30)

- Garmin Connect IQ API docs: `Toybox.BluetoothLowEnergy` (classes/methods
  "Since: API Level 3.1.0", `registerProfile` contract, max-profile behaviour),
  `Toybox.FitContributor` / data-field `createField()` (MoxyField sample
  pattern: `createField` in `initialize()`, `setData()` in `compute()`),
  CIQ 3.1 BLE device announcement (device list in §4).
- Bluetooth SIG GATT Specification Supplement structure for Treadmill Data
  (0x2ACD): flag order, field types and resolutions in §5 (via the SIG's
  published YAML structure).
- Garmin SDK Manager device list (180 devices, 2026-12-01): manifest
  product-ID verification in §4.

**Sources added 2026-12-03 (for §4's RPA finding and §12):**

- Garmin forum bug report — "fēnix 8: BLE scan drops advertisements
  from Resolvable Private Addresses of unpaired peripherals":
  https://forums.garmin.com/developer/connect-iq/i/bug-reports/fenix-8-ble-scan-never-returns-advertisements-from-peripherals-using-a-resolvable-private-address
  (sniffer-verified on fēnix 8 and Instinct 3 Solar; the maintainer
  added FR970 + NordicFTMS evidence, incl. the FTMSTreadmill control,
  to this thread 2026-12-03.)
- Garmin forum bug report — advertising-layer parsing bug (trailing
  16-bit UUID list truncated below `getRawData`/`getServiceUuids`):
  https://forums.garmin.com/developer/connect-iq/i/bug-reports/connect-iq-ble-advertising-layer-parsing-bug-prevent-many-devices-to-function-properly-paired-or-not-paired-toybox-bluetoothlowenergy-scanresult-getrawdata-getservicedata-getserviceuuids-are-broken
