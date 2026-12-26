import Foundation
import SharedModels

public enum PresetCodecError: Error, Equatable, Sendable {
    /// The data is not JSON, or a field is missing or has the wrong type.
    case malformedData(String)
    case unsupportedSchemaVersion(Int)
    /// The document is well formed but holds a value the models reject.
    case invalidPreset(ModelValidationError)
}

/// Converts presets to and from a versioned JSON document. It does not access the disk.
public struct PresetCodec: Sendable {
    public static let currentSchemaVersion = 1

    private struct Header: Decodable {
        let schemaVersion: Int
    }

    private struct Document: Codable {
        let schemaVersion: Int
        let preset: EqualizerPreset
    }

    public init() {}

    public func encode(_ preset: EqualizerPreset) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(
            Document(schemaVersion: Self.currentSchemaVersion, preset: preset)
        )
    }

    /// - Throws: `PresetCodecError`.
    public func decode(_ data: Data) throws -> EqualizerPreset {
        let decoder = JSONDecoder()
        do {
            // Read the version first: a newer document may not match today's layout.
            let version = try decoder.decode(Header.self, from: data).schemaVersion
            guard version == Self.currentSchemaVersion else {
                throw PresetCodecError.unsupportedSchemaVersion(version)
            }
            return try decoder.decode(Document.self, from: data).preset
        } catch let error as ModelValidationError {
            throw PresetCodecError.invalidPreset(error)
        } catch let error as DecodingError {
            throw PresetCodecError.malformedData(String(describing: error))
        }
    }
}
