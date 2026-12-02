using Toybox.BluetoothLowEnergy as Ble;

//! Thin BleDelegate: every callback forwards to FtmsBleManager, which owns
//! the state machine. Keep this class free of logic so callback signatures
//! stay easy to audit against the SDK docs.
class FtmsBleDelegate extends Ble.BleDelegate {

    hidden var _manager;

    function initialize(manager) {
        BleDelegate.initialize();
        _manager = manager;
    }

    function onProfileRegister(uuid, status) {
        _manager.onProfileRegistered(status);
    }

    function onScanResults(scanResults) {
        _manager.onScanResults(scanResults);
    }

    function onConnectedStateChanged(device, state) {
        _manager.onConnectedStateChanged(device, state);
    }

    function onCharacteristicChanged(characteristic, value) {
        _manager.onCharacteristicChanged(characteristic, value);
    }

    function onCharacteristicRead(characteristic, status, value) {
        _manager.onCharacteristicRead(characteristic, status, value);
    }

    function onDescriptorWrite(descriptor, status) {
        _manager.onDescriptorWrite(descriptor, status);
    }
}
