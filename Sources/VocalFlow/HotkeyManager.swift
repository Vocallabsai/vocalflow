import AppKit
import os.log

private let hotkeyLogger = Logger(subsystem: "com.vocalflow.app", category: "hotkey")

class HotkeyManager {
    private var flagsMonitor: Any?
    private var escapeMonitor: Any?
    /// Global monitors never see events while AgentPanda itself is frontmost (its notes, chat, the
    /// setup's practice box): these catch the same keys there.
    private var localFlagsMonitor: Any?
    private var localEscapeMonitor: Any?
    private let appState: AppState
    private var triggerKeyIsDown = false
    /// The latest press. An earlier one may still be finishing (server, AI Polish); only the
    /// latest one sets the recording state back to idle.
    private var activeStream: DictationStream?
    /// When the latest press started, for the timing line logged after each dictation.
    private var pressedAt = Date()

    /// Virtual key code for Esc (layout-independent).
    private static let escapeKeyCode: UInt16 = 53

    init(appState: AppState) {
        self.appState = appState
    }

    /// Safe to call more than once (onboarding and launch can both start it): a second set of
    /// monitors would start and stop every recording twice.
    func startListening() {
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlagsChanged(event)
        }
        // Esc anywhere in the system aborts an in-progress recording without
        // running transcription or pasting anything into the focused app.
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard event.keyCode == Self.escapeKeyCode else { return }
            self?.cancelRecording()
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
        localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            // Only swallow Esc while recording; otherwise it belongs to the window (sheets, fields).
            guard event.keyCode == Self.escapeKeyCode, let self,
                  case .recording = self.appState.recordingState else { return event }
            self.cancelRecording()
            return nil
        }
        hotkeyLogger.info("Listening for \(self.appState.selectedHotkey.displayName, privacy: .public) (accessibility trusted: \(AXIsProcessTrusted()))")
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let hotkey = appState.selectedHotkey
        guard event.keyCode == hotkey.keyCode else { return }

        let isNowPressed = event.modifierFlags.contains(hotkey.modifierFlag)

        if isNowPressed && !triggerKeyIsDown {
            triggerKeyIsDown = true
            startRecording()
        } else if !isNowPressed && triggerKeyIsDown {
            triggerKeyIsDown = false
            stopRecordingAndTranscribe()
        }
    }

    private func startRecording() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            hotkeyLogger.info("Hotkey down (signed in: \(PandaBackend.shared.isSignedIn))")
            // Speech-to-text runs on AgentPanda's server, which needs the account.
            guard PandaBackend.shared.isSignedIn else {
                self.triggerKeyIsDown = false
                self.appState.reportError("Sign in to AgentPanda to dictate.")
                NotificationCenter.default.post(name: PandaBackend.signInNeeded, object: nil)
                return
            }
            self.appState.recordingState = .recording
            self.pressedAt = Date()

            // Connect WebSocket and start capture immediately. DeepgramService
            // queues frames internally until the socket opens, so audio captured
            // during the handshake isn't lost. Previously we delayed capture by
            // 150ms (to let the chime finish before muting), which dropped the
            // start of the user's speech.
            // Buffer from the first word; the socket (through AgentPanda's server) opens as soon as the
            // login token is in hand — instant while it's fresh.
            let deepgram = self.appState.deepgramService
            let stream = deepgram.beginSession()
            self.activeStream = stream
            let model = self.appState.selectedModel
            let language = self.appState.selectedLanguage
            let keyterms = self.appState.focusWordTerms
            let hints = self.appState.languageHints
            Task { @MainActor in
                guard let token = await PandaBackend.shared.token() else {
                    deepgram.cancel(stream)
                    self.appState.reportError("Sign in to AgentPanda to dictate.")
                    return
                }
                deepgram.connect(stream, token: token, model: model, language: language, keyterms: keyterms,
                                 languageHints: hints)
            }
            do {
                try self.appState.audioEngine.startCapture(
                    deviceUID: self.appState.selectedAudioDeviceUID
                ) { buffer, _ in
                    deepgram.sendAudio(buffer, to: stream)
                }
            } catch {
                self.handleCaptureFailure(error, stream: stream)
                return
            }

            // Output-side feedback runs in parallel and doesn't gate capture.
            // The chime is short enough that any pickup by the mic transcribes
            // to nothing meaningful; the mute still waits so the chime isn't
            // cut off mid-play.
            self.playFeedbackSound()
            // Never mute system audio during a meeting — that's the other people on the call.
            guard !self.appState.isMeetingActive else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.appState.audioMuter.mute()
            }
        }
    }

    private func cancelRecording() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Only act while actively recording — ignore Esc during transcription
            // or idle so we don't clobber a paste-in-flight or a normal Esc press.
            guard case .recording = self.appState.recordingState else { return }
            self.appState.audioEngine.stopCapture()
            self.appState.audioMuter.unmute()
            if let stream = self.activeStream { self.appState.deepgramService.cancel(stream) }
            self.activeStream = nil
            // Discard the in-flight press so the imminent hotkey-up doesn't try
            // to "stop" a session we just aborted.
            self.triggerKeyIsDown = false
            self.appState.recordingState = .idle
        }
    }

    private func handleCaptureFailure(_ error: Error, stream: DictationStream) {
        appState.audioMuter.unmute()
        appState.deepgramService.cancel(stream)
        if activeStream === stream { activeStream = nil }
        let message = "Microphone failed: \(error.localizedDescription)"
        appState.recordingState = .error(message)
        appState.reportError(message)
        // Discard the in-flight press so the imminent key-up doesn't try to "stop"
        // a session that never started.
        triggerKeyIsDown = false
        // Auto-clear the error icon after a few seconds.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            if case .error = self.appState.recordingState {
                self.appState.recordingState = .idle
            }
        }
    }

    private func stopRecordingAndTranscribe() {
        Task { @MainActor [weak self] in
            guard let self, let stream = self.activeStream,
                  case .recording = self.appState.recordingState else { return }
            self.appState.recordingState = .transcribing
            let releasedAt = Date()
            let heldSeconds = releasedAt.timeIntervalSince(self.pressedAt)
            self.appState.audioEngine.stopCapture()
            self.appState.audioMuter.unmute()
            // Play chime after unmuting so it goes through
            self.playFeedbackSound()

            // Waits for the server too: if the socket was slow to open, the words still arrive.
            let finalTranscript = await self.appState.deepgramService.closeStream(stream)
            let wordsReadyMs = Int(Date().timeIntervalSince(releasedAt) * 1000)
            // A newer press may be recording by now; only the latest one owns the state.
            let finishState = { [weak self] in
                guard let self, self.activeStream === stream else { return }
                self.activeStream = nil
                self.appState.recordingState = .idle
            }
            guard !finalTranscript.isEmpty else {
                hotkeyLogger.info("Dictation timing: no words (held \(heldSeconds, format: .fixed(precision: 1))s, waited \(wordsReadyMs) ms after key-up)")
                finishState()
                return
            }

            let hasLLMConfig = PandaBackend.shared.isSignedIn

            let options = LLMProcessingOptions(
                codeMix: (self.appState.codeMixEnabled && !self.appState.selectedCodeMix.isEmpty)
                    ? self.appState.selectedCodeMix : nil,
                fixSpelling: self.appState.correctionModeEnabled,
                fixGrammar: self.appState.grammarCorrectionEnabled,
                targetLanguage: (self.appState.targetLanguageEnabled && !self.appState.selectedTargetLanguage.isEmpty)
                    ? self.appState.selectedTargetLanguage : nil,
                customPrompt: self.appState.customSystemPrompt
            )

            var processed: String? = nil
            var polishMs: Int? = nil
            if hasLLMConfig && options.hasAnyStep {
                let polishStart = Date()
                defer { polishMs = Int(Date().timeIntervalSince(polishStart) * 1000) }
                do {
                    processed = try await self.appState.llmService.processText(finalTranscript, options: options)
                } catch let error as APIError {
                    // Fall back to raw transcript so the user doesn't lose their dictation.
                    self.appState.reportError("AI Polish: \(error.userMessage)")
                } catch {
                    self.appState.reportError("AI Polish: \(error.localizedDescription)")
                }
            }

            // Apply the focus-words dictionary deterministically as the final pass — after any LLM
            // processing — so it's the authoritative spelling/expansion override and works even with
            // no LLM configured.
            let llmText = processed ?? finalTranscript
            let typed = FocusWordsDictionary.apply(self.appState.focusWords, to: llmText)
            self.appState.lastTranscript = typed
            self.appState.recordTranscript(raw: finalTranscript, processed: typed == finalTranscript ? nil : typed)
            self.appState.textInjector.inject(text: typed)
            // How long the user waited, for checking latency in the log (no dictated text is logged).
            let pastedMs = Int(Date().timeIntervalSince(releasedAt) * 1000)
            hotkeyLogger.info("Dictation timing: held \(heldSeconds, format: .fixed(precision: 1))s; words ready \(wordsReadyMs) ms after key-up; AI Polish \(polishMs.map { "\($0) ms" } ?? "off", privacy: .public); pasted \(pastedMs) ms after key-up")
            // Watch the focused field: if the user fixes a word's spelling, learn it.
            self.appState.noteInjection(typed)
            finishState()
        }
    }

    private func playFeedbackSound() {
        let name = appState.feedbackSoundName
        guard !name.isEmpty else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    deinit {
        for monitor in [flagsMonitor, escapeMonitor, localFlagsMonitor, localEscapeMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
    }
}
