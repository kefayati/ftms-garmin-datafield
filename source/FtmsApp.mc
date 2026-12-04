using Toybox.Application;
using Toybox.BluetoothLowEnergy as Ble;

//! App entry point (manifest entry="FtmsApp").
//!
//! Owns the single FtmsBleManager for the life of the data field, wires the
//! BleDelegate, and registers the FTMS profile once at start. Settings are
//! read with AppBase.getProperty() — Toybox.Application.Properties is newer
//! than this project's API 3.1.0 floor (see AGENTS.md / SPEC.md).
class FtmsApp extends Application.AppBase {

    hidden var _manager;

    function initialize() {
        AppBase.initialize();
    }

    function onStart(state) {
        var nameFilter = getProperty("deviceNameFilter");
        if (nameFilter != null && !(nameFilter instanceof String)) {
            nameFilter = null;
        }
        var autoReconnect = getProperty("autoReconnect");
        if (autoReconnect == null) {
            autoReconnect = true;
        }
        // machineType: 0 = treadmill, 1 = bike, 2 = auto by activity
        // sport (default). See FtmsBleManager.MODE_*.
        var machineType = getProperty("machineType");
        if (machineType == null || !(machineType instanceof Number)) {
            machineType = 2;
        }

        _manager = new FtmsBleManager(nameFilter, autoReconnect, machineType);
        Ble.setDelegate(new FtmsBleDelegate(_manager));
        _manager.registerProfile();
    }

    function onStop(state) {
        // A clean stop clears the diagnostic breadcrumb — whatever
        // survives in storage marks a session that died mid-run.
        if (_manager != null) {
            _manager.clearDiagBreadcrumb();
        }
        try {
            Ble.setScanState(Ble.SCAN_STATE_OFF);
        } catch (e) {
            // BLE may already be torn down; nothing useful to do here.
        }
    }

    function getInitialView() {
        return [new FtmsDataField(_manager)];
    }

    //! Exposed for the data field / future settings views.
    function getBleManager() {
        return _manager;
    }
}
