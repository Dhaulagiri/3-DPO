import AppKit
import SwiftUI

/// The window's three panes: the iterations, the part, and the inspector.
final class DesignSplitViewController: NSSplitViewController {
    private let model: WindowModel
    let sidebarItem: NSSplitViewItem
    let partItem: NSSplitViewItem
    let inspectorItem: NSSplitViewItem
    /// Set while the panes are being put where `model.layout` says, so that the positions passed
    /// through on the way are not taken for the user's.
    private var isApplying = false
    private var widthIsRestored = false

    init(model: WindowModel) {
        self.model = model
        func host(_ view: some View) -> NSViewController {
            let controller = NSHostingController(rootView: view.environment(\.look, model.look))
            controller.sizingOptions = []
            return controller
        }
        sidebarItem = NSSplitViewItem(sidebarWithViewController: host(IterationList(model: model)))
        sidebarItem.minimumThickness = WindowLayout.sidebarWidths.lowerBound
        sidebarItem.maximumThickness = WindowLayout.sidebarWidths.upperBound
        sidebarItem.isCollapsed = !model.layout.sidebarShown
        partItem = NSSplitViewItem(viewController: host(PartArea(model: model)))
        partItem.minimumThickness = WindowLayout.minimumPartWidth
        // The part is drawn on under the sidebar and the inspector.
        partItem.automaticallyAdjustsSafeAreaInsets = true
        inspectorItem = NSSplitViewItem(inspectorWithViewController: host(InspectorView(model: model)))
        inspectorItem.minimumThickness = WindowLayout.inspectorWidths.lowerBound
        inspectorItem.maximumThickness = WindowLayout.inspectorWidths.upperBound
        inspectorItem.isCollapsed = !model.layout.inspectorShown
        super.init(nibName: nil, bundle: nil)
        splitViewItems = [sidebarItem, partItem, inspectorItem]
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows and hides the panes as `model.layout` says.
    func applyLayout() {
        isApplying = true
        if sidebarItem.isCollapsed == model.layout.sidebarShown { sidebarItem.isCollapsed.toggle() }
        if inspectorItem.isCollapsed == model.layout.inspectorShown {
            inspectorItem.isCollapsed.toggle()
            if model.layout.inspectorShown { widthIsRestored = false }
        }
        isApplying = false
        view.needsLayout = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !widthIsRestored, !inspectorItem.isCollapsed, splitView.bounds.width > 0 else { return }
        isApplying = true
        let range = WindowLayout.inspectorWidths
        let width = min(max(model.layout.inspectorWidth, range.lowerBound), range.upperBound)
        splitView.setPosition(splitView.bounds.width - width, ofDividerAt: 1)
        isApplying = false
        widthIsRestored = true
    }

    /// Follows the dividers, including a pane dragged shut.
    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard !isApplying, widthIsRestored else { return }
        var layout = model.layout
        layout.sidebarShown = !sidebarItem.isCollapsed
        layout.inspectorShown = !inspectorItem.isCollapsed
        if !inspectorItem.isCollapsed { layout.inspectorWidth = inspectorItem.viewController.view.frame.width }
        if layout != model.layout { model.layout = layout }
    }

    // The standard toolbar buttons send these.
    override func toggleSidebar(_ sender: Any?) { model.perform(.toggleSidebar) }
    override func toggleInspector(_ sender: Any?) { model.perform(.toggleInspector) }
}
