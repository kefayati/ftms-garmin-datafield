# Store listing draft

Draft copy for the Connect IQ Store listing. Current state / living
document — last updated 2026-12-17.

## Name

FTMS Data Field

## Short description

Speed, pace, incline, distance, and power from FTMS treadmills and
indoor bikes — displayed on the watch and recorded to the activity.

## Full description

FTMS Data Field connects to Bluetooth fitness machines that speak the
Fitness Machine Service (FTMS) — treadmills and indoor bikes — and
shows what the machine reports, live, in a full-screen data field:

- Pace center stage on a treadmill (speed on a bike), with speed and
  incline (or cadence and power) alongside
- Slope and power band, distance and elapsed time
- The connected machine's name and signal strength, with connection
  state shown by header color; retained values grey out when the
  link drops so last-known numbers never look live
- Units follow the watch profile (mph/mi or km/h/km)
- Machine speed, incline, distance, power, and cadence recorded to
  the activity as developer fields, charted in Garmin Connect;
  the recorded set is configurable in settings and kept lean by
  default so the field coexists with other data fields
- Disconnect gaps are marked in the recording instead of freezing
  at the last values

The field is read-only: it never sends control commands to the
machine. It pairs with the first FTMS machine it finds, or with a
specific machine name set in settings, and reconnects automatically.

Open-source (Apache-2.0): https://github.com/kefayati/ftms-garmin-datafield

## What's new (first release)

First release.

## Listing checklist

- [ ] Category: Data Fields
- [ ] Icon: docs/store-icon-512.png (512x512)
- [ ] Screenshots: connected treadmill view, scanning view, bike view
      (capture on FR970; simulator captures acceptable for shapes
      not on hand)
- [ ] Support email / website: repository issues
- [ ] Privacy: no data collection; BLE used only to read the machine
