import Foundation

/// What a VM Library page card shows for one image. Built on `VMLibraryRow`, so the cards and the
/// Settings → VM Images table share the same status, size and actions.
struct VMLibraryCardModel: Identifiable, Equatable {
    enum Group: String, CaseIterable, Equatable {
        case macOS, linux, custom

        var title: String {
            switch self {
            case .macOS: return "macOS"
            case .linux: return "Linux"
            case .custom: return "Custom"
            }
        }
    }

    enum Badge: Equatable {
        case downloaded, inLibrary, downloading(Double), failed, missing, duplicate, unavailable

        var title: String {
            switch self {
            case .downloaded: return "Downloaded"
            case .inLibrary: return "In library"
            case .downloading(let progress): return "Downloading \(Int((progress * 100).rounded()))%"
            case .failed: return "Download failed"
            case .missing: return "Missing"
            case .duplicate: return "Duplicate"
            case .unavailable: return "Not available right now"
            }
        }
    }

    enum Action: Equatable {
        case library(VMLibraryAction)
        case useForNewVM(VMImageChoice)
        case showInFinder(UUID)
        case copyURL(URL)

        var title: String {
            switch self {
            case .library(let action): return action.title
            case .useForNewVM: return "Use for New VM…"
            case .showInFinder: return "Show in Finder"
            case .copyURL: return "Copy URL"
            }
        }

        var isDestructive: Bool {
            if case .library(let action) = self { return action.isDestructive }
            return false
        }
    }

    let id: String
    let title: String
    let description: String
    let metaLine: String
    let badge: Badge?
    /// 0...1 while downloading.
    let progress: Double?
    let primary: Action?
    let secondary: [Action]
    let group: Group
    let isDimmed: Bool
    let row: VMLibraryRow

    init(row: VMLibraryRow) {
        self.row = row
        id = row.id
        title = row.title
        progress = row.progress
        isDimmed = row.status == .unavailable
        let entry = row.image.libraryEntry
        group = entry?.isCustom == true ? .custom : (row.image.kind == .macOS ? .macOS : .linux)

        switch row.status {
        case .downloaded: badge = .downloaded
        case .inLibrary: badge = row.isDuplicate ? .duplicate : .inLibrary
        case .download: badge = nil
        case .downloading(let value): badge = .downloading(value)
        case .failed: badge = .failed
        case .missing: badge = .missing
        case .unavailable: badge = .unavailable
        }

        switch row.status {
        case .failed(let reason): description = reason
        case .missing: description = row.statusText
        default:
            description = row.isDuplicate ? VMLibraryModel.duplicateText : (row.image.detail ?? row.image.kind.displayName)
        }

        // Architecture only where Låda knows it: its catalog images and macOS restore images
        // (Apple silicon only), and only once something about the image was reported.
        let version = row.version.flatMap { $0.isEmpty ? nil : $0 }
        let knownArm64 = (row.image.catalogID != nil || row.image.kind == .macOS) && entry?.isCustom != true
        let reported = [version, row.sizeText].compactMap { $0 }
        metaLine = (reported.isEmpty ? [] : reported + (knownArm64 ? ["arm64"] : [])).joined(separator: " · ")

        var actions = row.actions.map(Action.library)
        var extra: [Action] = []
        if row.status.isReady, let choice = row.image.choice {
            actions.insert(.useForNewVM(choice), at: 0)
            if let entry { extra.append(.showInFinder(entry.id)) }
        }
        if let url = row.downloadURL { extra.append(.copyURL(url)) }
        primary = actions.first
        secondary = Array(actions.dropFirst()) + extra
    }

    /// Cards in macOS, Linux, Custom order; groups without cards are left out.
    static func groups(_ cards: [VMLibraryCardModel]) -> [(group: Group, cards: [VMLibraryCardModel])] {
        Group.allCases.compactMap { group in
            let members = cards.filter { $0.group == group }
            return members.isEmpty ? nil : (group, members)
        }
    }
}
