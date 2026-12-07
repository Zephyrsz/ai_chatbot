import SwiftUI
import AVFoundation

@main
struct ChatbotApp: App {
    var body: some Scene {
        WindowGroup { CallScreen() }
    }
}

struct CallScreen: View {
    @StateObject private var call = CallModel()
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("relayOverride") private var relay = ""
    @AppStorage("provider") private var provider = Provider.doubao
    @AppStorage("english") private var english = false
    @AppStorage("aec") private var echoCancellation = true
    @AppStorage("greeting") private var greeting = "你好，\n我是豆包\n很高兴为你服务。"
    @AppStorage("doubaoModel") private var doubaoModel = ""
    @AppStorage("doubaoVoice") private var doubaoVoice = ""
    @AppStorage("doubaoPrompt") private var doubaoPrompt = ""
    @AppStorage("qwenVoice") private var qwenVoice = ""
    @AppStorage("lingxVoice") private var lingxVoice = ""
    @AppStorage("qwenPrompt") private var qwenPrompt = ""
    @State private var settings = false
    @State private var clearConfirmation = false
    @State private var replacement = ""
    @State private var showReplacement = false
    @State private var followsTranscript = true

    private let mint = Color(red: 0.31, green: 0.88, blue: 0.75)
    private let blue = Color(red: 0.43, green: 0.66, blue: 1)
    private let ink = Color(red: 0.036, green: 0.052, blue: 0.077)
    private let panel = Color(red: 0.06, green: 0.086, blue: 0.125)
    private let muted = Color(red: 0.65, green: 0.71, blue: 0.77)

    private func t(_ chinese: String, _ englishText: String) -> String { english ? englishText : chinese }
    private var profile: RelayConfig.Profile? { call.config?.providers[provider.rawValue] }
    private var voice: Binding<String> {
        switch provider {
        case .doubao: $doubaoVoice
        case .qwen: $qwenVoice
        case .lingx: $lingxVoice
        }
    }
    private var prompt: Binding<String> { provider == .doubao ? $doubaoPrompt : $qwenPrompt }

    private var status: String {
        if let position = call.queuePosition {
            return t("聆芯排队中 · 第 \(position) 位", "LingX queue · Position \(position)")
        }
        return switch call.phase {
        case .idle: t("待通话", "Ready to call")
        case .connecting: t("连接中", "Connecting")
        case .live: t("通话中", "In call")
        case .closing: t("正在挂断", "Ending call")
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                GeometryReader { viewport in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Picker(t("模型服务", "Provider"), selection: $provider) {
                                ForEach(Provider.allCases) { Text($0.label(english)).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .disabled(call.phase != .idle)

                            voiceStage

                            if let error = call.error {
                                Label(message(error), systemImage: "exclamationmark.circle")
                                    .font(.callout)
                                    .foregroundStyle(.pink)
                                    .textSelection(.enabled)
                            }

                            transcript
                            GeometryReader { geometry in
                                Color.clear.preference(key: TranscriptEnd.self,
                                                       value: geometry.frame(in: .named("transcript")).maxY)
                            }
                            .frame(height: 1)
                            .id("transcript-end")
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                        .frame(maxWidth: 610)
                        .frame(maxWidth: .infinity)
                    }
                    .coordinateSpace(name: "transcript")
                    .onPreferenceChange(TranscriptEnd.self) { end in
                        followsTranscript = end <= viewport.size.height + 110
                    }
                    .onChange(of: call.turns.last.map { $0.id + $0.text }) {
                        if call.phase == .live, followsTranscript {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                reader.scrollTo("transcript-end", anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .background(ink.ignoresSafeArea())
            .navigationTitle(t("全双工语音", "Duplex Voice"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { settings = true } label: {
                        Image(systemName: "gearshape").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(t("会话设置", "Call settings"))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { callControls }
        }
        .preferredColorScheme(.dark)
        .tint(mint)
        .task(id: relay) { await call.refresh(relay) }
        .sheet(isPresented: $settings) { settingsScreen }
        .sheet(isPresented: $showReplacement) { replacementScreen }
        .confirmationDialog(t("清空本次对话记录？", "Clear this conversation?"),
                            isPresented: $clearConfirmation, titleVisibility: .visible) {
            Button(t("清空记录", "Clear history"), role: .destructive) { call.clear() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                call.finish()
            }
        }
    }

    private var voiceStage: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(status).font(.title2.weight(.semibold))
                Spacer()
                if call.phase == .connecting || call.phase == .closing {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(call.phase == .live ? mint : muted)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            Divider()
            channel(t("你的声音", "Your voice"), icon: "mic",
                    detail: call.listening ? t("正在聆听", "Listening") :
                        call.phase == .live ? t("麦克风已开启", "Microphone on") : t("麦克风空闲", "Microphone idle"),
                    color: mint, level: call.micLevel)
            channel(t("助手语音", "Assistant voice"), icon: "speaker.wave.2",
                    detail: call.speaking ? t("正在播放", "Speaking") : t("等待语音", "Waiting for audio"),
                    color: blue, level: call.speaking ? 0.72 : 0)
        }
        .padding(20)
        .background(panel, in: RoundedRectangle(cornerRadius: 16))
    }

    private func channel(_ title: String, icon: String, detail: String, color: Color, level: Double) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(color)
                .frame(width: 25)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(muted)
            }
            Spacer(minLength: 4)
            if !typeSize.isAccessibilitySize {
                Waveform(level: level, color: color, mobileMotion: !reduceMotion)
                    .frame(width: 94, height: 34)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(t("通话历史", "Call history"))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !call.turns.isEmpty {
                    Button { clearConfirmation = true } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(t("清空记录", "Clear history"))
                }
            }
            .frame(minHeight: 48)
            Divider()
            if call.turns.isEmpty {
                Label(t("通话中的语音和转写会显示在这里。", "Audio and transcripts appear here during a call."),
                      systemImage: "text.bubble")
                    .font(.subheadline)
                    .foregroundStyle(muted)
                    .padding(.vertical, 24)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(call.turns) { turn in
                        historyRow(turn)
                    }
                }
                .padding(.vertical, 14)
            }
        }
        .padding(.horizontal, 14)
        .background(panel, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func historyRow(_ turn: Turn) -> some View {
        if turn.role == .note {
            Text(turn.text)
                .font(.footnote)
                .foregroundStyle(muted)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
        } else {
            let fromUser = turn.role == .user
            let color = fromUser ? mint : blue
            VStack(alignment: .leading, spacing: 6) {
                Text(fromUser ? t("我", "Me") : "Chatbot")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(color)
                if !turn.text.isEmpty {
                    Text(turn.text)
                        .font(.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else if turn.pending, fromUser {
                    Text(t("正在转写…", "Transcribing…"))
                        .font(.footnote)
                        .foregroundStyle(muted)
                }
                if !turn.pcm.isEmpty {
                    historyAudio(turn, color: color)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(color.opacity(fromUser ? 0.13 : 0.09),
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: fromUser ? 14 : 5,
                            bottomLeadingRadius: 14,
                            bottomTrailingRadius: 14,
                            topTrailingRadius: fromUser ? 5 : 14
                        ))
            .padding(fromUser ? .leading : .trailing, typeSize.isAccessibilitySize ? 0 : 34)
            .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
            .accessibilityElement(children: .contain)
        }
    }

    private func historyAudio(_ turn: Turn, color: Color) -> some View {
        let playing = call.replayID == turn.id
        let seconds = turn.pcm.count / (turn.role == .user ? 32_000 : 48_000)
        let duration = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return Button { call.replayTurn(turn) } label: {
            HStack(spacing: 8) {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title3)
                Text(duration).font(.subheadline.monospacedDigit())
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(call.phase == .idle ? color : muted)
        .disabled(call.phase != .idle)
        .accessibilityLabel(playing ? t("停止播放", "Stop playback") : t("回听语音", "Replay audio"))
        .accessibilityValue(duration)
    }

    private func message(_ text: String) -> String {
        guard !english else { return text }
        switch text {
        case "Allow microphone access in Settings to start a call.":
            return "请在系统设置中允许麦克风访问，然后重新通话。"
        case "The app could not start microphone capture on the current audio route.":
            return "App 无法通过当前音频路径开始收音。"
        case "The selected provider is missing its local configuration.":
            return "所选语音服务缺少直连配置。请在会话设置中填写 Web 语音服务的代理地址。"
        case "The selected provider is unavailable. Check the relay configuration.":
            return "所选语音服务不可用。请检查代理配置。"
        case "Enter a valid HTTP or HTTPS relay address in Settings.":
            return "请在会话设置中输入有效的 HTTP 或 HTTPS 代理地址。"
        case "The relay did not return its configuration.":
            return "无法读取代理配置。请检查地址和服务状态。"
        case "The voice session timed out. Check the relay and try again.":
            return "会话连接超时。请检查代理后重试。"
        case "The relay must use 16 kHz PCM input and 24 kHz PCM output.":
            return "代理需要使用 16 kHz PCM 输入和 24 kHz PCM 输出。"
        default:
            return text
        }
    }

    private var callControls: some View {
        VStack(spacing: 8) {
            if call.phase == .live, provider == .doubao {
                Button(t("改口", "Replace reply")) { showReplacement = true }
                    .frame(minHeight: 44)
            }
            Button {
                if call.phase == .idle {
                    call.start(address: relay, provider: provider,
                               model: provider == .doubao ? doubaoModel : "",
                               speaker: voice.wrappedValue, instructions: prompt.wrappedValue,
                               greeting: greeting, echoCancellation: echoCancellation)
                } else {
                    call.hangUp()
                }
            } label: {
                Label(call.phase == .idle ? t("开始通话", "Start call") :
                        call.phase == .connecting ? t("取消连接", "Cancel connection") : t("挂断", "End call"),
                      systemImage: call.phase == .idle ? "phone.fill" : "phone.down.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .foregroundStyle(ink)
            .tint(call.phase == .idle ? mint : Color(red: 1, green: 0.57, blue: 0.64))
            .disabled(call.phase == .closing)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: 610)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var settingsScreen: some View {
        NavigationStack {
            Form {
                Section(t("连接", "Connection")) {
                    TextField(t("代理地址", "Relay address"), text: $relay, prompt: Text(t("留空直连", "Blank for direct connection")))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel(t("代理地址", "Relay address"))
                        .disabled(call.phase != .idle)
                    LabeledContent(t("连接方式", "Connection mode"),
                                   value: relay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                       ? t("直连", "Direct") : t("代理", "Relay"))
                    if let profile {
                        LabeledContent(t("上游端点", "Upstream"), value: profile.endpointHost)
                        LabeledContent(t("服务状态", "Provider status"),
                                       value: profile.ready ? t("已配置", "Configured") : t("未配置", "Unavailable"))
                    } else if relay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(t("请检查随 App 打包的语音服务配置，或填写 Web 语音代理地址。", "Check the bundled provider configuration or enter the Web voice relay address."))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(t("请确认代理地址和服务状态。", "Check the relay address and server status."))
                            .foregroundStyle(.secondary)
                    }
                    if !call.sessionID.isEmpty {
                        LabeledContent(t("会话 ID", "Session ID"), value: call.sessionID).textSelection(.enabled)
                    }
                }
                Section(t("语音", "Voice")) {
                    Toggle(t("回声消除", "Echo cancellation"), isOn: $echoCancellation)
                    if provider == .doubao {
                        TextField(t("模型", "Model"), text: $doubaoModel,
                                  prompt: Text(profile?.model ?? t("随服务端设置", "Server default")))
                            .accessibilityLabel(t("模型", "Model"))
                    } else {
                        LabeledContent(t("模型", "Model"), value: profile?.model ?? "—")
                    }
                    TextField(provider == .lingx ? t("音色库编码", "Voice code") : t("音色", "Voice"), text: voice,
                              prompt: Text(profile?.speaker ?? t("随服务端设置", "Server default")))
                        .accessibilityLabel(t("音色", "Voice"))
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(call.phase != .idle)

                if provider != .lingx {
                    Section(t("系统提示词", "System prompt")) {
                        TextField(t("系统提示词", "System prompt"), text: prompt,
                                  prompt: Text(profile?.instructions ?? t("随服务端设置", "Server default")),
                                  axis: .vertical)
                            .lineLimit(3...7)
                    }
                    .disabled(call.phase != .idle)
                }

                if provider == .doubao {
                    Section {
                        TextField(t("开场白", "Greeting"), text: $greeting, axis: .vertical).lineLimit(3...6)
                    } header: {
                        Text(t("开场白", "Greeting"))
                    } footer: {
                        Text(t("每行一句。留空可跳过开场白。", "Enter one line per phrase. Leave blank to skip."))
                    }
                    .disabled(call.phase != .idle)
                }

                Section {
                    Toggle("English", isOn: $english)
                    NavigationLink(t("开发者日志", "Developer log")) { logScreen }
                }
            }
            .navigationTitle(t("会话设置", "Call settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("完成", "Done")) { settings = false }
                }
            }
        }
    }

    private var logScreen: some View {
        List {
            if call.logs.isEmpty { Text(t("暂无会话事件", "No session events yet")).foregroundStyle(.secondary) }
            ForEach(Array(call.logs.enumerated()), id: \.offset) { _, log in
                Text(log).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle(t("开发者日志", "Developer log"))
    }

    private var replacementScreen: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(t("替换回复", "Replacement reply"), text: $replacement, axis: .vertical)
                        .lineLimit(3...7)
                } footer: {
                    Text(t("输入要让助手说出的替换回复。每行一句。", "Enter the reply the assistant should speak, one line per phrase."))
                }
            }
            .navigationTitle(t("改口", "Replace reply"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(t("取消", "Cancel")) { showReplacement = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("发送", "Send")) {
                        call.replace(replacement)
                        showReplacement = false
                    }
                    .disabled(call.phase != .live || replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct Waveform: View {
    let level: Double
    let color: Color
    let mobileMotion: Bool
    private let envelope: [Double] = [0.28, 0.44, 0.65, 0.89, 0.56, 1, 0.78, 0.54, 0.72, 0.43, 0.3]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: level < 0.01 || !mobileMotion)) { timeline in
            HStack(spacing: 4) {
                ForEach(envelope.indices, id: \.self) { index in
                    let position = timeline.date.timeIntervalSinceReferenceDate * 9 + Double(index) * 1.35
                    let motion = mobileMotion ? 0.73 + 0.27 * sin(position) : 1
                    Capsule().fill(color.opacity(level > 0.01 ? 0.95 : 0.48))
                        .frame(width: 4, height: 3 + envelope[index] * (5 + 42 * level * motion))
                }
            }
        }
    }
}


private struct TranscriptEnd: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
