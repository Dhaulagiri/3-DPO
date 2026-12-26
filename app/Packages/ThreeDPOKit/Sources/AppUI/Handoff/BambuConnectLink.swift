import Foundation

/// The link that asks Bambu Connect to import a sliced file. It opens Bambu Connect with the
/// file and stops there: the user picks the printer and presses Send. It is the link the toolkit
/// builds (`src/threedpo/connect.py`), and this only builds it. Opening it is `AppSetup.handOff`.
public enum BambuConnectLink {
    public static let scheme = "bambu-connect"

    public static func importing(_ file: URL, named name: String) -> URL? {
        URL(string: "\(scheme)://import-file?path=\(quoted(resolved(file)))&name=\(quoted(name))&version=1.0.0")
    }

    /// The file's own path, with every link in it followed. Foundation's `resolvingSymlinksInPath`
    /// takes "/private" off the front of a path, which the toolkit does not.
    private static func resolved(_ file: URL) -> String {
        guard let path = realpath(file.path(percentEncoded: false), nil) else { return file.standardizedFileURL.path(percentEncoded: false) }
        defer { free(path) }
        return String(cString: path)
    }

    /// Everything but letters, digits and `_.-~` as the percent-encoded bytes of its UTF-8, "/"
    /// included: Python's `quote(text, safe="")`.
    private static func quoted(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~")
}
