import SwiftUI

/// A section of the Design segment that folds away under its header. A folded header says in a few
/// words what is inside. Something wrong opens the section by itself; the user can fold it again,
/// and it stays folded until something else is wrong.
struct FoldingSection<Content: View, Footer: View>: View {
    let model: WindowModel
    /// What the choice to open or fold is remembered by.
    let id: String
    let title: String
    var summary: String?
    /// What is wrong in the section, or `nil`. Another text is another thing wrong.
    var problem: String?
    var startsOpen = true
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    private var isOpen: Bool { model.isOpen(id, startsOpen: startsOpen, problem: problem) }

    var body: some View {
        Section {
            if isOpen { content }
        } header: {
            Button { model.fold(id, startsOpen: startsOpen, problem: problem) } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.forward").imageScale(.small).foregroundStyle(Color.secondary)
                        .frame(width: 12)
                    Text(title).font(.headline).foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    if !isOpen, let summary { Text(summary).foregroundStyle(Color.secondary).lineLimit(1) }
                }
                // Left to the form, headers with no rows between them come out in different sizes and grays.
                .font(.body)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isOpen ? "Shown" : ["Hidden", summary].compactMap(\.self).joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("section-\(id)")
            // Once it is put right, the same thing going wrong again opens the section again.
            .onChange(of: problem) { if problem == nil { model.forget(problemIn: id) } }
        } footer: {
            if isOpen { footer }
        }
    }
}

extension FoldingSection where Footer == EmptyView {
    init(model: WindowModel, id: String, title: String, summary: String? = nil, problem: String? = nil, startsOpen: Bool = true,
         @ViewBuilder content: () -> Content) {
        self.init(model: model, id: id, title: title, summary: summary, problem: problem, startsOpen: startsOpen,
                  content: content, footer: { EmptyView() })
    }
}

extension WindowModel {
    func isOpen(_ section: String, startsOpen: Bool, problem: String?) -> Bool {
        if let problem, foldedProblems[section] != problem { return true }
        return layout.openSections?[section] ?? startsOpen
    }

    func fold(_ section: String, startsOpen: Bool, problem: String?) {
        let open = !isOpen(section, startsOpen: startsOpen, problem: problem)
        layout.openSections = (layout.openSections ?? [:]).merging([section: open]) { $1 }
        foldedProblems[section] = open ? nil : problem
    }

    func forget(problemIn section: String) { foldedProblems[section] = nil }
}
