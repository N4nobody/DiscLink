import AppKit
import SwiftUI
import UDFKit
import UniformTypeIdentifiers

/// The native table vends one file promise per row, including all selected rows
/// in a multi-item drag. Finder chooses the destination when the user drops them.
struct DiscFileTable: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = FileList()
        let coordinator = context.coordinator
        table.style = .inset
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.rowHeight = 30
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (key, width, minimum): (EntrySort, CGFloat, CGFloat) in
            [(.name, 320, 160), (.kind, 110, 70), (.size, 90, 70), (.date, 140, 110)] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key.rawValue))
            col.title = key.title
            col.width = width
            col.minWidth = minimum
            col.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: true)
            table.addTableColumn(col)
        }
        table.delegate = coordinator
        table.dataSource = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.openClickedRow(_:))
        table.buildMenu = { [weak coordinator] in coordinator?.contextMenu() }
        table.openSelection = { [weak coordinator] in coordinator?.openSelection() }
        table.previewSelection = { [weak coordinator] in coordinator?.previewSelection() }
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        let scroll = FileImportScrollView()
        scroll.model = model
        scroll.registerForDraggedTypes([.fileURL, FileImportScrollView.finderFileList])
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        // One background for the whole window, drawn behind the disc and the list.
        table.backgroundColor = .clear
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(table)
        // Only the rows: a faded header turns into a black bar in dark mode.
        table.alphaValue = model.showsActivity ? 0.5 : 1
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private let model: AppModel
        private var rows: [UDFEntry] = []
        private var updating = false
        private var shownPath: String?
        private let dates: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .short
            f.timeStyle = .short
            f.doesRelativeDateFormatting = true
            return f
        }()

        init(_ model: AppModel) { self.model = model }

        func update(_ table: NSTableView) {
            updating = true
            defer { updating = false }
            if rows != model.displayedEntries {
                rows = model.displayedEntries
                table.reloadData()
            }
            let descriptor = table.sortDescriptors.first
            if descriptor?.key != model.sortKey.rawValue || descriptor?.ascending != model.sortAscending {
                table.sortDescriptors = [NSSortDescriptor(key: model.sortKey.rawValue, ascending: model.sortAscending)]
            }
            let selection = IndexSet(rows.indices.filter { model.selection.contains(rows[$0].id) })
            if table.selectedRowIndexes != selection { table.selectRowIndexes(selection, byExtendingSelection: false) }
            // Every folder starts at its top, not where the last one was scrolled to.
            if shownPath != model.path, rows.first.map({ ($0.path as NSString).deletingLastPathComponent == model.path }) ?? true {
                shownPath = model.path
                if !rows.isEmpty { table.scrollRowToVisible(selection.first ?? 0) }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            model.selection = Set(table.selectedRowIndexes.filter { rows.indices.contains($0) }.map { rows[$0].id })
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !updating, let sort = tableView.sortDescriptors.first, let key = sort.key.flatMap(EntrySort.init) else { return }
            if model.sortKey != key { model.sortKey = key }
            if model.sortAscending != sort.ascending { model.sortAscending = sort.ascending }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let column = tableColumn, let key = EntrySort(rawValue: column.identifier.rawValue),
                  rows.indices.contains(row) else { return nil }
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? FileCell
                ?? FileCell(key: key)
            let entry = rows[row]
            switch key {
            case .name:
                cell.textField?.stringValue = entry.name
                cell.imageView?.image = FileKinds.icon(for: entry)
                cell.toolTip = entry.name
                cell.alphaValue = entry.isHidden ? 0.5 : 1
            case .kind: cell.textField?.stringValue = FileKinds.kind(of: entry)
            case .size: cell.textField?.stringValue = entry.isDirectory ? "--" : fmt(entry.size)
            case .date:
                cell.textField?.stringValue = entry.modified.map(dates.string) ?? ""
                cell.toolTip = entry.modified?.formatted(date: .complete, time: .standard)
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard rows.indices.contains(row) else { return nil }
            let entry = rows[row]
            guard let export = model.makeDragExporter(for: entry) else { return nil }
            let kind = FileKinds.type(of: entry)
            let type: UTType = entry.isDirectory ? .folder : (kind.conforms(to: .data) ? kind : .data)
            return DiscFilePromise(name: entry.name, fileType: type.identifier, export: export)
        }

        /// Typing the first letters of a name selects it, as in the Finder.
        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            tableColumn?.identifier.rawValue == EntrySort.name.rawValue && rows.indices.contains(row) ? rows[row].name : nil
        }

        @objc func openClickedRow(_ table: NSTableView) {
            guard rows.indices.contains(table.clickedRow) else { return }
            openSelection()
        }

        @objc func openSelection() {
            let selection = model.selection
            Task { await model.activate(selection) }
        }

        @objc func previewSelection() {
            guard let entry = model.previewableEntry else { return }
            Task { await model.preview(entry) }
        }

        func contextMenu() -> NSMenu? {
            let items = model.selectedEntries
            guard !items.isEmpty else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            if items.count == 1 && items[0].isDirectory {
                menu.addItem(withTitle: L("打开", "Open"), action: #selector(openSelection), keyEquivalent: "").target = self
            }
            if model.previewableEntry != nil {
                let preview = menu.addItem(withTitle: L("预览", "Quick Look"), action: #selector(previewSelection), keyEquivalent: "")
                preview.target = self
                preview.isEnabled = model.busy == nil
            }
            let export = menu.addItem(withTitle: L("导出…", "Export…"), action: #selector(exportSelection), keyEquivalent: "")
            export.target = self
            export.isEnabled = model.busy == nil
            menu.addItem(.separator())
            let delete = menu.addItem(withTitle: L("删除", "Delete"), action: #selector(deleteSelection), keyEquivalent: "")
            delete.target = self
            delete.isEnabled = model.canWrite
            return menu
        }

        @objc private func exportSelection() { model.exportPanel(model.selectedEntries) }
        @objc private func deleteSelection() { model.confirmingDelete = true }
    }
}

/// Import belongs to the current directory, including the blank area below the
/// last row. The table only starts exports; the enclosing scroll view receives imports.
private final class FileImportScrollView: NSScrollView {
    static let finderFileList = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    weak var model: AppModel?
    private var fittedWidth: CGFloat = 0

    /// The name column takes whatever the others leave, so a horizontal scroller only shows up
    /// when the user widens a column. Runs when the available width changes, not on every
    /// layout, to leave the user's own column widths alone.
    override func tile() {
        super.tile()
        guard let table = documentView as? NSTableView, let name = table.tableColumns.first,
              contentSize.width > 0, contentSize.width != fittedWidth else { return }
        fittedWidth = contentSize.width
        let margin = table.rect(ofColumn: 0).minX
        let used = table.rect(ofColumn: table.numberOfColumns - 1).maxX + margin
        name.width = max(name.minWidth, name.width + contentSize.width - used)
    }

    /// Scrolling down into a long list gives it the room the disc takes up; pulling down again
    /// at the top brings the disc back. This follows the wheel and not the scroll position, which
    /// also changes when the list gets taller, so the two can't chase each other.
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        guard let model, let table = documentView as? NSTableView, table.numberOfRows > 0 else { return }
        let clip = contentView
        let room = clip.bounds.height - clip.contentInsets.top - clip.contentInsets.bottom
        let overflows = table.rect(ofRow: table.numberOfRows - 1).maxY > room
        if event.scrollingDeltaY < -1, overflows, !model.headerCollapsed, model.pathComponents.isEmpty {
            model.headerCollapsed = true
        } else if event.scrollingDeltaY > 1, model.headerCollapsed, clip.bounds.minY <= 1 - clip.contentInsets.top {
            model.headerCollapsed = false
        }
    }

    private func canImport(_ sender: NSDraggingInfo) -> Bool {
        guard model?.canWrite == true, (sender.draggingSource as? NSTableView) !== documentView else { return false }
        return sender.draggingPasteboard.availableType(from: [.fileURL, Self.finderFileList]) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let allowed = canImport(sender)
        if model?.dropTargeted != allowed { model?.dropTargeted = allowed }
        return allowed ? .copy : []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { model?.dropTargeted = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { canImport(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { model?.dropTargeted = false }
        guard canImport(sender), let model else { return false }
        let pasteboard = sender.draggingPasteboard
        let items = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        var files = items.compactMap { ($0 as? NSURL)?.filePathURL }
        if files.isEmpty, let paths = pasteboard.propertyList(forType: Self.finderFileList) as? [String] {
            files = paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        }
        guard !files.isEmpty else { return false }
        model.add(files)
        return true
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        model?.dropTargeted = false
    }
}

private final class FileList: NSTableView {
    var buildMenu: (() -> NSMenu?)?
    var openSelection: (() -> Void)?
    var previewSelection: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.charactersIgnoringModifiers {
        case " " where modifiers.isEmpty && !selectedRowIndexes.isEmpty: previewSelection?()
        case "\r" where modifiers.isEmpty, "\u{3}" where modifiers.isEmpty: openSelection?()
        default: super.keyDown(with: event)
        }
    }

    /// Arrow keys and typing work right after a disc opens, without a click into the list first.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0 else { return nil }
        if !selectedRowIndexes.contains(index) { selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        return buildMenu?()
    }
}

private final class FileCell: NSTableCellView {
    init(key: EntrySort) {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(key.rawValue)
        let text = NSTextField(labelWithString: "")
        text.font = key == .size ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) : .systemFont(ofSize: NSFont.systemFontSize)
        text.textColor = key == .name ? .labelColor : .secondaryLabelColor
        text.lineBreakMode = key == .name ? .byTruncatingMiddle : .byTruncatingTail
        text.maximumNumberOfLines = 1
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        textField = text
        var textLeading = leadingAnchor
        if key == .name {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            imageView = icon
            NSLayoutConstraint.activate([icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                                         icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         icon.widthAnchor.constraint(equalToConstant: 22), icon.heightAnchor.constraint(equalToConstant: 22)])
            textLeading = icon.trailingAnchor
        }
        NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: textLeading, constant: key == .name ? 8 : 2),
                                     text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                                     text.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("FileCell is constructed in code") }
}
