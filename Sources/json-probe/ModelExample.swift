// README example: manual mapping of JSON to a Swift model on top of the pull API.
// Not part of the EmbeddedJSON library. It lives in json-probe so that it compiles on every
// target and stays in sync with the README. Update README.md when changing this file.
import EmbeddedJSON

/// A model without String and Array: fixed-size types only.
public struct Sensor {
    public var id: Int64 = 0
    public var temperature: Double = 0
    public var active = false
    /// The name in UTF-8: a fixed buffer instead of String.
    public var name = InlineArray<16, UInt8>(repeating: 0)
    public var nameCount = 0
    /// Up to 8 readings; extra array elements are skipped.
    public var readings = InlineArray<8, Int64>(repeating: 0)
    public var readingsCount = 0

    public init() {}
}

/// `{"id": 7, "name": "probe-1", "temperature": 21.5, "active": true, "readings": [1, 2, 3], "meta": {...}}`
///
/// Unknown members are skipped with `skipValue()`. A value of the wrong type gives
/// `unexpectedByte` at the offset right after that value (`scanner.offset`).
public func decodeSensor(_ input: Span<UInt8>) throws(JSONError) -> Sensor {
    var sensor = Sensor()
    var scanner = EmbeddedJSONScanner(input)
    guard try scanner.nextToken() == .objectStart else {
        throw JSONError(.unexpectedByte, at: scanner.offset)
    }

    while let token = try scanner.nextToken() {
        guard case .key(let keyRange) = token else { break }   // .objectEnd: the object is complete
        let key = input.extracting(keyRange)

        if JSONBytes.keyEquals(key, "id") {
            guard case .number(let r)? = try scanner.nextToken() else { throw mismatch(scanner) }
            sensor.id = try JSONBytes.decodeInt64(input.extracting(r))

        } else if JSONBytes.keyEquals(key, "temperature") {
            guard case .number(let r)? = try scanner.nextToken() else { throw mismatch(scanner) }
            sensor.temperature = try JSONBytes.decodeDouble(input.extracting(r))

        } else if JSONBytes.keyEquals(key, "active") {
            guard case .bool(let b)? = try scanner.nextToken() else { throw mismatch(scanner) }
            sensor.active = b

        } else if JSONBytes.keyEquals(key, "name") {
            guard case .string(let r)? = try scanner.nextToken() else { throw mismatch(scanner) }
            var out = sensor.name.mutableSpan              // write straight into the model field
            sensor.nameCount = try JSONBytes.decodeString(input.extracting(r), into: &out)

        } else if JSONBytes.keyEquals(key, "readings") {
            guard try scanner.nextToken() == .arrayStart else { throw mismatch(scanner) }
            sensor.readingsCount = 0
            while let element = try scanner.nextToken() {
                if element == .arrayEnd { break }
                guard case .number(let r) = element else { throw mismatch(scanner) }
                if sensor.readingsCount < sensor.readings.count {
                    sensor.readings[sensor.readingsCount] = try JSONBytes.decodeInt64(input.extracting(r))
                    sensor.readingsCount += 1
                }
                // The overflow policy is up to the application: here extra elements
                // are read and discarded; throwing an error is another option.
            }

        } else {
            try scanner.skipValue()                        // unknown member, any nesting
        }
    }

    while try scanner.nextToken() != nil {}                // validate the rest of the document
    return sensor
}

@inline(__always)
func mismatch(_ scanner: borrowing EmbeddedJSONScanner) -> JSONError {
    JSONError(.unexpectedByte, at: scanner.offset)
}
