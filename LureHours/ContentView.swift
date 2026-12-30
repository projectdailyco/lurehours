import SwiftUI
import PhotosUI
import UIKit

// MARK: - Models

struct FishingSpot: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var latitude: Double? = nil
    var longitude: Double? = nil
    var notes: String = ""
}

struct CatchRecord: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var species: String
    var lengthCm: Double? = nil
    var weightKg: Double? = nil
    var bait: String = ""
    var date: Date = Date()
    var notes: String = ""
    var spotID: UUID? = nil
    var photoFilename: String? = nil
}

/// Taiwan fishing method templates, used as a session tag.
enum FishingMethod: String, Codable, CaseIterable, Identifiable {
    case iso = "磯釣"
    case lure = "路亞"
    case shoreCasting = "岸拋"
    case boat = "船釣"
    case stream = "溪釣"
    var id: String { rawValue }
}

enum LureEventKind: String, Codable, CaseIterable, Identifiable {
    case follow, bite, lost, landed
    var id: String { rawValue }
    var label: String {
        switch self {
        case .follow: return "跟隨"
        case .bite: return "咬餌"
        case .lost: return "脫鉤"
        case .landed: return "上岸"
        }
    }
    var systemImage: String {
        switch self {
        case .follow: return "eye"
        case .bite: return "bolt.fill"
        case .lost: return "arrow.uturn.backward"
        case .landed: return "fish.fill"
        }
    }
    /// A strike = the fish actually took the lure (bite, lost or landed).
    var isStrike: Bool { self != .follow }
}

/// One continuous stretch fishing a single lure — the exposure denominator.
struct LureSegment: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var lure: String
    var start: Date = Date()
    var end: Date? = nil
    func duration(at now: Date = Date()) -> TimeInterval {
        max(0, (end ?? now).timeIntervalSince(start))
    }
}

struct LureEvent: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var kind: LureEventKind
    var date: Date = Date()
    var lure: String
    var segmentID: UUID? = nil
}

struct FishingSession: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var method: FishingMethod = .lure
    var spotID: UUID? = nil
    var start: Date = Date()
    var end: Date? = nil
    var segments: [LureSegment] = []
    var events: [LureEvent] = []
    var isActive: Bool { end == nil }
    var currentSegment: LureSegment? { segments.last(where: { $0.end == nil }) }
    func duration(at now: Date = Date()) -> TimeInterval {
        max(0, (end ?? now).timeIntervalSince(start))
    }
}

/// Per-lure efficiency with exposure denominator and a rough Poisson interval.
struct LureStat: Identifiable {
    let lure: String
    let exposureHours: Double
    let landed: Int
    let strikes: Int
    let follows: Int
    var id: String { lure }
    var fishPerHour: Double { exposureHours > 0 ? Double(landed) / exposureHours : 0 }
    var strikesPerHour: Double { exposureHours > 0 ? Double(strikes) / exposureHours : 0 }
    /// Too little exposure or too few strikes to conclude anything.
    var insufficientSample: Bool { exposureHours < 2 || strikes < 5 }
    /// Poisson-ish 95% range for the fish/hour rate: rate ± 1.96·√count / hours.
    /// With zero fish, the rule-of-three upper bound ≈ 3 / hours.
    var fishRateRange: (low: Double, high: Double) {
        guard exposureHours > 0 else { return (0, 0) }
        if landed == 0 { return (0, 3.0 / exposureHours) }
        let margin = 1.96 * sqrt(Double(landed)) / exposureHours
        return (max(0, fishPerHour - margin), fishPerHour + margin)
    }
}

private struct StoreData: Codable {
    var spots: [FishingSpot] = []
    var catches: [CatchRecord] = []
    var sessions: [FishingSession] = []

    init(spots: [FishingSpot] = [], catches: [CatchRecord] = [], sessions: [FishingSession] = []) {
        self.spots = spots
        self.catches = catches
        self.sessions = sessions
    }

    // Tolerate data files saved before sessions existed.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        spots = try container.decodeIfPresent([FishingSpot].self, forKey: .spots) ?? []
        catches = try container.decodeIfPresent([CatchRecord].self, forKey: .catches) ?? []
        sessions = try container.decodeIfPresent([FishingSession].self, forKey: .sessions) ?? []
    }
}

// MARK: - Store (local files only — nothing is uploaded)

final class FishingStore: ObservableObject {
    @Published var spots: [FishingSpot] = [] { didSet { save() } }
    @Published var catches: [CatchRecord] = [] { didSet { save() } }
    @Published var sessions: [FishingSession] = [] { didSet { save() } }
    private var loading = false

    private var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var dataURL: URL { documentsURL.appendingPathComponent("lurehours-data.json") }
    private var photosURL: URL { documentsURL.appendingPathComponent("photos", isDirectory: true) }

    init() {
        loading = true
        // Fall back to the pre-rename file so existing data survives the rename.
        let legacyURL = documentsURL.appendingPathComponent("hushcatch-data.json")
        let sourceURL = FileManager.default.fileExists(atPath: dataURL.path) ? dataURL : legacyURL
        if let data = try? Data(contentsOf: sourceURL),
           let decoded = try? JSONDecoder().decode(StoreData.self, from: data) {
            spots = decoded.spots
            catches = decoded.catches
            sessions = decoded.sessions
        }
        loading = false
    }

    private func save() {
        guard !loading else { return }
        let payload = StoreData(spots: spots, catches: catches, sessions: sessions)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: dataURL, options: .atomic)
        }
    }

    func spotName(for id: UUID?) -> String {
        guard let id, let spot = spots.first(where: { $0.id == id }) else { return "No spot" }
        return spot.name
    }

    func addSpot(_ spot: FishingSpot) { spots.append(spot) }

    func updateSpot(_ spot: FishingSpot) {
        if let index = spots.firstIndex(where: { $0.id == spot.id }) { spots[index] = spot }
    }

    func deleteSpots(at offsets: IndexSet) {
        let removedIDs = Set(offsets.map { spots[$0].id })
        spots.remove(atOffsets: offsets)
        // Keep the catches, just detach them from the deleted spot.
        catches = catches.map { record in
            var copy = record
            if let spotID = copy.spotID, removedIDs.contains(spotID) { copy.spotID = nil }
            return copy
        }
    }

    func addCatch(_ record: CatchRecord) { catches.append(record) }

    func updateCatch(_ record: CatchRecord) {
        if let index = catches.firstIndex(where: { $0.id == record.id }) { catches[index] = record }
    }

    func deleteCatches(at offsets: IndexSet, from sorted: [CatchRecord]) {
        let removedIDs = Set(offsets.map { sorted[$0].id })
        for record in catches where removedIDs.contains(record.id) {
            if let filename = record.photoFilename {
                try? FileManager.default.removeItem(at: photosURL.appendingPathComponent(filename))
            }
        }
        catches.removeAll { removedIDs.contains($0.id) }
    }

    // Photos are copied into the app's own folder; the original library item is untouched.
    func savePhoto(data: Data) -> String? {
        try? FileManager.default.createDirectory(at: photosURL, withIntermediateDirectories: true)
        let filename = UUID().uuidString + ".jpg"
        do {
            try data.write(to: photosURL.appendingPathComponent(filename), options: .atomic)
            return filename
        } catch {
            return nil
        }
    }

    func photoImage(filename: String?) -> UIImage? {
        guard let filename else { return nil }
        return UIImage(contentsOfFile: photosURL.appendingPathComponent(filename).path)
    }

    // MARK: Sessions / lure exposure

    var activeSession: FishingSession? { sessions.first(where: { $0.isActive }) }

    /// Lure names used before, most recent first — for one-tap switching.
    var recentLures: [String] {
        var seen: [String] = []
        let names = sessions.flatMap { $0.segments.map { ($0.lure, $0.start) } }
            + catches.map { ($0.bait, $0.date) }
        for (name, _) in names.sorted(by: { $0.1 > $1.1 }) where !name.isEmpty {
            if !seen.contains(name) { seen.append(name) }
        }
        return Array(seen.prefix(8))
    }

    func startSession(method: FishingMethod, lure: String, spotID: UUID?) {
        guard activeSession == nil else { return }
        let now = Date()
        let name = lure.trimmingCharacters(in: .whitespaces)
        sessions.append(FishingSession(
            method: method, spotID: spotID, start: now,
            segments: [LureSegment(lure: name.isEmpty ? "未命名餌" : name, start: now)]
        ))
    }

    /// One tap: close the current segment, open a new one for the next lure.
    func switchLure(to lure: String) {
        let name = lure.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty,
              let index = sessions.firstIndex(where: { $0.isActive }),
              sessions[index].currentSegment?.lure != name else { return }
        let now = Date()
        if let segIndex = sessions[index].segments.lastIndex(where: { $0.end == nil }) {
            sessions[index].segments[segIndex].end = now
        }
        sessions[index].segments.append(LureSegment(lure: name, start: now))
    }

    func recordEvent(_ kind: LureEventKind) {
        guard let index = sessions.firstIndex(where: { $0.isActive }),
              let segment = sessions[index].currentSegment else { return }
        sessions[index].events.append(
            LureEvent(kind: kind, lure: segment.lure, segmentID: segment.id))
    }

    func endSession() {
        guard let index = sessions.firstIndex(where: { $0.isActive }) else { return }
        let now = Date()
        if let segIndex = sessions[index].segments.lastIndex(where: { $0.end == nil }) {
            sessions[index].segments[segIndex].end = now
        }
        sessions[index].end = now
    }

    func deleteSessions(at offsets: IndexSet, from sorted: [FishingSession]) {
        let removedIDs = Set(offsets.map { sorted[$0].id })
        sessions.removeAll { removedIDs.contains($0.id) }
    }

    /// Efficiency per lure: events divided by hours actually fished with it.
    func lureStats(at now: Date = Date()) -> [LureStat] {
        var exposure: [String: TimeInterval] = [:]
        var landed: [String: Int] = [:]
        var strikes: [String: Int] = [:]
        var follows: [String: Int] = [:]
        for session in sessions {
            for segment in session.segments {
                exposure[segment.lure, default: 0] += segment.duration(at: now)
            }
            for event in session.events {
                if event.kind == .landed { landed[event.lure, default: 0] += 1 }
                if event.kind.isStrike { strikes[event.lure, default: 0] += 1 }
                if event.kind == .follow { follows[event.lure, default: 0] += 1 }
            }
        }
        return exposure.keys.map { lure in
            LureStat(lure: lure,
                     exposureHours: (exposure[lure] ?? 0) / 3600,
                     landed: landed[lure] ?? 0,
                     strikes: strikes[lure] ?? 0,
                     follows: follows[lure] ?? 0)
        }
        // Conclusive lures first by fish/hour; thin samples sink to the bottom.
        .sorted {
            if $0.insufficientSample != $1.insufficientSample { return !$0.insufficientSample }
            return $0.fishPerHour > $1.fishPerHour
        }
    }

    // MARK: CSV export

    func makeCSVFile() -> URL? {
        let formatter = ISO8601DateFormatter()
        var lines = ["date,species,length_cm,weight_kg,bait,spot,spot_latitude,spot_longitude,notes"]
        for record in catches.sorted(by: { $0.date < $1.date }) {
            let spot = spots.first(where: { $0.id == record.spotID })
            let fields: [String] = [
                formatter.string(from: record.date),
                record.species,
                record.lengthCm.map { String($0) } ?? "",
                record.weightKg.map { String($0) } ?? "",
                record.bait,
                spot?.name ?? "",
                spot?.latitude.map { String($0) } ?? "",
                spot?.longitude.map { String($0) } ?? "",
                record.notes
            ]
            lines.append(fields.map(csvEscape).joined(separator: ","))
        }
        // Lure exposure segments: the denominator behind every rate.
        lines.append("")
        lines.append("section,lure_segments")
        lines.append("session_start,method,spot,lure,segment_start,segment_end,duration_minutes")
        for session in sessions.sorted(by: { $0.start < $1.start }) {
            for segment in session.segments {
                let fields: [String] = [
                    formatter.string(from: session.start),
                    session.method.rawValue,
                    spotName(for: session.spotID),
                    segment.lure,
                    formatter.string(from: segment.start),
                    segment.end.map { formatter.string(from: $0) } ?? "",
                    String(format: "%.1f", segment.duration() / 60)
                ]
                lines.append(fields.map(csvEscape).joined(separator: ","))
            }
        }
        // Events recorded during sessions.
        lines.append("")
        lines.append("section,lure_events")
        lines.append("date,method,lure,event")
        for session in sessions.sorted(by: { $0.start < $1.start }) {
            for event in session.events.sorted(by: { $0.date < $1.date }) {
                let fields: [String] = [
                    formatter.string(from: event.date),
                    session.method.rawValue,
                    event.lure,
                    event.kind.rawValue
                ]
                lines.append(fields.map(csvEscape).joined(separator: ","))
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lurehours-export.csv")
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

// MARK: - Root

struct ContentView: View {
    var body: some View {
        TabView {
            SessionView()
                .tabItem { Label("釣行", systemImage: "timer") }
            CatchLogView()
                .tabItem { Label("Log", systemImage: "fish") }
            SpotsView()
                .tabItem { Label("Private Spots", systemImage: "lock.fill") }
            StatsView()
                .tabItem { Label("Stats", systemImage: "chart.bar") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}

private func formatDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: date)
}

// MARK: - Catch log

struct CatchLogView: View {
    @EnvironmentObject var store: FishingStore
    @State private var showingAdd = false
    @State private var editing: CatchRecord? = nil

    private var sorted: [CatchRecord] { store.catches.sorted(by: { $0.date > $1.date }) }

    var body: some View {
        NavigationStack {
            Group {
                if sorted.isEmpty {
                    ContentUnavailableView(
                        "No catches yet",
                        systemImage: "fish",
                        description: Text("Log your first catch. Everything stays on this device — no account, no feed, no public spots.")
                    )
                } else {
                    List {
                        ForEach(sorted) { record in
                            Button { editing = record } label: {
                                CatchRow(record: record)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in store.deleteCatches(at: offsets, from: sorted) }
                    }
                }
            }
            .navigationTitle("LureHours")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showingAdd) { CatchFormView(existing: nil) }
            .sheet(item: $editing) { record in CatchFormView(existing: record) }
        }
    }
}

struct CatchRow: View {
    @EnvironmentObject var store: FishingStore
    let record: CatchRecord

    var body: some View {
        HStack(spacing: 12) {
            if let image = store.photoImage(filename: record.photoFilename) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "fish")
                    .frame(width: 52, height: 52)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(record.species.isEmpty ? "Unknown species" : record.species)
                    .font(.headline)
                Text(detailLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("\(store.spotName(for: record.spotID)) · \(formatDate(record.date))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var detailLine: String {
        var parts: [String] = []
        if let length = record.lengthCm { parts.append(String(format: "%.1f cm", length)) }
        if let weight = record.weightKg { parts.append(String(format: "%.2f kg", weight)) }
        if !record.bait.isEmpty { parts.append(record.bait) }
        return parts.isEmpty ? "No measurements" : parts.joined(separator: " · ")
    }
}

struct CatchFormView: View {
    @EnvironmentObject var store: FishingStore
    @Environment(\.dismiss) var dismiss
    let existing: CatchRecord?

    @State private var species = ""
    @State private var lengthText = ""
    @State private var weightText = ""
    @State private var bait = ""
    @State private var date = Date()
    @State private var notes = ""
    @State private var spotID: UUID? = nil
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var newPhotoData: Data? = nil
    @State private var existingPhotoFilename: String? = nil
    @State private var populated = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Catch") {
                    TextField("Species", text: $species)
                    TextField("Length (cm)", text: $lengthText)
                        .keyboardType(.decimalPad)
                    TextField("Weight (kg)", text: $weightText)
                        .keyboardType(.decimalPad)
                    TextField("Bait / lure", text: $bait)
                    DatePicker("Date", selection: $date)
                }
                Section("Private spot") {
                    Picker("Spot", selection: $spotID) {
                        Text("No spot").tag(UUID?.none)
                        ForEach(store.spots) { spot in
                            Text(spot.name).tag(UUID?.some(spot.id))
                        }
                    }
                    Text("Spots are stored only on this device and are never shared.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Photo") {
                    if let data = newPhotoData, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 200)
                    } else if let image = store.photoImage(filename: existingPhotoFilename) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 200)
                    }
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("Choose photo", systemImage: "photo")
                    }
                }
                Section("Notes") {
                    TextField("Weather, water, what worked…", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .navigationTitle(existing == nil ? "Log Catch" : "Edit Catch")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(species.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { populate() }
            .onChange(of: photoItem) { _, newItem in
                Task {
                    if let data = try? await newItem?.loadTransferable(type: Data.self) {
                        newPhotoData = data
                    }
                }
            }
        }
    }

    private func populate() {
        guard !populated, let record = existing else { populated = true; return }
        populated = true
        species = record.species
        lengthText = record.lengthCm.map { String($0) } ?? ""
        weightText = record.weightKg.map { String($0) } ?? ""
        bait = record.bait
        date = record.date
        notes = record.notes
        spotID = record.spotID
        existingPhotoFilename = record.photoFilename
    }

    private func save() {
        var record = existing ?? CatchRecord(species: "")
        record.species = species.trimmingCharacters(in: .whitespaces)
        record.lengthCm = Double(lengthText.replacingOccurrences(of: ",", with: "."))
        record.weightKg = Double(weightText.replacingOccurrences(of: ",", with: "."))
        record.bait = bait.trimmingCharacters(in: .whitespaces)
        record.date = date
        record.notes = notes
        record.spotID = spotID
        if let data = newPhotoData, let filename = store.savePhoto(data: data) {
            record.photoFilename = filename
        }
        if existing == nil {
            store.addCatch(record)
        } else {
            store.updateCatch(record)
        }
        dismiss()
    }
}

// MARK: - Private spots

struct SpotsView: View {
    @EnvironmentObject var store: FishingStore
    @State private var showingAdd = false
    @State private var editing: FishingSpot? = nil

    var body: some View {
        NavigationStack {
            Group {
                if store.spots.isEmpty {
                    ContentUnavailableView(
                        "No private spots",
                        systemImage: "lock.fill",
                        description: Text("Add a spot with a name only, or type coordinates yourself. There is no map, no upload and no social feed — your spots never leave this phone.")
                    )
                } else {
                    List {
                        ForEach(store.spots) { spot in
                            Button { editing = spot } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(spot.name).font(.headline)
                                    Text(spotDetail(spot))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in store.deleteSpots(at: offsets) }
                    }
                }
            }
            .navigationTitle("Private Spots")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showingAdd) { SpotFormView(existing: nil) }
            .sheet(item: $editing) { spot in SpotFormView(existing: spot) }
        }
    }

    private func spotDetail(_ spot: FishingSpot) -> String {
        let count = store.catches.filter { $0.spotID == spot.id }.count
        var parts = ["\(count) catch\(count == 1 ? "" : "es")"]
        if let lat = spot.latitude, let lon = spot.longitude {
            parts.append(String(format: "%.5f, %.5f", lat, lon))
        }
        if !spot.notes.isEmpty { parts.append(spot.notes) }
        return parts.joined(separator: " · ")
    }
}

struct SpotFormView: View {
    @EnvironmentObject var store: FishingStore
    @Environment(\.dismiss) var dismiss
    let existing: FishingSpot?

    @State private var name = ""
    @State private var latitudeText = ""
    @State private var longitudeText = ""
    @State private var notes = ""
    @State private var populated = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Spot") {
                    TextField("Name (only you see this)", text: $name)
                    TextField("Notes — access, structure, best tide…", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section("Coordinates (optional, typed by you)") {
                    TextField("Latitude", text: $latitudeText)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("Longitude", text: $longitudeText)
                        .keyboardType(.numbersAndPunctuation)
                    Text("LureHours does not read your location and has no map data. Coordinates are stored only in this app's local file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(existing == nil ? "Add Spot" : "Edit Spot")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                guard !populated else { return }
                populated = true
                if let spot = existing {
                    name = spot.name
                    latitudeText = spot.latitude.map { String($0) } ?? ""
                    longitudeText = spot.longitude.map { String($0) } ?? ""
                    notes = spot.notes
                }
            }
        }
    }

    private func save() {
        var spot = existing ?? FishingSpot(name: "")
        spot.name = name.trimmingCharacters(in: .whitespaces)
        spot.latitude = Double(latitudeText.replacingOccurrences(of: ",", with: "."))
        spot.longitude = Double(longitudeText.replacingOccurrences(of: ",", with: "."))
        spot.notes = notes
        if existing == nil {
            store.addSpot(spot)
        } else {
            store.updateSpot(spot)
        }
        dismiss()
    }
}

// MARK: - Stats

struct StatsView: View {
    @EnvironmentObject var store: FishingStore

    var body: some View {
        NavigationStack {
            Group {
                if store.catches.isEmpty && store.sessions.isEmpty {
                    ContentUnavailableView(
                        "No stats yet",
                        systemImage: "chart.bar",
                        description: Text("Personal bests and spot / bait / season breakdowns appear after you log catches.")
                    )
                } else {
                    List {
                        Section("Overview") {
                            LabeledContent("Total catches", value: "\(store.catches.count)")
                            LabeledContent("Species", value: "\(Set(store.catches.map { $0.species }).count)")
                            LabeledContent("Private spots", value: "\(store.spots.count)")
                        }
                        Section("餌效率排行（除以實際釣的時間）") {
                            if store.lureStats().isEmpty {
                                Text("開始一趟釣行、切換餌並記錄事件後，這裡會算每支餌的魚/小時與咬口/小時。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(store.lureStats()) { stat in
                                LureStatRow(stat: stat)
                            }
                            Text("你最愛的那支餌，可能只是你釣最久的。咬口 = 咬餌＋脫鉤＋上岸；區間為 Poisson 近似 95% 範圍。使用未滿 2 小時或咬口少於 5 次的餌標示「還不能下結論」，不參與排名判斷。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Section("Personal best per species (longest)") {
                            ForEach(personalBests, id: \.species) { best in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(best.species).font(.headline)
                                    Text(best.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Section("By spot") {
                            ForEach(countsBySpot, id: \.name) { row in
                                LabeledContent(row.name, value: "\(row.count)")
                            }
                        }
                        Section("By bait / lure") {
                            ForEach(countsByBait, id: \.name) { row in
                                LabeledContent(row.name, value: "\(row.count)")
                            }
                        }
                        Section("By season") {
                            ForEach(countsBySeason, id: \.name) { row in
                                LabeledContent(row.name, value: "\(row.count)")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Stats")
        }
    }

    private struct BestRow { let species: String; let detail: String }
    private struct CountRow { let name: String; let count: Int }

    private var personalBests: [BestRow] {
        let grouped = Dictionary(grouping: store.catches, by: { $0.species })
        return grouped.keys.sorted().map { species in
            let records = grouped[species] ?? []
            let longest = records.max(by: { ($0.lengthCm ?? 0) < ($1.lengthCm ?? 0) })
            let heaviest = records.max(by: { ($0.weightKg ?? 0) < ($1.weightKg ?? 0) })
            var parts: [String] = ["\(records.count) caught"]
            if let length = longest?.lengthCm {
                parts.append(String(format: "longest %.1f cm", length))
            }
            if let weight = heaviest?.weightKg {
                parts.append(String(format: "heaviest %.2f kg", weight))
            }
            if let date = longest?.date {
                parts.append(formatDate(date))
            }
            return BestRow(species: species, detail: parts.joined(separator: " · "))
        }
    }

    private func counts(_ key: (CatchRecord) -> String) -> [CountRow] {
        let grouped = Dictionary(grouping: store.catches, by: key)
        return grouped
            .map { CountRow(name: $0.key, count: $0.value.count) }
            .sorted(by: { $0.count > $1.count })
    }

    private var countsBySpot: [CountRow] {
        counts { store.spotName(for: $0.spotID) }
    }

    private var countsByBait: [CountRow] {
        counts { $0.bait.isEmpty ? "Not recorded" : $0.bait }
    }

    private var countsBySeason: [CountRow] {
        let order = ["Spring", "Summer", "Autumn", "Winter"]
        let rows = counts { seasonName(for: $0.date) }
        return order.compactMap { name in rows.first(where: { $0.name == name }) }
    }

    private func seasonName(for date: Date) -> String {
        switch Calendar.current.component(.month, from: date) {
        case 3...5: return "Spring"
        case 6...8: return "Summer"
        case 9...11: return "Autumn"
        default: return "Winter"
        }
    }
}


// MARK: - Session timer / lure exposure

private func formatDuration(_ seconds: TimeInterval) -> String {
    let total = Int(seconds)
    return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
}

struct LureStatRow: View {
    let stat: LureStat

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(stat.lure).font(.headline)
                Spacer()
                if stat.insufficientSample {
                    Text("還不能下結論")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                }
            }
            Text(String(format: "使用 %.1f 小時 · 上岸 %d · 咬口 %d · 跟隨 %d",
                        stat.exposureHours, stat.landed, stat.strikes, stat.follows))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(format: "魚/小時 %.2f（約 %.2f–%.2f）· 咬口/小時 %.2f",
                        stat.fishPerHour, stat.fishRateRange.low, stat.fishRateRange.high,
                        stat.strikesPerHour))
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}

struct SessionView: View {
    @EnvironmentObject var store: FishingStore
    @State private var method: FishingMethod = .lure
    @State private var firstLure = ""
    @State private var spotID: UUID? = nil
    @State private var newLure = ""
    @State private var confirmingEnd = false

    private var pastSessions: [FishingSession] {
        store.sessions.filter { !$0.isActive }.sorted(by: { $0.start > $1.start })
    }

    var body: some View {
        NavigationStack {
            List {
                if let session = store.activeSession {
                    activeSection(session)
                } else {
                    startSection
                }
                if !pastSessions.isEmpty {
                    Section("過去釣行") {
                        ForEach(pastSessions) { session in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(session.method.rawValue) · \(store.spotName(for: session.spotID))")
                                    .font(.headline)
                                Text("\(formatDate(session.start)) · \(formatDuration(session.duration())) · \(session.segments.count) 段餌 · 上岸 \(session.events.filter { $0.kind == .landed }.count)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in store.deleteSessions(at: offsets, from: pastSessions) }
                    }
                }
            }
            .navigationTitle("LureHours 釣行")
            .confirmationDialog("結束這趟釣行？", isPresented: $confirmingEnd) {
                Button("結束釣行", role: .destructive) { store.endSession() }
                Button("繼續釣", role: .cancel) {}
            }
        }
    }

    private var startSection: some View {
        Section("開始釣行") {
            Picker("釣法", selection: $method) {
                ForEach(FishingMethod.allCases) { method in
                    Text(method.rawValue).tag(method)
                }
            }
            .pickerStyle(.segmented)
            TextField("第一支餌（例如：米諾 90mm 銀）", text: $firstLure)
            if !store.recentLures.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(store.recentLures, id: \.self) { lure in
                            Button(lure) { firstLure = lure }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
            Picker("私人釣點", selection: $spotID) {
                Text("不指定").tag(UUID?.none)
                ForEach(store.spots) { spot in
                    Text(spot.name).tag(UUID?.some(spot.id))
                }
            }
            Button {
                store.startSession(method: method, lure: firstLure, spotID: spotID)
                firstLure = ""
            } label: {
                Label("開始計時", systemImage: "play.fill")
            }
            Text("計時的目的不是催你，是給每支餌一個分母：釣了多久。沒有分母，釣最多魚的餌通常只是釣最久的餌。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func activeSection(_ session: FishingSession) -> some View {
        Section("進行中 · \(session.method.rawValue)") {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 4) {
                    Text(formatDuration(session.duration(at: context.date)))
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                    if let segment = session.currentSegment {
                        Text("現在這支：\(segment.lure)（已釣 \(formatDuration(segment.duration(at: context.date)))）")
                            .font(.headline)
                    }
                    Text("本趟：跟隨 \(count(session, .follow)) · 咬餌 \(count(session, .bite)) · 脫鉤 \(count(session, .lost)) · 上岸 \(count(session, .landed))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                ForEach(LureEventKind.allCases) { kind in
                    Button {
                        store.recordEvent(kind)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: kind.systemImage)
                            Text(kind.label).font(.caption.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(kind == .landed ? .green : kind == .lost ? .orange : .blue)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        }
        Section("換餌（點一下就切換計時）") {
            if !store.recentLures.filter({ $0 != session.currentSegment?.lure }).isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(store.recentLures.filter { $0 != session.currentSegment?.lure }, id: \.self) { lure in
                            Button(lure) { store.switchLure(to: lure) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
            HStack {
                TextField("新餌名稱", text: $newLure)
                Button("換上") {
                    store.switchLure(to: newLure)
                    newLure = ""
                }
                .disabled(newLure.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(session.segments) { segment in
                HStack {
                    Text(segment.lure)
                    Spacer()
                    Text(segment.end == nil ? "進行中" : formatDuration(segment.duration()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button(role: .destructive) {
                confirmingEnd = true
            } label: {
                Label("結束釣行", systemImage: "stop.fill")
            }
        }
    }

    private func count(_ session: FishingSession, _ kind: LureEventKind) -> Int {
        session.events.filter { $0.kind == kind }.count
    }
}

// MARK: - Settings / export / paywall placeholder

struct SettingsView: View {
    @EnvironmentObject var store: FishingStore
    @State private var showingPaywall = false
    @State private var exportURL: URL? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("Your data") {
                    Text("No account. No ads. No social feed. Spots and catches are stored only in this app's local file on this device.")
                        .font(.subheadline)
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("Share CSV export", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            exportURL = store.makeCSVFile()
                        } label: {
                            Label("Prepare CSV export", systemImage: "tablecells")
                        }
                        .disabled(store.catches.isEmpty && store.sessions.isEmpty)
                    }
                    Text("CSV includes spot names and any coordinates you typed — share it only with people you trust.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("LureHours Pro") {
                    Button {
                        showingPaywall = true
                    } label: {
                        Label("US$14.99 one-time — no subscription", systemImage: "lock.open")
                    }
                }
                Section("About this prototype") {
                    Text("Core prototype: local catch log, private spots, personal bests, stats and CSV export. No maps or fish data, no real purchase yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $showingPaywall) { PaywallView() }
        }
    }
}

struct PaywallView: View {
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.largeTitle)
                Text("你最愛的那支餌，可能只是你釣最久的。")
                    .font(.title2.bold())
                Text("Planned pricing: US$14.99 once. No subscription, no account, no ads. Lure exposure timing, private spots and catches never leave this device.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Text("Prototype placeholder — purchases are not enabled in this build.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Not now") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
            .navigationTitle("LureHours Pro")
        }
    }
}
