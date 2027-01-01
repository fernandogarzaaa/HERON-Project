import Foundation

extension PhoneReach {
    /// With this phone's own calendar, reminders, contacts and places.
    static func live(_ settings: UserDefaults) -> PhoneReach {
        #if os(iOS)
        PhoneReach(data: LivePhoneData(), places: .shared, settings: settings)
        #else
        PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        #endif
    }
}

/// For tests on a Mac: nothing is there, and iOS says no.
final class NoPhoneData: PhoneData {
    func access(_ kind: ReachKind) -> Access { .no }
    func allow(_ kind: ReachKind) async -> Bool { false }
    func events(from: Date, to: Date) async throws -> [Entry] { [] }
    func reminders() async throws -> [Entry] { [] }
    func here() async throws -> Spot { throw PhoneAnswer.Why.blocked }
    func find(_ place: String) async throws -> [Spot] { [] }
    func add(event: Addition) throws -> String { throw PhoneAnswer.Why.blocked }
    func add(reminder: Addition) throws -> String { throw PhoneAnswer.Why.blocked }
    func pick() async -> Person? { nil }
}

#if os(iOS)
import ContactsUI
import CoreLocation
import EventKit
import MapKit
import UIKit
import UserNotifications

extension PlaceJobs {
    /// The jobs of this phone, for the screens and for when iOS starts the app at a place.
    static let shared = PlaceJobs(file: URL.applicationSupportDirectory.appending(path: "places.json"), settings: AppGroup.settings)
}

/// This phone's own data. Nothing read here is kept.
final class LivePhoneData: PhoneData {
    private lazy var store = EKEventStore()
    private lazy var whereNow = WhereNow()
    private var picker: ContactPicker?

    // MARK: What iOS allows

    func access(_ kind: ReachKind) -> Access {
        switch kind {
        case .calendar: Self.access(EKEventStore.authorizationStatus(for: .event))
        case .reminders: Self.access(EKEventStore.authorizationStatus(for: .reminder))
        case .here: whereNow.access
        case .places: PlaceWatch.shared.access
        // The contacts open in a window of iOS's own, and the app gets only what is picked there.
        case .people: .yes
        }
    }

    private static func access(_ status: EKAuthorizationStatus) -> Access {
        switch status {
        case .fullAccess: .yes
        case .notDetermined: .notAsked
        default: .no
        }
    }

    func allow(_ kind: ReachKind) async -> Bool {
        switch kind {
        case .calendar: (try? await store.requestFullAccessToEvents()) ?? false
        case .reminders: (try? await store.requestFullAccessToReminders()) ?? false
        case .here: await whereNow.allow()
        // iOS is asked when the owner saves a job.
        case .places, .people: true
        }
    }

    // MARK: Reading

    func events(from: Date, to: Date) async throws -> [Entry] {
        store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
            .filter { $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .map { Entry(title: $0.title ?? "", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay, place: $0.location, list: $0.calendar?.title) }
    }

    func reminders() async throws -> [Entry] {
        let open = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let all: [Entry]? = await withCheckedContinuation { (done: CheckedContinuation<[Entry]?, Never>) in
            store.fetchReminders(matching: open) { @Sendable found in
                done.resume(returning: found?.map { one in
                    let ring = one.alarms?.first { $0.structuredLocation != nil && $0.proximity != .none }
                    var place: String?
                    if let ring, let title = ring.structuredLocation?.title { place = "\(ring.proximity == .leave ? "leaving" : "arriving at") \(title)" }
                    return Entry(title: one.title ?? "", start: one.dueDateComponents.flatMap { Calendar.current.date(from: $0) }, allDay: one.dueDateComponents?.hour == nil, place: place, list: one.calendar?.title)
                })
            }
        }
        guard let all else { throw PhoneAnswer.Why.failed }
        // Those with a day first, in order.
        return all.sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
    }

    func here() async throws -> Spot { try await whereNow.look() }

    func find(_ place: String) async throws -> [Spot] { try await MapSearch.find(place) }

    // MARK: Adding

    func add(event new: Addition) throws -> String {
        guard let start = new.start, let calendar = store.defaultCalendarForNewEvents else { throw PhoneAnswer.Why.failed }
        let event = EKEvent(eventStore: store)
        event.title = new.title
        event.notes = new.notes.flatMap(Self.some)
        event.location = new.place.flatMap(Self.some)
        event.calendar = calendar
        event.isAllDay = start.wholeDay
        event.startDate = start.date
        event.endDate = new.end?.date ?? (start.wholeDay ? start.date : start.date.addingTimeInterval(3600))
        guard event.endDate >= event.startDate else { throw PhoneAnswer.Why.failed }
        try store.save(event, span: .thisEvent, commit: true)
        let saved = Entry(title: new.title, start: event.startDate, end: event.endDate, allDay: event.isAllDay, place: event.location, list: calendar.title)
        return "Added to the calendar: \(ReachWords.line(saved))"
    }

    func add(reminder new: Addition) throws -> String {
        guard let list = store.defaultCalendarForNewReminders() else { throw PhoneAnswer.Why.failed }
        let reminder = EKReminder(eventStore: store)
        reminder.title = new.title
        reminder.notes = new.notes.flatMap(Self.some)
        reminder.calendar = list
        var when = ""
        if let start = new.start {
            let parts: Set<Calendar.Component> = start.wholeDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
            reminder.dueDateComponents = Calendar.current.dateComponents(parts, from: start.date)
            if !start.wholeDay { reminder.addAlarm(EKAlarm(absoluteDate: start.date)) }
        }
        if let ring = new.ring {
            // The name alone, because it is read back when Heron looks at the reminders.
            let place = EKStructuredLocation(title: ring.spot.name)
            place.geoLocation = CLLocation(latitude: ring.spot.latitude, longitude: ring.spot.longitude)
            place.radius = PlaceJobs.radius
            let alarm = EKAlarm()
            alarm.structuredLocation = place
            alarm.proximity = ring.leaving ? .leave : .enter
            reminder.addAlarm(alarm)
            when = ". It rings on \(ring.leaving ? "leaving" : "arriving at") \(ring.spot.name). Ask the owner to check the place on the map in that reminder"
        }
        try store.save(reminder, commit: true)
        let saved = Entry(title: new.title, start: new.start?.date, allDay: new.start?.wholeDay ?? false, list: list.title)
        return "Added to the reminders: \(ReachWords.line(saved))\(when)."
    }

    private static func some(_ text: String) -> String? { text.isEmpty ? nil : text }

    // MARK: People

    func pick() async -> Person? {
        let picker = ContactPicker()
        self.picker = picker
        defer { self.picker = nil }
        return await picker.pick()
    }
}

/// iOS's own contacts window. The app sees the one person who is picked there, and needs no access to the rest.
@MainActor
private final class ContactPicker: NSObject, CNContactPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private var done: CheckedContinuation<Person?, Never>?

    func pick() async -> Person? {
        let window = UIApplication.running?.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard var top = window?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let contacts = CNContactPickerViewController()
        contacts.delegate = self
        contacts.presentationController?.delegate = self
        return await withCheckedContinuation { waiting in
            done = waiting
            top.present(contacts, animated: true)
        }
    }

    private func finish(_ person: Person?) {
        done?.resume(returning: person)
        done = nil
    }

    /// Swiped away.
    func presentationControllerDidDismiss(_ controller: UIPresentationController) { finish(nil) }

    nonisolated func contactPickerDidCancel(_ picker: CNContactPickerViewController) { MainActor.assumeIsolated { finish(nil) } }

    nonisolated func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
        let person = Person(name: CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName,
                            numbers: contact.phoneNumbers.map(\.value.stringValue), emails: contact.emailAddresses.map { $0.value as String })
        MainActor.assumeIsolated { finish(person) }
    }
}

enum MapSearch {
    /// What Apple Maps finds for an address or a name, the likeliest first.
    @MainActor
    static func find(_ words: String) async throws -> [Spot] {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let ask = MKLocalSearch.Request()
        ask.naturalLanguageQuery = words
        do {
            return try await MKLocalSearch(request: ask).start().mapItems.prefix(8).map { item in
                let at = item.placemark.coordinate
                return Spot(name: item.name ?? words, address: item.placemark.title ?? "", latitude: at.latitude, longitude: at.longitude)
            }
        } catch let error as MKError where error.code == .placemarkNotFound { return [] }
    }
}

/// Where the phone is, looked up once when it is asked for and only while the app is open.
@MainActor
private final class WhereNow: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var allowing: [CheckedContinuation<Void, Never>] = []
    private var looking: [CheckedContinuation<CLLocation, Error>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var access: Access {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: .yes
        case .notDetermined: .notAsked
        default: .no
        }
    }

    func allow() async -> Bool {
        if access == .notAsked {
            await withCheckedContinuation { waiting in
                allowing.append(waiting)
                manager.requestWhenInUseAuthorization()
            }
        }
        return access == .yes
    }

    func look() async throws -> Spot {
        let at = try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<CLLocation, Error>) in
            looking.append(waiting)
            if looking.count == 1 { manager.requestLocation() }
        }
        let place = try? await CLGeocoder().reverseGeocodeLocation(at).first
        let town = [place?.subLocality, place?.locality, place?.country].compactMap { $0 }
        return Spot(name: town.first ?? "", address: town.dropFirst().joined(separator: ", "), latitude: at.coordinate.latitude, longitude: at.coordinate.longitude)
    }

    private func found(_ result: Result<CLLocation, Error>) {
        let waiting = looking
        looking = []
        for one in waiting { one.resume(with: result) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            // Also called at the start, before the owner has answered.
            guard access != .notAsked else { return }
            let waiting = allowing
            allowing = []
            for one in waiting { one.resume() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        MainActor.assumeIsolated { found(.success(last)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { found(.failure(PhoneAnswer.Why.failed)) }
    }
}

/// Has iOS watch the places, and starts a job when one is reached. iOS opens the app for it, also when it was closed.
@MainActor
final class PlaceWatch: NSObject, CLLocationManagerDelegate, PlaceWatching {
    static let shared = PlaceWatch()

    private let manager = CLLocationManager()
    private let jobs = PlaceJobs.shared
    /// The time iOS gives for each start.
    private var running: [String: UIBackgroundTaskIdentifier] = [:]

    /// Called each time the app starts, so iOS finds somebody to tell.
    func start() {
        jobs.watcher = self
        manager.delegate = self
        jobs.sync()
    }

    var access: Access {
        switch manager.authorizationStatus {
        // With Precise Location off iOS watches no places.
        case .authorizedAlways: manager.accuracyAuthorization == .fullAccuracy ? .yes : .no
        // iOS asks for "always" only after "while using".
        case .notDetermined, .authorizedWhenInUse: .notAsked
        default: .no
        }
    }

    /// iOS asks for "always" once, and shows nothing the next time.
    private static let asked = "asked-for-always-location"

    func allow() async -> Bool {
        if manager.authorizationStatus == .notDetermined {
            UserDefaults.standard.removeObject(forKey: Self.asked)
            manager.requestWhenInUseAuthorization()
            await settled(.seconds(10)) { $0 != .notDetermined }
        }
        if manager.authorizationStatus == .authorizedWhenInUse {
            let before = UserDefaults.standard.bool(forKey: Self.asked)
            UserDefaults.standard.set(true, forKey: Self.asked)
            manager.requestAlwaysAuthorization()
            await settled(.seconds(before ? 2 : 10)) { $0 != .authorizedWhenInUse }
        }
        return access == .yes
    }

    /// Waits for the owner's answer. iOS says nothing when the answer changes nothing, so the end of its question is
    /// seen by the app being active again. `patience` is for the question to come up, which takes a slow phone a while.
    private func settled(_ patience: Duration, _ done: (CLAuthorizationStatus) -> Bool) async {
        let clock = ContinuousClock(), start = clock.now
        var asked = false
        while clock.now - start < .seconds(120) {
            if done(manager.authorizationStatus) { return }
            let active = UIApplication.running?.applicationState == .active
            if !active { asked = true } else if asked || clock.now - start > patience { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Whether iOS let the app watch places when it last said so.
    private var watching: Bool?

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let may = access == .yes
            // Allowed later than the owner saved a job, or allowed again.
            if may, watching == false {
                for region in self.manager.monitoredRegions { self.manager.stopMonitoring(for: region) }
                add(jobs.all)
            }
            watching = may
        }
    }

    func watch(_ wanted: [PlaceJob]) {
        var now: [String: CLCircularRegion] = [:]
        for case let region as CLCircularRegion in manager.monitoredRegions { now[region.identifier] = region }
        var new: [PlaceJob] = []
        for job in wanted {
            // One that is watched already is left alone, so no crossing is lost.
            if let old = now.removeValue(forKey: job.id), old.center.latitude == job.spot.latitude, old.center.longitude == job.spot.longitude, old.notifyOnExit == job.leaving { continue }
            new.append(job)
        }
        for region in now.values { manager.stopMonitoring(for: region) }
        // Without leave they wait for `locationManagerDidChangeAuthorization`.
        if access == .yes { add(new) }
    }

    private func add(_ jobs: [PlaceJob]) {
        for job in jobs {
            let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: job.spot.latitude, longitude: job.spot.longitude), radius: PlaceJobs.radius, identifier: job.id)
            (region.notifyOnEntry, region.notifyOnExit) = (!job.leaving, job.leaving)
            manager.startMonitoring(for: region)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { crossed(id, leaving: false) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        let id = region.identifier
        MainActor.assumeIsolated { crossed(id, leaving: true) }
    }

    private func crossed(_ id: String, leaving: Bool) {
        guard let job = jobs.crossed(id, leaving: leaving) else { return }
        guard job.computer != PhoneModel.demoID else {
            // The demo has no computer. The card in the app starts it there.
            jobs.miss(job)
            Task { await tell(job) }
            return
        }
        // Another start of the same job is at least ten minutes away, so its id is free.
        running[id] = UIApplication.running?.beginBackgroundTask(withName: "place") { MainActor.assumeIsolated { self.end(id) } }
        Task {
            let taken = await PlaceStart.start(job, vault: KeychainVault(), settings: AppGroup.settings) { ComputerLink($0) }
            if taken != .yes {
                jobs.miss(job, unconfirmed: taken == .unconfirmed)
                await tell(job, unconfirmed: taken == .unconfirmed)
            }
            end(id)
        }
    }

    private func end(_ id: String) {
        if let task = running.removeValue(forKey: id) { UIApplication.running?.endBackgroundTask(task) }
    }

    /// The computer didn't answer. The owner can start it by opening the app.
    private func tell(_ job: PlaceJob, unconfirmed: Bool = false) async {
        let note = UNMutableNotificationContent()
        note.title = job.title
        note.body = unconfirmed ? "Your computer didn't confirm this job. It may have started already. Open \(AppName.text) to look: \(job.words)"
            : "\(job.computer == PhoneModel.demoID ? "This is the demo." : "Your computer didn't take this job.") Open \(AppName.text) to start it: \(job.words)"
        note.sound = .default
        note.userInfo = ["heron-note": ["kind": "notice", "session": "", "computer": job.computer]]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "place-\(job.id)", content: note, trigger: nil))
    }
}
#endif
