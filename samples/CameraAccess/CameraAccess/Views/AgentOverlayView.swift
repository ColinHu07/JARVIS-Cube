import SwiftUI

/// Top-level agent overlay: a semi-transparent panel that hosts cards and
/// sits above the live video stream + cube. It is hit-test transparent
/// outside the cards themselves so it never blocks cube interactions.
struct AgentOverlayView: View {
    @ObservedObject var session: AgentSessionViewModel
    @ObservedObject var ptt: PushToTalkController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                AgentHeaderView(session: session)
                Spacer(minLength: 8)
                Button {
                    session.toggleExpanded()
                } label: {
                    Image(systemName: session.isExpanded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Circle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            if session.isExpanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let info = session.lastInfo {
                            InfoCard(info: info)
                        }
                        if let proposal = session.currentProposal {
                            ProposalCard(
                                proposal: proposal,
                                isProcessing: session.isProcessing,
                                onConfirm: { Task { await session.confirm() } },
                                onCancel: { session.cancelProposal() }
                            )
                        }
                        if let clarify = session.currentClarification {
                            ClarifyCard(
                                clarification: clarify,
                                onAnswer: { ans in
                                    Task { await session.answerClarification(ans) }
                                }
                            )
                        }
                        if let result = session.lastResult {
                            ResultCard(result: result)
                        }
                        if let last = session.transcripts.last {
                            TranscriptCard(transcript: last)
                        }
                        if !session.history.isEmpty {
                            HistoryListView(items: session.history)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 360)
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if let partial = ptt.partialTranscript, !partial.isEmpty {
                LivePartialView(partial: partial)
                    .padding(.horizontal, 12)
            } else if !session.statusMessage.isEmpty {
                Text(session.statusMessage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 12)
            }
        }
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.55), Color.black.opacity(0.0)],
                startPoint: .top, endPoint: .bottom
            )
        )
        .animation(.easeInOut(duration: 0.18), value: session.isExpanded)
        .animation(.easeInOut(duration: 0.18), value: session.currentProposal)
        .animation(.easeInOut(duration: 0.18), value: session.currentClarification)
        .animation(.easeInOut(duration: 0.18), value: session.lastResult)
    }
}

// MARK: - Header

private struct AgentHeaderView: View {
    @ObservedObject var session: AgentSessionViewModel

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(session.isProcessing ? Color.yellow : Color.green)
                .frame(width: 8, height: 8)
            Text("Assistant")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
            Spacer(minLength: 8)
            Button {
                session.signInWithGoogleStub()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: session.googleSignedIn ? "checkmark.seal.fill" : "g.circle")
                        .font(.system(size: 12, weight: .bold))
                    Text(session.googleSignedIn ? "Google" : "Sign in (stub)")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.55))
                .clipShape(Capsule())
            }
        }
    }
}

// MARK: - Cards

struct TranscriptCard: View {
    let transcript: AgentTranscript
    var body: some View {
        AgentCard(title: "Transcript", icon: "text.bubble.fill", accent: .blue) {
            Text("\u{201C}\(transcript.text)\u{201D}")
                .font(.system(size: 14))
                .foregroundColor(.white)
        }
    }
}

struct ProposalCard: View {
    let proposal: AgentProposal
    let isProcessing: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        AgentCard(title: "Proposal", icon: "wand.and.stars", accent: .purple) {
            VStack(alignment: .leading, spacing: 8) {
                Text(proposal.summary)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                if let args = proposal.calendarArgs {
                    KeyValueRow(key: "Tool", value: proposal.tool.rawValue)
                    KeyValueRow(key: "Title", value: args.title)
                    KeyValueRow(key: "Start", value: humanReadable(args.startISO))
                    KeyValueRow(key: "Duration", value: "\(args.durationMinutes) min")
                    if !args.attendees.isEmpty {
                        KeyValueRow(key: "Attendees", value: args.attendees.joined(separator: ", "))
                    }
                }
                HStack(spacing: 8) {
                    Button(action: onConfirm) {
                        Text(isProcessing ? "Working…" : "Confirm")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.green.opacity(0.85))
                            .clipShape(Capsule())
                    }
                    .disabled(isProcessing)

                    Button(action: onCancel) {
                        Text("Cancel")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.18))
                            .clipShape(Capsule())
                    }
                    .disabled(isProcessing)
                }
                .padding(.top, 4)
            }
        }
    }
}

struct ResultCard: View {
    let result: AgentResult
    var body: some View {
        AgentCard(
            title: "Result",
            icon: result.success ? "checkmark.seal.fill" : "xmark.octagon.fill",
            accent: result.success ? .green : .red
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.summary)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                if let detail = result.detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.75))
                }
            }
        }
    }
}

struct ClarifyCard: View {
    let clarification: AgentClarification
    let onAnswer: (String) -> Void
    @State private var answer: String = ""

    var body: some View {
        AgentCard(title: "Clarify", icon: "questionmark.bubble.fill", accent: .orange) {
            VStack(alignment: .leading, spacing: 8) {
                Text(clarification.question)
                    .font(.system(size: 14))
                    .foregroundColor(.white)
                HStack(spacing: 8) {
                    TextField("Your answer", text: $answer)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit { send() }
                    Button("Send") { send() }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.blue.opacity(0.85))
                        .clipShape(Capsule())
                        .disabled(answer.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func send() {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onAnswer(trimmed)
        answer = ""
    }
}

struct InfoCard: View {
    let info: AgentInfo
    var body: some View {
        AgentCard(title: "Assistant", icon: "info.circle.fill", accent: .gray) {
            Text(info.message)
                .font(.system(size: 13))
                .foregroundColor(.white)
        }
    }
}

struct HistoryListView: View {
    let items: [AgentHistoryEntry]
    var body: some View {
        AgentCard(title: "History", icon: "clock.arrow.circlepath", accent: .teal) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.suffix(8)) { entry in
                    HStack(alignment: .top, spacing: 6) {
                        Text(symbol(for: entry.kind))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(color(for: entry.kind))
                            .frame(width: 14, alignment: .leading)
                        Text(entry.text)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    private func symbol(for k: AgentHistoryEntry.Kind) -> String {
        switch k {
        case .transcript: return ">"
        case .proposal: return "?"
        case .confirm: return "✓"
        case .execute: return "*"
        case .result: return "="
        case .clarify: return "?"
        case .info: return "i"
        case .errorEntry: return "!"
        case .reset: return "·"
        }
    }
    private func color(for k: AgentHistoryEntry.Kind) -> Color {
        switch k {
        case .transcript: return .blue
        case .proposal, .clarify: return .purple
        case .confirm, .execute, .result: return .green
        case .errorEntry: return .red
        case .info, .reset: return .gray
        }
    }
}

private struct LivePartialView: View {
    let partial: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform")
                .foregroundColor(.cyan)
            Text(partial)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.55))
        .clipShape(Capsule())
    }
}

// MARK: - Card chrome

private struct AgentCard<Content: View>: View {
    let title: String
    let icon: String
    let accent: Color
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundColor(accent)
                Text(title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                Spacer()
            }
            content()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.black.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(accent.opacity(0.4), lineWidth: 1)
        )
    }
}

private struct KeyValueRow: View {
    let key: String
    let value: String
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(key)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 70, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundColor(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Push-to-talk

/// Bridges SpeechService into SwiftUI state.
@MainActor
final class PushToTalkController: ObservableObject, SpeechServiceDelegate {
    @Published var isRecording: Bool = false
    @Published var partialTranscript: String?
    @Published var availability: SpeechAvailability = .available
    @Published var devModeOnly: Bool = false  // forced text-only when speech unavailable

    private let speech = SpeechService()
    weak var session: AgentSessionViewModel?

    init() {
        speech.delegate = self
    }

    func bind(session: AgentSessionViewModel) {
        self.session = session
    }

    func ensurePermissions() async {
        let result = await speech.requestPermissions()
        availability = result
        devModeOnly = (result != .available)
        NSLog("[PTT] availability=%@ devModeOnly=%d", String(describing: result), devModeOnly ? 1 : 0)
    }

    func beginPress() {
        guard !devModeOnly else {
            partialTranscript = "(use text input below)"
            return
        }
        do {
            try speech.start()
            isRecording = true
            partialTranscript = ""
        } catch {
            NSLog("[PTT] start failed: %@", String(describing: error))
            devModeOnly = true
            availability = .unknownError(String(describing: error))
        }
    }

    func endPress() {
        guard isRecording else { return }
        speech.stop()
        isRecording = false
    }

    // MARK: SpeechServiceDelegate
    func speechService(_ service: SpeechService, didUpdatePartial text: String) {
        partialTranscript = text
    }

    func speechService(_ service: SpeechService, didFinishWith text: String?) {
        let final = text ?? partialTranscript ?? ""
        partialTranscript = nil
        let trimmed = final.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let session else { return }
        Task { await session.submit(transcript: trimmed) }
    }

    func speechService(_ service: SpeechService, didFailWith error: Error) {
        NSLog("[PTT] error: %@", String(describing: error))
        availability = .unknownError(String(describing: error))
        devModeOnly = true
        isRecording = false
    }
}

/// Push-to-talk button + dev-mode text input. Lives at the bottom of the
/// screen alongside the existing controls.
struct AgentInputBar: View {
    @ObservedObject var session: AgentSessionViewModel
    @ObservedObject var ptt: PushToTalkController
    @FocusState private var devFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            if ptt.devModeOnly {
                HStack(spacing: 8) {
                    TextField("Type a request…", text: $session.devModeText)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .focused($devFocused)
                        .onSubmit { sendDevText() }
                    Button(action: sendDevText) {
                        Image(systemName: "paperplane.fill")
                            .foregroundColor(.white)
                            .padding(10)
                            .background(Color.blue.opacity(0.85))
                            .clipShape(Circle())
                    }
                    .disabled(session.devModeText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 12)

                if case .unknownError(let msg) = ptt.availability {
                    Text("Speech unavailable: \(msg)")
                        .font(.caption2)
                        .foregroundColor(.yellow)
                }
            }

            HStack(spacing: 12) {
                PTTButton(isRecording: ptt.isRecording, devOnly: ptt.devModeOnly) {
                    ptt.beginPress()
                } onRelease: {
                    ptt.endPress()
                }
            }
        }
    }

    private func sendDevText() {
        let text = session.devModeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        session.devModeText = ""
        devFocused = false
        Task { await session.submit(transcript: text) }
    }
}

private struct PTTButton: View {
    let isRecording: Bool
    let devOnly: Bool
    let onPress: () -> Void
    let onRelease: () -> Void
    @GestureState private var isPressed: Bool = false

    var body: some View {
        let label =
            devOnly ? "Speech off" : (isRecording ? "Listening…" : "Hold to talk")
        let bg: Color =
            devOnly ? Color.gray.opacity(0.6) : (isRecording ? Color.red : Color.blue)

        return HStack(spacing: 6) {
            Image(systemName: devOnly ? "mic.slash.fill" : (isRecording ? "waveform" : "mic.fill"))
            Text(label)
                .font(.system(size: 14, weight: .semibold))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(bg.opacity(isPressed ? 0.7 : 1.0))
        .clipShape(Capsule())
        .gesture(
            LongPressGesture(minimumDuration: 0.05)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .updating($isPressed) { _, state, _ in state = true }
                .onChanged { _ in
                    if !isRecording && !devOnly { onPress() }
                }
                .onEnded { _ in
                    if isRecording { onRelease() }
                }
        )
        .accessibilityLabel(label)
        .accessibilityIdentifier("ptt_button")
    }
}
