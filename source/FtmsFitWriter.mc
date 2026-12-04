using Toybox.FitContributor as Fit;

//! FitContributor wrapper for the FTMS developer fields.
//!
//! Field IDs and names are STABLE once shipped (see SPEC.md section 6) —
//! changing them breaks users' historical charts. Developer fields only:
//! no :nativeNum override (open maintainer decision, SPEC.md section 9).
//!
//! Usage: construct with the DataField itself (data fields create fields on
//! themselves — there is no ActivityRecording.Session in a data field),
//! then call writeSample() from compute().
class FtmsFitWriter {

    const FIELD_ID_SPEED = 0;
    const FIELD_ID_INCLINE = 1;
    const FIELD_ID_DISTANCE = 2;
    const FIELD_ID_POWER = 3;
    const FIELD_ID_ELEVATION_GAIN = 4;
    const FIELD_ID_HEART_RATE = 5;

    hidden var _speedField;
    hidden var _inclineField;
    hidden var _distanceField;
    hidden var _powerField;
    hidden var _elevationGainField;
    hidden var _heartRateField;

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
        _elevationGainField = dataField.createField(
            "ftms_elevation_gain", FIELD_ID_ELEVATION_GAIN, Fit.DATA_TYPE_FLOAT,
            { :mesgType => Fit.MESG_TYPE_RECORD, :units => "m" });
        _heartRateField = dataField.createField(
            "ftms_heart_rate", FIELD_ID_HEART_RATE, Fit.DATA_TYPE_UINT8,
            { :mesgType => Fit.MESG_TYPE_RECORD, :units => "bpm" });
    }

    //! Stage the values from one parsed TreadmillParser sample.
    //! Fields the machine did not send are simply not staged — absent is
    //! not zero, and a stale staged value would keep being written once
    //! per second by the system.
    //! TODO: verify against SDK — whether setData() on only a subset of
    //! fields per compute() leaves previously staged values in later
    //! records (MoxyField pattern stages every field every compute()).
    //! If it does, track "last written sample count" and clear fields
    //! explicitly when the machine stops sending them.
    function writeSample(sample) {
        if (sample == null) {
            return;
        }
        if (sample.hasKey(:speedKmh)) {
            _speedField.setData(sample[:speedKmh]);
        }
        if (sample.hasKey(:inclinePercent)) {
            _inclineField.setData(sample[:inclinePercent]);
        }
        if (sample.hasKey(:distanceM)) {
            _distanceField.setData(sample[:distanceM].toFloat());
        }
        if (sample.hasKey(:powerW)) {
            _powerField.setData(sample[:powerW]);
        }
        if (sample.hasKey(:elevationGainPosM)) {
            _elevationGainField.setData(sample[:elevationGainPosM]);
        }
        if (sample.hasKey(:heartRateBpm)) {
            _heartRateField.setData(sample[:heartRateBpm]);
        }
    }
}
