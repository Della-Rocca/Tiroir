import AppKit
import EventKit
import SwiftUI

@MainActor
struct RemindersView: View {
    let visible: Bool
    @StateObject private var store = RemindersStore()

    var body: some View {
        ToolStack {
            switch store.authorization {
            case .fullAccess:
                RemindersContent(
                    calendars: store.calendars.map {
                        ReminderListOption(id: $0.calendarIdentifier, name: store.displayName(for: $0))
                    },
                    selectedCalendarID: store.selectedCalendarID,
                    items: store.items.map {
                        ReminderRowEntry(id: $0.calendarItemIdentifier, title: $0.title ?? "",
                                         dueDate: $0.dueDateComponents)
                    },
                    canEdit: store.canEdit,
                    isLoading: store.isLoading,
                    loadFailed: store.loadFailed,
                    selectCalendar: { id in
                        UserDefaults.standard.set(id, forKey: "reminders.list")
                        store.selectCalendar(id)
                    },
                    refresh: {
                        store.actionError = nil
                        store.refresh()
                    },
                    add: store.add(_:),
                    complete: store.complete(_:)
                )
            case .notDetermined:
                accessPrompt
            case .denied, .writeOnly:
                ToolPlaceholder(icon: "checklist", title: "Accès désactivé",
                                detail: "Autorisez Tiroir à accéder à Rappels dans Réglages Système.") {
                    Button("Ouvrir les réglages") { store.openPrivacySettings() }
                }
            default:
                status("L’accès à Rappels est indisponible sur ce Mac.")
            }

            if let error = store.actionError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .environment(\.locale, Locale(identifier: "fr_FR"))
        .onChange(of: visible, initial: true) { if visible { store.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visible { store.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)
            .receive(on: DispatchQueue.main)) { _ in
            if visible { store.refresh() }
        }
    }

    private var accessPrompt: some View {
        ToolPlaceholder(icon: "checklist", title: "Vos listes de rappels",
                        detail: "Autorisez Tiroir à afficher, ajouter et cocher vos rappels.") {
            if store.isRequesting {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Demande d’accès à Rappels")
            } else {
                Button("Autoriser l’accès") {
                    Task { await store.requestAccess() }
                }
            }
        }
    }

    private func status(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ReminderListOption: Identifiable {
    let id: String
    let name: String
}

struct ReminderRowEntry: Identifiable {
    let id: String
    let title: String
    let dueDate: DateComponents?
}

struct ReminderDraft {
    var text = ""
    var hasDueDate = false
    var hasDueTime = false
    var date = Date.now

    var title: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var dueDateComponents: DateComponents? {
        guard hasDueDate else { return nil }

        let calendar = Calendar(identifier: .gregorian)
        let units: Set<Calendar.Component> = hasDueTime
            ? [.year, .month, .day, .hour, .minute]
            : [.year, .month, .day]
        var components = calendar.dateComponents(units, from: date)
        components.calendar = calendar
        if hasDueTime { components.second = 0 }
        return components
    }
}

struct RemindersContent: View {
    let calendars: [ReminderListOption]
    let selectedCalendarID: String?
    let items: [ReminderRowEntry]
    let canEdit: Bool
    let isLoading: Bool
    let loadFailed: Bool
    let selectCalendar: (String?) -> Void
    let refresh: () -> Void
    let add: (ReminderDraft) -> Bool
    let complete: (String) -> Void

    @FocusState private var composing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ReminderDraft()

    var body: some View {
        ToolStack {
            toolbar
            Divider()
            entries
            if canEdit {
                Divider()
                composer
            } else if selectedCalendarID != nil {
                Text("Liste en lecture seule").toolHint()
            }
        }
    }

    private var toolbar: some View {
        ToolBarRow {
            if !calendars.isEmpty {
                Picker("Liste", selection: Binding(get: { selectedCalendarID }, set: selectCalendar)) {
                    ForEach(calendars) { calendar in
                        Text(calendar.name).tag(Optional(calendar.id))
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.regular)
                .help(calendars.first { $0.id == selectedCalendarID }?.name ?? "Choisir une liste de rappels")
            }

            Spacer(minLength: 0)

            Button("Actualiser", systemImage: "arrow.clockwise", action: refresh)
                .labelStyle(.iconOnly)
                .help("Actualiser les rappels")
        }
    }

    private var entries: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(items) { reminder in
                    reminderRow(reminder)
                        .transition(.asymmetric(insertion: .identity,
                                                removal: .offset(x: 18).combined(with: .opacity)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(selectedCalendarID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if items.isEmpty {
                emptyList
                    .transition(.identity)
            }
        }
    }

    @ViewBuilder private var emptyList: some View {
        if calendars.isEmpty {
            status("Aucune liste dans l’app Rappels.")
        } else if loadFailed {
            status("Impossible de charger les rappels. Cliquez sur Actualiser pour réessayer.")
        } else if isLoading {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Chargement des rappels")
        } else {
            status("Aucun rappel à terminer dans cette liste.")
        }
    }

    private func reminderRow(_ reminder: ReminderRowEntry) -> some View {
        let title = reminder.title.isEmpty ? "Sans titre" : reminder.title

        return HStack(alignment: .top, spacing: ToolLayout.gap) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                    complete(reminder.id)
                }
            } label: {
                Label("Terminer « \(title) »", systemImage: "circle")
                    .labelStyle(.iconOnly)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Marquer comme terminé")
            .disabled(!canEdit)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .lineLimit(2)
                    .help(title)
                if let components = reminder.dueDate,
                   let date = (components.calendar ?? Calendar(identifier: .gregorian)).date(from: components) {
                    Text(date, format: components.hour == nil
                         ? .dateTime.day().month(.abbreviated).year()
                         : .dateTime.day().month(.abbreviated).year().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: ToolLayout.gap) {
            TextField("Nouveau rappel", text: $draft.text)
                .textFieldStyle(.roundedBorder)
                .focused($composing)
                .onSubmit(addReminder)

            HStack(alignment: .top, spacing: ToolLayout.section) {
                VStack(alignment: .leading, spacing: ToolLayout.gap) {
                    Toggle("Date", isOn: $draft.hasDueDate)
                    if draft.hasDueDate {
                        DatePicker("Date d’échéance", selection: $draft.date, displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityLabel("Date d’échéance")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if draft.hasDueDate {
                    VStack(alignment: .leading, spacing: ToolLayout.gap) {
                        Toggle("Heure", isOn: $draft.hasDueTime)
                            .help("Recevoir une alerte à l’heure choisie")
                        if draft.hasDueTime {
                            DatePicker("Heure d’échéance", selection: $draft.date, displayedComponents: .hourAndMinute)
                                .labelsHidden()
                                .accessibilityLabel("Heure d’échéance")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .toggleStyle(.checkbox)

            Button("Ajouter", systemImage: "plus", action: addReminder)
                .buttonStyle(.borderedProminent)
                .disabled(draft.title.isEmpty)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .controlSize(.large)
    }

    private func addReminder() {
        guard canEdit, !draft.title.isEmpty, add(draft) else { return }
        draft = ReminderDraft()
    }

    private func status(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }
}

@MainActor
private final class RemindersStore: ObservableObject {
    @Published private(set) var authorization = EKEventStore.authorizationStatus(for: .reminder)
    @Published private(set) var calendars: [EKCalendar] = []
    @Published private(set) var selectedCalendarID: String?
    @Published private(set) var items: [EKReminder] = []
    @Published private(set) var isRequesting = false
    @Published private(set) var isLoading = false
    @Published private(set) var loadFailed = false
    @Published var actionError: String?

    private lazy var eventStore = EKEventStore()
    private var fetchID: Any?
    private var fetchGeneration = UUID()

    private var selectedCalendar: EKCalendar? {
        calendars.first { $0.calendarIdentifier == selectedCalendarID }
    }

    var canEdit: Bool {
        selectedCalendar?.allowsContentModifications == true
    }

    func requestAccess() async {
        guard !isRequesting else { return }
        guard EKEventStore.authorizationStatus(for: .reminder) == .notDetermined else {
            refresh()
            return
        }
        isRequesting = true
        actionError = nil
        defer { isRequesting = false }

        do {
            _ = try await eventStore.requestFullAccessToReminders()
        } catch {
            actionError = "Impossible de demander l’accès à Rappels. Réessayez."
        }
        refresh()
    }

    func openPrivacySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
        if let url, NSWorkspace.shared.open(url) {
            actionError = nil
        } else {
            actionError = "Dans Réglages Système, ouvrez Confidentialité et sécurité, puis Rappels."
        }
    }

    func refresh() {
        authorization = EKEventStore.authorizationStatus(for: .reminder)
        guard authorization == .fullAccess else {
            calendars = []
            selectCalendar(nil)
            return
        }

        calendars = eventStore.calendars(for: .reminder).sorted { first, second in
            displayName(for: first).localizedStandardCompare(displayName(for: second)) == .orderedAscending
        }

        if let selectedCalendar {
            fetchItems(in: selectedCalendar)
        } else {
            let defaultID = eventStore.defaultCalendarForNewReminders()?.calendarIdentifier
            let preferredID = UserDefaults.standard.string(forKey: "reminders.list")
            let calendar = calendars.first { $0.calendarIdentifier == preferredID }
                ?? calendars.first { $0.calendarIdentifier == defaultID } ?? calendars.first
            selectCalendar(calendar?.calendarIdentifier)
        }
    }

    func selectCalendar(_ id: String?) {
        if id != selectedCalendarID, authorization == .fullAccess {
            actionError = nil
        }
        selectedCalendarID = id
        items = []
        fetchItems(in: selectedCalendar)
    }

    func displayName(for calendar: EKCalendar) -> String {
        let account = calendar.source?.title ?? ""
        guard !account.isEmpty else { return calendar.title }
        return "\(calendar.title) (\(account))"
    }

    func add(_ draft: ReminderDraft) -> Bool {
        guard let calendar = selectedCalendar, calendar.allowsContentModifications else {
            actionError = "Choisissez une liste modifiable pour ajouter un rappel."
            return false
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = calendar
        reminder.title = draft.title

        if let components = draft.dueDateComponents {
            reminder.dueDateComponents = components
            if components.hour != nil, let date = components.date {
                reminder.addAlarm(EKAlarm(absoluteDate: date))
            }
        }

        guard save(reminder, failure: "Impossible d’ajouter le rappel. Réessayez.") else { return false }
        fetchItems(in: calendar)
        return true
    }

    func complete(_ id: String) {
        guard let calendar = selectedCalendar, calendar.allowsContentModifications else { return }
        guard let reminder = eventStore.calendarItem(withIdentifier: id) as? EKReminder,
              reminder.calendar?.calendarIdentifier == calendar.calendarIdentifier else {
            actionError = "Ce rappel ne figure plus dans la liste."
            fetchItems(in: calendar)
            return
        }

        reminder.isCompleted = true
        if save(reminder, failure: "Impossible de terminer le rappel. Réessayez.") {
            items.removeAll { $0.calendarItemIdentifier == id }
            fetchItems(in: calendar)
        } else {
            reminder.reset()
        }
    }

    private func save(_ reminder: EKReminder, failure: String) -> Bool {
        do {
            try eventStore.save(reminder, commit: true)
            actionError = nil
            return true
        } catch {
            actionError = failure
            return false
        }
    }

    private func fetchItems(in calendar: EKCalendar?) {
        if let fetchID {
            eventStore.cancelFetchRequest(fetchID)
        }
        fetchID = nil

        let generation = UUID()
        fetchGeneration = generation
        isLoading = calendar != nil
        loadFailed = false
        guard let calendar else { return }

        let predicate = eventStore.predicateForIncompleteReminders(
            withDueDateStarting: nil, ending: nil, calendars: [calendar]
        )
        fetchID = eventStore.fetchReminders(matching: predicate) { [weak self] reminders in
            DispatchQueue.main.async {
                guard let self, self.fetchGeneration == generation else { return }
                self.fetchID = nil
                self.isLoading = false
                self.loadFailed = reminders == nil
                self.items = reminders ?? []
            }
        }
    }
}
