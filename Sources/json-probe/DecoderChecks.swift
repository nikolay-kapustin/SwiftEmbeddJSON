// Decoder checks on every target: strings, integers, Double (acceptance vectors),
// the decodeSensor example from the README.
import EmbeddedJSON

/// Calls body with a Span over the bytes of a StaticString.
func withBytes<R>(_ s: StaticString, _ body: (Span<UInt8>) -> R) -> R {
    s.withUTF8Buffer { body(Span(_unsafeElements: $0)) }
}

func doubleBits(_ lexeme: Span<UInt8>) -> UInt64? {
    do throws(JSONError) { return try JSONBytes.decodeDouble(lexeme).bitPattern } catch { return nil }
}

func checkDouble(_ s: StaticString, _ bits: UInt64?) -> Bool {
    withBytes(s) { doubleBits($0) == bits }
}

/// "1" + 800 zeros + "e-800" in a stack buffer: a long mantissa, the fallback path.
func checkLongMantissa() -> Bool {
    var buf = InlineArray<806, UInt8>(repeating: 0x30)    // '0'
    buf[0] = 0x31                                          // '1'
    buf[801] = 0x65                                        // 'e'
    buf[802] = 0x2D                                        // '-'
    buf[803] = 0x38; buf[804] = 0x30; buf[805] = 0x30      // 800
    return doubleBits(buf.span) == 0x3FF0_0000_0000_0000
}

func checkDecoders() -> Bool {
    var ok = true
    func expect(_ cond: Bool, _ label: StaticString) {
        if !cond { put("  FAIL: "); put(label); _ = putchar(10); ok = false }
    }

    // Double: acceptance vectors (boundaries, subnormals, overflow, long mantissa).
    expect(checkDouble("0", 0x0000_0000_0000_0000), "0")
    expect(checkDouble("-0", 0x8000_0000_0000_0000), "-0")
    expect(checkDouble("0.1", 0x3FB9_9999_9999_999A), "0.1")
    expect(checkDouble("9007199254740993", 0x4340_0000_0000_0000), "2^53+1")
    expect(checkDouble("9007199254740993.0000000000000000000001", 0x4340_0000_0000_0001), "2^53+1+eps")
    expect(checkDouble("5e-324", 0x0000_0000_0000_0001), "5e-324")
    expect(checkDouble("2.4703282292062327e-324", 0x0000_0000_0000_0000), "below half min subnormal")
    expect(checkDouble("2.4703282292062328e-324", 0x0000_0000_0000_0001), "above half min subnormal")
    expect(checkDouble("2.2250738585072011e-308", 0x000F_FFFF_FFFF_FFFF), "max subnormal")
    expect(checkDouble("2.2250738585072014e-308", 0x0010_0000_0000_0000), "min normal")
    expect(checkDouble("1.7976931348623157e308", 0x7FEF_FFFF_FFFF_FFFF), "max")
    expect(checkDouble("1.7976931348623158e308", 0x7FEF_FFFF_FFFF_FFFF), "max (rounds down)")
    expect(checkDouble("1.7976931348623159e308", nil), "overflow")
    expect(checkDouble("1e309", nil), "1e309")
    expect(checkDouble("1e-400", 0), "underflow")
    expect(checkDouble("-21.5", 0xC035_8000_0000_0000), "-21.5")
    expect(checkLongMantissa(), "1 + 800 zeros e-800")

    // Integers.
    let intOK = withBytes("-9223372036854775808") { s -> Bool in
        do throws(JSONError) { return try JSONBytes.decodeInt64(s) == Int64.min } catch { return false }
    }
    expect(intOK, "Int64.min")
    let uintOK = withBytes("18446744073709551615") { s -> Bool in
        do throws(JSONError) { return try JSONBytes.decodeUInt64(s) == UInt64.max } catch { return false }
    }
    expect(uintOK, "UInt64.max")
    let overflowOK = withBytes("9223372036854775808") { s -> Bool in
        do throws(JSONError) { _ = try JSONBytes.decodeInt64(s); return false }
        catch { return error == JSONError(.numberOutOfRange, at: 0) }
    }
    expect(overflowOK, "Int64 overflow")
    let intWidthOK = withBytes("2147483648") { s -> Bool in
        do throws(JSONError) { return Int64(try JSONBytes.decodeInt(s)) == 2_147_483_648 && Int.bitWidth == 64 }
        catch { return Int.bitWidth == 32 && error.kind == .numberOutOfRange }
    }
    expect(intWidthOK, "Int platform width")

    // Strings: escapes, a surrogate pair, output too small.
    var out = InlineArray<8, UInt8>(repeating: 0)
    let strOK = withBytes("A\u{5C}u00e9\u{5C}uD83D\u{5C}uDE00") { raw -> Bool in
        var span = out.mutableSpan
        do throws(JSONError) { return try JSONBytes.decodeString(raw, into: &span) == 7 } catch { return false }
    }
    expect(strOK && out[0] == 0x41 && out[1] == 0xC3 && out[2] == 0xA9 && out[3] == 0xF0 && out[6] == 0x80,
           "decodeString")
    let smallOK = withBytes("abcdefgh€") { raw -> Bool in
        var span = out.mutableSpan
        do throws(JSONError) { _ = try JSONBytes.decodeString(raw, into: &span); return false }
        catch { return error == JSONError(.outputTooSmall, at: 8) }
    }
    expect(smallOK, "outputTooSmall")
    let countOK = withBytes("\u{5C}uD83D\u{5C}uDE00\u{5C}n") { raw -> Bool in
        do throws(JSONError) { return try JSONBytes.decodedStringCount(raw) == 5 } catch { return false }
    }
    expect(countOK, "decodedStringCount")

    // Scenario: the id field, skipping the rest.
    let skipOK = withBytes("{\"x\":[1,{\"y\":2}],\"id\":42,\"z\":3}") { s -> Bool in
        do throws(JSONError) { return try scenarioSkip(s) == 42 } catch { return false }
    }
    expect(skipOK, "scenarioSkip")

    // README example: JSON -> Sensor.
    let sensorOK = withBytes("{\"id\": 7, \"name\": \"probe-1\", \"temperature\": 21.5, \"active\": true, \"readings\": [1, 2, 3, 4, 5, 6, 7, 8, 9], \"meta\": {\"a\": [null]}}") { s -> Bool in
        do throws(JSONError) {
            let v = try decodeSensor(s)
            return v.id == 7 && v.temperature.bitPattern == 0x4035_8000_0000_0000 && v.active && v.nameCount == 7
                && v.name[0] == 0x70 && v.name[6] == 0x31 && v.readingsCount == 8 && v.readings[7] == 8
        } catch { return false }
    }
    expect(sensorOK, "decodeSensor (README)")

    return ok
}
