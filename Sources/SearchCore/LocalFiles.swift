import Foundation
import Darwin

public enum LocalFiles {
    public static var userHome: URL {
        // NSHomeDirectory is the app container when App Sandbox is enabled.
        if let home = getpwuid(getuid())?.pointee.pw_dir { return URL(fileURLWithPath: String(cString: home), isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public static func isLocal(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.volumeIsLocalKey])
        // Unknown volume locality must not silently allow a network filesystem.
        return values.volumeIsLocal == true
    }

    package static func authorizedFile(at path: String, roots: [String], directory: Bool = false) -> (url: URL, metadata: stat)? {
        let url = URL(fileURLWithPath: path)
        guard roots.contains(where: { (directory && path == $0) || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }),
              let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        var info = stat()
        guard String(cString: resolved) == path,
              lstat(path, &info) == 0, info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              info.st_flags & UInt32(SF_DATALESS) == 0,
              (try? LocalFiles.isLocal(url)) == true else { return nil }
        return (url, info)
    }
}
