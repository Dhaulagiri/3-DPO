// The window: an AppKit shell (window controller, split view, toolbar, menu bar) around SwiftUI
// panes. Views read `Core.DesignState` and call `Core.DesignActions`; this module never imports
// Session. The way in is `DesignWindowController` for a window and `MainMenu` for the menu bar.
// `Places.swift` lists where views from Attribution/, Handoff/ and Settings/ go.
