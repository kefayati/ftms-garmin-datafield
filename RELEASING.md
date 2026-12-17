# Releasing

How a version gets from this repo to the Connect IQ Store.
(Current state / living document — last updated 2026-12-17.)

## State as of 2026-12-17

Motivation: developer fields only chart in Garmin Connect for the
store-registered app (sideloaded builds write a zero application ID,
so Connect offers no charts for them; the data is in the FIT file
regardless). Store publication is what turns on Connect charting.

Done:
- Launcher/store icon replaced (512x512 master, legible at 26 px).
- All 38 manifest products cross-checked against a shipping BLE data
  field's product list — every product is BLE-capable.
- Listing copy drafted in docs/store-listing.md.
- Compiles clean for fr970, fr945, and vivoactive4.

Open:
- Export (.iq) build proof: needs SDK Manager device definitions for
  all manifest products (copied definitions are not exportable —
  monkeyc: "No exportable devices are supported by the project").
  CI fetches them with connect-iq-sdk-manager-cli; locally they come
  from SDK Manager on a machine signed in to the maintainer account.
- Runtime fit on 32 KB-datafield devices (vivoactive4 class):
  unverified; trim the product list or verify before first upload.
- THE developer key (below), agreement hash, secrets or VM route.
- Screenshots for the listing.

## The shape of it

Garmin offers **no API for Connect IQ Store submission** — uploading a new
version is a manual action in the Garmin developer dashboard. So the
pipeline automates everything up to that point:

```
git tag vX.Y.Z  →  GitHub Actions builds the signed .iq package
                →  .iq attached to the GitHub Release
                →  maintainer downloads it and uploads it in the
                   Garmin developer dashboard (manual, by design —
                   AGENTS.md: the maintainer approves store submissions)
```

The build itself is `scripts/build-release.sh` (`monkeyc -e -r`, an export
build covering every product in `manifest.xml`). It runs the same way
locally and in CI. Device definitions for the manifest's products are
fetched headlessly with the open-source
[connect-iq-sdk-manager-cli](https://github.com/lindell/connect-iq-sdk-manager-cli)
(Garmin's downloads are account-gated; the CLI logs in with the
maintainer's Garmin account — the same account that owns the store
listing).

## Direction noted (maintainer, 2026-12-01)

First-release setup is **deferred** — no secrets are configured yet.
When it happens, the maintainer expects to run it from a VM (this dev
VM or another) rather than wiring up GitHub Actions first, with
**browser automation** driving the Garmin dashboard upload step. The
GitHub Actions workflow below stays as built (it remains the clean
path for repeatable tag builds); a VM-driven variant would reuse
`scripts/build-release.sh` unchanged and automate the dashboard in a
signed-in browser session. Record the chosen route here when it's set
up.

## One-time setup

1. **Choose THE developer key — read this first.** The developer key that
   signs the *first* uploaded version is bound to the app permanently:
   every future update must be signed with the same key, and losing it
   means losing the ability to update the app. Use the maintainer's
   long-term key (SDK Manager → developer key from his own Garmin
   developer setup), **not** a throwaway key generated for sideload
   testing. Back the `.der` up in a password manager before proceeding.
2. **Garmin agreement hash:** locally, run
   `connect-iq-sdk-manager agreement view`, read the agreement, note the
   acceptance hash it prints.
3. **Repository secrets** (GitHub → Settings → Secrets and variables →
   Actions):
   - `GARMIN_USERNAME` / `GARMIN_PASSWORD` — the maintainer's Garmin
     account (used only for SDK + device downloads in CI).
   - `CIQ_AGREEMENT_HASH` — from step 2.
   - `CIQ_DEVELOPER_KEY_B64` — `base64 -w0 developer_key.der` of THE key
     from step 1.
4. Sanity-run the workflow once via **Actions → Release → Run workflow**
   (a `workflow_dispatch` build; it produces the .iq as a workflow
   artifact without touching a release).

## Cutting a release

1. Make sure the pre-submission gates below are green.
2. `git tag vX.Y.Z && git push origin vX.Y.Z` — CI builds the .iq and
   attaches it to the GitHub Release for the tag. (The version string
   itself lives in the tag and in the store listing; `manifest.xml`
   carries no version field.)
3. Download `ftms-garmin-datafield.iq` from the GitHub Release.
4. Garmin developer dashboard (apps.garmin.com → your apps → FTMS Data
   Field): upload the .iq as a new version, set the version number to
   match the tag, write the changelog, submit for review.
5. Note the store approval / live version in this file's history (commit
   message or SPEC.md §10) once Garmin approves it.

## Pre-submission gates (first store submission)

- [ ] **Real launcher icon.** `resources/launcher_icon.png` is still the
      bootstrap placeholder glyph — replace before submitting.
- [ ] **BLE supported-devices check.** Confirm every product in
      `manifest.xml` appears in BluetoothLowEnergy's supported-devices
      list for data fields (SPEC.md §4). Product IDs themselves were
      verified against the SDK device list on 2026-12-01.
- [ ] **Hardware confirmation** of the current build on the FR970
      (treadmill binds the X22i; indoor-bike binds the trainer) — SPEC.md
      §10 ladder.
- [ ] THE developer key (setup step 1) is the one in the CI secret and
      backed up offline.

## Notes

- Per-device `.prg` sideload builds for testing stay the manual flow in
  README "Building" — the pipeline's job is only the store package.
- If Garmin's agreement text changes, CI login will fail on the hash:
  re-run setup step 2 and update the secret.
