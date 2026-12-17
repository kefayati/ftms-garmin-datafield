using Toybox.Activity;
using Toybox.Application;
using Toybox.Graphics;
using Toybox.Lang;
using Toybox.System;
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
    hidden var _statute;  // display units: true = mph/mi, false = km/h, km
    hidden var _sportResolved;
    hidden var _staleStaged;  // FIT invalid markers staged for this outage

    function initialize(manager) {
        DataField.initialize();
        _manager = manager;
        _lastWrittenSampleCount = -1;
        _sportResolved = false;
        _staleStaged = false;
        _statute = resolveStatute();
        // createField() must happen in the data field's initialize()
        // (MoxyField sample pattern).
        _fitWriter = new FtmsFitWriter(self, resolveFieldConfig());
    }

    //! Display units follow the watch's distance-unit preference
    //! (System.getDeviceSettings().distanceUnits); statute (mph/mi)
    //! is the fallback when the preference cannot be read. Display
    //! only — FIT recording is always km/h and metres.
    hidden function resolveStatute() {
        try {
            var settings = System.getDeviceSettings();
            if (settings != null && settings.distanceUnits != null) {
                return settings.distanceUnits != System.UNIT_METRIC;
            }
        } catch (e) {
            System.println("FTMS: distanceUnits read failed: "
                + e.getErrorMessage());
        }
        return true;
    }

    //! Which FIT fields to record. Master switch off (default): the
    //! five machine-reported primaries. Heart rate (duplicates native
    //! recording) and elevation gain (derived) stay off by default:
    //! the activity's developer-field pool (~16) is shared with every
    //! other data field, and the full seven plus a 9-field companion
    //! field hit it exactly and crashed the later creator
    //! (hardware-verified 2026-12-16). On: the individual record*
    //! toggles (each defaults on when unset).
    hidden function resolveFieldConfig() {
        var app = Application.getApp();
        var custom = app.getProperty("customFields");
        if (custom == null || !custom) {
            return {
                :speed => true, :distance => true, :incline => true,
                :power => true, :heartRate => false,
                :elevationGain => false, :cadence => true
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
        // Feed the activity profile's sport to the manager: in
        // machineType=auto it decides whether we bind as a treadmill
        // or an indoor bike, so the same field can be added once and
        // adapt per activity. Resolved once (a profile cannot change
        // mid-activity), retried while the profile is unavailable.
        if (!_sportResolved) {
            resolveSportPreference();
        }
        _manager.checkTimeouts();
        var count = _manager.getSampleCount();
        if (count != _lastWrittenSampleCount) {
            _fitWriter.writeSample(_manager.getLatestSample());
            _lastWrittenSampleCount = count;
            _staleStaged = false;
        } else if (!_staleStaged && _lastWrittenSampleCount > 0) {
            // Link down: staged values repeat in every record until
            // restaged, so after a grace period mark the gap invalid
            // instead of freezing the series at its last values.
            var ageMs = _manager.getSampleAgeMs();
            if (ageMs != null && ageMs > 10000) {
                _fitWriter.writeInvalid();
                _staleStaged = true;
            }
        }
    }

    //! Resolve the activity profile's sport into a machine-kind
    //! preference, once. Source: Activity.getProfileInfo() ->
    //! ProfileInfo.sport / .subSport (API 3.2.0+).
    //!
    //! HARD-WON LESSON (two crash-loops, 2026-11-30): the Activity.Info
    //! object handed to compute() has NO sport and NO subSport member
    //! at all — the full attribute list in Garmin's API docs contains
    //! neither, on any API level. Touching info.sport / info.subSport
    //! throws "Symbol Not Found", which is NOT catchable and NOT
    //! guarded by a null check; in compute() that means a crash every
    //! second and an unresponsive watch. Sport lives on ProfileInfo.
    //!
    //! Devices below API 3.2 lack getProfileInfo: the `has` check
    //! tests symbol existence without throwing, and auto mode then
    //! simply keeps its treadmill default (fixed modes unaffected).
    //! Comparisons use the raw FIT sport numbers instead of the
    //! Activity.SPORT_* enum symbols, so no enum lookup can throw on
    //! old firmware either: running=1, cycling=2, fitness-equipment=4,
    //! walking=11, e-biking=21; subSport treadmill=1, indoor-cycling=6.
    hidden function resolveSportPreference() {
        try {
            if (Activity has :getProfileInfo) {
                var p = Activity.getProfileInfo();
                if (p != null && p.sport != null) {
                    _sportResolved = true;
                    _manager.setSportPreference(mapProfile(p.sport, p.subSport));
                }
            } else {
                _sportResolved = true;
            }
        } catch (e) {
            System.println("FTMS: getProfileInfo failed: " + e.getErrorMessage());
            _sportResolved = true;
        }
    }

    hidden function mapProfile(sport, subSport) {
        if (subSport != null && subSport == 6) {
            return :bike;  // indoor cycling
        }
        if (sport == 2 || sport == 21) {
            return :bike;  // cycling, e-biking
        }
        if (subSport != null && subSport == 1) {
            return :treadmill;
        }
        if (sport == 1 || sport == 11 || sport == 4) {
            return :treadmill;  // running, walking, fitness equipment
        }
        return null;
    }

    //! Layout tuned for a full-screen round face (FR970 class); other
    //! devices/shapes get adapted once this is stable. Positions are
    //! fractions of the field cell; value lines are fit-checked
    //! against width/height budgets and step down a font instead of
    //! clipping at the bezel, header lines truncate to their chord
    //! budget (no smaller font exists).
    function onUpdate(dc) {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);

        var width = dc.getWidth();
        var height = dc.getHeight();
        var sample = (_manager != null) ? _manager.getLatestSample() : null;
        var state = (_manager != null) ? _manager.getState()
            : FtmsBleManager.STATE_IDLE;
        var subscribed = (state == FtmsBleManager.STATE_SUBSCRIBED);
        var isBike = (_manager != null && _manager.getMachineKind() == :bike);
        var speedKmh = (sample != null && sample.hasKey(:speedKmh))
            ? sample[:speedKmh] : null;

        // Header text color carries the connection state: green =
        // subscribed, yellow = working on it, red = disconnected,
        // grey = starting. (Monochrome displays collapse color to
        // black/white; their indicator is part of the later
        // per-device adaptation.)
        var stateColor = Graphics.COLOR_LT_GRAY;
        if (subscribed) {
            stateColor = Graphics.COLOR_GREEN;
        } else if (state == FtmsBleManager.STATE_SCANNING
            || state == FtmsBleManager.STATE_PAIRING
            || state == FtmsBleManager.STATE_CONNECTED) {
            stateColor = Graphics.COLOR_YELLOW;
        } else if (state == FtmsBleManager.STATE_DISCONNECTED) {
            stateColor = Graphics.COLOR_RED;
        }

        // WHICH machine we picked up: the advertised name captured at
        // pairing time (see FtmsBleManager.getDeviceName()); before
        // pairing this shows the mode so an empty config never looks
        // like a black box: "auto (any FTMS)" or the name filter.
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

        // Once subscribed, the device identity is all the header
        // needs; before that, status above it explains the wait.
        dc.setColor(stateColor, Graphics.COLOR_TRANSPARENT);
        if (subscribed) {
            drawHeaderLine(dc, width, height * 0.06, deviceText,
                width * 0.50);
        } else {
            var status = (_manager != null) ? _manager.getStatusText()
                : "Starting";
            drawHeaderLine(dc, width, height * 0.04, status,
                width * 0.42);
            drawHeaderLine(dc, width, height * 0.125, deviceText,
                width * 0.64);
        }
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);

        // Retained values grey out when the link is down or samples
        // have stopped: the header color already signals state, this
        // marks the numbers themselves as last-known, not live.
        var sampleAgeMs = (_manager != null)
            ? _manager.getSampleAgeMs() : null;
        var stale = (sample != null && (!subscribed
            || (sampleAgeMs != null && sampleAgeMs > 5000)));
        if (stale) {
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        }

        // Center stage: pace on a treadmill (the number a runner
        // actually watches), speed on a bike. The unit is small, at
        // the number's lower right, and dropped if it would not fit.
        var centerText;
        var centerUnit;
        if (isBike) {
            centerUnit = _statute ? "mph" : "km/h";
            centerText = "--";
            if (speedKmh != null) {
                centerText = displaySpeed(speedKmh).format("%.2f");
            }
        } else {
            centerUnit = _statute ? "/mi" : "/km";
            centerText = paceText(speedKmh);
        }
        var centerFont = fitFont(dc, centerText,
            [Graphics.FONT_NUMBER_MILD, Graphics.FONT_LARGE,
             Graphics.FONT_MEDIUM], width * 0.80, height * 0.30);
        var centerY = height * 0.22;
        dc.drawText(width / 2, centerY, centerFont, centerText,
            Graphics.TEXT_JUSTIFY_CENTER);
        var numW = dc.getTextWidthInPixels(centerText, centerFont);
        var unitFont = Graphics.FONT_XTINY;
        var unitW = dc.getTextWidthInPixels(centerUnit, unitFont);
        var unitX = width / 2 + numW / 2 + width * 0.02;
        if (unitX + unitW < width * 0.92) {
            // Baseline-align with the digits, not the font box: the
            // box bottom sits below the digit baseline, which left
            // the unit floating low and detached from the number.
            var centerFontH = dc.getFontHeight(centerFont);
            dc.drawText(unitX,
                centerY + centerFontH - dc.getFontHeight(unitFont)
                    - centerFontH * 0.12,
                unitFont, centerUnit, Graphics.TEXT_JUSTIFY_LEFT);
        }

        // Secondary line: treadmill speed + incline; bike cadence +
        // power. Distance/elapsed live on the bottom line.
        var secondaryText;
        if (isBike) {
            var cadenceText = "-- rpm";
            if (sample != null && sample.hasKey(:cadenceRpm)) {
                cadenceText = sample[:cadenceRpm].format("%.0f") + " rpm";
            }
            secondaryText = cadenceText + "   " + powerText(sample);
        } else {
            var speedText = _statute ? "-- mph" : "-- km/h";
            if (speedKmh != null) {
                speedText = displaySpeed(speedKmh).format("%.2f")
                    + (_statute ? " mph" : " km/h");
            }
            var inclineText = "-- %";
            if (sample != null && sample.hasKey(:inclinePercent)) {
                inclineText = sample[:inclinePercent].format("%.1f") + " %";
            }
            secondaryText = speedText + "   " + inclineText;
        }
        drawCenteredFit(dc, width, height * 0.52, secondaryText,
            [Graphics.FONT_SMALL, Graphics.FONT_TINY, Graphics.FONT_XTINY],
            width * 0.88, height * 0.13);

        // Visual band: treadmill draws the incline slope + grade bar;
        // bike draws a power bar scaled to 300 W (orange fill).
        var slopeY = height * 0.68;
        if (isBike) {
            if (sample != null && sample.hasKey(:powerW)) {
                var pBarW = width * 0.6;
                var pBarX = (width - pBarW) / 2;
                var pFrac = sample[:powerW] / 300.0;
                if (pFrac > 1.0) { pFrac = 1.0; }
                if (pFrac < 0.0) { pFrac = 0.0; }
                dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(pBarX, slopeY, pBarW, 8);
                dc.setColor(stale ? Graphics.COLOR_LT_GRAY
                    : Graphics.COLOR_ORANGE, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(pBarX, slopeY, pBarW * pFrac, 8);
                dc.setColor(stale ? Graphics.COLOR_LT_GRAY
                    : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            }
        } else if (sample != null && sample.hasKey(:inclinePercent)) {
            var incl = sample[:inclinePercent];
            var barW = width * 0.6;
            var barX = (width - barW) / 2;
            var frac = incl / 20.0;
            if (frac > 1.0) { frac = 1.0; }
            if (frac < -1.0) { frac = -1.0; }
            // slope line: rises to the right when incl > 0
            var rise = -frac * height * 0.05;
            dc.setPenWidth(3);
            dc.setColor(stale ? Graphics.COLOR_LT_GRAY
                : Graphics.COLOR_BLUE, Graphics.COLOR_TRANSPARENT);
            dc.drawLine(barX, slopeY, barX + barW, slopeY + rise);
            dc.setPenWidth(1);
            // grade bar under the slope line
            dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(barX, slopeY + 8, barW, 5);
            if (frac > 0.0) {
                dc.setColor(stale ? Graphics.COLOR_LT_GRAY
                    : Graphics.COLOR_BLUE, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(barX, slopeY + 8, barW * frac, 5);
            } else if (frac < 0.0) {
                dc.setColor(stale ? Graphics.COLOR_DK_GRAY
                    : Graphics.COLOR_ORANGE, Graphics.COLOR_TRANSPARENT);
                dc.fillRectangle(barX, slopeY + 8, barW * (-frac), 5);
            }
            dc.setColor(stale ? Graphics.COLOR_LT_GRAY
                : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        }

        // Bottom line: machine distance + machine elapsed time, plus
        // machine power on a treadmill when the machine reports it
        // (bike power is already on the secondary line).
        var bottomText = distanceText(sample) + "   " + elapsedText(sample);
        if (!isBike && sample != null && sample.hasKey(:powerW)) {
            bottomText += "   " + powerText(sample);
        }
        if (dc.getTextWidthInPixels(bottomText, Graphics.FONT_XTINY)
                > width * 0.62) {
            // Long-run string on a small face: compact the
            // separators before stepping the font down.
            bottomText = distanceText(sample) + " " + elapsedText(sample);
            if (!isBike && sample != null && sample.hasKey(:powerW)) {
                bottomText += " " + powerText(sample);
            }
        }
        // Budget is the round face's chord at this height, not the
        // full width: a long-run string (distance + elapsed + power)
        // must step down before it reaches the bezel.
        drawCenteredFit(dc, width, height * 0.78, bottomText,
            [Graphics.FONT_TINY, Graphics.FONT_XTINY], width * 0.62,
            height * 0.13);
    }

    //! Speed in display units (mph when statute, else km/h as-is).
    hidden function displaySpeed(speedKmh) {
        return _statute ? speedKmh * 0.621371 : speedKmh;
    }

    //! Pace as M:SS per display distance unit, derived from machine
    //! speed; "--:--" when there is no usable speed.
    hidden function paceText(speedKmh) {
        // Below ~0.5 mph the belt is ramping or coasting, not
        // running: show the placeholder instead of a 3-4 digit pace.
        if (speedKmh == null || speedKmh < 0.8) {
            return "--:--";
        }
        var paceMin = 60.0 / displaySpeed(speedKmh);
        if (paceMin >= 100.0) {
            return "--:--";
        }
        var wholeMin = paceMin.toNumber();
        var secs = ((paceMin - wholeMin) * 60.0 + 0.5).toNumber();
        if (secs >= 60) {
            wholeMin += 1;
            secs -= 60;
        }
        return wholeMin.format("%d") + ":" + secs.format("%02d");
    }

    hidden function distanceText(sample) {
        if (sample != null && sample.hasKey(:distanceM)) {
            if (_statute) {
                return (sample[:distanceM] * 0.000621371).format("%.2f") + " mi";
            }
            return (sample[:distanceM] / 1000.0).format("%.2f") + " km";
        }
        return _statute ? "-- mi" : "-- km";
    }

    hidden function powerText(sample) {
        if (sample != null && sample.hasKey(:powerW)) {
            return sample[:powerW].toString() + " W";
        }
        return "-- W";
    }

    hidden function elapsedText(sample) {
        if (sample != null && sample.hasKey(:elapsedTimeSec)) {
            var secs = sample[:elapsedTimeSec];
            return (secs / 60).format("%d") + ":"
                + (secs % 60).format("%02d");
        }
        return "--:--";
    }

    //! Largest font from the ladder whose rendering of text fits
    //! maxWidth and whose height fits maxHeight (the height budget
    //! keeps wide-but-short split cells from overlapping lines);
    //! the smallest ladder entry if none fit.
    hidden function fitFont(dc, text, fonts, maxWidth, maxHeight) {
        for (var i = 0; i < fonts.size(); i++) {
            if (dc.getTextWidthInPixels(text, fonts[i]) <= maxWidth
                && dc.getFontHeight(fonts[i]) <= maxHeight) {
                return fonts[i];
            }
        }
        return fonts[fonts.size() - 1];
    }

    hidden function drawCenteredFit(dc, width, y, text, fonts,
            maxWidth, maxHeight) {
        dc.drawText(width / 2, y,
            fitFont(dc, text, fonts, maxWidth, maxHeight),
            text, Graphics.TEXT_JUSTIFY_CENTER);
    }

    //! Header line in FONT_XTINY, trimmed by measured pixel width
    //! to the round face's chord budget at its height. There is no
    //! smaller font to step down to, so long names/status strings
    //! truncate instead of clipping at both bezels.
    hidden function drawHeaderLine(dc, width, y, text, maxWidth) {
        var font = Graphics.FONT_XTINY;
        while (text.length() > 1
            && dc.getTextWidthInPixels(text, font) > maxWidth) {
            text = text.substring(0, text.length() - 1);
        }
        dc.drawText(width / 2, y, font, text,
            Graphics.TEXT_JUSTIFY_CENTER);
    }
}
