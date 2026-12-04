# Parser test vectors

Reference vectors for `TreadmillParser` (see SPEC.md §5). Use these in Monkey C
unit tests once an SDK is available, or in any off-device port of the parser.
All byte strings are the raw notification value, flags first, little-endian.

## 1. SIG worked example
Bytes: `0C 04 1A 04 D2 04 00 0F 00 09 00 58 02`
Flags `0x040C` (bits 2, 3, 10; bit 0 = 0 so speed is present) →
speed 10.50 km/h, distance 1234 m, incline 1.5 %, ramp angle 0.9 °,
elapsed 600 s. No other keys.

## 2. Speed only
Bytes: `00 00 E8 03`
Flags `0x0000` → speed present (bit 0 == 0): 10.00 km/h. No other keys.

## 3. Negative incline (X22i goes to −6 %)
Bytes: `09 00 C4 FF C4 FF`
Flags `0x0009` (bit 0 = 1 suppresses speed; bit 3 sets incline + ramp) →
incline −6.0 %, ramp angle −6.0 °. Exists specifically to catch
unsigned/sint16 mistakes: `0xFFC4` must decode as −60, not 65476.

## 4. Truncated packet
Bytes: `04 00 E8 03 01`
Flags `0x0004` (bit 2: distance) with bit 0 = 0, so speed comes first:
speed 10.00 km/h decodes, then distance has only 1 of its 3 bytes →
result contains `:speedKmh` only, no `:distanceM`, and must not crash.

## 5. Malformed
Bytes: `01` (single byte), and the empty array → both return `null`.

## 6. Power present
Bytes: `01 10 32 00 C8 00`
Flags `0x1001` (bit 0 = 1: no speed; bit 12: force + power) →
forceOnBelt 50 N, power 200 W.

## 7. Indoor Bike Data (0x2AD2) — full common set

Bytes: `54 0A C4 09 B4 00 39 30 00 C8 00 91 08 07`
Flags `0x0A54` (bit 0 = 0: speed present; bit 2 cadence; bit 4 distance;
bit 6 power; bit 9 heart rate; bit 11 elapsed) →
speed 25.00 km/h, cadence 90.0 rpm, distance 12345 m, power 200 W,
heart rate 145 bpm, elapsed 1800 s. Validated by Python mirror of
IndoorBikeParser on 2026-11-30 (all 14 bytes consumed).
