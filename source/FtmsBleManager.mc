using Toybox.Application as App;
using Toybox.BluetoothLowEnergy as Ble;
using Toybox.Lang;
using Toybox.System;

//! BLE state machine for one FTMS machine (treadmill or indoor bike).
//!
//! States (see SPEC.md section 8):
//!   STATE_IDLE -> STATE_SCANNING -> STATE_PAIRING -> STATE_CONNECTED
//!   -> STATE_SUBSCRIBED; STATE_DISCONNECTED is transient and returns to
//!   STATE_SCANNING when auto-reconnect is enabled.
//!
//! Which machine kind we bind is decided by the machineType setting:
//!   MODE_TREADMILL / MODE_BIKE — bind that kind only; a paired device
//!     without the matching data characteristic is rejected (session
//!     ignore list + unpair + rescan).
//!   MODE_AUTO — prefer the kind implied by the activity's sport (fed
//!     in via setSportPreference() from the data field's compute()).
//!     Cross-kind fallback (bind the other kind when the preferred
//!     characteristic is absent) applies ONLY while the sport is
//!     unknown; once the sport is known, a device lacking the wanted
//!     characteristic is the wrong machine and is rejected like in the
//!     fixed modes. Hardware lesson 2026-12-01: with an unconditional
//!     fallback, a Treadmill activity happily bound a bike trainer
//!     (and showed the bike layout) because it won the pairing race.
//!
//! Advertisement matching is tiered, because Connect IQ scans
//! PASSIVELY: scan-response data is never received, so a machine that
//! puts its name and/or the FTMS service UUID only in its scan
//! response is anonymous to us — no name, no UUIDs. (Confirmed in
//! Garmin's developer forums; observed on hardware 2026-12-01/02 with
//! a NordicFTMS bridge: the phone connects and sees 0x1826 in the
//! GATT, the watch's scan results never show either.) Tiers:
//!   1. Advertisement carries the FTMS UUID and the name passes the
//!      filter / ignore list — pair (the normal path).
//!   2. A configured name filter matches the advertised name even
//!      though the FTMS UUID is not in the advertisement — pair and
//!      verify after connecting.
//!   3. Blank filter: after a grace period with no tier-1/2 match,
//!      pair the strongest NAMELESS advertiser and verify after
//!      connecting. Verification is the existing subscribe path: no
//!      FTMS service / no data characteristic for the wanted kind
//!      means reject (unpair + session ignore by advertisement
//!      signature + rescan). Anonymous discovery is scoped to the
//!      START of the activity (before the timer starts, plus a short
//!      window after) — mid-activity there is nothing to discover,
//!      only a known machine to reconnect to. A fallback device that
//!      verifies is remembered by signature, so reconnects re-match
//!      it immediately instead of waiting out the grace period again;
//!      an indistinguishable ("|") verified device reconnects by
//!      re-running the verify cycle, which is a reconnect, not
//!      discovery, and stays available all activity.
//!
//! The manager owns the latest parsed sample, stamped with
//! :machineKind (:treadmill / :bike). Parsing happens here, in the BLE
//! callback path — never in compute()/onUpdate().
//! Recording only: this class never writes to any FTMS characteristic.
//! The only descriptor write is the CCCD notify-enable subscription.
class FtmsBleManager {

    const STATE_IDLE = 0;
    const STATE_SCANNING = 1;
    const STATE_PAIRING = 2;
    const STATE_CONNECTED = 3;
    const STATE_SUBSCRIBED = 4;
    const STATE_DISCONNECTED = 5;

    const MODE_TREADMILL = 0;
    const MODE_BIKE = 1;
    const MODE_AUTO = 2;

    // Connect-and-verify fallback tuning (see class header): how long
    // a scan round runs on advertisement matching alone before an
    // anonymous candidate is tried, how strong that candidate must
    // be, and how many anonymous attempts one session gets.
    const ANON_GRACE_MS = 10000;
    // −100 dBm: the X22i's NordicFTMS advertises at about −94 dBm at
    // the watch (measured 2026-12-02) — a "sane" floor like −80
    // excludes the very machine this fallback exists for. The pool
    // cap + signature dedupe bound the cost of hearing weak junk.
    const ANON_MIN_RSSI = -100;
    const ANON_POOL_SIZE = 10;  // strongest nameless sightings kept per scan round
    // Anonymous discovery closes this long after the activity timer
    // starts (pairing before the start is unbounded — that is the
    // normal setup flow). No attempt-count budget: the window is
    // the bound. Reconnects to a verified machine are exempt.
    const DISCOVERY_AFTER_START_MS = 60000;
    // A candidate that accepts pairDevice() but never completes the
    // connection (observed on hardware 2026-12-02: the field sat in
    // PAIRING indefinitely) must not wedge the field: pairing and
    // verification are timeout-guarded, driven from compute().
    const PAIR_TIMEOUT_MS = 12000;
    const VERIFY_TIMEOUT_MS = 15000;

    // FTMS UUIDs (128-bit forms of 0x1826 / 0x2ACD / 0x2AD2 / 0x2902).
    const FTMS_SERVICE_UUID_STRING = "00001826-0000-1000-8000-00805f9b34fb";
    const TREADMILL_DATA_UUID_STRING = "00002acd-0000-1000-8000-00805f9b34fb";
    const BIKE_DATA_UUID_STRING = "00002ad2-0000-1000-8000-00805f9b34fb";
    const CCCD_UUID_STRING = "00002902-0000-1000-8000-00805f9b34fb";


    hidden var _state;
    hidden var _statusText;
    hidden var _device;
    hidden var _dataChar;
    hidden var _latestSample;
    hidden var _sampleCount;
    hidden var _nameFilter;
    hidden var _autoReconnect;
    hidden var _deviceName;
    hidden var _deviceRssi;
    hidden var _ignoredNames;
    hidden var _mode;
    hidden var _sportPreference;  // :treadmill / :bike / null (from activity sport)
    hidden var _machineKind;      // :treadmill / :bike once bound, else preference/default
    hidden var _scanStartMs;      // System.getTimer() when the current scan round began
    hidden var _anonCandidates;   // nameless ScanResults kept this round (strongest few)
    hidden var _anonCandidateRssis; // parallel to _anonCandidates
    hidden var _anonCandidateSigs;  // parallel to _anonCandidates
    hidden var _anonAttempts;     // anonymous pair attempts this session
    hidden var _anonRejectedSigs; // signatures verified as not-our-machine
    hidden var _pendingVerifySig; // signature of the fallback pair awaiting verification
    hidden var _verifiedSig;      // signature of a verified fallback device (reconnect match)
    hidden var _pendingSinceMs;   // when the current pairing / verification began
    hidden var _anonFastRetry;    // shorten the next grace period after a failed attempt
    hidden var _anonEpisode;      // draining the pooled candidates, strongest first
    hidden var _timerStartMs;     // when the activity timer first ran (null before)
    hidden var _anonVerifiedOnce; // a fallback device verified this session

    function initialize(nameFilter, autoReconnect, mode) {
        _state = STATE_IDLE;
        _statusText = "Starting";
        _deviceName = null;
        _deviceRssi = null;
        _device = null;
        _dataChar = null;
        _latestSample = null;
        _sampleCount = 0;
        _nameFilter = nameFilter;
        _autoReconnect = autoReconnect;
        _ignoredNames = [];
        _mode = (mode != null) ? mode : MODE_AUTO;
        _sportPreference = null;
        _machineKind = null;
        _scanStartMs = 0;
        _anonCandidates = [];
        _anonEpisode = false;
        _anonCandidateRssis = [];
        _anonCandidateSigs = [];
        _anonAttempts = 0;
        _anonRejectedSigs = [];
        _pendingVerifySig = null;
        _verifiedSig = null;
        _pendingSinceMs = null;
        _anonFastRetry = false;
        _anonEpisode = false;
        _timerStartMs = null;
        _anonVerifiedOnce = false;
        _diagFrozen = null;
        if (DEBUG_SCAN_LOG) {
            // A breadcrumb from a previous session that never got
            // cleared by a clean stop = that session died mid-run.
            try {
                var v = App.Storage.getValue("ftmsDiagCrumb");
                if (v != null && v instanceof String) {
                    _diagFrozen = v;
                }
            } catch (e) {
                // Storage unavailable — breadcrumb is best-effort.
            }
        }
    }

    //! TEMP diagnostic: persist a one-line snapshot of where the
    //! fallback machinery is (attempts, phase, uptime, ads heard,
    //! queue left). Written ~1 Hz from the data field's compute();
    //! cleared on a clean app stop, so whatever survives a crash is
    //! shown on the next launch as the "last:" line.
    function writeDiagBreadcrumb() {
        if (!DEBUG_SCAN_LOG) {
            return;
        }
        var phases = ["id", "sc", "pr", "cn", "sb", "dc"];
        var phase = (_state >= 0 && _state < phases.size())
            ? phases[_state] : "?";
        var crumb = "a" + _anonAttempts + " " + phase + " "
            + (System.getTimer() / 1000) + "s n" + _diagTotal
            + " q" + _anonCandidates.size()
            + " b" + ((_diagBondState != null) ? _diagBondState : "-");
        try {
            App.Storage.setValue("ftmsDiagCrumb", crumb);
        } catch (e) {
            // Best-effort only.
        }
    }

    function clearDiagBreadcrumb() {
        try {
            App.Storage.deleteValue("ftmsDiagCrumb");
        } catch (e) {
            // Best-effort only.
        }
    }

    function getDiagFrozen() {
        return _diagFrozen;
    }

    function getState() {
        return _state;
    }

    function getStatusText() {
        return _statusText;
    }

    //! Advertised name of the machine we paired with (captured from the
    //! scan result at pairing time; Ble.Device itself does not reliably
    //! expose a name). Null until a machine has been picked up. Kept
    //! across genuine disconnects so the field can show what dropped;
    //! cleared when a device is rejected as the wrong machine kind, so
    //! a rejected machine never displays as the current one.
    function getDeviceName() {
        return _deviceName;
    }

    //! RSSI (dBm) of the advertisement we paired with, or null.
    function getDeviceRssi() {
        return _deviceRssi;
    }

    //! Latest parsed sample dictionary (stamped :machineKind), or null.
    function getLatestSample() {
        return _latestSample;
    }

    //! Monotonic count of parsed samples; the data field uses changes in
    //! this counter as a freshness signal for FIT writes.
    function getSampleCount() {
        return _sampleCount;
    }

    //! The kind we are bound to (:treadmill / :bike); before binding,
    //! the kind we intend to bind (sport preference in auto mode, else
    //! the configured mode; treadmill as the final default).
    function getMachineKind() {
        if (_machineKind != null) {
            return _machineKind;
        }
        return preferredKind();
    }

    //! Fed by the data field's compute(info) (~1 Hz): whether the
    //! activity timer is running (Activity.TIMER_STATE_ON, compared
    //! on the caller's side). The first "running" latches the
    //! discovery window's closing time.
    function setTimerRunning(isRunning) {
        if (isRunning && _timerStartMs == null) {
            _timerStartMs = System.getTimer();
        }
    }

    //! May an anonymous connect-and-verify attempt start now?
    //! Reconnects (a fallback device verified earlier this session)
    //! always may. Discovery may until the post-start window closes.
    hidden function discoveryAllowed() {
        if (_anonVerifiedOnce) {
            return true;
        }
        if (_timerStartMs == null) {
            return true;
        }
        return (System.getTimer() - _timerStartMs) < DISCOVERY_AFTER_START_MS;
    }

    //! Fed by the data field's compute(info): the machine kind implied
    //! by the activity's sport (:treadmill / :bike), or null when the
    //! sport implies neither. Only consulted in MODE_AUTO.
    //!
    //! Late resolution: if we already bound the OTHER kind under the
    //! unknown-sport fallback and the sport now resolves against that
    //! binding, drop it and rescan for the right machine. (The device
    //! is NOT added to the ignore list — it is only wrong for this
    //! activity, not wrong in general.)
    function setSportPreference(kind) {
        _sportPreference = kind;
        if (_mode == MODE_AUTO && kind != null && _machineKind != null
            && _machineKind != kind && _device != null) {
            System.println("FTMS: sport resolved to " + kind
                + " but bound to " + _machineKind + " — unbinding");
            _statusText = "Wrong machine";
            _deviceName = null;
            _deviceRssi = null;
            try {
                Ble.unpairDevice(_device);
            } catch (e) {
                System.println("FTMS: unpairDevice failed: " + e.getErrorMessage());
            }
            handleDisconnect();
        }
    }

    hidden function preferredKind() {
        if (_mode == MODE_BIKE) {
            return :bike;
        }
        if (_mode == MODE_AUTO && _sportPreference != null) {
            return _sportPreference;
        }
        return :treadmill;
    }

    //! Register the (single) FTMS profile — one service, both data
    //! characteristics. Call once, from the app. The scan starts from
    //! onProfileRegistered() on success.
    function registerProfile() {
        var profile = {
            :uuid => Ble.stringToUuid(FTMS_SERVICE_UUID_STRING),
            :characteristics => [
                {
                    :uuid => Ble.stringToUuid(TREADMILL_DATA_UUID_STRING),
                    :descriptors => [Ble.stringToUuid(CCCD_UUID_STRING)]
                },
                {
                    :uuid => Ble.stringToUuid(BIKE_DATA_UUID_STRING),
                    :descriptors => [Ble.stringToUuid(CCCD_UUID_STRING)]
                }
            ]
        };
        // EXPERIMENT (2026-12-02, maintainer-approved): on API
        // 5.1.0+ devices, pair with CONNECTION_STRATEGY_SECURE_PAIR_BOND
        // so bonding happens as part of pairing. Bonding stores the
        // peer's identity key — the mechanism that lets a central
        // resolve rotating private addresses, the NordicFTMS
        // maintainer's prime suspect for Garmin pairing failures.
        // Question under test: do connections that hang under the
        // default strategy complete under this one? Set globally
        // here for the experiment; a production version would scope
        // it to fallback pairs. has-guarded — older devices keep the
        // default strategy and today's behavior.
        if (Ble has :setConnectionStrategy) {
            try {
                Ble.setConnectionStrategy(Ble.CONNECTION_STRATEGY_SECURE_PAIR_BOND);
                System.println("FTMS: connection strategy = SECURE_PAIR_BOND");
            } catch (e) {
                System.println("FTMS: setConnectionStrategy failed: " + e.getErrorMessage());
            }
        }
        try {
            Ble.registerProfile(profile);
        } catch (e) {
            _statusText = "Profile failed";
            System.println("FTMS: registerProfile failed: " + e.getErrorMessage());
        }
        // NOTE (2026-12-02): do NOT register a second profile for the
        // GAP service (0x1800) to read the peer's Device Name — the
        // attempt crashed the app at startup on the FR970 with
        // "Profile Registration Unhandled Error" (uncatchable; CIQ
        // reserves the system services). Peer identity for anonymous
        // candidates is the FTMS verification itself, plus the raw
        // advertisement fingerprint in the diagnostic display.
    }

    function startScanning() {
        _state = STATE_SCANNING;
        _statusText = "Scanning";
        // Each scan round restarts the fallback grace period and the
        // anonymous-candidate tracking: advertisement matching always
        // gets the first chance. After a failed anonymous attempt the
        // grace period is shortened — the remaining candidates should
        // be tried promptly, not after another full wait.
        _scanStartMs = System.getTimer();
        if (_anonFastRetry) {
            _scanStartMs -= (ANON_GRACE_MS - 3000);
            _anonFastRetry = false;
        }
        _anonCandidates = [];
        _anonCandidateRssis = [];
        _anonCandidateSigs = [];
        _anonEpisode = false;
        Ble.setScanState(Ble.SCAN_STATE_SCANNING);
    }

    // ---- Events forwarded from FtmsBleDelegate ---------------------------

    //! Bond state changes (API 5.0.0+; the delegate callback simply
    //! never fires on older devices). Recorded raw for the
    //! diagnostic breadcrumb: whether this callback fires at all
    //! during a pairing attempt already answers "did the bonding
    //! flow engage?".
    function onBondStateChanged(device, state) {
        _diagBondState = state;
        System.println("FTMS: bond state " + state);
    }

    function onProfileRegistered(status) {
        if (status == Ble.STATUS_SUCCESS && _state == STATE_IDLE) {
            startScanning();
        } else if (status != Ble.STATUS_SUCCESS) {
            _state = STATE_IDLE;
            _statusText = "BLE unavailable";
            System.println("FTMS: profile register status " + status);
        }
    }

    // TEMPORARY DIAGNOSTIC (2026-12-01/02): track and log every scan
    // result — added to debug a field that sat in Scanning next to a
    // NordicFTMS bridge that reported itself active while the phone
    // connected to it fine. On-device println capture needs a per-app
    // log file most setups don't have, so the data field also renders
    // these stats on screen (see FtmsDataField). Remove once the
    // no-connect case is closed.
    const DEBUG_SCAN_LOG = true;

    hidden var _diagFrozen;         // surviving breadcrumb of a crashed session
    hidden var _diagBondState = null; // last bond state seen (API 5.0+), raw value
    hidden var _diagTotal = 0;
    hidden var _diagNames = [];      // distinct advertised names, first-seen order
    hidden var _diagFtmsFlags = [];  // parallel: did that advertiser carry 0x1826?
    hidden var _diagUuids = [];      // parallel: short-form UUID list as heard

    //! Hex of the first bytes of the raw advertisement — the only
    //! fingerprint a nameless, UUID-less advertiser offers.
    hidden function rawHexOf(result, maxBytes) {
        if (!(result has :getRawData)) {
            return null;
        }
        var raw = null;
        try {
            raw = result.getRawData();
        } catch (e) {
            return null;
        }
        if (raw == null || raw.size() == 0) {
            return null;
        }
        var hex = "0123456789abcdef";
        var out = "";
        var n = (raw.size() < maxBytes) ? raw.size() : maxBytes;
        for (var i = 0; i < n; i++) {
            var b = raw[i];
            out += hex.substring((b >> 4) & 15, ((b >> 4) & 15) + 1);
            out += hex.substring(b & 15, (b & 15) + 1);
        }
        return out;
    }

    //! Shorten a service UUID for the diag display: a standard 16-bit
    //! UUID (0000XXXX-0000-1000-8000-00805f9b34fb) shows as its XXXX;
    //! anything else shows as its last 4 hex digits prefixed with "~".
    hidden function shortUuid(u) {
        var s = u.toString().toLower();
        if (s.length() == 36
            && s.substring(0, 4).equals("0000")
            && s.substring(8, 36).equals("-0000-1000-8000-00805f9b34fb")) {
            return s.substring(4, 8);
        }
        return "~" + s.substring(s.length() - 4, s.length());
    }

    hidden function logScanResult(result) {
        if (!DEBUG_SCAN_LOG) {
            return;
        }
        _diagTotal += 1;
        var name = result.getDeviceName();
        var named = (name != null && name.length() > 0);
        var label = named ? name : "(no name)";
        var hasFtms = advertisesFtms(result);
        var uuidShort = "";
        var uuids = result.getServiceUuids();
        if (uuids != null) {
            var u = uuids.next();
            var n = 0;
            while (u != null && n < 3) {
                if (n > 0) {
                    uuidShort += ",";
                }
                uuidShort += shortUuid(u);
                u = uuids.next();
                n += 1;
            }
        }
        // Nameless advertisers are keyed by their raw advertisement
        // bytes (the only way to tell them apart on screen), and the
        // raw bytes stand in for the UUID line when no UUIDs are
        // exposed.
        var key = label;
        if (!named) {
            var rawHex = rawHexOf(result, 14);
            if (rawHex != null) {
                key = label + " " + rawHex.substring(0, 8);
                if (uuidShort.length() == 0) {
                    uuidShort = "raw " + rawHex;
                }
            }
        }
        if (uuidShort.length() == 0) {
            uuidShort = "(no uuids)";
        }
        var idx = -1;
        for (var i = 0; i < _diagNames.size(); i++) {
            if (_diagNames[i].equals(key)) {
                idx = i;
                break;
            }
        }
        if (idx < 0 && _diagNames.size() < 12) {
            _diagNames.add(key);
            _diagFtmsFlags.add(hasFtms);
            _diagUuids.add(uuidShort);
        } else if (idx >= 0 && hasFtms) {
            _diagFtmsFlags[idx] = true;
        }
        System.println("FTMS scan: '" + name
            + "' rssi " + result.getRssi() + " uuids [" + uuidShort + "]");
    }

    //! Fallback status for the diagnostic display: how many
    //! anonymous attempts have started, how many candidates remain
    //! pooled this round, and whether a fallback pair is awaiting
    //! verification.
    function getAnonAttempts() {
        return _anonAttempts;
    }

    function getQueueSize() {
        return _anonCandidates.size();
    }

    function isFallbackPending() {
        return _pendingVerifySig != null;
    }

    //! Diagnostic getters (temporary, see DEBUG_SCAN_LOG).
    function getDiagTotal() {
        return _diagTotal;
    }

    function getDiagNames() {
        return _diagNames;
    }

    function getDiagFtmsFlags() {
        return _diagFtmsFlags;
    }

    function getDiagUuids() {
        return _diagUuids;
    }

    //! Advertisement identity for the fallback bookkeeping: CIQ scan
    //! results expose no hardware address, so a device is recognised
    //! by its advertised name plus its advertised service UUIDs. A
    //! nameless, UUID-less advertiser collapses to "|" — genuinely
    //! indistinguishable from any other, which the fallback logic
    //! accounts for (such a signature is never used for reconnect
    //! matching).
    hidden function signatureOf(result) {
        var sig = "";
        var name = result.getDeviceName();
        if (name != null) {
            sig += name;
        }
        sig += "|";
        var uuids = result.getServiceUuids();
        if (uuids != null) {
            var u = uuids.next();
            while (u != null) {
                sig += u.toString() + ",";
                u = uuids.next();
            }
        }
        // A nameless advertiser's raw bytes are its only fingerprint:
        // fold them in so distinct nameless devices get distinct
        // signatures (pool dedupe, precise session ignores, and
        // reconnect matching all depend on it). A result with no
        // name, no UUIDs and no raw bytes still collapses to "|".
        if (name == null || name.length() == 0) {
            var rawHex = rawHexOf(result, 10);
            if (rawHex != null) {
                sig += "|" + rawHex;
            }
        }
        return sig;
    }

    //! Pair with a scan result. verifySig is null for an
    //! advertisement-matched pair (nothing to prove — the FTMS UUID
    //! was in the advertisement) and the result's signature for a
    //! fallback pair, whose device must still prove it serves FTMS
    //! once connected (see subscribeToMachineData / rejectDevice).
    hidden function tryPair(result, verifySig) {
        // Capture identity BEFORE pairing: the scan result is the one
        // place the advertised name/RSSI are available.
        _deviceName = result.getDeviceName();
        _deviceRssi = result.getRssi();
        _pendingVerifySig = verifySig;
        _pendingSinceMs = System.getTimer();
        System.println("FTMS: pairing with '" + _deviceName
            + "' rssi " + _deviceRssi
            + ((verifySig != null) ? " (fallback, verifying)" : ""));
        Ble.setScanState(Ble.SCAN_STATE_OFF);
        _state = STATE_PAIRING;
        _statusText = "Pairing";
        try {
            _device = Ble.pairDevice(result);
        } catch (e) {
            System.println("FTMS: pairDevice failed: " + e.getErrorMessage());
            if (verifySig != null) {
                _anonRejectedSigs.add(verifySig);
            }
            _pendingVerifySig = null;
            _device = null;
            _state = STATE_DISCONNECTED;
            _statusText = "Pair failed";
            handleDisconnect();
        }
    }

    //! Track nameless advertisers of this scan round as
    //! connect-and-verify candidates. Nameless only: a device whose
    //! name IS in its advertisement but which does not advertise the
    //! FTMS UUID is some other gadget, not a machine hiding its
    //! identity in the scan response. Sightings are kept as a small
    //! strongest-first pool, deduped by signature (the raw-byte
    //! fingerprint in signatureOf tells nameless devices apart when
    //! their advertisement carries any bytes at all).
    hidden function trackAnonCandidate(result, sig) {
        var name = result.getDeviceName();
        if (name != null && name.length() > 0) {
            return;
        }
        for (var i = 0; i < _anonRejectedSigs.size(); i++) {
            if (sig.equals(_anonRejectedSigs[i])) {
                return;
            }
        }
        for (var i = 0; i < _anonCandidateSigs.size(); i++) {
            if (sig.equals(_anonCandidateSigs[i])) {
                return;
            }
        }
        var rssi = result.getRssi();
        if (rssi == null || rssi < ANON_MIN_RSSI) {
            return;
        }
        if (_anonCandidates.size() < ANON_POOL_SIZE) {
            _anonCandidates.add(result);
            _anonCandidateRssis.add(rssi);
            _anonCandidateSigs.add(sig);
            return;
        }
        var weakest = 0;
        for (var i = 1; i < _anonCandidateRssis.size(); i++) {
            if (_anonCandidateRssis[i] < _anonCandidateRssis[weakest]) {
                weakest = i;
            }
        }
        if (rssi > _anonCandidateRssis[weakest]) {
            _anonCandidates[weakest] = result;
            _anonCandidateRssis[weakest] = rssi;
            _anonCandidateSigs[weakest] = sig;
        }
    }

    //! Remove and return the strongest pooled candidate as
    //! [result, signature], or null when the pool is empty.
    hidden function pickAnonCandidate() {
        if (_anonCandidates.size() == 0) {
            return null;
        }
        var best = 0;
        for (var i = 1; i < _anonCandidateRssis.size(); i++) {
            if (_anonCandidateRssis[i] > _anonCandidateRssis[best]) {
                best = i;
            }
        }
        var picked = [_anonCandidates[best], _anonCandidateSigs[best]];
        _anonCandidates.remove(picked[0]);
        _anonCandidateRssis.remove(_anonCandidateRssis[best]);
        _anonCandidateSigs.remove(picked[1]);
        return picked;
    }

    function onScanResults(scanResults) {
        if (_state != STATE_SCANNING) {
            return;
        }
        var result = scanResults.next();
        while (result != null) {
            if (result instanceof Ble.ScanResult) {
                logScanResult(result);
                var sig = signatureOf(result);
                // Reconnect fast path: a fallback device that already
                // verified once is recognised by signature, no grace
                // period. ("|" is never stored — see signatureOf.)
                if (_verifiedSig != null && sig.equals(_verifiedSig)) {
                    tryPair(result, null);
                    return;
                }
                if (advertisesFtms(result)) {
                    // Tier 1: FTMS UUID in the advertisement.
                    if (nameMatches(result)) {
                        tryPair(result, null);
                        return;
                    }
                } else if (_nameFilter != null && _nameFilter.length() > 0
                    && nameMatches(result)) {
                    // Tier 2: the configured name filter matches, the
                    // UUID just is not in the advertisement — pair and
                    // verify after connecting.
                    tryPair(result, sig);
                    return;
                } else {
                    // Tier 3 candidate tracking (blank-filter case;
                    // with a filter set, an unmatched nameless device
                    // is not what the user asked for).
                    if (_nameFilter == null || _nameFilter.length() == 0) {
                        trackAnonCandidate(result, sig);
                    }
                }
            }
            result = scanResults.next();
        }
        // The grace period ran out with no advertisement match: try
        // the strongest anonymous candidate and let the subscribe
        // path verify whether it is really an FTMS machine. Scoped
        // to activity start (see discoveryAllowed).
        if (_anonCandidates.size() > 0 && discoveryAllowed()
            && (System.getTimer() - _scanStartMs) > ANON_GRACE_MS) {
            var picked = pickAnonCandidate();
            if (picked != null) {
                _anonAttempts += 1;
                _anonEpisode = true;
                System.println("FTMS: no advertisement match after"
                    + " grace period — trying anonymous candidate"
                    + " (attempt " + _anonAttempts + ")");
                tryPair(picked[0], picked[1]);
            }
        }
    }

    //! Timeout guard for the fallback, called ~1 Hz from the data
    //! field's compute(). A candidate can accept pairDevice() and
    //! then never complete the connection, which would otherwise
    //! leave the field in PAIRING for the whole activity; likewise a
    //! connected device that never reaches SUBSCRIBED is not our
    //! machine. Either way: abandon it and resume scanning (the next
    //! candidate gets a shortened grace period).
    function checkTimeouts() {
        if (_pendingSinceMs == null) {
            return;
        }
        var elapsed = System.getTimer() - _pendingSinceMs;
        if (_state == STATE_PAIRING && elapsed > PAIR_TIMEOUT_MS) {
            System.println("FTMS: pairing timed out — abandoning candidate");
            if (_pendingVerifySig != null && !_pendingVerifySig.equals("|")) {
                _anonRejectedSigs.add(_pendingVerifySig);
            }
            _pendingVerifySig = null;
            _pendingSinceMs = null;
            _anonFastRetry = true;
            if (_device != null) {
                try {
                    Ble.unpairDevice(_device);
                } catch (e) {
                    System.println("FTMS: unpairDevice failed: " + e.getErrorMessage());
                }
                _device = null;
            }
            _deviceName = null;
            _deviceRssi = null;
            _statusText = "Pair timed out";
            handleDisconnect();
        } else if (_state == STATE_CONNECTED && elapsed > VERIFY_TIMEOUT_MS) {
            System.println("FTMS: connected but not subscribed — rejecting");
            _anonFastRetry = (_pendingVerifySig != null);
            rejectDevice("verification timed out");
        }
    }

    function onConnectedStateChanged(device, state) {
        if (state == Ble.CONNECTION_STATE_CONNECTED) {
            _device = device;
            _state = STATE_CONNECTED;
            _statusText = "Connected";
            // The verification window starts at connect, not at pair.
            _pendingSinceMs = System.getTimer();
            subscribeToMachineData();
        } else if (state == Ble.CONNECTION_STATE_DISCONNECTED) {
            // Losing a machine we were subscribed to is a reconnect,
            // not a fresh discovery: shorten the next grace period so
            // the (signature- or verification-matched) machine is
            // picked back up promptly.
            if (_state == STATE_SUBSCRIBED) {
                _anonFastRetry = true;
            }
            handleDisconnect();
        }
    }

    function onCharacteristicChanged(characteristic, value) {
        if (_dataChar != null && characteristic != null
            && characteristic.getUuid().equals(_dataChar.getUuid())) {
            var sample = null;
            if (_machineKind == :bike) {
                sample = IndoorBikeParser.parse(value);
            } else {
                sample = TreadmillParser.parse(value);
            }
            if (sample != null) {
                sample[:machineKind] = getMachineKind();
                _latestSample = sample;
                _sampleCount += 1;
            }
        }
    }

    function onDescriptorWrite(descriptor, status) {
        if (status == Ble.STATUS_SUCCESS && _state == STATE_CONNECTED) {
            _state = STATE_SUBSCRIBED;
            _statusText = "Connected";
            _pendingSinceMs = null;
            _anonFastRetry = false;
            _anonEpisode = false;
            if (_pendingVerifySig != null) {
                // The fallback pair proved itself an FTMS machine:
                // remember it for reconnects (unless its signature is
                // the indistinguishable "|"). From here on, anonymous
                // attempts are reconnects to this machine, no longer
                // discovery, and stay available all activity.
                if (_pendingVerifySig.length() > 1) {
                    _verifiedSig = _pendingVerifySig;
                }
                _pendingVerifySig = null;
                _anonVerifiedOnce = true;
                System.println("FTMS: fallback device verified as FTMS");
            }
        } else if (status != Ble.STATUS_SUCCESS) {
            _statusText = "Subscribe failed";
            System.println("FTMS: CCCD write status " + status);
        }
    }

    // ---- Internals --------------------------------------------------------

    hidden function advertisesFtms(scanResult) {
        var uuids = scanResult.getServiceUuids();
        if (uuids == null) {
            return false;
        }
        var target = Ble.stringToUuid(FTMS_SERVICE_UUID_STRING);
        var uuid = uuids.next();
        while (uuid != null) {
            if (uuid.equals(target)) {
                return true;
            }
            uuid = uuids.next();
        }
        return false;
    }

    hidden function nameMatches(scanResult) {
        var name = scanResult.getDeviceName();
        // Session ignore list: a device we already paired with and found
        // to be the wrong machine kind must not win the pairing race
        // again this session.
        if (name != null) {
            for (var i = 0; i < _ignoredNames.size(); i++) {
                if (name.equals(_ignoredNames[i])) {
                    return false;
                }
            }
        }
        if (_nameFilter == null || _nameFilter.length() == 0) {
            return true;
        }
        if (name == null) {
            return false;
        }
        return name.find(_nameFilter) != null;
    }

    //! The paired device cannot serve the machine kind we need:
    //! remember its name for this session, unpair, and resume scanning
    //! so the right machine nearby can be picked up instead of sitting
    //! bound to the wrong one. Found on hardware 2026-11-30: a JetBlack
    //! Victory trainer (FTMS service but Indoor Bike Data only) won the
    //! auto-pair race against the X22i treadmill.
    hidden function rejectDevice(reason) {
        System.println("FTMS: rejecting '" + _deviceName + "': " + reason);
        if (_deviceName != null) {
            _ignoredNames.add(_deviceName);
        }
        // A fallback pair that failed verification is ignored by
        // signature (it may have no name to ignore by) — except the
        // indistinguishable "|" signature: blacklisting it would
        // block every nameless, UUID-less advertiser for the session,
        // including the machine we are looking for.
        if (_pendingVerifySig != null && !_pendingVerifySig.equals("|")) {
            _anonRejectedSigs.add(_pendingVerifySig);
        }
        _pendingVerifySig = null;
        // Clear the identity: the display line shows the paired device,
        // and a rejected machine must not sit there looking like the
        // current one while we keep scanning. (A genuine drop keeps
        // its identity — see handleDisconnect — a rejection does not.)
        _deviceName = null;
        _deviceRssi = null;
        if (_device != null) {
            try {
                Ble.unpairDevice(_device);
            } catch (e) {
                System.println("FTMS: unpairDevice failed: " + e.getErrorMessage());
            }
        }
        _statusText = "Wrong machine";
        handleDisconnect();
    }

    hidden function subscribeToMachineData() {
        if (_device == null) {
            _statusText = "No device";
            return;
        }
        var service = _device.getService(Ble.stringToUuid(FTMS_SERVICE_UUID_STRING));
        if (service == null) {
            rejectDevice("no FTMS service");
            return;
        }
        var treadmillChar = service.getCharacteristic(Ble.stringToUuid(TREADMILL_DATA_UUID_STRING));
        var bikeChar = service.getCharacteristic(Ble.stringToUuid(BIKE_DATA_UUID_STRING));

        // Pick the characteristic for the kind we want. Cross-kind
        // fallback (bind the other kind when the wanted one is absent)
        // applies only while the sport is genuinely UNKNOWN — pre-3.2
        // devices, or pairing won the race against the first compute().
        // Once the sport is known, a device without the wanted
        // characteristic is the wrong machine for this activity:
        // reject it below and keep scanning for the right one.
        var want = preferredKind();
        var fallbackOk = (_mode == MODE_AUTO && _sportPreference == null);
        var chosen = null;
        var chosenKind = null;
        if (want == :bike) {
            chosen = bikeChar;
            chosenKind = :bike;
            if (chosen == null && fallbackOk) {
                chosen = treadmillChar;
                chosenKind = :treadmill;
            }
        } else {
            chosen = treadmillChar;
            chosenKind = :treadmill;
            if (chosen == null && fallbackOk) {
                chosen = bikeChar;
                chosenKind = :bike;
            }
        }
        if (chosen == null) {
            rejectDevice("no data characteristic for mode " + _mode);
            return;
        }
        _dataChar = chosen;
        _machineKind = chosenKind;

        var cccd = _dataChar.getDescriptor(Ble.stringToUuid(CCCD_UUID_STRING));
        if (cccd == null) {
            _statusText = "No CCCD";
            return;
        }
        // Enable notifications: CCCD value 0x0001, little-endian.
        var notifyEnable = [0x01, 0x00]b;
        try {
            cccd.requestWrite(notifyEnable);
        } catch (e) {
            _statusText = "Subscribe failed";
            System.println("FTMS: CCCD requestWrite failed: " + e.getErrorMessage());
        }
    }

    hidden function handleDisconnect() {
        _device = null;
        _dataChar = null;
        _machineKind = null;
        _pendingVerifySig = null;
        _pendingSinceMs = null;
        _state = STATE_DISCONNECTED;
        if (_statusText.equals("Connected") || _statusText.equals("Starting")) {
            _statusText = "Disconnected";
        }
        if (_autoReconnect) {
            // Mid-episode: a failed anonymous attempt does NOT end
            // discovery — walk straight to the next pooled candidate
            // instead of rescanning. Rescanning here would rebuild
            // the pool strongest-first and starve the weak entries
            // at the bottom forever (seen on hardware 2026-12-02:
            // 21 attempts, all spent re-trying the loudest gadgets,
            // while the target advertised at −94 dBm). The episode
            // ends when the pool empties or the window closes.
            if (_anonEpisode && _anonCandidates.size() > 0
                && discoveryAllowed()) {
                var picked = pickAnonCandidate();
                if (picked != null) {
                    _anonAttempts += 1;
                    System.println("FTMS: trying next anonymous"
                        + " candidate (attempt " + _anonAttempts
                        + ", " + _anonCandidates.size() + " left)");
                    tryPair(picked[0], picked[1]);
                    return;
                }
            }
            _anonEpisode = false;
            startScanning();
        }
    }
}
