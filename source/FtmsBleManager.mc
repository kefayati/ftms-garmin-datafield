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

    const PAIR_TIMEOUT_MS = 12000;
    const VERIFY_TIMEOUT_MS = 15000;

    // FTMS UUIDs (128-bit forms of 0x1826 / 0x2ACD / 0x2AD2 / 0x2902).
    const FTMS_SERVICE_UUID_STRING = "00001826-0000-1000-8000-00805f9b34fb";
    const TREADMILL_DATA_UUID_STRING = "00002acd-0000-1000-8000-00805f9b34fb";
    const BIKE_DATA_UUID_STRING = "00002ad2-0000-1000-8000-00805f9b34fb";
    const CCCD_UUID_STRING = "00002902-0000-1000-8000-00805f9b34fb";

    hidden var _ftmsUuid;
    hidden var _treadmillUuid;
    hidden var _bikeUuid;
    hidden var _cccdUuid;

    hidden var _state;
    hidden var _statusText;
    hidden var _device;
    hidden var _dataChar;
    hidden var _latestSample;
    hidden var _sampleCount;
    hidden var _lastSampleMs;  // System.getTimer() of the latest sample
    hidden var _nameFilter;
    hidden var _autoReconnect;
    hidden var _deviceName;
    hidden var _deviceRssi;
    hidden var _ignoredNames;
    hidden var _mode;
    hidden var _sportPreference;  // :treadmill / :bike / null (from activity sport)
    hidden var _machineKind;      // :treadmill / :bike once bound, else preference/default
    hidden var _pendingScanResult; // ScanResult waiting for SCAN_STATE_OFF before pairDevice()
    hidden var _pendingSinceMs;    // System.getTimer() when pairing or subscribe started

    function initialize(nameFilter, autoReconnect, mode) {
        _ftmsUuid = Ble.stringToUuid(FTMS_SERVICE_UUID_STRING);
        _treadmillUuid = Ble.stringToUuid(TREADMILL_DATA_UUID_STRING);
        _bikeUuid = Ble.stringToUuid(BIKE_DATA_UUID_STRING);
        _cccdUuid = Ble.stringToUuid(CCCD_UUID_STRING);
        _state = STATE_IDLE;
        _statusText = "Starting";
        _deviceName = null;
        _deviceRssi = null;
        _device = null;
        _dataChar = null;
        _latestSample = null;
        _sampleCount = 0;
        _lastSampleMs = null;
        _nameFilter = nameFilter;
        _autoReconnect = autoReconnect;
        _ignoredNames = [];
        _mode = (mode != null) ? mode : MODE_AUTO;
        _sportPreference = null;
        _machineKind = null;
        _pendingScanResult = null;
        _pendingSinceMs = null;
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

    //! Milliseconds since the latest parsed sample, or null when no
    //! sample has arrived yet. Drives stale-value display/FIT marking
    //! when the link drops: the retained sample must not masquerade
    //! as live data.
    function getSampleAgeMs() {
        if (_lastSampleMs == null) {
            return null;
        }
        return System.getTimer() - _lastSampleMs;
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
            // Clear _device before unpairing so an async DISCONNECTED callback
            // for oldDevice cannot clobber a subsequent pairing attempt.
            var oldDevice = _device;
            _device = null;
            try {
                Ble.unpairDevice(oldDevice);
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
            :uuid => _ftmsUuid,
            :characteristics => [
                {
                    :uuid => _treadmillUuid,
                    :descriptors => [_cccdUuid]
                },
                {
                    :uuid => _bikeUuid,
                    :descriptors => [_cccdUuid]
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
        _pendingScanResult = null;
        _pendingSinceMs = null;
        _state = STATE_SCANNING;
        _statusText = "Scanning";
        Ble.setScanState(Ble.SCAN_STATE_SCANNING);
    }

    //! Tear down active scanning and pairing on app stop so CIQ pairing
    //! slots are not left occupied across sessions.
    function stop() {
        _pendingScanResult = null;
        _pendingSinceMs = null;
        try {
            Ble.setScanState(Ble.SCAN_STATE_OFF);
        } catch (e) {
            // BLE may already be torn down; nothing useful to do here.
        }
        var oldDevice = _device;
        _device = null;
        _dataChar = null;
        _machineKind = null;
        _state = STATE_IDLE;
        if (oldDevice != null) {
            try {
                Ble.unpairDevice(oldDevice);
            } catch (e) {
                System.println("FTMS: unpairDevice on stop failed: " + e.getErrorMessage());
            }
        }
    }

    //! Timeout guard driven ~1 Hz from FtmsDataField.compute() so a
    //! stalled pairDevice() or incomplete CCCD subscription cannot wedge
    //! the state machine.
    function checkTimeouts() {
        if (_pendingSinceMs == null) {
            return;
        }
        var elapsed = System.getTimer() - _pendingSinceMs;
        if (_state == STATE_PAIRING && elapsed > PAIR_TIMEOUT_MS) {
            System.println("FTMS: pairing timed out");
            _pendingScanResult = null;
            _pendingSinceMs = null;
            var oldDevice = _device;
            _device = null;
            if (oldDevice != null) {
                try {
                    Ble.unpairDevice(oldDevice);
                } catch (e) {
                    System.println("FTMS: unpairDevice failed: " + e.getErrorMessage());
                }
            }
            _deviceName = null;
            _deviceRssi = null;
            _statusText = "Pair timed out";
            handleDisconnect();
        } else if (_state == STATE_CONNECTED && elapsed > VERIFY_TIMEOUT_MS) {
            System.println("FTMS: connected but not subscribed — rejecting");
            rejectDevice("subscribe timed out");
        }
    }

    // ---- Events forwarded from FtmsBleDelegate ---------------------------

    function onProfileRegistered(status) {
        if (status == Ble.STATUS_SUCCESS && _state == STATE_IDLE) {
            cleanupStalePairings();
            startScanning();
        } else if (status != Ble.STATUS_SUCCESS) {
            _state = STATE_IDLE;
            _statusText = "BLE unavailable";
            System.println("FTMS: profile register status " + status);
        }
    }

    function onScanStateChange(scanState, status) {
        if (scanState == Ble.SCAN_STATE_OFF) {
            if (_state == STATE_PAIRING && _pendingScanResult != null) {
                var target = _pendingScanResult;
                _pendingScanResult = null;
                beginPair(target);
            }
        } else if (scanState == Ble.SCAN_STATE_SCANNING && status != Ble.STATUS_SUCCESS) {
            if (_state == STATE_SCANNING) {
                _state = STATE_IDLE;
                _statusText = "Scan failed";
                System.println("FTMS: scan start failed, status " + status);
            }
        }
    }

    function onScanResults(scanResults) {
        if (_state != STATE_SCANNING) {
            return;
        }
        var result = scanResults.next();
        while (result != null) {
            if (result instanceof Ble.ScanResult && advertisesFtms(result)) {
                if (nameMatches(result)) {
                    // Capture identity BEFORE pairing: the scan result is
                    // the one place the advertised name/RSSI are available.
                    _deviceName = result.getDeviceName();
                    _deviceRssi = result.getRssi();
                    System.println("FTMS: pairing with '" + _deviceName
                        + "' rssi " + _deviceRssi);
                    _pendingScanResult = result;
                    _state = STATE_PAIRING;
                    _statusText = "Pairing";
                    _pendingSinceMs = System.getTimer();
                    try {
                        Ble.setScanState(Ble.SCAN_STATE_OFF);
                    } catch (e) {
                        _pendingScanResult = null;
                        beginPair(result);
                    }
                    return;
                }
            }
            result = scanResults.next();
        }
    }

    hidden function beginPair(result) {
        _device = null;
        try {
            _device = Ble.pairDevice(result);
        } catch (e) {
            System.println("FTMS: pairDevice failed: " + e.getErrorMessage());
            _device = null;
        }
        if (_device == null) {
            _pendingSinceMs = null;
            _state = STATE_DISCONNECTED;
            _statusText = "Pair failed";
            handleDisconnect();
        }
    }

    function onConnectedStateChanged(device, state) {
        if (state == Ble.CONNECTION_STATE_CONNECTED) {
            if (_device != null && device != null && !_device.equals(device)) {
                return;
            }
            if (_state == STATE_SCANNING) {
                try {
                    Ble.setScanState(Ble.SCAN_STATE_OFF);
                } catch (e) {
                    // Best effort stopping scan on auto-reconnect.
                }
            }
            _pendingScanResult = null;
            _device = device;
            _state = STATE_CONNECTED;
            _statusText = "Connected";
            _pendingSinceMs = System.getTimer();
            subscribeToMachineData();
        } else if (state == Ble.CONNECTION_STATE_DISCONNECTED) {
            if (_device == null) {
                return;
            }
            if (device != null && !_device.equals(device)) {
                return;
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
                _lastSampleMs = System.getTimer();
            }
        }
    }

    function onDescriptorWrite(descriptor, status) {
        if (status == Ble.STATUS_SUCCESS && _state == STATE_CONNECTED) {
            _pendingSinceMs = null;
            _state = STATE_SUBSCRIBED;
            _statusText = "Connected";
        } else if (status != Ble.STATUS_SUCCESS) {
            _statusText = "Subscribe failed";
            System.println("FTMS: CCCD write status " + status);
        }
    }

    // ---- Internals --------------------------------------------------------

    //! Clear any leftover CIQ pairings from previous/crashed sessions so
    //! they do not occupy the platform's pairing slot limit.
    hidden function cleanupStalePairings() {
        try {
            var paired = Ble.getPairedDevices();
            if (paired == null) {
                return;
            }
            var dev = paired.next();
            while (dev != null) {
                try {
                    Ble.unpairDevice(dev);
                } catch (e) {
                    System.println("FTMS: stale unpair failed: " + e.getErrorMessage());
                }
                dev = paired.next();
            }
        } catch (e) {
            System.println("FTMS: getPairedDevices failed: " + e.getErrorMessage());
        }
    }

    hidden function advertisesFtms(scanResult) {
        var uuids = scanResult.getServiceUuids();
        if (uuids != null) {
            var uuid = uuids.next();
            while (uuid != null) {
                if (uuid.equals(_ftmsUuid)) {
                    return true;
                }
                uuid = uuids.next();
            }
        }
        // Check AD type 0x16 (16-bit Service Data for 0x1826, API 3.1.0).
        try {
            if (scanResult.getServiceData(_ftmsUuid) != null) {
                return true;
            }
        } catch (e) {
            // Best-effort check.
        }
        return hasRawFtmsAd(scanResult);
    }

    //! Fallback TLV scan over raw advertisement bytes (API 3.2.0+, has-guarded)
    //! for 0x1826 in 16-bit Service UUID lists (0x02/0x03) or Service Data (0x16).
    hidden function hasRawFtmsAd(scanResult) {
        if (!(scanResult has :getRawData)) {
            return false;
        }
        var raw = null;
        try {
            raw = scanResult.getRawData();
        } catch (e) {
            return false;
        }
        if (raw == null) {
            return false;
        }
        var size = raw.size();
        var i = 0;
        while (i < size) {
            var len = raw[i] & 0xFF;
            if (len == 0 || i + len >= size) {
                break;
            }
            var adType = raw[i + 1] & 0xFF;
            var payloadStart = i + 2;
            var payloadEnd = i + 1 + len;
            var payloadLen = len - 1;
            if (adType == 0x02 || adType == 0x03) {
                for (var p = payloadStart; p + 1 < payloadEnd; p += 2) {
                    if ((raw[p] & 0xFF) == 0x26 && (raw[p + 1] & 0xFF) == 0x18) {
                        return true;
                    }
                }
            } else if (adType == 0x16) {
                if (payloadLen >= 2
                    && (raw[payloadStart] & 0xFF) == 0x26
                    && (raw[payloadStart + 1] & 0xFF) == 0x18) {
                    return true;
                }
            }
            i += len + 1;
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
        // Clear _device before unpairing so an async DISCONNECTED callback
        // for oldDevice cannot clobber a subsequent pairing attempt.
        var oldDevice = _device;
        _device = null;
        if (oldDevice != null) {
            try {
                Ble.unpairDevice(oldDevice);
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
        var service = _device.getService(_ftmsUuid);
        if (service == null) {
            rejectDevice("no FTMS service");
            return;
        }
        var treadmillChar = service.getCharacteristic(_treadmillUuid);
        var bikeChar = service.getCharacteristic(_bikeUuid);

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

        var cccd = _dataChar.getDescriptor(_cccdUuid);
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
        _pendingScanResult = null;
        _pendingSinceMs = null;
        _state = STATE_DISCONNECTED;
        if (_statusText.equals("Connected") || _statusText.equals("Starting")) {
            _statusText = "Disconnected";
        }
        if (_autoReconnect) {
            startScanning();
        }
    }
}
