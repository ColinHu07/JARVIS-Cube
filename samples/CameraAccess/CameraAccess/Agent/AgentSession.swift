import CoreLocation
import Foundation
import SwiftUI

// MARK: - Models

/// A single recognized utterance from speech (or dev-mode text input).
struct AgentTranscript: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let timestamp: Date
}

/// Tools the agent can propose. MVP: calendar create. Read/find-free are stubs.
enum AgentTool: String, Codable, Equatable {
    case createCalendarEvent
    case readSchedule
    case findFreeTime
}

/// Structured arguments for `createCalendarEvent`.
struct CalendarEventArgs: Equatable, Codable {
    var title: String
    var startISO: String
    var durationMinutes: Int
    var attendees: [String]
    var notes: String?
}

/// What the backend can return for a transcript submission.
enum AgentResponse: Equatable {
    case proposal(AgentProposal)
    case clarification(AgentClarification)
    case info(AgentInfo)
    case error(String)
}

struct AgentProposal: Identifiable, Equatable {
    let id = UUID()
    let summary: String
    let tool: AgentTool
    let calendarArgs: CalendarEventArgs?
    let requiresConfirmation: Bool
}

struct AgentClarification: Identifiable, Equatable {
    let id = UUID()
    let question: String
}

struct AgentInfo: Identifiable, Equatable {
    let id = UUID()
    let message: String
}

struct AgentResult: Identifiable, Equatable {
    let id = UUID()
    let success: Bool
    let summary: String
    let detail: String?
}

/// One audit entry; we keep an append-only list of these.
struct AgentHistoryEntry: Identifiable, Equatable {
    enum Kind: String {
        case transcript
        case proposal
        case confirm
        case execute
        case result
        case clarify
        case info
        case errorEntry
        case reset
    }
    let id = UUID()
    let kind: Kind
    let text: String
    let timestamp: Date
}

/// User context sent with every request.
struct AgentContext: Equatable {
    let timeZoneIdentifier: String
    let nowISO: String
    let location: AgentLocation?
}

struct AgentLocation: Equatable, Codable {
    let lat: Double
    let lon: Double
    let placeName: String?
    let accuracy: Double?
    let timestamp: Date
}

// MARK: - Backend protocol

/// Abstraction so we can plug in a real backend later (HTTP, GraphQL, etc.).
protocol AgentBackend: Sendable {
    func submit(transcript: String, context: AgentContext) async -> AgentResponse
    func confirm(proposal: AgentProposal, context: AgentContext) async -> AgentResult
}

// MARK: - Mock backend

/// In-memory mock that:
/// - Parses keywords ("schedule", "meeting", "remind", "tomorrow", etc.)
/// - Returns a Proposal (create_calendar_event) for actionable utterances
/// - Returns a Clarification when the request is ambiguous
/// - Returns Info for greetings / "what's on my calendar"
/// - Stores accepted events in `acceptedEvents` so you can verify execution
actor MockAgentBackend: AgentBackend {
    private(set) var acceptedEvents: [CalendarEventArgs] = []

    func submit(transcript: String, context: AgentContext) async -> AgentResponse {
        let lower = transcript.lowercased()
        guard !lower.isEmpty else {
            return .error("Empty transcript")
        }

        // Greeting / informational
        if lower.contains("hello") || lower.contains("hi ") || lower == "hi" {
            return .info(AgentInfo(message: "Hi! Try: 'Schedule a meeting tomorrow at 2pm'."))
        }
        if lower.contains("what's on my calendar") || lower.contains("schedule today") {
            return .info(AgentInfo(message: "(mock) You have 0 events today."))
        }

        // Calendar create intent
        let isCalendarIntent =
            lower.contains("schedule") || lower.contains("meeting")
            || lower.contains("calendar") || lower.contains("remind") || lower.contains("event")
            || lower.contains("appointment") || lower.contains("set up") || lower.contains("book")

        if isCalendarIntent {
            let parsed = parseRoughTime(from: lower, contextNowISO: context.nowISO)
            if parsed.isAmbiguous {
                return .clarification(
                    AgentClarification(
                        question:
                            "When should I schedule it? (e.g. 'tomorrow at 2pm' or 'Friday at 10am')"
                    )
                )
            }
            let title = guessTitle(from: lower)
            let args = CalendarEventArgs(
                title: title,
                startISO: parsed.startISO,
                durationMinutes: 30,
                attendees: [],
                notes: "Drafted by agent from: \"\(transcript)\""
            )
            let summary =
                "Create '\(title)' on \(humanReadable(args.startISO)) for \(args.durationMinutes) min"
            return .proposal(
                AgentProposal(
                    summary: summary,
                    tool: .createCalendarEvent,
                    calendarArgs: args,
                    requiresConfirmation: true
                )
            )
        }

        return .info(
            AgentInfo(
                message:
                    "I didn't quite catch an action. Try: 'Schedule lunch with Alex tomorrow at noon'."
            )
        )
    }

    func confirm(proposal: AgentProposal, context: AgentContext) async -> AgentResult {
        guard proposal.tool == .createCalendarEvent, let args = proposal.calendarArgs else {
            return AgentResult(
                success: false,
                summary: "Unsupported tool",
                detail: "Tool \(proposal.tool.rawValue) not implemented in mock backend."
            )
        }
        // Simulate API latency
        try? await Task.sleep(nanoseconds: 350_000_000)
        acceptedEvents.append(args)
        return AgentResult(
            success: true,
            summary: "Created '\(args.title)' on \(humanReadable(args.startISO))",
            detail: "Mock backend stored event #\(acceptedEvents.count). No real Google API call."
        )
    }

    // MARK: Helpers

    private func guessTitle(from lower: String) -> String {
        if lower.contains("lunch") { return "Lunch" }
        if lower.contains("standup") { return "Standup" }
        if lower.contains("interview") { return "Interview" }
        if lower.contains("call") { return "Call" }
        if lower.contains("meeting") { return "Meeting" }
        return "Event"
    }

    private func parseRoughTime(from lower: String, contextNowISO: String)
        -> (startISO: String, isAmbiguous: Bool)
    {
        let now = ISO8601DateFormatter().date(from: contextNowISO) ?? Date()
        var date = now.addingTimeInterval(60 * 60)  // default: 1h from now
        var hadHint = false

        if lower.contains("tomorrow") {
            date = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? date
            hadHint = true
        } else if lower.contains("today") {
            hadHint = true
        } else if lower.contains("friday") {
            date = nextWeekday(7 - 1, after: now) ?? date  // Friday = 6 (Sun=1)
            hadHint = true
        } else if lower.contains("monday") {
            date = nextWeekday(2, after: now) ?? date
            hadHint = true
        }

        // Time of day
        if let hour = extractHour(from: lower) {
            var comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
            comps.hour = hour
            comps.minute = 0
            if let combined = Calendar.current.date(from: comps) { date = combined }
            hadHint = true
        }

        let iso = ISO8601DateFormatter().string(from: date)
        return (iso, !hadHint)
    }

    private func nextWeekday(_ targetWeekday: Int, after date: Date) -> Date? {
        let cal = Calendar.current
        var comps = DateComponents()
        comps.weekday = targetWeekday
        return cal.nextDate(after: date, matching: comps, matchingPolicy: .nextTime)
    }

    private func extractHour(from lower: String) -> Int? {
        // "2pm", "2 pm", "14:00", "noon", "midnight"
        if lower.contains("noon") { return 12 }
        if lower.contains("midnight") { return 0 }
        let pattern = #"(\d{1,2})\s?(am|pm|:00)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        guard let match = regex.firstMatch(in: lower, range: nsRange),
            match.numberOfRanges >= 2,
            let hRange = Range(match.range(at: 1), in: lower),
            let h = Int(lower[hRange])
        else { return nil }
        var hour = h
        if match.numberOfRanges >= 3, let suf = Range(match.range(at: 2), in: lower) {
            let s = String(lower[suf])
            if s == "pm" && hour < 12 { hour += 12 }
            if s == "am" && hour == 12 { hour = 0 }
        }
        if hour > 23 { return nil }
        return hour
    }
}

// MARK: - Free helpers (visible to view + view model)

func humanReadable(_ iso: String) -> String {
    guard let date = ISO8601DateFormatter().date(from: iso) else { return iso }
    let f = DateFormatter()
    f.dateStyle = .medium
    f.timeStyle = .short
    return f.string(from: date)
}

// MARK: - Session view model

@MainActor
final class AgentSessionViewModel: ObservableObject {
    // UI state
    @Published var isExpanded: Bool = false
    @Published var transcripts: [AgentTranscript] = []
    @Published var currentProposal: AgentProposal?
    @Published var currentClarification: AgentClarification?
    @Published var lastResult: AgentResult?
    @Published var lastInfo: AgentInfo?
    @Published var history: [AgentHistoryEntry] = []
    @Published var isProcessing: Bool = false
    @Published var devModeText: String = ""
    @Published var googleSignedIn: Bool = false  // Stubbed; see signInWithGoogleStub
    @Published var statusMessage: String = ""

    private let backend: AgentBackend
    private let location: LocationContextProviding

    init(backend: AgentBackend = MockAgentBackend(), location: LocationContextProviding = NoLocationProvider())
    {
        self.backend = backend
        self.location = location
    }

    // MARK: Public API

    func submit(transcript text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let entry = AgentTranscript(text: trimmed, timestamp: Date())
        transcripts.append(entry)
        history.append(.init(kind: .transcript, text: trimmed, timestamp: Date()))
        currentClarification = nil
        currentProposal = nil
        lastResult = nil
        lastInfo = nil
        isProcessing = true
        statusMessage = "Thinking…"
        NSLog("[Agent] submit transcript=\"%@\"", trimmed)

        let context = makeContext()
        let response = await backend.submit(transcript: trimmed, context: context)
        await MainActor.run { self.handle(response: response) }
    }

    func confirm() async {
        guard let proposal = currentProposal else { return }
        history.append(
            .init(kind: .confirm, text: "Confirmed: \(proposal.summary)", timestamp: Date())
        )
        isProcessing = true
        statusMessage = "Executing…"
        NSLog("[Agent] confirm proposal=\"%@\"", proposal.summary)
        let context = makeContext()
        let result = await backend.confirm(proposal: proposal, context: context)
        await MainActor.run {
            self.lastResult = result
            self.currentProposal = nil
            self.isProcessing = false
            self.statusMessage = result.success ? "Done" : "Failed"
            self.history.append(
                .init(
                    kind: .result,
                    text: (result.success ? "✓ " : "✗ ") + result.summary,
                    timestamp: Date()
                )
            )
        }
    }

    func cancelProposal() {
        guard let p = currentProposal else { return }
        history.append(.init(kind: .info, text: "Cancelled: \(p.summary)", timestamp: Date()))
        currentProposal = nil
        statusMessage = "Cancelled"
        NSLog("[Agent] proposal cancelled")
    }

    func answerClarification(_ answer: String) async {
        guard currentClarification != nil else { return }
        let combined: String
        if let last = transcripts.last {
            combined = "\(last.text). \(answer)"
        } else {
            combined = answer
        }
        currentClarification = nil
        await submit(transcript: combined)
    }

    func resetForNewSession() {
        NSLog("[Agent] resetForNewSession")
        transcripts.removeAll()
        currentProposal = nil
        currentClarification = nil
        lastResult = nil
        lastInfo = nil
        history.removeAll()
        history.append(.init(kind: .reset, text: "Session reset", timestamp: Date()))
        isProcessing = false
        devModeText = ""
        statusMessage = ""
        isExpanded = false
    }

    func toggleExpanded() { isExpanded.toggle() }

    // Stub: real OAuth requires a backend + GoogleSignIn SDK + URL scheme.
    func signInWithGoogleStub() {
        googleSignedIn.toggle()
        let msg =
            googleSignedIn
            ? "Signed in (stub) — backend would now hold refresh token"
            : "Signed out (stub)"
        statusMessage = msg
        history.append(.init(kind: .info, text: msg, timestamp: Date()))
        NSLog("[Agent] %@", msg)
    }

    // MARK: Private

    private func handle(response: AgentResponse) {
        isProcessing = false
        switch response {
        case .proposal(let p):
            currentProposal = p
            statusMessage = "Proposal ready"
            history.append(.init(kind: .proposal, text: p.summary, timestamp: Date()))
            NSLog("[Agent] response=proposal: %@", p.summary)
        case .clarification(let c):
            currentClarification = c
            statusMessage = "Needs more info"
            history.append(.init(kind: .clarify, text: c.question, timestamp: Date()))
            NSLog("[Agent] response=clarification: %@", c.question)
        case .info(let i):
            lastInfo = i
            statusMessage = "Info"
            history.append(.init(kind: .info, text: i.message, timestamp: Date()))
            NSLog("[Agent] response=info: %@", i.message)
        case .error(let e):
            lastInfo = AgentInfo(message: "Error: \(e)")
            statusMessage = "Error"
            history.append(.init(kind: .errorEntry, text: e, timestamp: Date()))
            NSLog("[Agent] response=error: %@", e)
        }
    }

    private func makeContext() -> AgentContext {
        AgentContext(
            timeZoneIdentifier: TimeZone.current.identifier,
            nowISO: ISO8601DateFormatter().string(from: Date()),
            location: location.currentLocation()
        )
    }
}

// MARK: - Location context (stubbed; CoreLocation hookup is opt-in)

protocol LocationContextProviding: Sendable {
    func currentLocation() -> AgentLocation?
}

struct NoLocationProvider: LocationContextProviding {
    func currentLocation() -> AgentLocation? { nil }
}
