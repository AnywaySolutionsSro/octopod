import AppKit
import SwiftUI

/// Hosts the full table view for every table under it: puts a `TableOpener` in the
/// environment and shows the opened table in a sheet that covers the window, less `inset`,
/// and follows it when the window is resized. Closed with the window's content (the app lock
/// takes it away with the rest). `presence` tells the model while the view is up, so the
/// session's menu chords leave the session behind it alone.
struct TableViewerHost: ViewModifier {
    /// The room left between the sheet and the window's edges.
    static let inset: CGFloat = Metrics.windowInset
    @State private var viewer: TableViewerModel?
    /// The size of the content the host is on: the window's content area under `RootView`.
    @State private var windowSize: CGSize = .zero
    var pasteboard: PasteboardWriter = .general
    var presence: @MainActor (Bool) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.tableOpener, TableOpener(open: open))
            .onGeometryChange(for: CGSize.self, of: \.size, action: measured)
            .sheet(item: shown, onDismiss: dismissed, content: sheet)
    }

    func sheet(_ model: TableViewerModel) -> some View {
        let size = Self.sheetSize(in: windowSize)
        return TableViewerSheet(model: model).frame(width: size.width, height: size.height)
    }

    /// The opened table, once the window is measured: a sheet takes its size when it is
    /// presented, so it waits for the window's.
    var shown: Binding<TableViewerModel?> {
        // The binding reads its initial value during body evaluation. Reading
        // windowSize with no viewer republishes the opener on every resize step.
        Binding(get: {
            guard let viewer, windowSize != .zero else { return nil }
            return viewer
        }, set: { viewer = $0 })
    }

    func measured(_ size: CGSize) {
        windowSize = size
    }

    /// The window's size less `inset` on every side, never under the sheet's minimum.
    static func sheetSize(in window: CGSize) -> CGSize {
        CGSize(
            width: max(window.width - 2 * inset, TableViewerSheet.minimumSize.width),
            height: max(window.height - 2 * inset, TableViewerSheet.minimumSize.height))
    }

    func open(_ table: MarkdownTable) {
        viewer = TableViewerModel(table: table, pasteboard: pasteboard, close: close)
        presence(true)
    }

    func close() {
        viewer = nil
        presence(false)
    }

    /// However the sheet went (Escape, the lock): the view is no longer up.
    func dismissed() {
        presence(false)
    }
}

/// The full table view: every row and every cell in full, wrapping; a header that stays on
/// top while the rows scroll; columns that resize by dragging a header's right edge; sort by
/// a header's click; a filter field; copy as Markdown, CSV or TSV, of the selection or of
/// everything shown. Keyboard first (`ShortcutCatalog.tableView`): arrows move between cells, ⇧
/// extends, ⌘A selects all, ⌘C copies, ⌘F filters, Return sorts, Escape closes.
struct TableViewerSheet: View {
    static let size = CGSize(width: 1_040, height: 700)
    static let minimumSize = CGSize(width: 640, height: 420)
    static let handleWidth: CGFloat = 8

    let model: TableViewerModel
    @FocusState private var focus: Field?

    enum Field: Hashable {
        case grid, filter
    }

    init(model: TableViewerModel) {
        self.model = model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            TableViewerToolbar(model: model, filterFocus: $focus)
            grid
            footer
        }
        .padding(Metrics.xl)
        .frame(
            minWidth: Self.minimumSize.width, idealWidth: Self.size.width, maxWidth: .infinity,
            minHeight: Self.minimumSize.height, idealHeight: Self.size.height, maxHeight: .infinity, alignment: .topLeading)
        .background(Layers.sheet)
        .onAppear(perform: focusGrid)
        .onChange(of: model.filterRequests, focusFilter)
    }

    /// The rows are exactly as wide as the columns (a lazy stack in a two-way scroll view does
    /// not measure that itself, and centred its rows past the leading edge), and the scroll view
    /// starts, and aligns a short table, at its top-leading corner.
    private var grid: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(model.order.indices, id: \.self, content: row)
                } header: {
                    headerRow
                }
            }
            .frame(width: model.widths.reduce(0, +), alignment: .leading)
        }
        .defaultScrollAnchor(.topLeading)
        .flatLayer(RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous), fill: Palette.well)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous))
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .grid)
        .onKeyPress(phases: .down, action: handle)
        .onCopyCommand(perform: model.copySelectionProviders)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MarkdownTableView.accessibilityLabel(model.table))
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            ForEach(0..<model.table.columnCount, id: \.self) { column in
                TableViewerHeaderCell(model: model, column: column)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.well)
    }

    func row(_ position: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<model.table.columnCount, id: \.self) { column in
                TableViewerCell(model: model, position: TableCellPosition(row: position, column: column), focus: focusGrid)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Row \(position + 1)")
    }

    private var footer: some View {
        HStack(spacing: Metrics.sm) {
            Text(verbatim: Self.hints).font(Typography.small).foregroundStyle(Palette.textTertiary).lineLimit(1)
            Spacer(minLength: Metrics.sm)
            if model.table.droppedRows > 0 {
                Text(verbatim: Self.droppedNote(model.table))
                    .font(Typography.small)
                    .foregroundStyle(Palette.warning)
            }
        }
    }

    /// "↑ move · ⇧↑ extend · ⌘C copy · ⌘F filter · ↩ sort · esc close", from the catalog.
    static var hints: String {
        let pairs: [(KeyIntent, String)] = [
            (.movePrevious, "move"), (.extendUp, "extend"), (.selectAllCells, "all"), (.copySelection, "copy"),
            (.focusSearch, "filter"), (.sortColumn, "sort"), (.cancel, "close"),
        ]
        return pairs.compactMap { intent, word in AssistantKeys.hint(for: intent, in: .tableViewer).map { $0 + " " + word } }
            .joined(separator: " · ")
    }

    static func droppedNote(_ table: MarkdownTable) -> String {
        "\(table.droppedRows) more rows are not shown (a table keeps its first \(MarkdownRenderer.Limits.tableRows))"
    }

    func handle<Event: KeyEventRepresentable>(_ event: Event) -> KeyPress.Result {
        model.handle(KeyInput(event)) ? .handled : .ignored
    }

    func focusGrid() {
        focus = .grid
    }

    func focusFilter() {
        focus = .filter
    }
}

/// The title, the row count, the filter field, the Copy menu and Done.
struct TableViewerToolbar: View {
    let model: TableViewerModel
    var filterFocus: FocusState<TableViewerSheet.Field?>.Binding

    var body: some View {
        HStack(spacing: Metrics.sm) {
            Image(systemName: "tablecells").foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            Text(verbatim: "Table").font(Typography.title).foregroundStyle(Palette.textPrimary)
            Text(verbatim: model.rowSummary).font(Typography.small).foregroundStyle(Palette.textTertiary)
            Spacer(minLength: Metrics.sm)
            TextField("Filter rows (⌘F)", text: Binding(get: { model.filter }, set: model.setFilter))
                .textFieldStyle(.roundedBorder)
                .frame(width: Metrics.searchWidth)
                .focused(filterFocus, equals: .filter)
                .onSubmit(focusGrid)
                .onKeyPress(.downArrow, action: moveDown)
            Menu {
                ForEach(TableExport.Format.allCases, id: \.self, content: copyItems)
            } label: {
                Label(model.copied == nil ? "Copy" : "Copied", systemImage: model.copied == nil ? "doc.on.doc" : "checkmark")
            }
            .fixedSize()
            Button(action: model.close) { PillLabel(title: "Done", symbol: nil, key: "esc") }
                .buttonStyle(PillStyle(kind: .outline))
                .keyboardShortcut(.cancelAction)
                .fixedSize()
        }
    }

    func moveDown() -> KeyPress.Result {
        focusGrid()
        return .handled
    }

    /// Return or Down in the filter field moves to the grid.
    func focusGrid() {
        filterFocus.wrappedValue = .grid
    }

    @ViewBuilder func copyItems(_ format: TableExport.Format) -> some View {
        Button("Selection as \(format.title)", action: TableCopy(model: model, format: format, everything: false).run)
        Button("All as \(format.title)", action: TableCopy(model: model, format: format, everything: true).run)
    }
}

/// One Copy menu item's action.
@MainActor
struct TableCopy {
    let model: TableViewerModel
    let format: TableExport.Format
    let everything: Bool

    func run() {
        model.copy(format, everything: everything)
    }
}

/// A header cell: its text and sort arrow (a click sorts), and a handle on its right edge
/// that resizes the column.
struct TableViewerHeaderCell: View {
    let model: TableViewerModel
    let column: Int
    @State private var dragStart: CGFloat?

    var body: some View {
        Button(action: sort) {
            TableCellView(table: model.table, row: -1, column: column, tintsHeader: false)
                .frame(width: max(model.widths[column] - TableViewerModel.sortRoom, 0))
                .padding(.trailing, TableViewerModel.sortRoom)
                .overlay(alignment: .topTrailing) {
                    if let symbol = Self.sortSymbol(model.sort, column: column) {
                        Image(systemName: symbol)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.accent)
                            .padding(.top, Metrics.sm)
                            .padding(.trailing, Metrics.sm)
                    }
                }
                .background { Rectangle().fill(Palette.neutralSoft) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: model.widths[column])
        .frame(maxHeight: .infinity)
        .overlay(alignment: .trailing) { handle }
        .help("Sort by this column")
        .accessibilityHint("Sorts by this column")
    }

    private var handle: some View {
        Rectangle()
            .fill(Palette.stroke)
            .frame(width: 1)
            .frame(width: TableViewerSheet.handleWidth, alignment: .trailing)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1).onChanged(dragged).onEnded(dragEnded))
            .accessibilityHidden(true)
    }

    func sort() {
        model.toggleSort(column)
    }

    func dragged(_ value: some DragTranslation) {
        drag(by: value.translation.width)
    }

    func dragEnded(_ value: some DragTranslation) {
        dragStart = nil
    }

    /// The column's width at the drag's start plus `offset`.
    func drag(by offset: CGFloat) {
        let start = dragStart ?? model.widths[column]
        dragStart = start
        model.resize(column, to: start + offset)
    }

    static func sortSymbol(_ sort: TableSort?, column: Int) -> String? {
        guard let sort, sort.column == column else { return nil }
        return sort.ascending ? "chevron.up" : "chevron.down"
    }
}

/// A body cell of the full view: selected cells tinted, the cursor's outlined. A click
/// selects it; ⇧-click extends the selection.
struct TableViewerCell: View {
    let model: TableViewerModel
    let position: TableCellPosition
    /// Called after a click, to move keyboard focus to the grid.
    var focus: () -> Void = {}

    var body: some View {
        let isCursor = model.cursor == position
        TableCellView(table: model.table, row: model.order[position.row], column: position.column)
            .background { Rectangle().fill(model.isSelected(position) ? Palette.accentSoft : Color.clear) }
            .overlay { if isCursor { Rectangle().strokeBorder(Palette.accent, lineWidth: 1.5) } }
            .frame(width: model.widths[position.column])
            .contentShape(Rectangle())
            .onTapGesture(perform: click)
            .accessibilityAddTraits(model.isSelected(position) ? .isSelected : [])
    }

    func click() {
        select(extending: NSEvent.modifierFlags.contains(.shift))
        focus()
    }

    func select(extending: Bool) {
        model.select(position, extending: extending)
    }
}

/// What a column's resize drag reads of a drag: its translation.
protocol DragTranslation {
    var translation: CGSize { get }
}

extension DragGesture.Value: DragTranslation {}
