import Core
import SwiftUI

/// The files that can be taken out of the design now, at the end of the Design segment. Each row
/// can be dragged to another app, and has buttons that save and share it for whoever does not drag.
struct FilesSection: View {
    let model: WindowModel

    private var files: [DesignFile] { [.model, .cadModel, .printFile].filter(model.sharing.offers) }

    var body: some View {
        if !files.isEmpty {
            FoldingSection(model: model, id: "files", title: "Files", summary: "\(files.count) \(files.count == 1 ? "file" : "files")", startsOpen: false) {
                ForEach(files, id: \.self) { FileRow(file: $0, sharing: model.sharing) }
            } footer: {
                Text("Drag a file to the Finder or to another app, or use its buttons to save or share it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct FileRow: View {
    let file: DesignFile
    let sharing: FileSharing

    var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.title)
                    Text(file.purpose).font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                // One width for all, or a wide symbol pushes its row's title aside.
                Image(systemName: file.symbol).frame(width: 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .overlay { FileDragHandle(fileExtension: file.fileExtension) { sharing.fileToDrag(file) } }
            button("Save \(file.title)", "square.and.arrow.down") { sharing.save(file) }
            button("Share \(file.title)", "square.and.arrow.up") { sharing.share(file) }
        }
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Larger than the symbol, so that it is easy to hit.
            Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(width: 24, height: 24).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
    }
}

extension DesignFile {
    /// What the user reads it as, in the inspector and in the Share menu.
    var title: String {
        switch self {
        case .design: "Design"
        case .designWithoutHistory: "Design Without History"
        case .model: "3D Model (STL)"
        case .cadModel: "CAD Model (STEP)"
        case .printFile: "Print File"
        }
    }

    fileprivate var purpose: String {
        switch self {
        case .design, .designWithoutHistory: "For 3-DPO"
        case .model: "For any slicer"
        case .cadModel: "For other CAD programs"
        case .printFile: "Sliced for the printer"
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .design, .designWithoutHistory: "doc"
        case .model: "cube"
        case .cadModel: "ruler"
        case .printFile: "printer"
        }
    }
}
