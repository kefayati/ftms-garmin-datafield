# Contributing

Thanks for helping build an open FTMS data field for Garmin devices.
This project is Apache-2.0 licensed; contributions are accepted under the same
license.

## Before you start

- Read [SPEC.md](SPEC.md) — the living specification, including the MVP scope,
  the device/API support matrix, and the open questions.
- If you are a coding agent (Claude, Gemini, Copilot, or any other), read
  [AGENTS.md](AGENTS.md) first. It is the canonical instruction file for this
  repo; the per-tool files (`CLAUDE.md`, `GEMINI.md`,
  `.github/copilot-instructions.md`) only point to it.

## Ground rules

- **Recording only.** No FTMS Control Point writes (no setting speed/incline)
  in the MVP line. See `SPEC.md` roadmap before proposing control features.
- **minApiLevel stays 3.1.0** unless the maintainer decides otherwise in
  `SPEC.md`. That means classic, untyped Monkey C and no APIs newer than
  CIQ 3.1.0 — the one documented exception pattern is an existence-guarded
  (`has`) call recorded in `SPEC.md`. Older-device support is a feature,
  not an accident.
- **Keep it small.** Data-field memory on older devices is tiny. Justify any
  new dependency, buffer, or FIT field in the change description.
- **FIT field IDs/names are stable** once shipped. Propose changes in
  `SPEC.md` first.

## Workflow

1. Fork / branch from `main`.
2. Make the change, keeping commits logical and cleanly separated
   (scaffolding vs. implementation vs. docs).
3. Verify at the highest rung you can, and say which rung in your PR:
   structural review → `monkeyc` compile (one new + one API-3.1-floor device)
   → simulator → physical device + FTMS machine. Never claim a rung you
   didn't actually run.
4. Update `SPEC.md` in the same change whenever behaviour, device support, or
   FIT fields change.
5. Open a PR describing: what changed, why, what you verified, and any
   `// TODO: verify against SDK` items you left or resolved.

## Building

You need the Garmin Connect IQ SDK and a developer key:

```sh
monkeyc -d fr970 -f monkey.jungle -o bin/ftms-fr970.prg -y <developer_key.der>
monkeyc -d fr945 -f monkey.jungle -o bin/ftms-fr945.prg -y <developer_key.der>
```

Sideload by copying the `.prg` to the device's `GARMIN/APPS` folder, or publish
through the Connect IQ store (maintainer only).

## Reporting bugs

Include: device + firmware, Connect IQ version if shown, treadmill/machine and
how it exposes FTMS, the activity type used, and — most valuable of all — the
activity FIT file or a raw Treadmill Data packet capture if you can get one.
