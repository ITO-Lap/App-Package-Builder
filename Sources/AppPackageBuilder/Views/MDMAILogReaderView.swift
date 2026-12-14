import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum MDMAILogReaderTab: String, CaseIterable, Identifiable {
    case summary = "Executive Summary"
    case issues = "Errors & Warnings"
    case timeline = "Timeline"
    case rootCause = "Root Cause"
    case fixes = "Recommended Fix"
    case raw = "Raw Logs"
    case chat = "AI Chat"
    var id: String { rawValue }
}

private enum MDMAILogReaderTextSize: String, CaseIterable, Identifiable {
    case comfortable = "Comfortable"
    case large = "Large"
    case extraLarge = "Extra Large"

    var id: String { rawValue }

    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .comfortable: .xLarge
        case .large: .xxLarge
        case .extraLarge: .accessibility1
        }
    }
}

struct MDMAILogReaderView: View {
    @State private var documents: [MDMLogDocument] = []
    @State private var pasteText = ""
    @State private var source = MDMLogSource.autoDetect
    @State private var platform = MDMLogPlatform.autoDetect
    @State private var hostname = ""
    @State private var userName = ""
    @State private var applicationName = ""
    @State private var ticketNumber = ""
    @State private var analysis: MDMLogAnalysis?
    @State private var selectedTab = MDMAILogReaderTab.summary
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var isAnalyzing = false
    @State private var progressStage = "Validating files"
    @State private var isCloudWorking = false
    @State private var showCloudPreview = false
    @State private var cloudPreview = ""
    @State private var cloudExplanation: MDMLogAIExplanation?
    @State private var question = ""
    @State private var chat: [(question: String, answer: String)] = []
    @State private var issueSearch = ""
    @State private var severityFilter: MDMLogSeverityFilter = .all
    @State private var completedActions = Set<String>()
    @AppStorage("ai.enabled") private var aiEnabled = false
    @AppStorage("mdmAILogReader.textSize") private var textSizeRaw = MDMAILogReaderTextSize.comfortable.rawValue

    private var modelName: String { AIConfiguration.load().model }
    private var availableAIKey: String? { AIKeyStore().load() }
    private var readerTextSize: MDMAILogReaderTextSize { MDMAILogReaderTextSize(rawValue: textSizeRaw) ?? .comfortable }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    privacyBanner
                    inputPanel
                    if let statusMessage { Label(statusMessage, systemImage: "checkmark.shield.fill").font(.caption).foregroundStyle(.green) }
                    if isAnalyzing { progressPanel }
                    if let analysis { results(analysis) }
                }
                .padding(22)
                .frame(maxWidth: 1200, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(AppBackground())
        .navigationTitle("MDM AI Log Reader")
        .environment(\.dynamicTypeSize, readerTextSize.dynamicTypeSize)
        .alert("Unable to analyze logs", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .sheet(isPresented: $showCloudPreview) { cloudConsentSheet }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("ENDPOINT OPERATIONS  /  TROUBLESHOOTING")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(AppTheme.accent)
                    Text("MDM AI Log Reader")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 8)
                Menu {
                    Picker("Reading size", selection: $textSizeRaw) {
                        ForEach(MDMAILogReaderTextSize.allCases) { size in
                            Text(size.rawValue).tag(size.rawValue)
                        }
                    }
                } label: {
                    Label("Text: \(readerTextSize.rawValue)", systemImage: "textformat.size")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border))
                }
                .menuStyle(.borderlessButton)
                .help("Change text size for this reader")
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Upload endpoint-management logs and get a clear explanation, likely cause, and practical next steps.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Label("LOCAL FIRST", systemImage: "lock.shield")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 21)
        .padding(.bottom, 17)
    }

    private var privacyBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 3) {
                Text("Private by default").font(.subheadline.weight(.semibold))
                Text("Your logs stay on this Mac and are not saved or sent anywhere. Cloud explanation is optional; you’ll review the redacted text before anything is sent.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.green.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(.green.opacity(0.18)))
    }

    private var progressPanel: some View {
        let steps = ["Validating", "Detecting", "Redacting", "Parsing", "Correlating", "Explaining"]
        let activeStep = progressStage.contains("Validating") ? 0
            : progressStage.contains("Detecting") ? 1
            : progressStage.contains("Redacting") ? 2
            : progressStage.contains("Parsing") ? 3
            : progressStage.contains("Correlating") ? 4 : 5
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView().controlSize(.small)
                Text(progressStage).font(.subheadline.weight(.semibold))
                Spacer()
                Text("LOCAL").font(.caption.weight(.bold)).foregroundStyle(.green)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, item in
                        progressStep(index: index, title: item, activeStep: activeStep)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, item in
                        progressStep(index: index, title: item, activeStep: activeStep)
                    }
                }
            }
        }
        .padding(13)
        .glassPanel()
    }

    private func progressStep(index: Int, title: String, activeStep: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: index < activeStep ? "checkmark.circle.fill" : index == activeStep ? "circle.dotted" : "circle")
            Text(title)
        }
        .font(.caption.weight(index == activeStep ? .semibold : .regular))
        .foregroundStyle(index <= activeStep ? AppTheme.accent : .secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(index == activeStep ? AppTheme.accent.opacity(0.1) : AppTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
    }

    private var fileDropTarget: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Choose log files", systemImage: "doc.badge.plus")
                .font(.headline)
                .foregroundStyle(AppTheme.accent)
            Text("LOG, TXT, JSON, XML, or CSV. Extract ZIPs and convert ETL files first.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Browse files…", systemImage: "folder") { chooseFiles() }
                .buttonStyle(.interactive)
        }
        .padding(15)
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
        .background(AppTheme.canvas.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4])).foregroundStyle(AppTheme.border))
        .dropDestination(for: URL.self) { urls, _ in
            Task { await loadFiles(urls) }
            return true
        }
    }

    private var pasteInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paste log text").font(.headline)
            TextEditor(text: $pasteText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 128, maxHeight: 220)
                .scrollContentBackground(.hidden)
                .padding(7)
                .background(AppTheme.canvas.opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(AppTheme.border))
            Text("Paste the few minutes around the failure for the clearest results.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(AppTheme.border))
    }

    private var inputPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("01 / INPUT").font(.caption.weight(.bold)).foregroundStyle(AppTheme.accent)
                    Text("Let’s make sense of your logs").font(.title3.weight(.semibold))
                }
                Spacer()
                Text("10 files · 20 MiB each · 30 MiB total")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Start with a file or paste the lines around the problem. Choose whichever is easier.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    fileDropTarget
                    pasteInput
                }
                VStack(alignment: .leading, spacing: 12) {
                    fileDropTarget
                    pasteInput
                }
            }

            HStack(spacing: 8) {
                Label("Try a safe example", systemImage: "sparkles")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Menu("Choose sample…") {
                    ForEach(MDMLogSample.allCases) { sample in
                        Button(sample.rawValue, systemImage: "doc.text") { loadSample(sample) }
                    }
                }
                .buttonStyle(.interactive)
                Spacer()
                if !documents.isEmpty || !pasteText.isEmpty {
                    Button("Clear", systemImage: "trash") { clearInput() }
                        .buttonStyle(.interactive)
                        .tint(.secondary)
                }
            }

            if !documents.isEmpty {
                VStack(spacing: 0) {
                    ForEach(documents) { document in
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text").foregroundStyle(.secondary)
                            Text(document.name).lineLimit(1).font(.subheadline)
                            Text("· \(document.encoding)").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(document.text.utf8.count / 1024) KiB").font(.caption).foregroundStyle(.secondary)
                            Button(role: .destructive) { documents.removeAll { $0.id == document.id }; analysis = nil } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(document.name)")
                        }
                        .font(.caption)
                        .padding(.vertical, 7)
                        if document.id != documents.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .background(AppTheme.canvas.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("Log source") {
                        Picker("Log source", selection: $source) { ForEach(MDMLogSource.allCases) { Text($0.rawValue).tag($0) } }
                            .labelsHidden().pickerStyle(.menu)
                    }
                    fieldLabel("Device platform") {
                        Picker("Device platform", selection: $platform) { ForEach(MDMLogPlatform.allCases.filter { $0 != .unknown }) { Text($0.rawValue).tag($0) } }
                            .labelsHidden().pickerStyle(.menu)
                    }
                }
            }

            DisclosureGroup("Optional incident context") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        contextField("Device hostname", text: $hostname)
                        contextField("User name", text: $userName)
                    }
                    GridRow {
                        contextField("Application name", text: $applicationName)
                        contextField("Incident / ticket number", text: $ticketNumber)
                    }
                }
                .padding(.top, 8)
                Text("Context stays in this screen and is not included in the cloud prompt.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .font(.caption.weight(.semibold))

            HStack {
                Label("Files are read as text; nothing inside them is run.", systemImage: "checkmark.shield")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button {
                    analyze()
                } label: {
                    Label(isAnalyzing ? "Analyzing…" : "Analyse Logs", systemImage: "sparkles.magnifyingglass")
                }
                .buttonStyle(.primaryGradient)
                .disabled(isAnalyzing || (documents.isEmpty && pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            .padding(.top, 4)
        }
        .padding(17)
        .glassPanel()
    }

    private func fieldLabel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 4)
                .background(AppTheme.canvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func contextField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text).textFieldStyle(.roundedBorder)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func results(_ result: MDMLogAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("02 / FINDINGS").font(.caption.weight(.bold)).foregroundStyle(AppTheme.accent)
                    Text("Analysis results").font(.title3.weight(.semibold))
                    Text("\(result.source) · \(result.platform) · \(result.lineCount) lines · \(result.issues.count) findings")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("Export redacted TXT…", systemImage: "doc.text") { exportText(result) }
                    Button("Export redacted JSON…", systemImage: "curlybraces") { exportJSON(result) }
                    Button("Print / Save as PDF…", systemImage: "printer") { printPDF(result) }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up").font(.caption.weight(.semibold))
                }
                .buttonStyle(.interactive)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], alignment: .leading, spacing: 8) {
                Button { selectedTab = .issues; severityFilter = .all } label: {
                    stat(value: "\(result.issues.count)", label: "All findings")
                }
                .buttonStyle(.plain).help("Show all findings")
                Button { selectedTab = .issues; severityFilter = .high } label: {
                    stat(value: "\(result.issues.filter { $0.severity == .critical || $0.severity == .high }.count)", label: "High / critical")
                }
                .buttonStyle(.plain).help("Filter to high and critical findings")
                Button { selectedTab = .timeline } label: { stat(value: "\(result.timeline.count)", label: "Timeline events") }
                    .buttonStyle(.plain).help("View the event timeline")
                stat(value: "\(result.documents.count)", label: "Log files")
            }
            .padding(.vertical, 2)

            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(MDMAILogReaderTab.allCases) { tab in
                        Button(tab.rawValue) { selectedTab = tab }
                            .font(.caption.weight(selectedTab == tab ? .semibold : .regular))
                            .buttonStyle(.interactivePlain)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(selectedTab == tab ? AppTheme.accent.opacity(0.15) : Color.clear, in: Capsule())
                    }
                }
            }
            .scrollIndicators(.hidden)
            Divider()
            tabContent(result)
                .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
            if let cloudExplanation {
                cloudExplanationCard(cloudExplanation)
            }
        }
        .padding(17)
        .glassPanel()
    }

    private func stat(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.bold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.border))
    }

    @ViewBuilder
    private func tabContent(_ result: MDMLogAnalysis) -> some View {
        switch selectedTab {
        case .summary:
            VStack(alignment: .leading, spacing: 12) {
                SectionCard(title: "Plain-English summary") {
                    Text(result.issues.isEmpty ? "No matching errors or warnings were extracted. This does not prove that the operation succeeded." : summary(result))
                        .font(.callout)
                    Text("Local pattern-based assessment. Causes are not confirmed unless the log evidence proves them.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !result.issues.isEmpty {
                        Button("Copy ticket update", systemImage: "doc.on.doc") { copyTicketUpdate(result) }
                            .buttonStyle(.interactive)
                    }
                }
                issueCards(Array(result.issues.prefix(3)))
                cloudAction
            }
        case .issues:
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Search message, code, source, or app…", text: $issueSearch)
                        .textFieldStyle(.roundedBorder)
                    Picker("Severity", selection: $severityFilter) {
                        ForEach(MDMLogSeverityFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .frame(width: 150)
                }
                let query = issueSearch.trimmingCharacters(in: .whitespacesAndNewlines)
                let filtered = result.issues.filter { issue in
                    severityFilter.includes(issue.severity) && (query.isEmpty || "\(issue.rawMessage) \(issue.errorCode ?? "") \(issue.source) \(issue.application) \(issue.category.rawValue)".localizedCaseInsensitiveContains(query))
                }
                Text("Showing \(filtered.count) of \(result.issues.count) findings")
                    .font(.caption).foregroundStyle(.secondary)
                issueCards(filtered)
            }
        case .timeline:
            if result.timeline.isEmpty { emptyResult("No timestamped or actionable events were extracted.") }
            else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(result.timeline) { event in
                        HStack(alignment: .top, spacing: 12) {
                            Text(event.timestamp ?? "Time unavailable")
                                .font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 190, alignment: .leading)
                            Circle().fill(AppTheme.accent).frame(width: 7, height: 7).padding(.top, 4)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Line \(event.lineNumber) · \(event.source)").font(.caption.weight(.semibold))
                                Text(event.message).font(.caption).textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(9).background(AppTheme.canvas.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        case .rootCause:
            if result.issues.isEmpty { emptyResult("No likely root cause identified from these logs.") }
            else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(result.issues) { issue in
                        SectionCard(title: "\(issue.category.rawValue) · \(issue.errorCode ?? "No error code")") {
                            Text(issue.probableCause).font(.callout)
                            Label("Likely area: \(issue.likelySide) · Confidence: \(issue.confidence)", systemImage: "questionmark.circle")
                                .font(.caption).foregroundStyle(.secondary)
                            evidence(issue)
                        }
                    }
                    cloudAction
                }
            }
        case .fixes:
            if result.issues.isEmpty { emptyResult("No troubleshooting actions suggested.") }
            else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(result.issues) { issue in
                        SectionCard(title: issue.category.rawValue) {
                            ForEach(Array(issue.suggestedActions.enumerated()), id: \.offset) { index, action in
                                let actionID = "\(issue.id):\(index)"
                                Button {
                                    if completedActions.contains(actionID) { completedActions.remove(actionID) }
                                    else { completedActions.insert(actionID) }
                                } label: {
                                    Label("\(index + 1). \(action)", systemImage: completedActions.contains(actionID) ? "checkmark.circle.fill" : "circle")
                                        .font(.callout)
                                        .foregroundStyle(completedActions.contains(actionID) ? .secondary : .primary)
                                        .strikethrough(completedActions.contains(actionID))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                            Text("General troubleshooting guidance, not proof of cause.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    cloudAction
                }
            }
        case .raw:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(result.documents) { document in
                    DisclosureGroup("\(document.name) · \(document.encoding)") {
                        ScrollView([.horizontal, .vertical]) {
                            Text(document.text.components(separatedBy: .newlines).enumerated().map { "\($0.offset + 1)  \($0.element)" }.joined(separator: "\n"))
                                .font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 420)
                    }
                    .padding(10).background(AppTheme.canvas.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                }
            }
        case .chat:
            VStack(alignment: .leading, spacing: 10) {
                Label("Local evidence assistant. Answers use extracted findings only; conclusions not proven by logs are labeled assumptions.", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
                cloudAction
                ScrollView(.horizontal) {
                    HStack {
                        suggestedQuestion("Why did this fail?", analysis: result)
                        suggestedQuestion("Explain simply", analysis: result)
                        suggestedQuestion("Could packaging be the cause?", analysis: result)
                        suggestedQuestion("Make a ticket update", analysis: result)
                        suggestedQuestion("Show critical only", analysis: result)
                    }
                }
                .scrollIndicators(.hidden)
                ForEach(Array(chat.enumerated()), id: \.offset) { _, item in
                    SectionCard(title: "You · \(item.question)") { Text(item.answer).font(.callout).textSelection(.enabled) }
                }
                HStack {
                    TextField("Ask about the log evidence…", text: $question)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { ask(question, analysis: result) }
                    Button("Ask") { ask(question, analysis: result) }
                        .buttonStyle(.interactiveProminent)
                        .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private var cloudAction: some View {
        if aiEnabled && availableAIKey != nil {
            HStack {
                Label("Cloud AI sends redacted log evidence to Anthropic.", systemImage: "cloud")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Review redacted prompt…", systemImage: "eye") { prepareCloudPreview() }
                    .buttonStyle(.interactive)
                    .disabled(isCloudWorking)
            }
            .padding(11).background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var cloudConsentSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Optional cloud AI analysis", systemImage: "cloud.fill")
                .font(.title3.weight(.semibold))
            Text("Review this redacted prompt before sending it to Anthropic. The raw log files and optional incident fields are not sent. Do not continue if the remaining text is sensitive.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(cloudPreview).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 7))
            }
            .frame(minHeight: 200, maxHeight: 360)
            HStack {
                Button("Cancel", role: .cancel) { showCloudPreview = false }
                    .buttonStyle(.interactive)
                Spacer()
                Button(isCloudWorking ? "Sending…" : "Send redacted logs to Anthropic") { Task { await sendCloudAnalysis() } }
                    .buttonStyle(.primaryGradient).disabled(isCloudWorking)
            }
        }
        .padding(22)
        .frame(minWidth: 580, minHeight: 460)
    }

    private func issueCards(_ issues: [MDMLogIssue]) -> some View {
        Group {
            if issues.isEmpty { emptyResult("No matching errors or warnings were extracted.") }
            else {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(issues) { issue in
                        SectionCard(title: "\(issue.severity.rawValue) · \(issue.category.rawValue)") {
                            HStack {
                                Text(issue.source).font(.caption.weight(.semibold))
                                if let timestamp = issue.timestamp { Text(timestamp).font(.caption.monospaced()).foregroundStyle(.secondary) }
                                Spacer()
                                if let code = issue.errorCode { Text(code).font(.caption.monospaced()).padding(4).background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 4)) }
                            }
                            Text(issue.simplifiedExplanation).font(.callout)
                            Text(issue.rawMessage).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            Text("App: \(applicationName.isEmpty ? issue.application : applicationName) · Device: \(hostname.isEmpty ? issue.device : hostname)")
                                .font(.caption).foregroundStyle(.secondary)
                            evidence(issue)
                        }
                    }
                }
            }
        }
    }

    private func evidence(_ issue: MDMLogIssue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Evidence").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(issue.evidenceLines, id: \.lineNumber) { line in
                Text("Line \(line.lineNumber): \(line.text)")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    .background(AppTheme.canvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(.top, 3)
    }

    private func emptyResult(_ message: String) -> some View {
        ContentUnavailableView("No findings", systemImage: "doc.text.magnifyingglass", description: Text(message))
            .frame(maxWidth: .infinity, minHeight: 140)
    }

    private func cloudExplanationCard(_ explanation: MDMLogAIExplanation) -> some View {
        SectionCard(title: "Optional cloud AI explanation · \(explanation.confidence) confidence") {
            Text(explanation.summary).font(.callout)
            Text("Likely root cause: \(explanation.rootCause)").font(.caption)
            if !explanation.recommendedActions.isEmpty {
                Text("Recommended checks").font(.caption.weight(.semibold))
                ForEach(Array(explanation.recommendedActions.enumerated()), id: \.offset) { index, action in
                    Text("\(index + 1). \(action)").font(.caption)
                }
            }
            Text("Evidence lines: \(explanation.evidenceLineNumbers.map(String.init).joined(separator: ", "))")
                .font(.caption.monospaced()).foregroundStyle(.secondary)
            if !explanation.assumptions.isEmpty {
                Text("Assumptions").font(.caption.weight(.semibold))
                ForEach(explanation.assumptions, id: \.self) { Text("• \($0)").font(.caption) }
            }
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["log", "txt", "json", "xml", "csv", "zip", "etl"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }
        Task { await loadFiles(panel.urls) }
    }

    private func loadFiles(_ urls: [URL]) async {
        do {
            guard documents.count + urls.count <= MDMLogAnalysisService.maximumFiles else { throw MDMLogAnalysisError.tooManyFiles }
            var loaded = documents
            var byteCount = loaded.reduce(0) { $0 + $1.text.utf8.count }
            for url in urls {
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.fileSizeKey])
                let size = values.fileSize ?? 0
                try MDMLogAnalysisService.validateFile(name: url.lastPathComponent, byteCount: size)
                byteCount += size
                guard byteCount <= MDMLogAnalysisService.maximumTotalBytes else { throw MDMLogAnalysisError.totalTooLarge }
                let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                try MDMLogAnalysisService.validateFile(name: url.lastPathComponent, byteCount: data.count)
                let decoded = try MDMLogAnalysisService.decode(data: data, name: url.lastPathComponent)
                loaded.append(MDMLogDocument(name: url.lastPathComponent, text: decoded.text, encoding: decoded.encoding))
            }
            documents = loaded
            analysis = nil
            cloudExplanation = nil
            statusMessage = "Loaded \(urls.count) file(s). Files remain in memory only for this screen."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func analyze() {
        isAnalyzing = true
        progressStage = "Validating files"
        errorMessage = nil
        statusMessage = nil
        cloudExplanation = nil
        chat = []
        completedActions = []
        var input = documents
        let selectedSource = source
        let selectedPlatform = platform
        let trimmed = pasteText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { input.append(MDMLogDocument(name: "Pasted log", text: trimmed, encoding: "Unicode")) }
        Task { @MainActor in
            do {
                await Task.yield()
                progressStage = "Detecting source and platform"
                await Task.yield()
                progressStage = "Redacting sensitive data"
                await Task.yield()
                progressStage = "Parsing logs"
                await Task.yield()
                progressStage = "Correlating events"
                let result = try await Task.detached(priority: .userInitiated) {
                    try MDMLogAnalysisService.analyze(documents: input, source: selectedSource, platform: selectedPlatform)
                }.value
                progressStage = "Generating explanation"
                analysis = result
                selectedTab = .summary
                statusMessage = "Analysis completed locally. No logs were sent to a cloud service."
            } catch {
                errorMessage = error.localizedDescription
            }
            isAnalyzing = false
        }
    }

    private func summary(_ result: MDMLogAnalysis) -> String {
        guard let issue = result.issues.first else { return "No important issue was extracted." }
        return "\(result.source) logs show \(issue.category.rawValue.lowercased()) evidence\(issue.errorCode.map { " (\($0))" } ?? ""). \(issue.simplifiedExplanation) The likely area is \(issue.likelySide.lowercased()); this pattern-based assessment does not prove the cause."
    }

    private func ask(_ prompt: String, analysis: MDMLogAnalysis) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lower = trimmed.lowercased()
        let answer: String
        if lower.contains("critical") {
            let critical = analysis.issues.filter { $0.severity == .critical }
            answer = critical.isEmpty ? "No Critical-severity lines were extracted. Unrecognized or lower-severity issues may still exist." : critical.map { "Line \($0.evidenceLines.first?.lineNumber ?? 0): \($0.simplifiedExplanation)" }.joined(separator: "\n")
        } else if lower.contains("ticket") || lower.contains("ticket update") {
            answer = "Ticket update: \(summary(analysis))\n\nEvidence: \(analysis.issues.first?.rawMessage ?? "No matching failure line was found.")\n\nAssumption: the provided logs cover the relevant time window; cause is not confirmed."
        } else if lower.contains("simply") || lower.contains("non-technical") || lower.contains("plain") {
            answer = analysis.issues.first.map { "In simple terms: \($0.simplifiedExplanation) We can’t confirm the exact cause from these lines alone." } ?? "I didn’t find a clear error in the provided lines. That doesn’t necessarily mean everything succeeded."
        } else if let issue = analysis.issues.first {
            answer = "\(issue.simplifiedExplanation) Likely cause: \(issue.probableCause) Evidence: line \(issue.evidenceLines.first?.lineNumber ?? 0): \(issue.rawMessage) Confidence: \(issue.confidence). Assumption: this is the relevant failure event; logs alone may not confirm the cause."
        } else {
            answer = "I could not find a matching error in the supplied logs. That does not prove success. Assumption: the provided files include the failing operation."
        }
        chat.append((trimmed, answer))
        question = ""
    }

    private func loadSample(_ sample: MDMLogSample) {
        documents = [sample.document]
        pasteText = ""
        source = sample.source
        platform = sample.platform
        analysis = nil
        cloudExplanation = nil
        chat = []
        issueSearch = ""
        severityFilter = .all
        completedActions = []
        statusMessage = "Loaded a sanitized \(sample.rawValue) example. Nothing real is included."
    }

    private func clearInput() {
        documents = []
        pasteText = ""
        analysis = nil
        cloudExplanation = nil
        chat = []
        issueSearch = ""
        severityFilter = .all
        completedActions = []
        statusMessage = nil
        errorMessage = nil
    }

    private func copyTicketUpdate(_ analysis: MDMLogAnalysis) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textReport(analysis), forType: .string)
        statusMessage = "A redacted ticket update was copied to the clipboard."
    }

    private func suggestedQuestion(_ prompt: String, analysis: MDMLogAnalysis) -> some View {
        Button(prompt) { ask(prompt, analysis: analysis) }
            .buttonStyle(.interactive)
            .font(.caption)
    }

    private func prepareCloudPreview() {
        guard let analysis else { return }
        guard aiEnabled, availableAIKey != nil else {
            errorMessage = "Enable AI and save an API key in Managed Settings → AI Assistant before using cloud explanation."
            return
        }
        cloudPreview = MDMLogAnalysisService.aiPrompt(for: analysis).user.text
        showCloudPreview = true
    }

    @MainActor
    private func sendCloudAnalysis() async {
        guard let analysis, let key = availableAIKey else { return }
        isCloudWorking = true
        do {
            let prompt = MDMLogAnalysisService.aiPrompt(for: analysis)
            let client = AnthropicClient(apiKey: key, model: modelName)
            let response = try await client.complete(system: prompt.system, user: prompt.user.text, maxTokens: 1200)
            let allowed = Set(analysis.issues.flatMap { $0.evidenceLines.map(\.lineNumber) })
            guard let validated = MDMLogAnalysisService.validateAIResponse(response.text, allowedLineNumbers: allowed) else {
                throw MDMLogAnalysisError.invalidAIResponse
            }
            cloudExplanation = validated
            AIAuditLog().record(AIAuditEvent(
                timestamp: Date(), kind: .request, feature: "mdm-log-analysis",
                appBundleIdentifier: nil, model: response.model,
                detail: "User confirmed redacted log analysis (\(prompt.user.total) redactions)",
                promptSHA256: AIHash.sha256(prompt.system + "\n" + prompt.user.text), redactionCount: prompt.user.total
            ))
            statusMessage = "Cloud explanation received and checked against evidence line numbers."
            showCloudPreview = false
        } catch {
            errorMessage = error.localizedDescription
        }
        isCloudWorking = false
    }

    private func exportText(_ analysis: MDMLogAnalysis) {
        let report = textReport(analysis)
        save(report.data(using: .utf8) ?? Data(), name: "mdm-log-analysis.txt", type: .plainText)
    }

    private func exportJSON(_ analysis: MDMLogAnalysis) {
        let redactedIssues = analysis.issues.map { issue in
            MDMLogIssue(id: issue.id, severity: issue.severity, source: issue.source, device: MDMLogAnalysisService.redacted(issue.device).text, application: MDMLogAnalysisService.redacted(issue.application).text, timestamp: issue.timestamp,
                        errorCode: issue.errorCode, category: issue.category, rawMessage: MDMLogAnalysisService.redacted(issue.rawMessage).text,
                        simplifiedExplanation: issue.simplifiedExplanation, probableCause: issue.probableCause, confidence: issue.confidence,
                        likelySide: issue.likelySide, suggestedActions: issue.suggestedActions,
                        evidenceLines: issue.evidenceLines.map { MDMLogEvidence(lineNumber: $0.lineNumber, text: MDMLogAnalysisService.redacted($0.text).text) })
        }
        let redactedTimeline = analysis.timeline.map { event in
            MDMLogTimelineEvent(id: event.id, timestamp: event.timestamp, source: event.source, lineNumber: event.lineNumber, message: MDMLogAnalysisService.redacted(event.message).text)
        }
        let export = MDMLogAnalysis(source: analysis.source, platform: analysis.platform, lineCount: analysis.lineCount, issues: redactedIssues, timeline: redactedTimeline, documents: [])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(export) else { errorMessage = "Could not encode the analysis report."; return }
        save(data, name: "mdm-log-analysis.json", type: .json)
    }

    private func save(_ data: Data, name: String, type: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            statusMessage = "Exported redacted report to \(url.lastPathComponent)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func printPDF(_ analysis: MDMLogAnalysis) {
        let printView = NSHostingView(rootView: MDMLogPrintReport(analysis: analysis))
        printView.frame = NSRect(x: 0, y: 0, width: 720, height: max(900, CGFloat(analysis.issues.count * 250 + 280)))
        let operation = NSPrintOperation(view: printView)
        operation.jobTitle = "MDM AI Log Reader Analysis"
        operation.printInfo = NSPrintInfo.shared
        operation.run()
    }

    private func textReport(_ analysis: MDMLogAnalysis) -> String {
        var lines = ["MDM AI Log Reader", "Source: \(analysis.source)", "Platform: \(analysis.platform)", "Lines: \(analysis.lineCount)", "Findings: \(analysis.issues.count)"]
        if !ticketNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Ticket: \(MDMLogAnalysisService.redacted(ticketNumber).text)")
        }
        lines += ["", "Summary", summary(analysis), "", "Findings"]
        for issue in analysis.issues {
            lines += ["\(issue.severity.rawValue) | \(issue.source) | \(issue.errorCode ?? issue.category.rawValue)",
                      MDMLogAnalysisService.redacted(issue.rawMessage).text,
                      issue.simplifiedExplanation, "Likely cause: \(issue.probableCause)",
                      "Confidence: \(issue.confidence) · Likely area: \(issue.likelySide)",
                      "Evidence line \(issue.evidenceLines.first?.lineNumber ?? 0): \(issue.evidenceLines.first.map { MDMLogAnalysisService.redacted($0.text).text } ?? "")",
                      "Actions: \(issue.suggestedActions.joined(separator: "; "))", ""]
        }
        lines.append("Local pattern-based analysis. Root causes are not confirmed.")
        return lines.joined(separator: "\n")
    }
}

private struct MDMLogPrintReport: View {
    let analysis: MDMLogAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MDM AI Log Reader").font(.largeTitle.bold())
            Text("\(analysis.source) · \(analysis.platform) · \(analysis.issues.count) findings")
            ForEach(analysis.issues) { issue in
                Divider()
                Text("\(issue.severity.rawValue) · \(issue.errorCode ?? issue.category.rawValue)").font(.headline)
                Text(issue.simplifiedExplanation)
                Text("Likely cause: \(issue.probableCause)")
                Text("Evidence: line \(issue.evidenceLines.first?.lineNumber ?? 0): \(MDMLogAnalysisService.redacted(issue.rawMessage).text)").font(.caption)
            }
            Text("Local pattern-based analysis. Root causes are not confirmed.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(30)
        .frame(width: 720, alignment: .topLeading)
    }
}