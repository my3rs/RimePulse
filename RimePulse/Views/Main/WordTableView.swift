import AppKit
import SwiftUI
import RimePulseCore

/// 右侧词条表格：底层采用原生 NSTableView 虚拟化复用，支持十万级词库瞬开与丝滑滚动
struct WordTableView: View {
    @Environment(DictWorkspaceStore.self) private var store
    @State private var editingEntry: WordEntry?

    var body: some View {
        let otherDicts = store.dictFiles.filter { $0.id != store.selectedFile?.id }
        AppKitWordTableView(
            words: store.displayedWords,
            version: store.wordsVersion,
            contextSwitchVersion: store.contextSwitchVersion,
            canReorder: store.canReorderWords,
            otherDicts: otherDicts,
            onEdit: { entry in
                editingEntry = entry
            },
            onDelete: { ids in
                store.deleteWords(ids: ids)
            },
            onMove: { offsets, destination in
                store.moveWords(fromOffsets: offsets, toOffset: destination)
            },
            onMoveToDict: { ids, targetFile in
                Task { await store.moveWords(ids: ids, to: targetFile) }
            }
        )
        .sheet(item: $editingEntry) { entry in
            EditWordSheet(entry: entry) { updated in
                store.updateWord(updated)
            }
        }
    }
}

// MARK: - 原生 NSTableView 桥接

/// 支持 Delete / Backspace 键直接删除选中行的 NSTableView 子类
private final class DeletableTableView: NSTableView {
    var onDeleteKeyPressed: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace 或 Forward Delete
            onDeleteKeyPressed?()
            return
        }
        super.keyDown(with: event)
    }
}

private struct AppKitWordTableView: NSViewRepresentable {
    let words: [WordEntry]
    let version: UInt64
    let contextSwitchVersion: UInt64
    let canReorder: Bool
    let otherDicts: [DictFileInfo]
    let onEdit: (WordEntry) -> Void
    let onDelete: (Set<UInt64>) -> Void
    let onMove: (IndexSet, Int) -> Void
    let onMoveToDict: (Set<UInt64>, DictFileInfo) -> Void

    private static let rowDragType = NSPasteboard.PasteboardType("com.rimepulse.word-row-index")

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onEdit: onEdit,
            onDelete: onDelete,
            onMove: onMove,
            onMoveToDict: onMoveToDict
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let tableView = DeletableTableView()
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = false
        tableView.gridStyleMask = []
        tableView.rowHeight = 24
        tableView.intercellSpacing = NSSize(width: 8, height: 2)
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        for columnSpec in ColumnID.allCases {
            let column = NSTableColumn(identifier: columnSpec.identifier)
            column.title = columnSpec.title
            column.width = columnSpec.defaultWidth
            column.minWidth = columnSpec.minWidth
            tableView.addTableColumn(column)
        }

        let coordinator = context.coordinator
        coordinator.tableView = tableView
        coordinator.canReorder = canReorder
        coordinator.otherDicts = otherDicts
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.target = coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick)
        tableView.registerForDraggedTypes([Self.rowDragType])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.onDeleteKeyPressed = { [weak coordinator] in
            coordinator?.deleteSelectedRows()
        }

        let menu = NSMenu()
        menu.delegate = coordinator
        tableView.menu = menu

        scrollView.wantsLayer = true
        scrollView.documentView = tableView
        coordinator.scrollView = scrollView
        coordinator.updateData(
            words: words,
            version: version,
            contextSwitchVersion: contextSwitchVersion
        )
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.canReorder = canReorder
        coordinator.otherDicts = otherDicts
        coordinator.onEdit = onEdit
        coordinator.onDelete = onDelete
        coordinator.onMove = onMove
        coordinator.onMoveToDict = onMoveToDict
        coordinator.updateData(
            words: words,
            version: version,
            contextSwitchVersion: contextSwitchVersion
        )
    }

    // MARK: - 列定义

    private enum ColumnID: String, CaseIterable {
        case word
        case code
        case priority
        case note

        var identifier: NSUserInterfaceItemIdentifier {
            NSUserInterfaceItemIdentifier(rawValue)
        }

        var title: String {
            switch self {
            case .word: return "词条"
            case .code: return "编码"
            case .priority: return "权重"
            case .note: return "备注"
            }
        }

        var defaultWidth: CGFloat {
            switch self {
            case .word: return 220
            case .code: return 140
            case .priority: return 80
            case .note: return 220
            }
        }

        var minWidth: CGFloat {
            switch self {
            case .word: return 100
            case .code: return 80
            case .priority: return 56
            case .note: return 100
            }
        }
    }

    // MARK: - DataSource & Delegate

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        weak var tableView: NSTableView?
        weak var scrollView: NSScrollView?
        var canReorder: Bool = false
        var otherDicts: [DictFileInfo] = []
        var onEdit: (WordEntry) -> Void
        var onDelete: (Set<UInt64>) -> Void
        var onMove: (IndexSet, Int) -> Void
        var onMoveToDict: (Set<UInt64>, DictFileInfo) -> Void

        private var words: [WordEntry] = []
        private var lastVersion: UInt64 = .max
        private var lastContextSwitchVersion: UInt64 = .max
        private var pendingSelectionAfterReload: IndexSet?

        init(
            onEdit: @escaping (WordEntry) -> Void,
            onDelete: @escaping (Set<UInt64>) -> Void,
            onMove: @escaping (IndexSet, Int) -> Void,
            onMoveToDict: @escaping (Set<UInt64>, DictFileInfo) -> Void
        ) {
            self.onEdit = onEdit
            self.onDelete = onDelete
            self.onMove = onMove
            self.onMoveToDict = onMoveToDict
        }

        func updateData(words: [WordEntry], version: UInt64, contextSwitchVersion: UInt64) {
            guard version != lastVersion else { return }
            let didSwitchContext = lastContextSwitchVersion != .max
                && contextSwitchVersion != lastContextSwitchVersion

            self.words = words
            self.lastVersion = version
            self.lastContextSwitchVersion = contextSwitchVersion

            guard let tableView else { return }

            if didSwitchContext, let layer = scrollView?.layer {
                // 切换词库或分组时施加轻量淡入过渡并滚回顶部，缓解视觉跳变
                let transition = CATransition()
                transition.type = .fade
                transition.duration = 0.16
                transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(transition, forKey: "contextSwitchFade")
            }

            tableView.reloadData()

            if let pending = pendingSelectionAfterReload {
                pendingSelectionAfterReload = nil
                let valid = IndexSet(pending.filter { $0 >= 0 && $0 < words.count })
                if !valid.isEmpty {
                    tableView.selectRowIndexes(valid, byExtendingSelection: false)
                }
            } else if didSwitchContext, !words.isEmpty {
                tableView.scrollRowToVisible(0)
            }
        }

        // MARK: NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            words.count
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard canReorder else { return nil }
            let item = NSPasteboardItem()
            item.setString(String(row), forType: AppKitWordTableView.rowDragType)
            return item
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: any NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard canReorder,
                  (info.draggingSource as? NSTableView) === tableView else {
                return []
            }
            // 强制仅允许插入行间缝隙（显示原生蓝色插入指示线），不覆盖行内
            if dropOperation == .on {
                tableView.setDropRow(row, dropOperation: .above)
            }
            return .move
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: any NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard canReorder else { return false }

            var sourceIndexes = IndexSet()
            info.enumerateDraggingItems(
                options: [],
                for: tableView,
                classes: [NSPasteboardItem.self],
                searchOptions: [:]
            ) { draggingItem, _, _ in
                if let pbItem = draggingItem.item as? NSPasteboardItem,
                   let str = pbItem.string(forType: AppKitWordTableView.rowDragType),
                   let idx = Int(str) {
                    sourceIndexes.insert(idx)
                }
            }

            guard !sourceIndexes.isEmpty else { return false }

            // 记录拖拽完成后的新位置，待 reloadData 后恢复选中高亮
            let removedBefore = sourceIndexes.filter { $0 < row }.count
            let newStart = max(0, row - removedBefore)
            let newEnd = min(newStart + sourceIndexes.count, words.count)
            pendingSelectionAfterReload = IndexSet(integersIn: newStart..<newEnd)

            onMove(sourceIndexes, row)
            return true
        }

        // MARK: NSTableViewDelegate

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < words.count,
                  let id = tableColumn?.identifier,
                  let column = ColumnID(rawValue: id.rawValue) else {
                return nil
            }

            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
                cell = reused
            } else {
                cell = makeCellView(for: column)
            }

            let entry = words[row]
            switch column {
            case .word:
                cell.textField?.stringValue = entry.word
            case .code:
                cell.textField?.stringValue = entry.code
            case .priority:
                cell.textField?.stringValue = entry.priority
            case .note:
                cell.textField?.stringValue = entry.note
            }
            return cell
        }

        private func makeCellView(for column: ColumnID) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = column.identifier

            let textField = NSTextField(labelWithString: "")
            textField.lineBreakMode = .byTruncatingTail
            textField.translatesAutoresizingMaskIntoConstraints = false

            switch column {
            case .word:
                textField.font = .systemFont(ofSize: NSFont.systemFontSize)
                textField.textColor = .labelColor
            case .code, .priority:
                textField.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                textField.textColor = .secondaryLabelColor
            case .note:
                textField.font = .systemFont(ofSize: NSFont.systemFontSize)
                textField.textColor = .secondaryLabelColor
            }

            cell.addSubview(textField)
            cell.textField = textField

            NSLayoutConstraint.activate([
                textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }

        // MARK: 交互与右键菜单

        @objc func handleDoubleClick() {
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard row >= 0, row < words.count else { return }
            onEdit(words[row])
        }

        func deleteSelectedRows() {
            guard let tableView else { return }
            let indexes = tableView.selectedRowIndexes
            guard !indexes.isEmpty else { return }
            let ids = Set(indexes.compactMap { $0 < words.count ? words[$0].id : nil })
            guard !ids.isEmpty else { return }
            onDelete(ids)
        }

        /// 计算当前右键操作作用的行集合（若右键行不在已选行内，则仅作用于该右键行）
        private func contextTargetRows() -> IndexSet {
            guard let tableView else { return IndexSet() }
            let clicked = tableView.clickedRow
            guard clicked >= 0, clicked < words.count else { return IndexSet() }
            if tableView.selectedRowIndexes.contains(clicked) {
                return tableView.selectedRowIndexes
            }
            return IndexSet(integer: clicked)
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let targetRows = contextTargetRows()
            guard !targetRows.isEmpty else { return }

            if targetRows.count == 1, let row = targetRows.first {
                let editItem = NSMenuItem(
                    title: "编辑词条...",
                    action: #selector(contextEditAction(_:)),
                    keyEquivalent: ""
                )
                editItem.target = self
                editItem.representedObject = row
                menu.addItem(editItem)

                let copyWordItem = NSMenuItem(
                    title: "复制词条",
                    action: #selector(contextCopyWordAction(_:)),
                    keyEquivalent: ""
                )
                copyWordItem.target = self
                copyWordItem.representedObject = row
                menu.addItem(copyWordItem)

                let copyCodeItem = NSMenuItem(
                    title: "复制编码",
                    action: #selector(contextCopyCodeAction(_:)),
                    keyEquivalent: ""
                )
                copyCodeItem.target = self
                copyCodeItem.representedObject = row
                menu.addItem(copyCodeItem)

                menu.addItem(.separator())
            }

            if !otherDicts.isEmpty {
                let moveRootItem = NSMenuItem(title: "移动到词库", action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for target in otherDicts {
                    let subItem = NSMenuItem(
                        title: target.displayName,
                        action: #selector(contextMoveToDictAction(_:)),
                        keyEquivalent: ""
                    )
                    subItem.target = self
                    subItem.representedObject = (targetRows, target)
                    submenu.addItem(subItem)
                }
                moveRootItem.submenu = submenu
                menu.addItem(moveRootItem)
                menu.addItem(.separator())
            }

            let deleteItem = NSMenuItem(
                title: "删除选中（\(targetRows.count)）",
                action: #selector(contextDeleteAction(_:)),
                keyEquivalent: ""
            )
            deleteItem.target = self
            deleteItem.representedObject = targetRows
            menu.addItem(deleteItem)
        }

        @objc private func contextMoveToDictAction(_ sender: NSMenuItem) {
            guard let payload = sender.representedObject as? (IndexSet, DictFileInfo) else { return }
            let ids = Set(payload.0.compactMap { $0 < words.count ? words[$0].id : nil })
            guard !ids.isEmpty else { return }
            onMoveToDict(ids, payload.1)
        }

        @objc private func contextEditAction(_ sender: NSMenuItem) {
            guard let row = sender.representedObject as? Int, row < words.count else { return }
            onEdit(words[row])
        }

        @objc private func contextCopyWordAction(_ sender: NSMenuItem) {
            guard let row = sender.representedObject as? Int, row < words.count else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(words[row].word, forType: .string)
        }

        @objc private func contextCopyCodeAction(_ sender: NSMenuItem) {
            guard let row = sender.representedObject as? Int, row < words.count else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(words[row].code, forType: .string)
        }

        @objc private func contextDeleteAction(_ sender: NSMenuItem) {
            guard let rows = sender.representedObject as? IndexSet else { return }
            let ids = Set(rows.compactMap { $0 < words.count ? words[$0].id : nil })
            guard !ids.isEmpty else { return }
            onDelete(ids)
        }
    }
}
