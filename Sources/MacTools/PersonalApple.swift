import Foundation
import Contacts
import EventKit

public enum PersonalApple {
    static func components(_ due: String) throws -> DateComponents {
        let date = try Calendars.date(due)
        let fields: Set<Calendar.Component> = due.count == 10 ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
        return Calendar.current.dateComponents(fields, from: date)
    }

    private static func reminderStore() throws -> EKEventStore {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            throw ToolError("Allow Reminders in Tether’s Mac permissions first.")
        }
        return EKEventStore()
    }

    public static func addReminder(_ title: String, due: String?) throws -> String {
        let store = try reminderStore()
        guard let list = store.defaultCalendarForNewReminders() else { throw ToolError("Choose a default Reminders list first.") }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = list
        reminder.title = title
        if let due {
            reminder.dueDateComponents = try components(due)
            if due.count > 10 { reminder.addAlarm(EKAlarm(absoluteDate: try Calendars.date(due))) }
        }
        try store.save(reminder, commit: true)
        return "Added the reminder to \(list.title)."
    }

    public static func reminders() async throws -> String {
        let store = try reminderStore()
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return try await withCheckedThrowingContinuation { continuation in
            _ = store.fetchReminders(matching: predicate) { reminders in
                guard let reminders else { continuation.resume(throwing: ToolError("Could not read Reminders.")); return }
                let cal = Calendar.current
                let items = reminders.map { r in
                    (r.dueDateComponents.flatMap { cal.date(from: $0) }, r.dueDateComponents?.hour != nil, String((r.title ?? "Untitled").prefix(150)))
                }.sorted { ($0.0 ?? .distantFuture) < ($1.0 ?? .distantFuture) }
                let lines = items.prefix(30).map { date, timed, title in
                    let when = date?.formatted(date: .abbreviated, time: timed ? .shortened : .omitted) ?? "No date"
                    return "\(when) — \(title)"
                }
                continuation.resume(returning: lines.isEmpty ? "No incomplete reminders." : lines.joined(separator: "\n"))
            }
        }
    }

    /// Request only the field the user asked for, never an entire address book.
    public static func contacts(name: String, field: String) throws -> String {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized else { throw ToolError("Allow Contacts in Tether’s Mac permissions first.") }
        guard name.filter(\.isLetter).count >= 2, ["phone", "email", "name"].contains(field) else {
            throw ToolError("Give a contact name and one field.")
        }
        var keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
        if field == "phone" { keys.append(CNContactPhoneNumbersKey as CNKeyDescriptor) }
        if field == "email" { keys.append(CNContactEmailAddressesKey as CNKeyDescriptor) }
        let matches = try CNContactStore().unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
        guard !matches.isEmpty else { return "No matching contacts." }
        return matches.prefix(5).map { contact in
            let name = CNContactFormatter.string(from: contact, style: .fullName) ?? "Unnamed"
            guard matches.count == 1, field != "name" else { return name }
            let values = field == "phone" ? contact.phoneNumbers.map { $0.value.stringValue } : contact.emailAddresses.map { String($0.value) }
            return name + " — " + (values.isEmpty ? "No \(field) on file." : values.prefix(3).joined(separator: ", "))
        }.joined(separator: "\n")
    }
}
