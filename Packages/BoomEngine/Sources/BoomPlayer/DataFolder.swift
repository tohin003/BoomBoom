import Foundation

/// The name of one of the app's folders. The Mac app is not sandboxed, so copies with different identifiers share the
/// listener's Library: the one other people download has folders of its own, beside a copy built on the same Mac.
public func dataFolderName(_ name: String, for bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String {
    bundleIdentifier == "io.github.boomboom.app.mac" ? name + " App" : name
}
