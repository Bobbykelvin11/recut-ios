import Foundation

enum Storage {
    static func dir(_ u: URL) -> URL {
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Imported videos and sounds (kept out of the Files app).
    static var importsDir: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return dir(lib.appendingPathComponent("Imports", isDirectory: true))
    }

    static var workDir: URL { dir(FileManager.default.temporaryDirectory.appendingPathComponent("Work", isDirectory: true)) }

    /// Shows in the Files app as On My iPhone > ReCut.
    static var exportsDir: URL { documents }

    static func importCopy(of src: URL) throws -> URL {
        let folder = dir(importsDir.appendingPathComponent(UUID().uuidString, isDirectory: true))
        let name = src.lastPathComponent.isEmpty ? "media.mov" : src.lastPathComponent
        let dest = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: src, to: dest)
        return dest
    }

    static func newWorkFile(_ ext: String) -> URL {
        workDir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}
