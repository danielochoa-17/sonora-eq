import RealtimeAudio
import SharedModels
import SonoraDSP

/// What the owner wants to hear.
struct EqualizerSettings: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case on
        /// No filters, but the same level as the preset, so that the switch changes only the tone.
        case off
    }

    var preset: EqualizerPreset
    var mode: Mode

    /// - Parameter sampleRate: In hertz.
    /// - Throws: `DSPParameterError`.
    func design(sampleRate: Double) throws -> (program: RAProgram, skippedBands: [EqualizerBand]) {
        let design = try EqualizerProgram(preset: preset, sampleRate: sampleRate)
        var program = RAProgram()
        program.preamp = try Decibels.toAmplitude(design.preamp)
        guard mode == .on else { return (program, []) }
        // The Swift and C limits must agree, or the copy below would lose bands.
        precondition(design.appliedBands.count <= Int(RA_MAXIMUM_BANDS))
        program.bandCount = UInt32(design.appliedBands.count)
        withUnsafeMutableBytes(of: &program.bands) { bytes in
            let slots = bytes.bindMemory(to: RABand.self)
            for (index, band) in design.appliedBands.enumerated() {
                slots[index] = RABand(frequency: band.frequency, gain: band.gain, q: band.q)
            }
        }
        return (program, design.skippedBands)
    }
}
