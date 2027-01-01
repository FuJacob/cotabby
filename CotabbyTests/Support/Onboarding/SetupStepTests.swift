import XCTest
@testable import Cotabby

final class SetupStepTests: XCTestCase {
    func test_appleIntelligenceSkipsTheDetailsBothWays() {
        XCTAssertEqual(SetupStep.engine.next(engine: .appleIntelligence), .tryIt)
        XCTAssertEqual(SetupStep.tryIt.previous(engine: .appleIntelligence), .engine)
    }

    func test_theOtherEnginesHaveADetailsStep() {
        for engine in [SuggestionEngineKind.llamaOpenSource, .openAICompatible] {
            XCTAssertEqual(SetupStep.engine.next(engine: engine), .engineDetails)
            XCTAssertEqual(SetupStep.tryIt.previous(engine: engine), .engineDetails)
        }
    }

    func test_theStepsStartAndEnd() {
        XCTAssertNil(SetupStep.hello.previous(engine: .appleIntelligence))
        XCTAssertNil(SetupStep.done.next(engine: .appleIntelligence))
    }

    func test_theDotsNeverGoBackward() {
        let indexes = SetupStep.allCases.compactMap(\.progressIndex)
        XCTAssertEqual(indexes, indexes.sorted())
        XCTAssertEqual(indexes.last, SetupStep.progressCount)
    }

    func test_everyStoredStepOpensSomewhere() {
        XCTAssertEqual(SetupStep.resuming(.personalize, hasRequiredPermissions: true), .tryIt)
        XCTAssertEqual(SetupStep.resuming(.template, hasRequiredPermissions: true), .engine)
        for step in SetupStep.allCases where step != .engineDetails {
            XCTAssertEqual(SetupStep.resuming(step.stored, hasRequiredPermissions: true), step)
        }
    }

    func test_missingPermissionsComeFirst() {
        XCTAssertEqual(SetupStep.resuming(.done, hasRequiredPermissions: false), .permissions)
        XCTAssertEqual(SetupStep.resuming(.welcome, hasRequiredPermissions: false), .hello)
    }
}
