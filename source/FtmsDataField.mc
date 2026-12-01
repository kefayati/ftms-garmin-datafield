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

        // Connection dot: green = subscribed, yellow = working on it,
        // red = disconnected, white/grey = starting. First visual cue
        // before reading any text.
        var dotColor = Graphics.COLOR_LT_GRAY;
        if (_manager != null) {
            var st = _manager.getState();
            if (st == FtmsBleManager.STATE_SUBSCRIBED) {
                dotColor = Graphics.COLOR_GREEN;
            } else if (st == FtmsBleManager.STATE_SCANNING
                || st == FtmsBleManager.STATE_PAIRING
                || st == FtmsBleManager.STATE_CONNECTED) {
                dotColor = Graphics.COLOR_YELLOW;
            } else if (st == FtmsBleManager.STATE_DISCONNECTED) {
                dotColor = Graphics.COLOR_RED;
            }
        }
        dc.setColor(dotColor, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(14, 14, 6);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);

        // Line 1: connection status
        dc.drawText(width / 2, height * 0.04, Graphics.FONT_XTINY,
            "FTMS: " + status, Graphics.TEXT_JUSTIFY_CENTER);

        // Line 2: WHICH machine we picked up. The advertised name is
        // captured from the scan result at pairing time (see
        // FtmsBleManager.getDeviceName()); before pairing this shows the
        // mode so an empty config never looks like a black box:
        // "auto (any FTMS)" or the configured name filter.
        var deviceText = "auto (any FTMS)";
        if (_manager != null) {
            var pairedName = _manager.getDeviceName();
            if (pairedName != null && pairedName.length() > 0) {
                deviceText = pairedName;
                var rssi = _manager.getDeviceRssi();
                if (rssi != null) {
                    deviceText += " " + rssi.toString();
                }
            } else {
                var filter = Application.getApp().getProperty("deviceNameFilter");
                if (filter != null && filter.length() > 0) {
                    deviceText = "looking for: " + filter;
                }
            }
        }
        if (deviceText.length() > 22) {
            deviceText = deviceText.substring(0, 22);
        }
        dc.drawText(width / 2, height * 0.17, Graphics.FONT_XTINY,
            deviceText, Graphics.TEXT_JUSTIFY_CENTER);

        // Line 3: speed (big)
        var speedText = "--";
        if (sample != null && sample.hasKey(:speedKmh)) {
            if (_displayMph) {
                speedText = (sample[:speedKmh] * 0.621371).format("%.2f") + " mph";
            } else {
                speedText = sample[:speedKmh].format("%.2f") + " km/h";
            }
        }
        dc.drawText(width / 2, height * 0.30, Graphics.FONT_NUMBER_MEDIUM,
            speedText, Graphics.TEXT_JUSTIFY_CENTER);

        // Line 4: incline + machine distance
        var inclineText = "-- %";
        if (sample != null && sample.hasKey(:inclinePercent)) {
            inclineText = sample[:inclinePercent].format("%.1f") + " %";
        }
        var distanceText = "-- km";
        if (sample != null && sample.hasKey(:distanceM)) {
            if (_displayMph) {
                distanceText = (sample[:distanceM] * 0.000621371).format("%.2f") + " mi";
            } else {
                distanceText = (sample[:distanceM] / 1000.0).format("%.2f") + " km";
            }
        }
        dc.drawText(width / 2, height * 0.62, Graphics.FONT_SMALL,
            inclineText + "   " + distanceText, Graphics.TEXT_JUSTIFY_CENTER);

        // Incline visual: a slope line whose angle follows the grade,
        // plus a bar scaled to 20% (fills blue; a downhill grade draws
        // in orange from the same baseline). Cheap primitives only.
        var slopeY = height * 0.76;
        if (sample != null && sample.hasKey(:inclinePercent)) {
            var incl = sample[:inclinePercent];
            var barW = width * 0.6;
            var barX = (width - barW) / 2;
            var frac = incl / 20.0;
            if (frac > 1.0) { frac = 1.0; }
            if (frac < -1.0) { frac = -1.0; }
            // slope line: rises to the right when incl > 0
            var rise = -frac * height * 0.07;
            dc.setPenWidth(3);
            dc.setColor(Graphics.COLOR_BLUE, Graphics.COLOR_TRANSPARENT);
            dc.drawLine(barX, slopeY, barX + barW, slopeY + rise);
            dc.setPenWidth(1);
            // grade bar under the slope line
            dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(barX, slopeY + 8, barW, 5);
            if (frac > 0.0) {
                dc.setColor(Graphics.COLOR_BLUE, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(barX, slopeY + 8, barW * frac, 5);
            } else if (frac < 0.0) {
                dc.setColor(Graphics.COLOR_ORANGE, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(barX, slopeY + 8, barW * (-frac), 5);
            }
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        }

        // Line 5: machine power + machine elapsed time (when the
        // machine reports them; FTMS treadmills commonly send both).
        var powerText = "-- W";
        if (sample != null && sample.hasKey(:powerW)) {
            powerText = sample[:powerW].toString() + " W";
        }
        var elapsedText = "--:--";
        if (sample != null && sample.hasKey(:elapsedTimeSec)) {
            var secs = sample[:elapsedTimeSec];
            elapsedText = (secs / 60).format("%d") + ":"
                + (secs % 60).format("%02d");
        }
        dc.drawText(width / 2, height * 0.90, Graphics.FONT_XTINY,
            powerText + "   " + elapsedText, Graphics.TEXT_JUSTIFY_CENTER);
    }
}
