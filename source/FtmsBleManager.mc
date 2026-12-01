using Toybox.BluetoothLowEnergy as Ble;
using Toybox.Lang;
using Toybox.System;

//! BLE state machine for one FTMS machine.
//!
//! States (see SPEC.md section 8):
//!   STATE_IDLE -> STATE_SCANNING -> STATE_PAIRING -> STATE_CONNECTED
//!   -> STATE_SUBSCRIBED; STATE_DISCONNECTED is transient and returns to
//!   STATE_SCANNING when auto-reconnect is enabled.
//!
//! The manager owns the latest parsed Treadmill Data sample. Parsing happens
//! here, in the BLE callback path — never in compute()/onUpdate().
//! Recording only: this class never writes to any characteristic. The only
//! descriptor write is the CCCD notify-enable required to subscribe.
class FtmsBleManager {

    const STATE_IDLE = 0;
    const STATE_SCANNING = 1;
    const STATE_PAIRING = 2;
    const STATE_CONNECTED = 3;
    const STATE_SUBSCRIBED = 4;
    const STATE_DISCONNECTED = 5;

    // FTMS UUIDs (128-bit forms of 0x1826 / 0x2ACD / 0x2902).
    const FTMS_SERVICE_UUID_STRING = "00001826-0000-1000-8000-00805f9b34fb";
    const TREADMILL_DATA_UUID_STRING = "00002acd-0000-1000-8000-00805f9b34fb";
    const CCCD_UUID_STRING = "00002902-0000-1000-8000-00805f9b34fb";

    hidden var _state;
    hidden var _statusText;
    hidden var _device;
    hidden var _treadmillChar;
    hidden var _latestSample;
    hidden var _sampleCount;
    hidden var _nameFilter;
    hidden var _autoReconnect;
    hidden var _deviceName;
    hidden var _deviceRssi;
    hidden var _ignoredNames;

    function initialize(nameFilter, autoReconnect) {
        _state = STATE_IDLE;
        _statusText = "Starting";
        _deviceName = null;
        _deviceRssi = null;
        _device = null;
        _treadmillChar = null;
        _latestSample = null;
        _sampleCount = 0;
        _nameFilter = nameFilter;
        _autoReconnect = autoReconnect;
        _ignoredNames = [];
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
    //! across disconnects so the field can show what dropped.
    function getDeviceName() {
        return _deviceName;
    }

    //! RSSI (dBm) of the advertisement we paired with, or null.
    function getDeviceRssi() {
        return _deviceRssi;
    }

    //! Latest parsed TreadmillParser dictionary, or null if none yet.
    function getLatestSample() {
        return _latestSample;
    }

    //! Monotonic count of parsed samples; the data field uses changes in
    //! this counter as a freshness signal for FIT writes.
    function getSampleCount() {
        return _sampleCount;
    }

    //! Register the (single) FTMS profile. Call once, from the app.
    //! The scan starts from onProfileRegistered() on success.
    function registerProfile() {
        var profile = {
            :uuid => Ble.stringToUuid(FTMS_SERVICE_UUID_STRING),
            :characteristics => [
                {
                    :uuid => Ble.stringToUuid(TREADMILL_DATA_UUID_STRING),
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
            subscribeToTreadmillData();
        } else if (state == Ble.CONNECTION_STATE_DISCONNECTED) {
            handleDisconnect();
        }
    }

    function onCharacteristicChanged(characteristic, value) {
        if (_treadmillChar != null && characteristic != null
            && characteristic.getUuid().equals(_treadmillChar.getUuid())) {
            var sample = TreadmillParser.parse(value);
            if (sample != null) {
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
        // to have no Treadmill Data (e.g. an FTMS smart trainer, which
        // advertises 0x1826 but serves Indoor Bike Data 0x2AD2 instead)
        // must not win the pairing race again this session.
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

    //! The paired device advertises FTMS but is not a treadmill (no
    //! service, or no Treadmill Data characteristic): remember its name
    //! for this session, unpair, and resume scanning so a real treadmill
    //! nearby can be picked up instead of sitting bound to the wrong
    //! machine. Found on hardware 2026-11-30: a JetBlack Victory trainer
    //! won the auto-pair race against the X22i.
    hidden function rejectNonTreadmill(reason) {
        System.println("FTMS: rejecting '" + _deviceName + "': " + reason);
        if (_deviceName != null) {
            _ignoredNames.add(_deviceName);
        }
        if (_device != null) {
            try {
                Ble.unpairDevice(_device);
            } catch (e) {
                System.println("FTMS: unpairDevice failed: " + e.getErrorMessage());
            }
        }
        _statusText = "Not a treadmill";
        handleDisconnect();
    }

    hidden function subscribeToTreadmillData() {
        if (_device == null) {
            _statusText = "No device";
            return;
        }
        var service = _device.getService(Ble.stringToUuid(FTMS_SERVICE_UUID_STRING));
        if (service == null) {
            rejectNonTreadmill("no FTMS service");
            return;
        }
        _treadmillChar = service.getCharacteristic(Ble.stringToUuid(TREADMILL_DATA_UUID_STRING));
        if (_treadmillChar == null) {
            rejectNonTreadmill("no Treadmill Data characteristic");
            return;
        }
        var cccd = _treadmillChar.getDescriptor(Ble.stringToUuid(CCCD_UUID_STRING));
        if (cccd == null) {
            _statusText = "No CCCD";
            return;
        }
        // Enable notifications: CCCD value 0x0001, little-endian.
        // TODO: verify against SDK — CCCD write idiom follows the
        // NordicThingy52 sample pattern (ByteArray literal, requestWrite).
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
        _treadmillChar = null;
        _state = STATE_DISCONNECTED;
        if (_statusText.equals("Connected") || _statusText.equals("Starting")) {
            _statusText = "Disconnected";
        }
        if (_autoReconnect) {
            startScanning();
        }
    }
}
