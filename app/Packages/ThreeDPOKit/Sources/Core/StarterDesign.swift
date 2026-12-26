import Foundation

/// A ready-made design that a new window offers. The toolkit has them and gives them to the app
/// with its templates; once opened, one is a design like any other.
public struct StarterDesign: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// "Wall hook", as the user sees it.
    public var name: String
    /// Its `part.py`.
    public var code: String
    /// What it looks like, as PNG data with nothing behind the object.
    public var picture: Data

    public init(id: String, name: String, code: String, picture: Data) {
        self.id = id
        self.name = name
        self.code = code
        self.picture = picture
    }
}
