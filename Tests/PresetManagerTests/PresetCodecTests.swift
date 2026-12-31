import Foundation
import PresetManager
import SharedModels
import SonoraDSP
import XCTest

final class PresetCodecTests: XCTestCase {
    private let codec = PresetCodec()

    func testBassPresetBoostsLowFrequenciesAndLeavesHeadroom() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Presets/bass-boost.json"))
        let preset = try codec.decode(data)
        let program = try EqualizerProgram(preset: preset, sampleRate: 48_000)
        XCTAssertTrue(program.appliedBands.contains { $0.frequency <= 150 && $0.gain > 0 })
        XCTAssertLessThan(program.preamp, 0)
    }

    func testRoundTripAndDeterministicOutput() throws {
        let preset = try EqualizerPreset(name: "Bass 🎧", preamp: -4, bands: [
            EqualizerBand(frequency: 60, gain: 4, q: 0.8),
        ])
        let data = try codec.encode(preset)
        XCTAssertEqual(try codec.decode(data), preset)
        XCTAssertEqual(try codec.encode(preset), data)
    }

    /// Guards the on-disk format: changing it requires a new schema version.
    func testDecodesVersionOneDocument() throws {
        let json = """
        {"schemaVersion": 1, "preset": {"name": "Voice", "preamp": -2,
         "bands": [{"frequency": 3000, "gain": 3, "q": 1}]}}
        """
        let expected = try EqualizerPreset(name: "Voice", preamp: -2, bands: [
            EqualizerBand(frequency: 3_000, gain: 3, q: 1),
        ])
        XCTAssertEqual(try codec.decode(Data(json.utf8)), expected)
    }

    func testEncodedDocumentHasVersionOneLayout() throws {
        let data = try codec.encode(EqualizerPreset(name: "Flat", bands: []))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        let preset = try XCTUnwrap(object["preset"] as? [String: Any])
        XCTAssertEqual(Set(preset.keys), ["name", "preamp", "bands"])
    }

    func testRejectsUnsupportedVersionEvenWithUnknownLayout() {
        XCTAssertThrowsError(try codec.decode(Data(#"{"schemaVersion": 2, "data": []}"#.utf8))) {
            XCTAssertEqual($0 as? PresetCodecError, .unsupportedSchemaVersion(2))
        }
    }

    func testRejectsMalformedDocuments() {
        let documents = [
            "",
            "not json",
            "{}",
            #"{"schemaVersion": 1}"#,
            #"{"schemaVersion": 1, "preset": {"name": "A", "preamp": "loud", "bands": []}}"#,
        ]
        for document in documents {
            XCTAssertThrowsError(try codec.decode(Data(document.utf8)), document) {
                guard case PresetCodecError.malformedData = $0 else {
                    return XCTFail("Unexpected error \($0) for: \(document)")
                }
            }
        }
    }

    func testRejectsOutOfRangeValues() {
        let json = #"{"schemaVersion": 1, "preset": {"name": "A", "preamp": 99, "bands": []}}"#
        XCTAssertThrowsError(try codec.decode(Data(json.utf8))) {
            XCTAssertEqual(
                $0 as? PresetCodecError,
                .invalidPreset(.outOfRange(field: "preamp", value: 99, allowed: -24...24))
            )
        }
    }
}
