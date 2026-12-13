import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A VM dragged inside the Virtual Machines list (declared in Info.plist).
    static let ladaVirtualMachine = UTType(exportedAs: "app.lada.desktop.virtual-machine")
}

/// What a VM row drags: its id, nothing else.
struct VMDragItem: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .ladaVirtualMachine)
    }
}

/// A folder row: disclosure, name (or the rename field), how many VMs and how many run. Dropping a
/// VM on it moves the VM into the folder.
struct VMFolderHeader: View {
    let folder: VMFolder
    let total: Int
    let running: Int
    let accent: Color
    /// A VM is being dragged over the row.
    let isTargeted: Bool
    @Binding var renameText: String
    let isRenaming: Bool
    var onToggle: () -> Void
    var onCommitRename: () -> Void
    var onCancelRename: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(folder.collapsed ? 0 : 90))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(NordicTheme.secondaryText)
            .help(folder.collapsed ? "Show the VMs in “\(folder.name)”" : "Hide the VMs in “\(folder.name)”")
            .accessibilityLabel(folder.collapsed ? "Expand \(folder.name)" : "Collapse \(folder.name)")
            .accessibilityIdentifier(AccessibilityID.vmFolderDisclosure)

            Image(systemName: isTargeted ? "folder.fill.badge.plus" : (folder.collapsed ? "folder" : "folder.fill"))
                .font(.system(size: 13))
                .foregroundStyle(accent)
                .frame(width: 18)

            if isRenaming {
                TextField("Folder name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, weight: .semibold))
                    .focused($fieldFocused)
                    .onSubmit(onCommitRename)
                    .onExitCommand(perform: onCancelRename)
                    .onAppear { fieldFocused = true }
                    .onChange(of: fieldFocused) { _, focused in if !focused { onCommitRename() } }
                    .accessibilityIdentifier(AccessibilityID.vmFolderNameField)
            } else {
                Text(folder.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NordicTheme.primaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(VMFolderLayout.countText(total: total, running: running))
                .font(.system(size: 11))
                .foregroundStyle(NordicTheme.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 36)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isTargeted ? accent.opacity(0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isTargeted ? accent : Color.clear, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.vmFolderRow)
    }
}

/// "Not in a Folder": the top level, as a drop target for VMs dragged out of a folder.
struct VMTopLevelHeader: View {
    let count: Int
    let accent: Color
    let isTargeted: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "tray")
                .font(.system(size: 12))
                .foregroundStyle(NordicTheme.secondaryText)
                .frame(width: 18)
            Text("NOT IN A FOLDER")
                .font(NordicTheme.sectionHeaderFont)
                .tracking(0.6)
                .foregroundStyle(NordicTheme.secondaryText)
            Spacer()
            if count == 0 {
                Text("Drag a VM here to take it out of its folder")
                    .font(.system(size: 11))
                    .foregroundStyle(NordicTheme.secondaryText)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 32)
        .background(RoundedRectangle(cornerRadius: 8).fill(isTargeted ? accent.opacity(0.16) : Color.clear))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isTargeted ? accent : Color.clear, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        )
        .contentShape(Rectangle())
        .accessibilityIdentifier(AccessibilityID.vmFolderTopLevel)
    }
}
