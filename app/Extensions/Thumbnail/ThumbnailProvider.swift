import Core
import Foundation
import QuickLookThumbnailing

/// The Finder icon of a saved design: the picture the document keeps for this at a fixed path.
/// Nothing else in the package is read, so this is quick and cannot fail on what is in there. A
/// design without a picture gets the document's ordinary icon.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        let picture = request.fileURL.appending(path: PackageLayout.quickLookPreview)
        guard FileManager.default.isReadableFile(atPath: picture.path(percentEncoded: false)) else {
            return handler(nil, CocoaError(.fileNoSuchFile))
        }
        handler(QLThumbnailReply(imageFileURL: picture), nil)
    }
}
