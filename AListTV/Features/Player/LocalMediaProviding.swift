import Foundation

/// Files kept on this device for offline playback: the iPhone and iPad
/// downloads. The player plays a local copy instead of streaming it, and uses
/// the local copies of a folder (its subtitles, the next episode) when the
/// server can't be reached.
@MainActor
protocol LocalMediaProviding: AnyObject {
    /// The finished local copy of the file `identity` names, if there is one.
    func localFile(for identity: PlaybackProgressIdentity) -> URL?
    /// The finished local copies inside `folder` for this account, as
    /// listing entries with their virtual paths.
    func localObjects(baseURL: String, username: String, folder: String) -> [AListObject]
}
