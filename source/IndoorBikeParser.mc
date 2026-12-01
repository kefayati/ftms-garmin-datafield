using Toybox.Lang;

//! Pure parser for the FTMS Indoor Bike Data characteristic (0x2AD2).
//!
//! Imports Toybox.Lang only, same contract as TreadmillParser: raw
//! ByteArray in, Dictionary out, only fields the packet carried.
//! Keys deliberately reuse the treadmill names where the quantity is
//! the same (:speedKmh, :distanceM, :powerW, :heartRateBpm,
//! :elapsedTimeSec) so display and FIT code can share paths; bike-only
//! quantities get their own keys (:cadenceRpm, :avgCadenceRpm,
//! :resistanceLevel, :avgPowerW).
//!
//! Field order is flags-driven (FTMS spec, Indoor Bike Data):
//!   bit 0  More Data — INVERTED: Instantaneous Speed present when 0
//!   bit 1  Average Speed            uint16, 0.01 km/h
//!   bit 2  Instantaneous Cadence    uint16, 0.5 rpm
//!   bit 3  Average Cadence          uint16, 0.5 rpm
//!   bit 4  Total Distance           uint24, 1 m
//!   bit 5  Resistance Level         sint16, unitless
//!          TODO: verify resolution against the FTMS spec text
//!          (stored raw for now).
//!   bit 6  Instantaneous Power      sint16, W
//!   bit 7  Average Power            sint16, W
//!   bit 8  Expended Energy          total uint16 kcal + per-hour
//!          uint16 kcal + per-minute uint8 kcal
//!   bit 9  Heart Rate               uint8, bpm
//!   bit 10 Metabolic Equivalent     uint8, 0.1 MET
//!   bit 11 Elapsed Time             uint16, s
//!   bit 12 Remaining Time           uint16, s
class IndoorBikeParser {

    static function parse(value) {
        if (value == null || value.size() < 2) {
            return null;
        }

        var result = {};
        var flags = TreadmillParser.readUint16(value, 0);
        result[:flags] = flags;
        var offset = 2;

        // Bit 0 is inverted: Instantaneous Speed present when bit is 0.
        if ((flags & 0x0001) == 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:speedKmh] = TreadmillParser.readUint16(value, offset) / 100.0;
            offset += 2;
        }
        // Bit 1: Average Speed, 0.01 km/h
        if ((flags & 0x0002) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:avgSpeedKmh] = TreadmillParser.readUint16(value, offset) / 100.0;
            offset += 2;
        }
        // Bit 2: Instantaneous Cadence, 0.5 rpm
        if ((flags & 0x0004) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:cadenceRpm] = TreadmillParser.readUint16(value, offset) / 2.0;
            offset += 2;
        }
        // Bit 3: Average Cadence, 0.5 rpm
        if ((flags & 0x0008) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:avgCadenceRpm] = TreadmillParser.readUint16(value, offset) / 2.0;
            offset += 2;
        }
        // Bit 4: Total Distance, uint24, 1 m
        if ((flags & 0x0010) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 3)) { return result; }
            result[:distanceM] = TreadmillParser.readUint24(value, offset);
            offset += 3;
        }
        // Bit 5: Resistance Level, sint16, unitless (raw; see header TODO)
        if ((flags & 0x0020) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:resistanceLevel] = TreadmillParser.readSint16(value, offset);
            offset += 2;
        }
        // Bit 6: Instantaneous Power, sint16, W
        if ((flags & 0x0040) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:powerW] = TreadmillParser.readSint16(value, offset);
            offset += 2;
        }
        // Bit 7: Average Power, sint16, W
        if ((flags & 0x0080) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:avgPowerW] = TreadmillParser.readSint16(value, offset);
            offset += 2;
        }
        // Bit 8: Expended Energy (uint16) + Energy/Hour (uint16) + Energy/Min (uint8), kcal
        if ((flags & 0x0100) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 5)) { return result; }
            result[:totalEnergyKcal] = TreadmillParser.readUint16(value, offset);
            offset += 2;
            result[:energyPerHourKcal] = TreadmillParser.readUint16(value, offset);
            offset += 2;
            result[:energyPerMinuteKcal] = value[offset];
            offset += 1;
        }
        // Bit 9: Heart Rate, uint8, bpm
        if ((flags & 0x0200) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 1)) { return result; }
            result[:heartRateBpm] = value[offset];
            offset += 1;
        }
        // Bit 10: Metabolic Equivalent, uint8, 0.1 MET
        if ((flags & 0x0400) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 1)) { return result; }
            result[:metabolicEquivalent] = value[offset] / 10.0;
            offset += 1;
        }
        // Bit 11: Elapsed Time, uint16, s
        if ((flags & 0x0800) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:elapsedTimeSec] = TreadmillParser.readUint16(value, offset);
            offset += 2;
        }
        // Bit 12: Remaining Time, uint16, s
        if ((flags & 0x1000) != 0) {
            if (!TreadmillParser.hasBytes(value, offset, 2)) { return result; }
            result[:remainingTimeSec] = TreadmillParser.readUint16(value, offset);
            offset += 2;
        }

        return result;
    }
}
