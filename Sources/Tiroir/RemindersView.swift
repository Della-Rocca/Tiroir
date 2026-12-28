import AppKit
import EventKit
import SwiftUI

@MainActor
struct RemindersView: View {
    let visible: Bool
    @Binding var noteTitle: String?
    @StateObject private var store = RemindersStore()
    @FocusState private var composing: Bool
    @State private var draft = ""
    @State private var hasDueDate = false
    @State private var hasDueTime = false
    @State private var dueDate = Date.now

    private var title: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ToolStack {
            switch store.authorization {
            case .fullAccess:
                reminders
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

    private var reminders: some View {
        VStack(spacing: 10) {
            ToolBarRow {
                if !store.calendars.isEmpty {
                    Picker("Liste", selection: Binding(
                        get: { store.selectedCalendarID },
                        set: { id in
                            UserDefaults.standard.set(id, forKey: "reminders.list")
                            store.selectCalendar(id)
                        }
                    )) {
                        ForEach(store.calendars, id: \.calendarIdentifier) { calendar in
                            Text(store.displayName(for: calendar))
                                .tag(Optional(calendar.calendarIdentifier))
                        }
                    }
                    .labelsHidden()
                }
                Spacer(minLength: 0)
                Button {
                    store.actionError = nil
                    store.refresh()
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("Actualiser les rappels")
            }

            Divider()

            if store.calendars.isEmpty {
                status("Aucune liste dans l’app Rappels.")
            } else if store.loadFailed {
                status("Impossible de charger les rappels. Cliquez sur Actualiser pour réessayer.")
            } else if store.items.isEmpty {
                if store.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Chargement des rappels")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if store.canEdit {
                        Button { composing = true } label: {
                            VStack(spacing: 10) {
                                Image(systemName: "plus.circle").font(.largeTitle)
                                Text("Ajouter un rappel").font(.headline)
                                Text("Dans la liste sélectionnée").font(.callout).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        status("Aucun rappel à terminer dans cette liste.")
                    }
                }
            } else {
                GeometryReader { area in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(store.items, id: \.calendarItemIdentifier) { reminder in
                                reminderRow(reminder)
                            }
                            if store.canEdit {
                                Button { composing = true } label: {
                                    Label("Ajouter un rappel", systemImage: "plus.circle")
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, minHeight: 32, maxHeight: .infinity, alignment: .topLeading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .onTapGesture { if store.canEdit { composing = true } }
                    }
                }
                .id(store.selectedCalendarID)
                .frame(maxHeight: .infinity)
            }

            if store.canEdit {
                Divider()
                composer
            } else if !store.calendars.isEmpty {
                Text("Liste en lecture seule")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func reminderRow(_ reminder: EKReminder) -> some View {
        let reminderTitle = reminder.title ?? ""
        let title = reminderTitle.isEmpty ? "Sans titre" : reminderTitle

        return HStack(alignment: .top, spacing: 8) {
            Button {
                store.complete(reminder.calendarItemIdentifier)
            } label: {
                Label("Terminer « \(title) »", systemImage: "circle")
                    .labelStyle(.iconOnly)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Marquer comme terminé")
            .disabled(!store.canEdit)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .lineLimit(2)
                    .help(title)
                if let components = reminder.dueDateComponents,
                   let date = (components.calendar ?? Calendar(identifier: .gregorian)).date(from: components) {
                    Text(date, format: components.hour == nil
                         ? .dateTime.day().month(.abbreviated).year()
                         : .dateTime.day().month(.abbreviated).year().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Nouveau rappel", text: $draft)
                    .focused($composing)
                    .onSubmit(addReminder)
                Toggle(isOn: $hasDueDate) {
                    Label("Date", systemImage: "calendar")
                }
                .toggleStyle(.button)
                .help("Définir une échéance")
                Button("Ajouter", action: addReminder)
                    .buttonStyle(.borderedProminent)
                    .disabled(title.isEmpty)
            }

            if hasDueDate {
                HStack(spacing: 8) {
                    DatePicker("Date d’échéance", selection: $dueDate, displayedComponents: .date)
                        .labelsHidden()
                        .fixedSize()
                    Toggle("Heure", isOn: $hasDueTime)
                        .help("Recevoir une alerte à l’heure choisie")
                        .toggleStyle(.checkbox)
                    if hasDueTime {
                        DatePicker("Heure d’échéance", selection: $dueDate, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .fixedSize()
                    }
                }
            }
        }
        .task(id: noteTitle) {
            guard let noteTitle, !Task.isCancelled else { return }
            draft = noteTitle
            hasDueDate = false
            hasDueTime = false
            dueDate = .now
            composing = true
            self.noteTitle = nil
        }
    }

    private func addReminder() {
        guard !title.isEmpty else { return }
        if store.add(title, dueDate: hasDueDate ? dueDate : nil, includesTime: hasDueTime) {
            draft = ""
            hasDueDate = false
            hasDueTime = false
            dueDate = .now
        }
    }

    private func status(_ message: String) -> some View {
        Text(message)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    func add(_ title: String, dueDate: Date?, includesTime: Bool) -> Bool {
        guard let calendar = selectedCalendar, calendar.allowsContentModifications else {
            actionError = "Choisissez une liste modifiable pour ajouter un rappel."
            return false
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = calendar
        reminder.title = title

        if let dueDate {
            let calendar = Calendar(identifier: .gregorian)
            let units: Set<Calendar.Component> = includesTime
                ? [.year, .month, .day, .hour, .minute, .second]
                : [.year, .month, .day]
            var components = calendar.dateComponents(units, from: dueDate)
            if includesTime {
                components.second = 0
            }
            components.calendar = calendar
            reminder.dueDateComponents = components
            if includesTime, let date = components.date {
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
              reminder.calendar.calendarIdentifier == calendar.calendarIdentifier else {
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
