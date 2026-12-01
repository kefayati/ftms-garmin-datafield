using Toybox.Activity;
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
        _fitWriter = new FtmsFitWriter(self, resolveFieldConfig());
    }

    //! Which FIT fields to record. Master switch off (default): the
    //! default prioritized set — everything on. On: the individual
    //! record* toggles (each defaults on when unset).
    hidden function resolveFieldConfig() {
        var app = Application.getApp();
        var custom = app.getProperty("customFields");
        if (custom == null || !custom) {
            return {
                :speed => true, :distance => true, :incline => true,
                :power => true, :heartRate => true,
                :elevationGain => true, :cadence => true
            };
        }
        return {
            :speed => fieldToggle(app, "recordSpeed"),
            :distance => fieldToggle(app, "recordDistance"),
            :incline => fieldToggle(app, "recordIncline"),
            :power => fieldToggle(app, "recordPower"),
            :heartRate => fieldToggle(app, "recordHeartRate"),
            :elevationGain => fieldToggle(app, "recordElevationGain"),
            :cadence => fieldToggle(app, "recordCadence")
        };
    }

    hidden function fieldToggle(app, key) {
        var v = app.getProperty(key);
        if (v == null) {
            return true;
        }
        return v;
    }

    function compute(info) {
        if (_manager == null || _fitWriter == null) {
            return;
        }
        // Feed the activity's sport to the manager: in machineType=auto
        // it decides whether we bind as a treadmill or an indoor bike,
        // so the same field can be added once and adapt per activity.
        // Guarded: a symbol surprise here must never crash compute()
        // (see sportPreference — the subSport crash of 2026-11-30).
        if (info != null) {
            try {
                _manager.setSportPreference(sportPreference(info));
            } catch (e) {
                System.println("FTMS: sport read failed: " + e.getErrorMessage());
            }
        }
        var count = _manager.getSampleCount();
        if (count != _lastWrittenSampleCount) {
            _fitWriter.writeSample(_manager.getLatestSample());
            _lastWrittenSampleCount = count;
        }
    }

    //! Map an Activity.Info sport to a machine kind: cycling -> bike;
    //! running/walking/fitness-equipment -> treadmill; anything else
    //! returns null (auto mode then defaults to treadmill).
    //!
    //! SPORT ONLY — do not touch info.subSport. On the FR970
    //! (firmware 19.23, CIQ API 6.0.4) Activity.Info has no 'subSport'
    //! symbol, and in Monkey C the member lookup itself throws
    //! "Symbol Not Found" (a null check does NOT protect against it).
    //! That crashed compute() every second on 2026-11-30 and made the
    //! watch unresponsive. Garmin's Bike Indoor profile reports
    //! SPORT_CYCLING and its Treadmill profile reports SPORT_RUNNING,
    //! so sport alone carries the signal we need.
    hidden function sportPreference(info) {
        var sport = info.sport;
        if (sport == null) {
            return null;
        }
        if (sport == Activity.SPORT_CYCLING) {
            return :bike;
        }
        if (sport == Activity.SPORT_RUNNING
            || sport == Activity.SPORT_WALKING
            || sport == Activity.SPORT_FITNESS_EQUIPMENT) {
            return :treadmill;
        }
        return null;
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

        // Line 4: treadmill shows incline + distance; bike shows
        // cadence + distance. Distance is shared.
        var isBike = (_manager != null && _manager.getMachineKind() == :bike);
        var leadText = "-- %";
        if (isBike) {
            leadText = "-- rpm";
            if (sample != null && sample.hasKey(:cadenceRpm)) {
                leadText = sample[:cadenceRpm].format("%.0f") + " rpm";
            }
        } else if (sample != null && sample.hasKey(:inclinePercent)) {
            leadText = sample[:inclinePercent].format("%.1f") + " %";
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
            leadText + "   " + distanceText, Graphics.TEXT_JUSTIFY_CENTER);

        // Visual band: treadmill draws the incline slope + grade bar;
        // bike draws a power bar scaled to 300 W (orange fill).
        var slopeY = height * 0.76;
        if (isBike) {
            if (sample != null && sample.hasKey(:powerW)) {
                var pBarW = width * 0.6;
                var pBarX = (width - pBarW) / 2;
                var pFrac = sample[:powerW] / 300.0;
                if (pFrac > 1.0) { pFrac = 1.0; }
                if (pFrac < 0.0) { pFrac = 0.0; }
                dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(pBarX, slopeY, pBarW, 8);
                dc.setColor(Graphics.COLOR_ORANGE, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(pBarX, slopeY, pBarW * pFrac, 8);
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            }
        } else if (sample != null && sample.hasKey(:inclinePercent)) {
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
