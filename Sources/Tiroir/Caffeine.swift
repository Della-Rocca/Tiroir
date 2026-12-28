import AppKit
import IOKit.pwr_mgt
import SwiftUI

@MainActor
final class Caffeine: ObservableObject {
    enum EndCondition {
        case duration(Duration)
        case manual
        case export(isRunning: @MainActor () -> Bool)
        case application(ApplicationTarget, isRunning: @MainActor () -> Bool)
    }

    struct ApplicationTarget: Codable, Equatable {
        enum ID: Hashable, Codable {
            case bundleIdentifier(String)
            case path(String)

            init?(_ application: NSRunningApplication) {
                if let identifier = application.bundleIdentifier, !identifier.isEmpty {
                    self = .bundleIdentifier(identifier)
                } else if let url = application.bundleURL ?? application.executableURL {
                    self = .path(url.standardizedFileURL.path)
                } else {
                    return nil
                }
            }
        }

        let id: ID
        let name: String
    }

    fileprivate struct Session: Codable, Equatable {
        enum End: Codable, Equatable {
            case duration(Duration)
            case manual
            case application(ApplicationTarget)
        }

        let end: End
        let keepsDisplayAwake: Bool
    }

    @Published private(set) var active: Bool = false
    @Published private(set) var applicationName: String?
    private(set) var untilExportEnds = false
    @Published private(set) var keepsDisplayAwake = false
    @Published private(set) var error: String?

    private let defaults: UserDefaults
    private static let lastSessionKey = "caffeine.lastSession"
    fileprivate private(set) var lastSession: Session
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

    var sessionSummary: String {
        if active {
            if let remainingSeconds {
                return Duration.seconds(remainingSeconds).formatted(.time(pattern: .hourMinuteSecond))
            }
            if untilExportEnds { return "Jusqu’à la fin de l’export dans Tiroir" }
            if let applicationName { return "Jusqu’à la fermeture de \(applicationName)" }
            return "Jusqu’à l’arrêt manuel"
        }

        switch lastSession.end {
        case .duration(let duration):
            return Self.durationSummary(duration)
        case .manual:
            return "Jusqu’à l’arrêt manuel"
        case .application(let target):
            return "Jusqu’à la fermeture de \(target.name)"
        }
    }

    var countdownTimelineStart: Date? {
        guard let remainingDuration else { return nil }
        // Aligne les rafraîchissements sur les changements de seconde du compte à rebours.
        let fraction = Double(remainingDuration.components.attoseconds) / 1e18
        return Date.now.addingTimeInterval(fraction - 1)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.lastSessionKey),
           let session = try? JSONDecoder().decode(Session.self, from: data) {
            lastSession = session
        } else {
            lastSession = Session(
                end: .duration(.seconds(30 * 60)),
                keepsDisplayAwake: defaults.object(forKey: "caffeine.keepDisplayAwake") as? Bool ?? true
            )
        }
    }

    deinit {
        monitor?.cancel()
    }

    func startLastSession() {
        guard !active else { return }
        let end: EndCondition
        switch lastSession.end {
        case .duration(let duration):
            end = .duration(duration)
        case .manual:
            end = .manual
        case .application(let target):
            guard let application = RunningApplication.available.first(where: { $0.id == target.id }) else {
                error = "Ouvrez \(target.name) pour relancer cette session."
                return
            }
            end = application.endCondition
        }
        start(end, keepDisplayAwake: lastSession.keepsDisplayAwake)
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

        let rememberedEnd: Session.End?
        switch end {
        case .duration(let duration):
            rememberedEnd = .duration(duration)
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
            if case .application(let target, _) = end {
                applicationName = target.name
                rememberedEnd = .application(target)
            } else {
                untilExportEnds = true
                rememberedEnd = nil
            }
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
            rememberedEnd = .manual
        }
        if let rememberedEnd { save(Session(end: rememberedEnd, keepsDisplayAwake: keepDisplayAwake)) }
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
        if !untilExportEnds {
            save(Session(end: lastSession.end, keepsDisplayAwake: enabled))
        }
        keepsDisplayAwake = enabled
    }

    private func save(_ session: Session) {
        lastSession = session
        if let data = try? JSONEncoder().encode(session) {
            defaults.set(data, forKey: Self.lastSessionKey)
        }
    }

    fileprivate static func durationSummary(_ duration: Duration) -> String {
        duration.formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)
                .locale(Locale(identifier: "fr_FR"))
        )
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

@MainActor
private struct RunningApplication {
    let target: Caffeine.ApplicationTarget
    let application: NSRunningApplication

    var id: Caffeine.ApplicationTarget.ID { target.id }

    var endCondition: Caffeine.EndCondition {
        .application(target) { !application.isTerminated }
    }

    static var available: [Self] {
        var seen: Set<Caffeine.ApplicationTarget.ID> = []
        return NSWorkspace.shared.runningApplications.compactMap { application -> Self? in
            guard application.activationPolicy == .regular, !application.isTerminated,
                  application != NSRunningApplication.current,
                  let id = Caffeine.ApplicationTarget.ID(application), seen.insert(id).inserted else { return nil }
            let target = Caffeine.ApplicationTarget(id: id, name: application.localizedName ?? "Application")
            return Self(target: target, application: application)
        }.sorted {
            $0.target.name.localizedStandardCompare($1.target.name) == .orderedAscending
        }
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
    @State private var duration = Duration.seconds(30 * 60)
    @State private var keepsDisplayAwake = true
    @State private var applications: [RunningApplication] = []
    @State private var applicationTarget: Caffeine.ApplicationTarget?

    private static let durations: [(label: String, value: Duration)] = [
        ("15 minutes", .seconds(15 * 60)),
        ("30 minutes", .seconds(30 * 60)),
        ("1 heure", .seconds(60 * 60)),
        ("2 heures", .seconds(120 * 60))
    ]

    private enum Mode: String, CaseIterable {
        case duration = "Après une durée"
        case manual = "À l’arrêt manuel"
        case application = "En quittant une application"
    }

    private var selectedApplication: RunningApplication? {
        applications.first { $0.id == applicationTarget?.id }
    }

    private var applicationSelection: Binding<Caffeine.ApplicationTarget.ID?> {
        Binding(
            get: { applicationTarget?.id },
            set: { id in applicationTarget = applications.first { $0.id == id }?.target }
        )
    }

    var body: some View {
        if visible { controls }
    }

    private var controls: some View {
        ToolStack {
            if caffeine.active {
                activeSession
            } else {
                configuration
            }

            if let error = caffeine.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                if caffeine.active {
                    Button("Rétablir la veille automatique") { caffeine.stop() }
                } else {
                    Button("Empêcher la veille", action: start)
                        .buttonStyle(.borderedProminent)
                        .disabled(mode == .application && selectedApplication == nil)
                }
            }
        }
        .onAppear(perform: restoreConfiguration)
        .onChange(of: caffeine.lastSession) { restoreConfiguration() }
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
        VStack(alignment: .leading, spacing: ToolLayout.section) {
            HStack {
                Text("Rétablir la veille")
                Spacer(minLength: 0)
                Picker("Rétablir la veille", selection: $mode) {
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
                    Picker("Durée", selection: $duration) {
                        ForEach(Self.durations, id: \.value) { option in
                            Text(option.label).tag(option.value)
                        }
                        if !Self.durations.contains(where: { $0.value == duration }) {
                            Text(Caffeine.durationSummary(duration)).tag(duration)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 212, alignment: .trailing)
                }
            case .manual:
                EmptyView()
            case .application:
                HStack {
                    Text("Application")
                    Spacer(minLength: 0)
                    Picker("Application", selection: applicationSelection) {
                        Text("Choisir une application…").tag(nil as Caffeine.ApplicationTarget.ID?)
                        if let applicationTarget, selectedApplication == nil {
                            Text(applicationTarget.name).tag(Optional(applicationTarget.id))
                        }
                        ForEach(applications, id: \.id) { application in
                            Text(application.target.name).tag(Optional(application.id))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 212, alignment: .trailing)
                    .disabled(applications.isEmpty)
                }
                applicationHint
            }
            Divider()
            Toggle("Garder l’écran allumé", isOn: $keepsDisplayAwake)
                .toggleStyle(.switch)
        }
    }

    private var applicationHint: some View {
        let isFinder = selectedApplication?.id == .bundleIdentifier("com.apple.finder")
        let hint: String
        if let applicationTarget, selectedApplication == nil {
            hint = "Ouvrez \(applicationTarget.name) pour démarrer la session."
        } else if isFinder {
            hint = "Le Finder reste actif après la fermeture de ses fenêtres. Arrêtez la session dans Caféine."
        } else {
            hint = "Quittez l’application avec ⌘Q pour rétablir la veille."
        }
        return Text(hint).toolHint().fixedSize(horizontal: false, vertical: true)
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
                } else {
                    Text(caffeine.sessionSummary)
                }
                Toggle("Garder l’écran allumé", isOn: Binding(
                    get: { caffeine.keepsDisplayAwake },
                    set: { caffeine.setDisplayAwake($0) }
                ))
                .toggleStyle(.switch)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func start() {
        let end: Caffeine.EndCondition
        switch mode {
        case .duration:
            end = .duration(duration)
        case .manual:
            end = .manual
        case .application:
            guard let application = selectedApplication else { return }
            end = application.endCondition
        }
        caffeine.start(end, keepDisplayAwake: keepsDisplayAwake)
    }

    private func restoreConfiguration() {
        let session = caffeine.lastSession
        keepsDisplayAwake = session.keepsDisplayAwake
        switch session.end {
        case .duration(let savedDuration):
            mode = .duration
            duration = savedDuration
        case .manual:
            mode = .manual
        case .application(let target):
            mode = .application
            applicationTarget = target
        }
        refreshApplicationsIfSelecting()
    }

    private func refreshApplicationsIfSelecting() {
        if mode == .application && !caffeine.active { refreshApplications() }
    }

    private func refreshApplications() {
        applications = RunningApplication.available
    }
}
