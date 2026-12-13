import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A container or stack row dragged inside the Containers list (declared in Info.plist).
    static let ladaContainer = UTType(exportedAs: "app.lada.desktop.container")
}

/// What a container or stack row drags: its list ID (a container ID or `stack:<name>`), nothing else.
struct ContainerDragItem: Codable, Transferable {
    let id: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .ladaContainer)
    }
}

/// A folder's Name cell: the folder icon and its name.
struct ContainerFolderNameCell: View {
    let folder: ContainerFolder
    let accent: Color
    /// Double-click: rename (see `folderCellRenames`).
    var onRename: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: folder.collapsed ? "folder" : "folder.fill")
                .font(.system(size: 12))
                .foregroundStyle(accent)
                .frame(width: 16)
            Text(folder.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NordicTheme.primaryText)
                .lineLimit(1)
                .help("Folder \(folder.name): drag containers or stacks onto it; double-click to rename")
        }
        .folderCellRenames(onRename)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AccessibilityID.containerFolderRow)
    }
}

extension View {
    /// A folder row's cell, in any column: the whole cell width, and a double-click renames the
    /// folder. On the cells, because the table never selects a folder row, so the table's own
    /// double-click action never sees one.
    func folderCellRenames(_ onRename: @escaping () -> Void) -> some View {
        frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count: 2).onEnded { onRename() })
    }
}

/// What the folder name prompt is for.
enum ContainerFolderPrompt: Equatable {
    case new
    case rename(UUID)
}

/// "Not in a Folder": a drop target above the table for taking containers and stacks out of
/// their folders (dropping on a row outside the folders works too).
struct ContainerTopLevelDropBar: View {
    let accent: Color
    var onDrop: (String) -> Void
    @State private var isTargeted = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "tray")
                .font(.system(size: 12))
                .foregroundStyle(isTargeted ? accent : NordicTheme.secondaryText)
                .frame(width: 18)
            Text("Drag a container or stack here to take it out of its folder")
                .font(.system(size: 11))
                .foregroundStyle(NordicTheme.secondaryText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 28)
        .background(RoundedRectangle(cornerRadius: 8).fill(isTargeted ? accent.opacity(0.16) : Color.clear))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isTargeted ? accent : NordicTheme.borderSubtle, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .contentShape(Rectangle())
        .dropDestination(for: ContainerDragItem.self) { items, _ in
            guard let id = items.first?.id else { return false }
            onDrop(id)
            return true
        } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AccessibilityID.containerFolderTopLevel)
    }
}
