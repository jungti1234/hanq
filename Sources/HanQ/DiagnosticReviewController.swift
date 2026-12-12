import AppKit
import UniformTypeIdentifiers

private final class DiagnosticReviewBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill(); dirtyRect.fill()
        super.draw(dirtyRect)
    }
}

private final class DiagnosticReviewHeaderCell: NSTableHeaderCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame.insetBy(dx: 10, dy: 0), in: controlView)
    }
}

private final class DiagnosticReviewScrollView: NSScrollView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.masksToBounds = true
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
}

private enum DiagnosticPreviewRow {
    case document(DiagnosticReviewFile)
    case shared([String])

    static func rows(for files: [DiagnosticReviewFile]) -> [Self] {
        let visible = files.filter { !$0.archiveOnly }
        let dependencies = visible.filter(\.sharedDependency).map(\.path)
        var rows = [Self]()
        var addedGroup = false
        for file in visible {
            if file.sharedDependency {
                if !addedGroup {
                    rows.append(.shared(dependencies))
                    addedGroup = true
                }
            } else {
                rows.append(.document(file))
            }
        }
        return rows
    }

    var title: String {
        switch self {
        case .document(let file): return file.title
        case .shared(let paths): return "함께 첨부되는 자료 \(paths.count)개"
        }
    }

    func content(showNames: Bool) -> (text: String, document: DiagnosticReviewDocument?) {
        switch self {
        case .document(let file):
            return (file.readableText, file.previewDocument)
        case .shared(let paths):
            let reason = DiagnosticReviewField(label: "내용", value: "선택한 기록을 복원하는 데 필요한 공통 자료입니다. 다른 사건과 공유하는 관측과 공통 정보가 포함되며 ZIP에 함께 저장됩니다.")
            var sections = [DiagnosticReviewSection(title: "첨부 이유", fields: [reason])]
            if showNames {
                sections.append(.init(title: "파일 목록", fields: [.init(label: "파일", value: paths.joined(separator: "\n"))]))
            }
            let document = DiagnosticReviewDocument(title, sections)
            return (document.readableText, document)
        }
    }
}

/// A standalone review window. It never creates input hooks or changes the
/// diagnostic collection preference, and works while collection is OFF.
final class DiagnosticReviewController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let worker = DispatchQueue(label: "hanq.diagnostics.review", qos: .utility)
    private let environment: DiagnosticReviewEnvironment
    private var snapshot: DiagnosticReviewSnapshot?
    var hasRecords: Bool { snapshot?.hasRecords == true }
    private var selected = Set<String>()
    private var archive: DiagnosticReviewArchive?
    private var generation = 0
    private var loadRequest: DiagnosticSnapshotRequest?
    private var selectionRequest: DiagnosticSnapshotRequest?

    private func cancelPreparation() {
        loadRequest?.cancel()
        loadRequest = nil
        selectionRequest?.cancel()
        selectionRequest = nil
        generation += 1
    }
    private var closed = false
    private var saving = false
    private var savedURL: URL?
    var onClose: (() -> Void)?
    var onFeedback: (() -> Void)?

    private let recordTable = NSTableView()
    private let fileTable = NSTableView()
    private let textView = NSTextView()
    private let countLabel = NSTextField(labelWithString: "기록을 불러오는 중…")
    private let selectionLabel = NSTextField(labelWithString: "선택한 기록 0/5건")
    private let statusLabel = NSTextField(labelWithString: "저장 중인 후속 기록을 기다리고 있습니다.")
    private let previewTitle = NSTextField(labelWithString: "미리보기")
    private let filenamesButton = NSButton(title: "파일 목록 보기", target: nil, action: nil)
    private let saveButton = NSButton(title: "내보내기…", target: nil, action: nil)
    private let finderButton = NSButton(title: "Finder에서 보기", target: nil, action: nil)
    private let feedbackButton = NSButton(title: UserFacingText.feedbackAction, target: nil, action: nil)
    private let cancelButton = NSButton(title: "취소", target: nil, action: nil)

    private var watchingPending = false
    private var loadedPendingState: DiagnosticQuitState?
    private func watchPending(_ trace: InputIncidentTrace) {
        guard pendingOnly, !closed, !watchingPending else { return }
        watchingPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak trace] in
            guard let self, let trace, !self.closed else { return }
            trace.readQuitState { state in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.closed else { return }
                    self.watchingPending = false
                    if let previous = self.loadedPendingState, previous != state, !self.saving {
                        self.loadedPendingState = nil
                        self.archive = nil
                        self.saveButton.isEnabled = false
                        self.clearPreview()
                        self.fileTable.reloadData()
                        self.statusLabel.stringValue = "현재 저장 대기 기록을 다시 확인하고 있습니다."
                        self.load(from: trace)
                    } else { self.watchPending(trace) }
                }
            }
        }
    }
    private var visibleIncidents: [DiagnosticReviewIncident] = []
    private var previewRows: [DiagnosticPreviewRow] = []
    private let pendingOnly: Bool
    init(environment: DiagnosticReviewEnvironment, pendingOnly: Bool = false) {
        self.pendingOnly = pendingOnly
        self.environment = environment
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 850),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = pendingOnly ? "한Q - 대기 기록 내보내기" : "한Q - 진단 기록 내보내기"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 740)
        window.contentView = DiagnosticReviewBackground(frame: window.contentView!.bounds)
        super.init(window: window)
        window.delegate = self
        buildView()
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func load(from trace: InputIncidentTrace) {
        guard !closed, !saving else { return }
        cancelPreparation()
        snapshot = nil
        archive = nil
        selected.removeAll()
        visibleIncidents.removeAll()
        clearPreview()
        recordTable.reloadData()
        fileTable.reloadData()
        saveButton.isEnabled = false
        finderButton.isHidden = true
        savedURL = nil
        countLabel.stringValue = "기록을 불러오는 중…"
        statusLabel.stringValue = "저장 중인 후속 기록을 기다리고 있습니다."
        let request = generation
        let operation=DiagnosticSnapshotRequest { [weak self] phase,completed,total in
            DispatchQueue.main.async {
                guard let self, !self.closed, self.generation == request, self.loadRequest != nil else { return }
                switch phase {
                case .waiting:self.statusLabel.stringValue="저장 중인 후속 기록 \(completed)건을 기다리고 있습니다…"
                case .copying:self.statusLabel.stringValue="기록 사본을 준비하고 있습니다… \(completed)/\(total)개"
                case .listing:self.statusLabel.stringValue="기록 목록을 읽고 있습니다… \(completed)/\(total)개"
                }
            }
        }
        loadRequest = operation
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HanQ-Review-" + UUID().uuidString)
        Self.loadSnapshot(from: trace, directory: directory, request: operation) { [weak self] result in
            guard let self, !self.closed, self.generation == request else { return }
            self.loadRequest = nil
            self.installLoadResult(result)
            if self.pendingOnly, case .success(let snapshot) = result {
                self.loadedPendingState = snapshot.pendingState
                self.watchPending(trace)
            }
        }
    }

    /// Share the writer's immutable snapshot with the interruption report route.
    /// Pending post-captures finish before this decides whether logs exist.
    static func loadSnapshot(from trace: InputIncidentTrace,
                             directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("HanQ-Review-" + UUID().uuidString),
                             request: DiagnosticSnapshotRequest = DiagnosticSnapshotRequest(),
                             completion: @escaping (Result<DiagnosticReviewSnapshot, Error>) -> Void) {
        trace.prepareExport(to: directory, reviewMetadata: true, request: request) { result in
            worker.async {
                let loaded = result.flatMap { _ in
                    Result<DiagnosticReviewSnapshot, Error> {
                        do {
                            return try DiagnosticReviewSnapshot(directory: directory, request: request)
                        } catch {
                            // Only a successful export transferred this temporary directory to us.
                            try? FileManager.default.removeItem(at: directory)
                            throw error
                        }
                    }
                }
                DispatchQueue.main.async { completion(loaded) }
            }
        }
    }
    func installLoadResult(_ result: Result<DiagnosticReviewSnapshot, Error>) {
        guard !closed else { return }
        switch result {
        case .success(let snapshot): install(snapshot)
        case .failure(let error):
            if (error as? DiagnosticLogExport.Failure) == .noLogs {
                countLabel.stringValue = pendingOnly ? "내보낼 대기 기록이 없습니다." : "보관 중인 기록이 없습니다."
                statusLabel.stringValue = "진단 기록 없이도 피드백을 남길 수 있습니다."
                return
            }
            countLabel.stringValue = "기록을 불러오지 못했습니다."
            statusLabel.stringValue = (error as? DiagnosticLogExport.Failure)?.localizedDescription ?? "기록을 안전하게 읽을 수 없습니다. 원본은 유지됩니다. 창을 닫고 다시 시도해 주세요."
        }
    }
    /// Also used by an isolated UI fixture; no app singleton is needed.
    func install(_ snapshot: DiagnosticReviewSnapshot) {
        guard !closed else { return }
        self.snapshot = snapshot
        selected.removeAll()
        if pendingOnly {
            selected = snapshot.pendingIncidentIDs
            visibleIncidents = snapshot.pendingIncidents
        } else {
            visibleIncidents = snapshot.incidents
            if let first = visibleIncidents.first { selected = [first.id] }
        }
        if pendingOnly {
            countLabel.stringValue = "저장 대기 중인 상세 기록 \(selected.count)건 · 오류·사건 기록 \(snapshot.pendingJournalCount)개"
        } else {
            countLabel.stringValue = "전체 \(snapshot.incidents.count)건 · 최신순" + (snapshot.critical == nil ? "" : " · 최소 사건 기록 포함")
        }
        prepareSelection()
        if !visibleIncidents.isEmpty { recordTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    private func label(_ title: String, size: CGFloat = 13, bold: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: title)
        field.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        field.lineBreakMode = .byTruncatingTail
        return field
    }
    private func horizontal(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = .horizontal; stack.spacing = 12; stack.alignment = .centerY
        return stack
    }
    private func spacer() -> NSView {
        let view = NSView(); view.setContentHuggingPriority(.defaultLow, for: .horizontal); return view
    }
    private func scrollView(document: NSView) -> NSScrollView {
        let scroll = DiagnosticReviewScrollView()
        scroll.wantsLayer = true; scroll.borderType = .noBorder
        scroll.documentView = document; scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        return scroll
    }
    private func cell(_ view: NSView, centered: Bool = false) -> NSView {
        let cell = NSTableCellView()
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        if let field = view as? NSTextField {
            cell.textField = field
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        view.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        if centered {
            view.centerXAnchor.constraint(equalTo: cell.centerXAnchor).isActive = true
        } else {
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
                view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10)])
        }
        return cell
    }
    private func configure(_ table: NSTableView, columns: [(String, String, CGFloat)]) -> NSScrollView {
        table.delegate = self; table.dataSource = self; table.headerView = NSTableHeaderView()
        table.rowHeight = 40; table.intercellSpacing = NSSize(width: 0, height: 1)
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.headerCell = DiagnosticReviewHeaderCell(textCell: title)
            column.width = width; column.minWidth = width
            column.resizingMask = id == "title" || id == "file" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            table.addTableColumn(column)
        }
        return scrollView(document: table)
    }
    private func buildView() {
        guard let content = window?.contentView else { return }
        let root = NSStackView(); root.orientation = .vertical; root.alignment = .leading; root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 28)])
        let logo = NSImageView()
        logo.imageScaling = .scaleProportionallyUpOrDown
        if let url = Bundle.main.url(forResource: "HanQ-Logo", withExtension: "png") { logo.image = NSImage(contentsOf: url) }
        logo.setAccessibilityLabel("한Q 로고")
        let title = label("진단 기록 내보내기", size: 19); title.font = .systemFont(ofSize: 19, weight: .semibold)
        let subtitle = label("내보낼 기록을 선택하고 내용을 확인하세요.", size: 12)
        subtitle.textColor = .secondaryLabelColor
        let headingText = NSStackView(views: [title, subtitle])
        headingText.orientation = .vertical; headingText.alignment = .leading; headingText.spacing = 8
        let intro = horizontal([logo, headingText]); intro.spacing = 14
        logo.widthAnchor.constraint(equalToConstant: 56).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 48).isActive = true
        root.addArrangedSubview(intro); root.setCustomSpacing(20, after: intro)
        countLabel.font = .systemFont(ofSize: 12); countLabel.textColor = .secondaryLabelColor
        countLabel.toolTip = "검토창을 연 시점의 사본입니다. 새 기록은 창을 닫고 다시 열어 확인하세요."
        selectionLabel.font = .systemFont(ofSize: 12)
        selectionLabel.toolTip = "최대 5건까지 선택할 수 있습니다. 같은 사건의 전후 기록은 1건으로 계산합니다."
        let heading = horizontal([label("보관 중인 최근 기록", size: 16, bold: true), spacer(), selectionLabel, countLabel])
        root.addArrangedSubview(heading)
        let records = configure(recordTable, columns: [("check", "", 34), ("date", "저장 시각", 165), ("title", "기록 내용", 515), ("kind", "구분", 70)])
        records.heightAnchor.constraint(equalToConstant: 232).isActive = true
        root.addArrangedSubview(records)
        root.addArrangedSubview(label("미리보기", size: 16, bold: true))

        let filesScroll = configure(fileTable, columns: [("file", "포함 파일", 220)])
        fileTable.headerView = nil
        let left = NSStackView(); left.orientation = .vertical; left.alignment = .leading; left.spacing = 8
        left.addArrangedSubview(label("포함 파일", bold: true))
        left.addArrangedSubview(filesScroll)
        filesScroll.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
        left.widthAnchor.constraint(equalToConstant: 250).isActive = true

        let right = NSStackView(); right.orientation = .vertical; right.alignment = .leading; right.spacing = 8
        previewTitle.identifier = NSUserInterfaceItemIdentifier("diagnosticPreviewTitle")
        previewTitle.font = .systemFont(ofSize: 13, weight: .medium); right.addArrangedSubview(previewTitle)
        filenamesButton.bezelStyle = .recessed
        filenamesButton.setButtonType(.pushOnPushOff)
        filenamesButton.target = self
        filenamesButton.action = #selector(toggleFilenames)
        filenamesButton.setAccessibilityIdentifier("diagnosticSharedFilenames")
        filenamesButton.isHidden = true
        right.addArrangedSubview(filenamesButton)
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = false
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.isVerticallyResizable = true; textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        let preview = scrollView(document: textView)
        right.addArrangedSubview(preview)
        preview.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        let split = horizontal([left, right]); split.alignment = .top
        // Stack-view hugging must not shrink the preview to the selected title's
        // intrinsic width (particularly the short summary title).
        right.widthAnchor.constraint(equalTo: split.widthAnchor, constant: -262).isActive = true
        previewTitle.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        left.heightAnchor.constraint(equalTo: split.heightAnchor).isActive = true
        right.heightAnchor.constraint(equalTo: split.heightAnchor).isActive = true
        split.heightAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true
        split.setContentHuggingPriority(.defaultLow, for: .vertical)
        root.addArrangedSubview(split)
        for button in [saveButton, finderButton, feedbackButton, cancelButton] { button.bezelStyle = .rounded; button.target = self }
        saveButton.action = #selector(saveZIP); saveButton.keyEquivalent = "\r"; saveButton.isEnabled = false
        cancelButton.action = #selector(cancel); cancelButton.keyEquivalent = "\u{1b}"
        finderButton.action = #selector(reveal); feedbackButton.action = #selector(feedback)
        feedbackButton.setAccessibilityIdentifier("diagnosticReviewFeedback")
        feedbackButton.toolTip = "진단 기록 첨부는 선택 사항입니다. 피드백 폼을 브라우저에서 엽니다."
        finderButton.isHidden = true
        statusLabel.font = .systemFont(ofSize: 12); statusLabel.lineBreakMode = .byTruncatingMiddle
        let footer = horizontal([cancelButton, finderButton, feedbackButton, spacer(), statusLabel, saveButton])
        footer.spacing = 10
        let separator = NSBox(); separator.boxType = .separator
        for view in [separator, footer] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: root.bottomAnchor, constant: 20),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 14),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)])
        for view in [heading, records, split] { view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === recordTable ? visibleIncidents.count : previewRows.count
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === fileTable {
            guard previewRows.indices.contains(row) else { return nil }
            let field = label(previewRows[row].title)
            if case .document(let file) = previewRows[row] { field.toolTip = file.path }
            return cell(field)
        }
        let incidents = visibleIncidents
        guard incidents.indices.contains(row) else { return nil }
        let incident = incidents[row]
        switch tableColumn?.identifier.rawValue {
        case "check":
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRecord(_:)))
            button.tag = row; button.state = selected.contains(incident.id) ? .on : .off
            button.setAccessibilityLabel("\(incident.title) 내보내기 선택")
            button.isEnabled = !pendingOnly && !saving && (selected.contains(incident.id) || selected.count < DiagnosticReviewSnapshot.selectionLimit)
            if !button.isEnabled && !saving { button.toolTip = DiagnosticReviewError.tooManySelections.localizedDescription }
            return cell(button, centered: true)
        case "date":
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "ko_KR"); formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
            return cell(label(incident.savedAt.map(formatter.string) ?? "저장 시각 미확인"))
        case "kind": return cell(label(incident.manual ? "수동" : "자동"))
        default:
            return cell(label(incident.title + (incident.complete ? "" : " · 전후 기록 일부 없음")))
        }
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === fileTable { showFile() }
    }
    @objc private func toggleRecord(_ sender: NSButton) {
        let incidents = visibleIncidents
        guard !pendingOnly, !saving, incidents.indices.contains(sender.tag) else { return }
        let id = incidents[sender.tag].id
        if selected.contains(id) {
            selected.remove(id)
        } else {
            guard selected.count < DiagnosticReviewSnapshot.selectionLimit else { sender.state = .off; return }
            selected.insert(id)
        }
        prepareSelection()
    }
    private func prepareSelection() {
        cancelPreparation()
        let request = generation
        selectionLabel.stringValue = pendingOnly ? "대기 기록 전체 사본 · 내보내도 원본은 저장 대기에 남습니다." : "선택한 기록 \(selected.count)/\(DiagnosticReviewSnapshot.selectionLimit)건"
        recordTable.reloadData()
        archive = nil; clearPreview(); savedURL = nil
        finderButton.isHidden = true
        saveButton.isEnabled = false; fileTable.reloadData(); textView.string = ""
        previewTitle.stringValue = "미리보기"
        guard let snapshot, pendingOnly ? snapshot.hasPendingCopies : (!selected.isEmpty || snapshot.critical != nil) else {
            statusLabel.stringValue = pendingOnly ? "내보낼 대기 기록이 없습니다." : snapshot?.incidents.isEmpty == true ? "보관 중인 기록이 없습니다." : "저장할 기록을 하나 이상 선택해 주세요."
            return
        }
        let selection = selected, environment = environment, pendingOnly = pendingOnly
        let operation = DiagnosticSnapshotRequest()
        selectionRequest = operation
        statusLabel.stringValue = "선택한 기록의 ZIP을 준비하고 있습니다…"
        Self.worker.async { [weak self] in
            let result = Result {
                let files = try snapshot.files(selected: selection, environment: environment, request: operation, allPending: pendingOnly)
                return try DiagnosticReviewArchive(files: files, request: operation)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, self.generation == request else { return }
                self.selectionRequest = nil
                switch result {
                case .success(let archive):
                    self.archive = archive
                    self.previewRows = DiagnosticPreviewRow.rows(for: archive.files)
                    self.fileTable.reloadData()
                    self.fileTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                    self.showFile()
                    self.saveButton.isEnabled = true
                    self.statusLabel.stringValue = "ZIP · \(ByteCountFormatter.string(fromByteCount: Int64(archive.bytes), countStyle: .file))"
                case .failure(let error):
                    self.statusLabel.stringValue = (error as? DiagnosticLogExport.Failure)?.localizedDescription ?? "ZIP을 준비하지 못했습니다. 선택을 바꾸거나 창을 다시 열어 주세요."
                }
            }
        }
    }
    private func clearPreview() {
        previewRows.removeAll()
        filenamesButton.state = .off
        filenamesButton.isHidden = true
        previewTitle.stringValue = "미리보기"
        textView.string = ""
    }
    private func showFile() {
        filenamesButton.state = .off
        renderPreview()
    }
    @objc private func toggleFilenames() {
        renderPreview()
    }
    private func renderPreview() {
        guard previewRows.indices.contains(fileTable.selectedRow) else {
            filenamesButton.isHidden = true
            previewTitle.stringValue = "미리보기"
            textView.string = ""
            return
        }
        let row = previewRows[fileTable.selectedRow]
        if case .shared = row { filenamesButton.isHidden = false } else { filenamesButton.isHidden = true }
        let expanded = filenamesButton.state == .on
        filenamesButton.title = expanded ? "파일 목록 숨기기" : "파일 목록 보기"
        let content = row.content(showNames: expanded)
        previewTitle.stringValue = row.title
        let value = NSMutableAttributedString(string: content.text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        let paragraphs = NSMutableParagraphStyle(); paragraphs.lineSpacing = 5; paragraphs.paragraphSpacing = 4
        value.addAttribute(.paragraphStyle, value: paragraphs, range: NSRange(location: 0, length: value.length))
        if let document = content.document {
            for title in [document.title] + document.sections.map(\.title) {
                let range = (value.string as NSString).range(of: title)
                if range.location != NSNotFound { value.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: range) }
            }
        }
        textView.textStorage?.setAttributedString(value)
        textView.scrollToBeginningOfDocument(nil)
    }
    @objc private func saveZIP() {
        guard let archive, let window, !saving else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.zip]; panel.canCreateDirectories = true
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "HanQ-Diagnostics-" + formatter.string(from: Date()) + ".zip"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let destination = panel.url else { return }
            self.saving = true; self.saveButton.isEnabled = false; self.recordTable.reloadData()
            self.statusLabel.stringValue = "ZIP을 저장하고 있습니다…"
            Self.worker.async { [weak self] in
                let result = Result { try archive.save(to: destination) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.saving = false; self.saveButton.isEnabled = true; self.recordTable.reloadData()
                    switch result {
                    case .success:
                        self.savedURL = destination
                        self.statusLabel.stringValue = "ZIP을 저장했습니다. 피드백 폼에 직접 첨부해 주세요."
                        self.finderButton.isHidden = false
                    case .failure:
                        self.statusLabel.stringValue = "ZIP을 저장하지 못했습니다. 다른 위치에 다시 저장해 주세요."
                    }
                }
            }
        }
    }
    @objc private func cancel() { if !saving { close() } }
    @objc private func reveal() { if let savedURL { NSWorkspace.shared.activateFileViewerSelecting([savedURL]) } }
    @objc private func feedback() { if !closed { onFeedback?() } }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !saving }
    func windowWillClose(_ notification: Notification) {
        closed = true
        cancelPreparation()
        archive = nil; snapshot = nil
        clearPreview(); visibleIncidents.removeAll(); onClose?()
    }
}
