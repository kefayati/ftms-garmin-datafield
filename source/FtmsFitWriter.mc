using Toybox.FitContributor as Fit;
using Toybox.System;

//! FitContributor wrapper for the FTMS developer fields.
//!
//! Field IDs and names are STABLE once shipped (see SPEC.md section 6) —
//! changing them breaks users' historical charts. Developer fields only:
//! no :nativeNum override (open maintainer decision, SPEC.md section 9).
//!
//! FIELD BUDGET — hardware-verified 2026-11-30 (FR970, CIQ 6.0.4):
//! creating a 9th field throws "New Field out of memory for FIT data"
//! in initialize() and kills the whole field. Eight fields is the
//! ceiling there, so this writer stays at SEVEN and SHARES the generic
//! quantities across machine kinds: one activity is one machine kind
//! anyway, so per-activity the series stay pure. (v0.2's separate bike
//! speed/power/distance fields, ids 6–9, never recorded a single
//! activity — the build crashed on load — so id 6 is reused here for
//! cadence with no shipped history to protect.)
//!
//! Optional fields (elevation gain, cadence) are created inside
//! try/catch: on a device with a smaller budget the field degrades to
//! the core series instead of crashing.
//!
//! Usage: construct with the DataField itself (data fields create
//! fields on themselves — there is no ActivityRecording.Session in a
//! data field), then call writeSample() from compute().
class FtmsFitWriter {

    const FIELD_ID_SPEED = 0;
    const FIELD_ID_INCLINE = 1;
    const FIELD_ID_DISTANCE = 2;
    const FIELD_ID_POWER = 3;
    const FIELD_ID_ELEVATION_GAIN = 4;
    const FIELD_ID_HEART_RATE = 5;
    const FIELD_ID_CADENCE = 6;

    hidden var _speedField;
    hidden var _inclineField;
    hidden var _distanceField;
    hidden var _powerField;
    hidden var _elevationGainField;
    hidden var _heartRateField;
    hidden var _cadenceField;

    function initialize(dataField) {
        _speedField = dataField.createField(
            "ftms_speed", FIELD_ID_SPEED, Fit.DATA_TYPE_FLOAT,
            { :mesgType => Fit.MESG_TYPE_RECORD, :units => "km/h" });
        _inclineField = dataField.createField(
            "ftms_incline", FIELD_ID_INCLINE, Fit.DATA_TYPE_FLOAT,
            { :mesgType => Fit.MESG_TYPE_RECORD, :units => "%" });
        _distanceField = dataField.createField(
            "ftms_distance", FIELD_ID_DISTANCE, Fit.DATA_TYPE_FLOAT,
            { :mesgType => Fit.MESG_TYPE_RECORD, :units => "m" });
        _powerField = dataField.createField(
            "ftms_power", FIELD_ID_POWER, Fit.DATA_TYPE_SINT16,
            { :mesgType => Fit.MESG_TYPE_RECORD, :units => "W" });
        _heartRateField = dataField.createField(
            "ftms_heart_rate", FIELD_ID_HEART_RATE, Fit.DATA_TYPE_UINT8,
            { :mesgType => Fit.MESG_TYPE_RECORD, :units => "bpm" });
        // Optional fields: a smaller FIT budget on some device must
        // degrade the recording, not kill the field.
        try {
            _elevationGainField = dataField.createField(
                "ftms_elevation_gain", FIELD_ID_ELEVATION_GAIN, Fit.DATA_TYPE_FLOAT,
                { :mesgType => Fit.MESG_TYPE_RECORD, :units => "m" });
        } catch (e) {
            System.println("FTMS: no FIT budget for elevation gain field");
            _elevationGainField = null;
        }
        try {
            _cadenceField = dataField.createField(
                "ftms_cadence", FIELD_ID_CADENCE, Fit.DATA_TYPE_FLOAT,
                { :mesgType => Fit.MESG_TYPE_RECORD, :units => "rpm" });
        } catch (e) {
            System.println("FTMS: no FIT budget for cadence field");
            _cadenceField = null;
        }
    }

    //! Stage the values from one parsed sample (either parser; the
    //! manager stamps :machineKind). Fields the machine did not send
    //! are simply not staged — absent is not zero, and a stale staged
    //! value would keep being written once per second by the system.
    //! TODO: verify against SDK — whether setData() on only a subset of
    //! fields per compute() leaves previously staged values in later
    //! records (MoxyField pattern stages every field every compute()).
    function writeSample(sample) {
        if (sample == null) {
            return;
        }
        // Shared quantities: same field for treadmill and bike.
        if (sample.hasKey(:speedKmh)) {
            _speedField.setData(sample[:speedKmh]);
        }
        if (sample.hasKey(:distanceM)) {
            _distanceField.setData(sample[:distanceM].toFloat());
        }
        if (sample.hasKey(:powerW)) {
            _powerField.setData(sample[:powerW]);
        }
        if (sample.hasKey(:heartRateBpm)) {
            _heartRateField.setData(sample[:heartRateBpm]);
        }
        // Kind-specific quantities.
        if (sample.hasKey(:inclinePercent)) {
            _inclineField.setData(sample[:inclinePercent]);
        }
        if (sample.hasKey(:elevationGainPosM) && _elevationGainField != null) {
            _elevationGainField.setData(sample[:elevationGainPosM]);
        }
        if (sample.hasKey(:cadenceRpm) && _cadenceField != null) {
            _cadenceField.setData(sample[:cadenceRpm]);
        }
    }
}
