import XCTest
@testable import PodKnot

final class AppMaintenanceCoordinatorTests: XCTestCase {
    func testBatteryAndUnknownPowerNeverAuthorizeRoutineRepair() {
        var environment = MaintenanceEnvironmentSnapshot(
            execution: .foreground, power: .unknown, lowPowerMode: false,
            networkSatisfied: true, networkConstrained: false, networkExpensive: false
        )
        XCTAssertTrue(environment.mayExchange)
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.power = .battery
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.power = .charging
        XCTAssertTrue(environment.mayRepairAutomatically)
    }

    func testPowerNetworkAndExecutionTransitionsSuspendRepairWithoutBlockingShortExchange() {
        var environment = MaintenanceEnvironmentSnapshot(
            execution: .foreground, power: .full, lowPowerMode: false,
            networkSatisfied: true, networkConstrained: false, networkExpensive: false
        )
        environment.networkExpensive = true
        XCTAssertTrue(environment.mayExchange)
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.networkExpensive = false
        environment.networkConstrained = true
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.networkConstrained = false
        environment.lowPowerMode = true
        XCTAssertEqual(environment.exchangeInterval, 30 * 60)
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.lowPowerMode = false
        XCTAssertEqual(environment.exchangeInterval, 15 * 60)
        environment.execution = .suspended
        XCTAssertFalse(environment.mayExchange)
        environment.execution = .audio
        XCTAssertTrue(environment.mayRepairAutomatically)
        environment.networkSatisfied = false
        XCTAssertFalse(environment.mayExchange)
    }
}
