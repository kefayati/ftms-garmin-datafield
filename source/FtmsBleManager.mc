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
        try {
            Ble.registerProfile(profile);
        } catch (e) {
            _statusText = "Profile failed";
            System.println("FTMS: registerProfile failed: " + e.getErrorMessage());
        }
    }

    function startScanning() {
        _state = STATE_SCANNING;
        _statusText = "Scanning";
        Ble.setScanState(Ble.SCAN_STATE_SCANNING);
    }

    // ---- Events forwarded from FtmsBleDelegate ---------------------------

    function onProfileRegistered(status) {
        if (status == Ble.STATUS_SUCCESS) {
            startScanning();
        } else {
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

    hidden var _diagTotal = 0;
    hidden var _diagNames = [];      // distinct advertised names, first-seen order
    hidden var _diagFtmsFlags = [];  // parallel: did that advertiser carry 0x1826?
    hidden var _diagUuids = [];      // parallel: short-form UUID list as heard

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
        var label = (name != null && name.length() > 0) ? name : "(no name)";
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
        if (uuidShort.length() == 0) {
            uuidShort = "(no uuids)";
        }
        var idx = -1;
        for (var i = 0; i < _diagNames.size(); i++) {
            if (_diagNames[i].equals(label)) {
                idx = i;
                break;
            }
        }
        if (idx < 0 && _diagNames.size() < 12) {
            _diagNames.add(label);
            _diagFtmsFlags.add(hasFtms);
            _diagUuids.add(uuidShort);
        } else if (idx >= 0 && hasFtms) {
            _diagFtmsFlags[idx] = true;
        }
        System.println("FTMS scan: '" + name
            + "' rssi " + result.getRssi() + " uuids [" + uuidShort + "]");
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

    function onScanResults(scanResults) {
        if (_state != STATE_SCANNING) {
            return;
        }
        var result = scanResults.next();
        while (result != null) {
            if (result instanceof Ble.ScanResult) {
                logScanResult(result);
            }
            if (result instanceof Ble.ScanResult && advertisesFtms(result)) {
                if (nameMatches(result)) {
                    // Capture identity BEFORE pairing: the scan result is
                    // the one place the advertised name/RSSI are available.
                    _deviceName = result.getDeviceName();
                    _deviceRssi = result.getRssi();
                    System.println("FTMS: pairing with '" + _deviceName
                        + "' rssi " + _deviceRssi);
                    Ble.setScanState(Ble.SCAN_STATE_OFF);
                    _state = STATE_PAIRING;
                    _statusText = "Pairing";
                    try {
                        _device = Ble.pairDevice(result);
                    } catch (e) {
                        System.println("FTMS: pairDevice failed: " + e.getErrorMessage());
                        _device = null;
                        _state = STATE_DISCONNECTED;
                        _statusText = "Pair failed";
                        handleDisconnect();
                    }
                    return;
                }
            }
            result = scanResults.next();
        }
    }

    function onConnectedStateChanged(device, state) {
        if (state == Ble.CONNECTION_STATE_CONNECTED) {
            _device = device;
            _state = STATE_CONNECTED;
            _statusText = "Connected";
            subscribeToMachineData();
        } else if (state == Ble.CONNECTION_STATE_DISCONNECTED) {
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
        _state = STATE_DISCONNECTED;
        if (_statusText.equals("Connected") || _statusText.equals("Starting")) {
            _statusText = "Disconnected";
        }
        if (_autoReconnect) {
            startScanning();
        }
    }
}
