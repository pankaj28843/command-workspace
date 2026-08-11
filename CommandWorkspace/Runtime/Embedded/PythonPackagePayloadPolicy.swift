import Foundation

/// Converts executable text shipped by pure-Python packages into inert package
/// data and rejects payload shapes that cannot be activated safely on iOS.
struct PythonPackagePayloadPolicy {
    private static let maximumExecutableTextSize = 4 * 1024 * 1024

    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func prepareForActivation(at root: URL) throws {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw PythonPackageStoreError.invalidState
        }

        let stagingRoot = root.standardizedFileURL.path
        for item in enumerator {
            guard let url = item as? URL else { continue }
            let normalizedPath = url.standardizedFileURL.path
            guard normalizedPath.hasPrefix(stagingRoot + "/") else {
                throw PythonPackageStoreError.incompatiblePayload("path escapes staging: \(url.lastPathComponent)")
            }

            let relativePath = String(normalizedPath.dropFirst(stagingRoot.count + 1))
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey
                ])
            } catch {
                throw PythonPackageStoreError.invalidState
            }

            if values.isSymbolicLink == true {
                throw PythonPackageStoreError.incompatiblePayload("symbolic link: \(relativePath)")
            }

            try rejectUnsupportedName(url.lastPathComponent, relativePath: relativePath)

            if values.isDirectory == true {
                continue
            }
            guard values.isRegularFile == true else {
                throw PythonPackageStoreError.incompatiblePayload(
                    "unsupported filesystem entry: \(relativePath)"
                )
            }

            do {
                if try hasExecutableSignature(at: url) {
                    throw PythonPackageStoreError.incompatiblePayload("executable payload: \(relativePath)")
                }

                let attributes = try fileManager.attributesOfItem(atPath: url.path)
                guard let permissions = attributes[.posixPermissions] as? NSNumber else {
                    throw PythonPackageStoreError.invalidState
                }
                if permissions.intValue & 0o111 != 0 {
                    guard try isNormalizableExecutableText(at: url, relativePath: relativePath) else {
                        throw PythonPackageStoreError.incompatiblePayload("executable file: \(relativePath)")
                    }
                    try fileManager.setAttributes(
                        [.posixPermissions: permissions.intValue & ~0o111],
                        ofItemAtPath: url.path
                    )
                }
            } catch let error as PythonPackageStoreError {
                throw error
            } catch {
                throw PythonPackageStoreError.invalidState
            }
        }
    }

    private func rejectUnsupportedName(_ rawName: String, relativePath: String) throws {
        let name = rawName.lowercased()
        if name.hasSuffix(".pth") || name == "sitecustomize.py" || name == "usercustomize.py" {
            throw PythonPackageStoreError.incompatiblePayload("startup hook: \(relativePath)")
        }

        let executableExtensions = [
            ".so", ".dylib", ".dll", ".exe", ".framework", ".fwork", ".a", ".o"
        ]
        if executableExtensions.contains(where: { name.hasSuffix($0) }) || name.contains(".so.") {
            throw PythonPackageStoreError.incompatiblePayload("native extension: \(relativePath)")
        }
    }

    private func isNormalizableExecutableText(at url: URL, relativePath: String) throws -> Bool {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber,
              size.intValue <= Self.maximumExecutableTextSize else {
            return false
        }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            return false
        }

        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard components.first == "bin" else { return true }
        return components.count == 2 && text.hasPrefix("#!") && text.firstIndex(of: "\n") != nil
    }

    private func hasExecutableSignature(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let prefix = Array((try handle.read(upToCount: 4) ?? Data()).prefix(4))
        guard prefix.count == 4 else { return false }

        return prefix == [0x7f, 0x45, 0x4c, 0x46] ||
            prefix.starts(with: [0x4d, 0x5a]) ||
            prefix == [0xfe, 0xed, 0xfa, 0xce] ||
            prefix == [0xce, 0xfa, 0xed, 0xfe] ||
            prefix == [0xfe, 0xed, 0xfa, 0xcf] ||
            prefix == [0xcf, 0xfa, 0xed, 0xfe] ||
            prefix == [0xca, 0xfe, 0xba, 0xbe] ||
            prefix == [0xbe, 0xba, 0xfe, 0xca]
    }
}
