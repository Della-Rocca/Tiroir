import AppKit
import IOKit.pwr_mgt
import SwiftUI

@MainActor
final class Caffeine: ObservableObject {
    enum EndCondition {
        case duration(Duration)
        case manual
        case export(isRunning: @MainActor () -> Bool)
        case application(name: String, isRunning: @MainActor () -> Bool)
    }

    @Published private(set) var active: Bool = false
    @Published private(set) var applicationName: String?
    private(set) var untilExportEnds = false
    @Published private(set) var keepsDisplayAwake = false
    @Published private(set) var error: String?

    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?
    private var assertions: [IdleSleepAssertion] = []
    private var monitor: Task<Void, Never>?

    private var remainingDuration: Duration? {
        deadline.map { max(.zero, clock.now.duration(to: $0)) }
    }

    var remainingSeconds: Int64? {
        remainingDuration.map(Self.roundedSeconds)
    }

    fileprivate var countdownTimelineStart: Date? {
        guard let remainingDuration else { return nil }
        // Aligne les rafraîchissements sur les changements de seconde du compte à rebours.
        let fraction = Double(remainingDuration.components.attoseconds) / 1e18
        return Date.now.addingTimeInterval(fraction - 1)
    }

    init() {}

    deinit {
        monitor?.cancel()
    }

    func start(_ end: EndCondition, keepDisplayAwake: Bool) {
        guard !active else { return }
        error = nil

        switch end {
        case .duration(let duration) where duration <= .zero:
            return
        case .export(let isRunning) where !isRunning():
            return
        case .application(_, let isRunning) where !isRunning():
            error = "Cette application est déjà fermée. Choisissez une application ouverte."
            return
        default:
            break
        }

        // Les assertions locales sont libérées si l’une des acquisitions échoue.
        guard let system = IdleSleepAssertion(type: "PreventUserIdleSystemSleep") else {
            error = "Impossible d’empêcher la mise en veille. Réessayez."
            return
        }
        var acquired = [system]
        if keepDisplayAwake {
            guard let display = IdleSleepAssertion(type: "PreventUserIdleDisplaySleep") else {
                error = "Impossible de garder l’écran allumé. Réessayez."
                return
            }
            acquired.append(display)
        }
        assertions = acquired
        keepsDisplayAwake = keepDisplayAwake

        switch end {
        case .duration(let duration):
            let deadline = clock.now.advanced(by: duration)
            self.deadline = deadline
            monitor = Task { [weak self, clock] in
                do {
                    try await clock.sleep(until: deadline)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        case .application(_, let isRunning), .export(let isRunning):
            if case .application(let name, _) = end { applicationName = name }
            else { untilExportEnds = true }
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    guard isRunning() else {
                        self?.stop()
                        return
                    }
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        return
                    }
                }
            }
        case .manual:
            break
        }
        active = true
    }

    func setDisplayAwake(_ enabled: Bool) {
        guard active, enabled != keepsDisplayAwake else { return }
        if enabled {
            guard let display = IdleSleepAssertion(type: "PreventUserIdleDisplaySleep") else {
                error = "Impossible de garder l’écran allumé. Réessayez."
                return
            }
            assertions.append(display)
        } else {
            assertions.removeLast()
        }
        error = nil
        keepsDisplayAwake = enabled
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        error = nil
        assertions.removeAll()
        deadline = nil
        applicationName = nil
        untilExportEnds = false
        keepsDisplayAwake = false
        if active { active = false }
    }

    private static func roundedSeconds(_ duration: Duration) -> Int64 {
        let components = duration.components
        return components.attoseconds > 0 && components.seconds < .max
            ? components.seconds + 1
            : components.seconds
    }
}

private final class IdleSleepAssertion {
    private let id: IOPMAssertionID

    init?(type: String) {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            type as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Tiroir Caféine" as CFString,
            &id
        )
        guard result == kIOReturnSuccess else { return nil }
        self.id = id
    }

    deinit {
        IOPMAssertionRelease(id)
    }
}

@MainActor
struct CaffeineView: View {
    @ObservedObject var caffeine: Caffeine
    let visible: Bool
    @State private var mode: Mode = .duration
    @State private var minutes = 30
    @AppStorage("caffeine.keepDisplayAwake") private var keepsDisplayAwake = true
    @State private var applications: [NSRunningApplication] = []
    @State private var appPID: pid_t?

    private enum Mode: String, CaseIterable {
        case duration = "Après une durée"
        case manual = "À l’arrêt manuel"
        case application = "En quittant une application"
    }

    private var selectedApplication: NSRunningApplication? {
        applications.first { $0.processIdentifier == appPID }
    }

    var body: some View {
        if visible { controls }
    }

    private var controls: some View {
        ToolStack {
            if caffeine.active {
                activeSession
            } else {
                Label("Garder le Mac éveillé", systemImage: "moon.zzz")
                    .font(.headline)
                configuration
            }

            Spacer(minLength: 0)

            if let error = caffeine.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()
            Group {
                if caffeine.active {
                    Button("Rétablir la veille automatique") { caffeine.stop() }
                } else {
                    Button("Empêcher la veille", action: start)
                        .buttonStyle(.borderedProminent)
                        .disabled(mode == .application && selectedApplication == nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .onAppear(perform: refreshApplicationsIfSelecting)
        .onChange(of: caffeine.active) { refreshApplicationsIfSelecting() }
        .onChange(of: mode) { _, mode in
            if mode == .application { refreshApplications() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshApplicationsIfSelecting()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshApplicationsIfSelecting()
        }
    }

    private var configuration: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: ToolLayout.section) {
                HStack {
                    Text("Fin de la session")
                    Spacer(minLength: 0)
                    Picker("Fin de la session", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 212, alignment: .trailing)
                }
                switch mode {
                case .duration:
                    HStack {
                        Text("Durée")
                        Spacer(minLength: 0)
                        Picker("Durée", selection: $minutes) {
                            Text("15 minutes").tag(15)
                            Text("30 minutes").tag(30)
                            Text("1 heure").tag(60)
                            Text("2 heures").tag(120)
                        }
                        .labelsHidden()
                        .frame(width: 212, alignment: .trailing)
                    }
                case .manual:
                    Text("Cliquez sur « Rétablir la veille automatique » pour terminer la session.")
                        .toolHint()
                case .application:
                    HStack {
                        Text("Application")
                        Spacer(minLength: 0)
                        Picker("Application", selection: $appPID) {
                            Text("Choisir une application…").tag(nil as pid_t?)
                            ForEach(applications, id: \.processIdentifier) { application in
                                Text(application.localizedName ?? "Application")
                                    .tag(Optional(application.processIdentifier))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 212, alignment: .trailing)
                        .disabled(applications.isEmpty)
                    }
                    let name = selectedApplication?.localizedName ?? "l’application choisie"
                    let isFinder = selectedApplication?.bundleIdentifier == "com.apple.finder"
                    Text(isFinder
                         ? "Le Finder reste ouvert même quand vous fermez ses fenêtres. Pour rétablir la veille, arrêtez la session dans Caféine."
                         : "Le Mac reste éveillé tant que \(name) tourne, même en arrière-plan. La veille reprend quand l’app se ferme. Fermer sa fenêtre ne suffit pas toujours.")
                        .toolHint()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                HStack {
                    Text("Garder l’écran allumé")
                    Spacer(minLength: 0)
                    Toggle("Garder l’écran allumé", isOn: $keepsDisplayAwake)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            .padding(8)
        }
    }

    private var activeSession: some View {
        GroupBox("Veille automatique suspendue") {
            VStack(alignment: .leading, spacing: 8) {
                if let start = caffeine.countdownTimelineStart {
                    TimelineView(.periodic(from: start, by: 1)) { _ in
                        let remaining = Duration.seconds(caffeine.remainingSeconds ?? 0)
                        LabeledContent("Temps restant") {
                            Text(remaining.formatted(.time(pattern: .hourMinuteSecond)))
                                .font(.title2.monospacedDigit())
                                .accessibilityLabel(remaining.formatted(
                                    .units(allowed: [.hours, .minutes, .seconds], width: .wide)
                                        .locale(Locale(identifier: "fr_FR"))
                                ))
                        }
                    }
                } else if caffeine.untilExportEnds {
                    Text("Jusqu’à la fin de l’export dans Tiroir")
                } else if let name = caffeine.applicationName {
                    Text("La veille automatique reprend quand vous quittez \(name).")
                } else {
                    Text("Jusqu’à l’arrêt manuel")
                }
                Toggle("Garder l’écran allumé", isOn: Binding(
                    get: { caffeine.keepsDisplayAwake },
                    set: { enabled in
                        caffeine.setDisplayAwake(enabled)
                        if !caffeine.untilExportEnds { keepsDisplayAwake = caffeine.keepsDisplayAwake }
                    }
                ))
                .toggleStyle(.switch)
                if !caffeine.keepsDisplayAwake {
                    Text("L’écran peut s’éteindre. Le Mac reste éveillé.").toolHint()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func start() {
        let end: Caffeine.EndCondition
        switch mode {
        case .duration:
            end = .duration(.seconds(minutes * 60))
        case .manual:
            end = .manual
        case .application:
            guard let application = selectedApplication else { return }
            end = .application(name: application.localizedName ?? "l’application") {
                !application.isTerminated
            }
        }
        caffeine.start(end, keepDisplayAwake: keepsDisplayAwake)
    }

    private func refreshApplicationsIfSelecting() {
        if mode == .application && !caffeine.active { refreshApplications() }
    }

    private func refreshApplications() {
        applications = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0 != NSRunningApplication.current
        }.sorted {
            ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending
        }
        if selectedApplication == nil { appPID = nil }
    }
}
