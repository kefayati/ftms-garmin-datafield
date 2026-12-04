using Toybox.Application;
using Toybox.Graphics;
using Toybox.Lang;
using Toybox.WatchUi;

//! The data field itself: display + FIT recording.
//!
//! compute(info) runs about once per second while the activity timer runs;
//! it stages the latest FTMS sample into the FIT writer — but only when the
//! BLE manager's sample counter has advanced, so a dead treadmill does not
//! get its last values written as if they were fresh every second.
//! (The system may still repeat the last staged value in records; see the
//! TODO in FtmsFitWriter.)
class FtmsDataField extends WatchUi.DataField {

    hidden var _manager;
    hidden var _fitWriter;
    hidden var _lastWrittenSampleCount;
    hidden var _displayMph;

    function initialize(manager) {
        DataField.initialize();
        _manager = manager;
        _lastWrittenSampleCount = -1;
        _displayMph = false;
        var mph = Application.getApp().getProperty("displayMph");
        if (mph != null) {
            _displayMph = mph;
        }
        // createField() must happen in the data field's initialize()
        // (MoxyField sample pattern).
        _fitWriter = new FtmsFitWriter(self);
    }

    function compute(info) {
        if (_manager == null || _fitWriter == null) {
            return;
        }
        var count = _manager.getSampleCount();
        if (count != _lastWrittenSampleCount) {
            _fitWriter.writeSample(_manager.getLatestSample());
            _lastWrittenSampleCount = count;
        }
    }

    function onUpdate(dc) {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);

        var width = dc.getWidth();
        var height = dc.getHeight();
        var sample = (_manager != null) ? _manager.getLatestSample() : null;
        var status = (_manager != null) ? _manager.getStatusText() : "Starting";

        // Line 1: connection status
        dc.drawText(width / 2, height * 0.08, Graphics.FONT_XTINY,
            "FTMS: " + status, Graphics.TEXT_JUSTIFY_CENTER);

        // Line 2: speed
        var speedText = "--";
        if (sample != null && sample.hasKey(:speedKmh)) {
            if (_displayMph) {
                speedText = (sample[:speedKmh] * 0.621371).format("%.2f") + " mph";
            } else {
                speedText = sample[:speedKmh].format("%.2f") + " km/h";
            }
        }
        dc.drawText(width / 2, height * 0.32, Graphics.FONT_NUMBER_MEDIUM,
            speedText, Graphics.TEXT_JUSTIFY_CENTER);

        // Line 3: incline + machine distance
        var inclineText = "-- %";
        if (sample != null && sample.hasKey(:inclinePercent)) {
            inclineText = sample[:inclinePercent].format("%.1f") + " %";
        }
        var distanceText = "-- km";
        if (sample != null && sample.hasKey(:distanceM)) {
            distanceText = (sample[:distanceM] / 1000.0).format("%.2f") + " km";
        }
        dc.drawText(width / 2, height * 0.72, Graphics.FONT_SMALL,
            inclineText + "   " + distanceText, Graphics.TEXT_JUSTIFY_CENTER);
    }
}
