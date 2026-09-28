import Foundation
import Network
import Observation
import UIKit

struct MaintenanceEnvironmentSnapshot: Equatable, Sendable {
    enum Power: Sendable { case battery, charging, full, unknown }
    enum Execution: Sendable { case foreground, audio, background, suspended }

    var execution: Execution = .suspended
    var power: Power = .unknown
    var lowPowerMode = false
    var networkSatisfied = false
    var networkConstrained = false
    var networkExpensive = false

    var mayExecute: Bool { execution != .suspended }
    var mayExchange: Bool { mayExecute && networkSatisfied }
    var mayRepairAutomatically: Bool {
        mayExchange && (power == .charging || power == .full) && !lowPowerMode
            && !networkConstrained && !networkExpensive
    }

    var exchangeInterval: TimeInterval { lowPowerMode ? 30 * 60 : 15 * 60 }
}

@MainActor
@Observable
final class MaintenanceEnvironment {
    private(set) var snapshot = MaintenanceEnvironmentSnapshot()
    @ObservationIgnored var onChange: (@MainActor () -> Void)?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var audioActive = false
    @ObservationIgnored private var backgroundGrant = false

    init(monitorSystem: Bool = true) {
        guard monitorSystem else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let notifications = NotificationCenter.default
        observers.append(notifications.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.updatePower() } })
        observers.append(notifications.addObserver(
            forName: Notification.Name("NSProcessInfoPowerStateDidChange"), object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.updatePower() } })
        updatePower()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let constrained = path.isConstrained
            let expensive = path.isExpensive
            Task { @MainActor [weak self] in
                self?.updateNetwork(satisfied: satisfied, constrained: constrained, expensive: expensive)
            }
        }
        monitor.start(queue: DispatchQueue(label: "PodKnot.maintenance.network"))
    }

    func setSceneActive(_ active: Bool) { foreground = active; updateExecution() }
    func setAudioActive(_ active: Bool) { audioActive = active; updateExecution() }
    func setBackgroundGrant(_ granted: Bool) { backgroundGrant = granted; updateExecution() }

    func updatePower(_ power: MaintenanceEnvironmentSnapshot.Power, lowPowerMode: Bool) {
        var next = snapshot
        next.power = power
        next.lowPowerMode = lowPowerMode
        set(next)
    }

    func updateNetwork(satisfied: Bool, constrained: Bool, expensive: Bool) {
        var next = snapshot
        next.networkSatisfied = satisfied
        next.networkConstrained = constrained
        next.networkExpensive = expensive
        set(next)
    }

    private func updatePower() {
        let power: MaintenanceEnvironmentSnapshot.Power
        switch UIDevice.current.batteryState {
        case .charging: power = .charging
        case .full: power = .full
        case .unplugged: power = .battery
        default: power = .unknown
        }
        updatePower(power, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private func updateExecution() {
        var next = snapshot
        next.execution = foreground ? .foreground : audioActive ? .audio : backgroundGrant ? .background : .suspended
        set(next)
    }

    private func set(_ next: MaintenanceEnvironmentSnapshot) {
        guard next != snapshot else { return }
        Diagnostics.log(.lifecycle, next.diagnosticSummary)
        snapshot = next
        onChange?()
    }

    isolated deinit {
        monitor.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}
