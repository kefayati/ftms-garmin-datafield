using Toybox.Lang;

//! Pure parser for the FTMS Treadmill Data characteristic (0x2ACD).
//!
//! Imports Toybox.Lang only, so it can be unit-tested without a radio,
//! a session, or any other Toybox module. See SPEC.md section 5 for the
//! field table this implements.
//!
//! Input : Lang.ByteArray, the raw notification value.
//! Output: Lang.Dictionary with a subset of these keys (only fields the
//!         packet actually carried are present):
//!           :flags, :speedKmh, :avgSpeedKmh, :distanceM,
//!           :inclinePercent, :rampAngleDeg,
//!           :elevationGainPosM, :elevationGainNegM,
//!           :paceSecPer500m, :avgPaceSecPer500m,
//!           :totalEnergyKcal, :energyPerHourKcal, :energyPerMinuteKcal,
//!           :heartRateBpm, :metabolicEquivalent,
//!           :elapsedTimeSec, :remainingTimeSec,
//!           :forceOnBeltN, :powerW
//!         Floats for scaled values, Numbers for raw-count values.
//!         null if the packet is malformed (< 2 bytes). A truncated
//!         packet returns the fields decoded before the truncation.
class TreadmillParser {

    //! Parse one Treadmill Data value.
    static function parse(value) {
        if (value == null || value.size() < 2) {
            return null;
        }

        var result = {};
        var flags = readUint16(value, 0);
        result[:flags] = flags;
        var offset = 2;

        // Bit 0 is inverted: Instantaneous Speed present when bit is 0.
        if ((flags & 0x0001) == 0) {
            if (!hasBytes(value, offset, 2)) { return result; }
            result[:speedKmh] = readUint16(value, offset) / 100.0;
            offset += 2;
        }
        // Bit 1: Average Speed, 0.01 km/h
        if ((flags & 0x0002) != 0) {
            if (!hasBytes(value, offset, 2)) { return result; }
            result[:avgSpeedKmh] = readUint16(value, offset) / 100.0;
            offset += 2;
        }
        // Bit 2: Total Distance, uint24, 1 m
        if ((flags & 0x0004) != 0) {
            if (!hasBytes(value, offset, 3)) { return result; }
            result[:distanceM] = readUint24(value, offset);
            offset += 3;
        }
        // Bit 3: Inclination (sint16, 0.1 %) + Ramp Angle (sint16, 0.1 deg)
        if ((flags & 0x0008) != 0) {
            if (!hasBytes(value, offset, 4)) { return result; }
            result[:inclinePercent] = readSint16(value, offset) / 10.0;
            offset += 2;
            result[:rampAngleDeg] = readSint16(value, offset) / 10.0;
            offset += 2;
        }
        // Bit 4: Positive + Negative Elevation Gain, uint16 each, 0.1 m
        if ((flags & 0x0010) != 0) {
            if (!hasBytes(value, offset, 4)) { return result; }
            result[:elevationGainPosM] = readUint16(value, offset) / 10.0;
            offset += 2;
            result[:elevationGainNegM] = readUint16(value, offset) / 10.0;
            offset += 2;
        }
        // Bit 5: Instantaneous Pace, seconds per 500 m
        // TODO: verify pace unit basis against the FTMS specification text.
        if ((flags & 0x0020) != 0) {
            if (!hasBytes(value, offset, 2)) { return result; }
            result[:paceSecPer500m] = readUint16(value, offset);
            offset += 2;
        }
        // Bit 6: Average Pace, seconds per 500 m (same TODO as bit 5)
        if ((flags & 0x0040) != 0) {
            if (!hasBytes(value, offset, 2)) { return result; }
            result[:avgPaceSecPer500m] = readUint16(value, offset);
            offset += 2;
        }
        // Bit 7: Total Energy (uint16) + Energy/Hour (uint16) + Energy/Min (uint8), kcal
        if ((flags & 0x0080) != 0) {
            if (!hasBytes(value, offset, 5)) { return result; }
            result[:totalEnergyKcal] = readUint16(value, offset);
            offset += 2;
            result[:energyPerHourKcal] = readUint16(value, offset);
            offset += 2;
            result[:energyPerMinuteKcal] = value[offset];
            offset += 1;
        }
        // Bit 8: Heart Rate, uint8, bpm
        if ((flags & 0x0100) != 0) {
            if (!hasBytes(value, offset, 1)) { return result; }
            result[:heartRateBpm] = value[offset];
            offset += 1;
        }
        // Bit 9: Metabolic Equivalent, uint8
        // TODO: verify resolution (assumed 0.1 MET) against FTMS spec text.
        if ((flags & 0x0200) != 0) {
            if (!hasBytes(value, offset, 1)) { return result; }
            result[:metabolicEquivalent] = value[offset] / 10.0;
            offset += 1;
        }
        // Bit 10: Elapsed Time, uint16, s
        if ((flags & 0x0400) != 0) {
            if (!hasBytes(value, offset, 2)) { return result; }
            result[:elapsedTimeSec] = readUint16(value, offset);
            offset += 2;
        }
        // Bit 11: Remaining Time, uint16, s
        if ((flags & 0x0800) != 0) {
            if (!hasBytes(value, offset, 2)) { return result; }
            result[:remainingTimeSec] = readUint16(value, offset);
            offset += 2;
        }
        // Bit 12: Force On Belt (sint16, N) + Power Output (sint16, W)
        if ((flags & 0x1000) != 0) {
            if (!hasBytes(value, offset, 4)) { return result; }
            result[:forceOnBeltN] = readSint16(value, offset);
            offset += 2;
            result[:powerW] = readSint16(value, offset);
            offset += 2;
        }
        // Bits 13-15 are reserved and carry no fields.

        return result;
    }

    static function hasBytes(value, offset, count) {
        return value.size() >= offset + count;
    }

    //! Little-endian uint16 at offset. ByteArray elements are Numbers 0-255.
    static function readUint16(value, offset) {
        return (value[offset] & 0xFF) | ((value[offset + 1] & 0xFF) << 8);
    }

    //! Little-endian uint24 at offset.
    static function readUint24(value, offset) {
        return (value[offset] & 0xFF)
            | ((value[offset + 1] & 0xFF) << 8)
            | ((value[offset + 2] & 0xFF) << 16);
    }

    //! Little-endian sint16 (two's complement) at offset.
    static function readSint16(value, offset) {
        var raw = readUint16(value, offset);
        if (raw >= 0x8000) {
            raw -= 0x10000;
        }
        return raw;
    }
}
