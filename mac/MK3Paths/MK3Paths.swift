import Foundation

public enum MK3Paths {
    public static let support = URL.applicationSupportDirectory.appendingPathComponent("MK3Live", isDirectory: true)
    public static let userLibrary = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Music/Ableton/User Library")
}
