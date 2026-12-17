using Toybox.FitContributor as Fit;
using Toybox.Math;
using Toybox.System;

//! FitContributor wrapper for the FTMS developer fields.
//!
//! Field IDs and names are STABLE once shipped (see SPEC.md section 6) —
//! changing them breaks users' historical charts. Developer fields only:
//! no :nativeNum override (open maintainer decision, SPEC.md section 9).
//!
//! FIELD BUDGET — two limits bind. (1) 32 bytes of developer fields
//! per record message for a data field: the v0.2 build crossed it at
//! its 9th createField() ("New Field out of memory for FIT data",
//! FR970 2026-11-30). (2) A shared activity pool of roughly 16
//! developer fields across ALL Connect IQ data fields in the
//! activity: hardware-verified 2026-12-16, when this field's 7 plus
//! another field's 9 hit the pool exactly and the later creator
//! crashed. The default set is therefore FIVE machine-reported
//! primaries (speed, distance, incline, power, cadence; 18 bytes),
//! leaving pool headroom for other fields; heart rate (duplicates
//! native recording) and elevation gain (derived, recomputable) are
//! opt-in via the customFields setting. Generic quantities are
//! SHARED across machine kinds: one activity is one machine kind
//! anyway, so per-activity the series stay pure. (v0.2's separate
//! bike speed/power/distance fields, ids 6-9, never recorded a
//! single activity — the build crashed on load — so id 6 is reused
//! here for cadence with no shipped history to protect.)
//!
//! Optional fields (elevation gain, cadence) are created inside
//! try/catch: on a device with a smaller budget the field degrades to
//! the core series instead of crashing.
//!
//! Which fields exist is configurable (see properties.xml): with the
//! customFields master switch off, the default prioritized set (the
//! five primaries above) is created; with it on, only the record*
//! toggles the user enabled. Fields are created in priority order (speed, distance,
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
    //! are simply not staged — absent is not zero. NOTE, verified on
    //! hardware 2026-12-16: staged values DO repeat in later records
    //! until restaged, so a dropped link freezes the series at its
    //! last values unless writeInvalid() marks the gap.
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

    //! Mark every created field invalid, once, when the link has been
    //! down long enough that repeating the last staged values would
    //! falsify the record. Float fields take NaN (the FIT invalid
    //! pattern), integer fields their type's invalid sentinel. Each
    //! stage is individually guarded: a refused marker must not take
    //! the field down with it.
    function writeInvalid() {
        // No NaN literal in Monkey C (0.0/0.0 is a compile error);
        // sqrt of a negative yields NaN at runtime.
        var nan = 0.0;
        try {
            nan = Math.sqrt(-1.0);
        } catch (e) {
            System.println("FTMS: NaN unavailable, staging 0.0");
        }
        stageInvalid(_speedField, nan);
        stageInvalid(_distanceField, nan);
        stageInvalid(_inclineField, nan);
        stageInvalid(_powerField, 32767);
        stageInvalid(_heartRateField, 255);
        stageInvalid(_elevationGainField, nan);
        stageInvalid(_cadenceField, nan);
    }

    hidden function stageInvalid(field, value) {
        if (field == null) {
            return;
        }
        try {
            field.setData(value);
        } catch (e) {
            System.println("FTMS: invalid marker refused: "
                + e.getErrorMessage());
        }
    }
}
