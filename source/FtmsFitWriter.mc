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
//! Which fields exist is configurable (see properties.xml): with the
//! customFields master switch off, the default prioritized set (all
//! seven) is created; with it on, only the record* toggles the user
//! enabled. Fields are created in priority order (speed, distance,
//! incline, power, heart rate, elevation gain, cadence) and EVERY
//! create is in try/catch — a field that cannot be allocated (budget)
//! or is disabled by config is simply null, and writeSample() skips
//! nulls. The display never depends on this class.
//!
//! Usage: construct with the DataField itself (data fields create
//! fields on themselves — there is no ActivityRecording.Session in a
//! data field) plus the resolved field config, then call writeSample()
//! from compute().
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

    //! fieldConfig: dictionary of :speed/:distance/:incline/:power/
    //! :heartRate/:elevationGain/:cadence -> Boolean (missing = on).
    function initialize(dataField, fieldConfig) {
        _speedField = makeField(dataField, fieldConfig, :speed,
            "ftms_speed", FIELD_ID_SPEED, Fit.DATA_TYPE_FLOAT, "km/h");
        _distanceField = makeField(dataField, fieldConfig, :distance,
            "ftms_distance", FIELD_ID_DISTANCE, Fit.DATA_TYPE_FLOAT, "m");
        _inclineField = makeField(dataField, fieldConfig, :incline,
            "ftms_incline", FIELD_ID_INCLINE, Fit.DATA_TYPE_FLOAT, "%");
        _powerField = makeField(dataField, fieldConfig, :power,
            "ftms_power", FIELD_ID_POWER, Fit.DATA_TYPE_SINT16, "W");
        _heartRateField = makeField(dataField, fieldConfig, :heartRate,
            "ftms_heart_rate", FIELD_ID_HEART_RATE, Fit.DATA_TYPE_UINT8, "bpm");
        _elevationGainField = makeField(dataField, fieldConfig, :elevationGain,
            "ftms_elevation_gain", FIELD_ID_ELEVATION_GAIN, Fit.DATA_TYPE_FLOAT, "m");
        _cadenceField = makeField(dataField, fieldConfig, :cadence,
            "ftms_cadence", FIELD_ID_CADENCE, Fit.DATA_TYPE_FLOAT, "rpm");
    }

    //! Create one field if enabled; null when disabled or when the
    //! FIT budget refuses it (never throws — see class header).
    hidden function makeField(dataField, config, key, name, id, type, units) {
        if (config != null && config.hasKey(key) && !config[key]) {
            return null;
        }
        try {
            return dataField.createField(name, id, type,
                { :mesgType => Fit.MESG_TYPE_RECORD, :units => units });
        } catch (e) {
            System.println("FTMS: FIT field not created: " + name
                + " (" + e.getErrorMessage() + ")");
            return null;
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
        if (sample.hasKey(:speedKmh) && _speedField != null) {
            _speedField.setData(sample[:speedKmh]);
        }
        if (sample.hasKey(:distanceM) && _distanceField != null) {
            _distanceField.setData(sample[:distanceM].toFloat());
        }
        if (sample.hasKey(:powerW) && _powerField != null) {
            _powerField.setData(sample[:powerW]);
        }
        if (sample.hasKey(:heartRateBpm) && _heartRateField != null) {
            _heartRateField.setData(sample[:heartRateBpm]);
        }
        // Kind-specific quantities.
        if (sample.hasKey(:inclinePercent) && _inclineField != null) {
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
