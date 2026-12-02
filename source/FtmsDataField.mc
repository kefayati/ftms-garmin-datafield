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
    hidden var _sportResolved;
    hidden var _diagTick = 0;  // TEMP diagnostic rotation counter

    function initialize(manager) {
        DataField.initialize();
        _manager = manager;
        _lastWrittenSampleCount = -1;
        _sportResolved = false;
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
        // Feed the activity profile's sport to the manager: in
        // machineType=auto it decides whether we bind as a treadmill
        // or an indoor bike, so the same field can be added once and
        // adapt per activity. Resolved once (a profile cannot change
        // mid-activity), retried while the profile is unavailable.
        if (!_sportResolved) {
            resolveSportPreference();
        }
        // The manager has no timer of its own; compute()'s ~1 Hz
        // cadence is the heartbeat for its pairing/verify timeouts,
        // and the activity timer's state scopes anonymous discovery
        // to the start of the activity.
        _manager.checkTimeouts();
        if (info != null && info.timerState != null) {
            _manager.setTimerRunning(info.timerState == Activity.TIMER_STATE_ON);
        }
        var count = _manager.getSampleCount();
        if (count != _lastWrittenSampleCount) {
            _fitWriter.writeSample(_manager.getLatestSample());
            _lastWrittenSampleCount = count;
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

        // TEMP DIAGNOSTIC (see FtmsBleManager.DEBUG_SCAN_LOG): while no
        // machine has produced a sample, replace the data lines with the
        // scan picture — how many advertisements were heard, and a
        // rotating list of who advertised, marked when they carried
        // the FTMS service UUID. A photo of the watch is the evidence;
        // no log file needed.
        if (FtmsBleManager.DEBUG_SCAN_LOG && _manager != null && sample == null) {
            _diagTick += 1;
            var names = _manager.getDiagNames();
            var flags = _manager.getDiagFtmsFlags();
            var uuids = _manager.getDiagUuids();
            dc.drawText(width / 2, height * 0.30, Graphics.FONT_XTINY,
                "heard " + _manager.getDiagTotal() + " adv, "
                    + names.size() + " devs",
                Graphics.TEXT_JUSTIFY_CENTER);
            // What the connect-and-verify fallback is doing right
            // now: which attempt, what phase, how many candidates
            // remain in this round's queue.
            var attempts = _manager.getAnonAttempts();
            var queueLeft = _manager.getQueueSize();
            var st = _manager.getState();
            var phase;
            if (st == FtmsBleManager.STATE_PAIRING) {
                if (_manager.isFallbackPending() && attempts > 0) {
                    phase = "try #" + attempts + " connecting, "
                        + queueLeft + " left";
                } else if (_manager.isFallbackPending()) {
                    phase = "connecting (filter match)";
                } else {
                    phase = "pairing";
                }
            } else if (st == FtmsBleManager.STATE_CONNECTED) {
                phase = _manager.isFallbackPending()
                    ? ("try #" + attempts + " verifying, " + queueLeft + " left")
                    : "connected";
            } else if (st == FtmsBleManager.STATE_SUBSCRIBED) {
                phase = "connected";
            } else {
                phase = "queue: " + queueLeft + " waiting";
                if (attempts > 0) {
                    phase += ", tried " + attempts;
                }
                if (_manager.isWideNet()) {
                    phase += " · wide-net";
                }
            }
            dc.drawText(width / 2, height * 0.44, Graphics.FONT_XTINY,
                phase, Graphics.TEXT_JUSTIFY_CENTER);
            // Who the last fallback connection actually reached (GAP
            // Device Name read over the connection — the identity the
            // advertisement never gave us).
            var peerName = _manager.getDiagPeerName();
            if (peerName != null && peerName.length() > 0) {
                var peerText = "peer: " + peerName;
                if (peerText.length() > 26) {
                    peerText = peerText.substring(0, 26);
                }
                dc.drawText(width / 2, height * 0.85, Graphics.FONT_XTINY,
                    peerText, Graphics.TEXT_JUSTIFY_CENTER);
            }
            if (names.size() > 0) {
                // One advertiser at a time, ~4 s each (onUpdate ticks
                // about once a second): name + FTMS flag, then the
                // service UUIDs it advertised, short form. FTMS-flagged
                // advertisers sort first so they stay findable.
                var order = [];
                for (var i = 0; i < names.size(); i++) {
                    if (flags[i]) {
                        order.add(i);
                    }
                }
                for (var i = 0; i < names.size(); i++) {
                    if (!flags[i]) {
                        order.add(i);
                    }
                }
                var pos = (_diagTick / 4) % order.size();
                var idx = order[pos];
                var entry = names[idx];
                if (entry.length() > 16) {
                    entry = entry.substring(0, 16);
                }
                entry += flags[idx] ? " +1826" : " -----";
                dc.drawText(width / 2, height * 0.58, Graphics.FONT_XTINY,
                    (pos + 1) + "/" + order.size() + " " + entry,
                    Graphics.TEXT_JUSTIFY_CENTER);
                dc.drawText(width / 2, height * 0.71, Graphics.FONT_XTINY,
                    uuids[idx], Graphics.TEXT_JUSTIFY_CENTER);
            }
            return;
        }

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
