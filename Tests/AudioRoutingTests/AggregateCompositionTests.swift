@testable import AudioRouting
import CoreAudio
import XCTest

final class AggregateCompositionTests: XCTestCase {
    func testAcceptsOnlyTheExpectedTapWithDriftCompensation() {
        func tap(_ uid: String, drift: Int?) -> [String: Any] {
            var tap: [String: Any] = [kAudioSubTapUIDKey: uid]
            tap[kAudioSubTapDriftCompensationKey] = drift
            return tap
        }
        let cases: [(taps: [[String: Any]]?, isAccepted: Bool)] = [
            ([tap("A", drift: 1)], true),
            ([tap("A", drift: 0)], false),
            ([tap("A", drift: nil)], false),
            ([tap("B", drift: 1)], false),
            ([tap("A", drift: 1), tap("B", drift: 1)], false),
            ([], false),
            (nil, false),
        ]
        for (index, item) in cases.enumerated() {
            var composition: [String: Any] = [:]
            composition[kAudioAggregateDeviceTapListKey] = item.taps
            XCTAssertEqual(
                AggregateComposition.compensatesDrift(composition, tapUID: "A"), item.isAccepted,
                "case \(index)"
            )
        }
    }
}
