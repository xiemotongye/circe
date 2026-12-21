//
//  CRCIpa.swift
//  Circe
//
//  Created by huangyimin on 2024/4/25.
//

import Foundation

/// Converts an unpacked arm64 iOS app (an IPA directory or a `Payload` directory)
/// to arm64 iOS Simulator in place.
///
/// Every bundle is handled recursively: the app itself, `Frameworks/*.framework`,
/// `Frameworks/*.dylib`, `PlugIns/*.appex` and `Extensions/*.appex`, including the
/// `Frameworks` nested inside each extension. Mach-O binaries are rewritten without
/// signing, `embedded.mobileprovision` is removed, and signing then runs once per
/// bundle from the innermost outwards, so each outer seal covers the already
/// converted inner bundles.
///
/// Entitlements are not carried over: bundles are re-signed ad-hoc without them.
class CRCIpa {
    private static let fileManager = FileManager.default

    static func convertIpa(_ path: String) throws {
        let payloadPath = fileManager.fileExists(atPath: path + "/Payload") ? path + "/Payload" : path
        let appPaths = try fileManager.contentsOfDirectory(atPath: payloadPath)
            .filter { $0.hasSuffix(".app") }
            .sorted()
            .map { payloadPath + "/" + $0 }
        if appPaths.isEmpty {
            throw CRCError.appNotfound
        }
        for appPath in appPaths {
            try convertBundle(appPath)
        }
    }

    /// Converts the bundle at `bundlePath` and everything nested in it, then signs it.
    private static func convertBundle(_ bundlePath: String) throws {
        for nested in try nestedBundles(of: bundlePath) {
            try convertBundle(nested)
        }
        for dylib in try nestedDylibs(of: bundlePath) {
            try CRCMacho.convertMacho(dylib)
        }

        let infoPlistPath = bundlePath + "/Info.plist"
        let executable = try bundleExecutable(bundlePath, infoPlistPath: infoPlistPath)
        try CRCMacho.convertMacho(bundlePath + "/" + executable, sign: false)
        if fileManager.fileExists(atPath: infoPlistPath) {
            try CRCInfoPlist.convertInfoPlist(infoPlistPath)
        }

        let provisionPath = bundlePath + "/embedded.mobileprovision"
        if fileManager.fileExists(atPath: provisionPath) {
            try fileManager.removeItem(atPath: provisionPath)
        }

        try CRCShell.signBundle(URL(fileURLWithPath: bundlePath))
    }

    /// Bundles directly nested in `bundlePath` that need their own conversion and seal.
    private static func nestedBundles(of bundlePath: String) throws -> [String] {
        let locations: [(dir: String, suffix: String)] = [
            ("Frameworks", ".framework"),
            ("PlugIns", ".appex"),
            ("Extensions", ".appex"),
        ]
        var result: [String] = []
        for location in locations {
            let dir = bundlePath + "/" + location.dir
            guard isDirectory(dir) else { continue }
            result += try fileManager.contentsOfDirectory(atPath: dir)
                .filter { $0.hasSuffix(location.suffix) }
                .sorted()
                .map { dir + "/" + $0 }
        }
        return result
    }

    /// Loose dylibs in the bundle's `Frameworks` directory (e.g. Swift runtime libraries).
    private static func nestedDylibs(of bundlePath: String) throws -> [String] {
        let dir = bundlePath + "/Frameworks"
        guard isDirectory(dir) else { return [] }
        return try fileManager.contentsOfDirectory(atPath: dir)
            .filter { $0.hasSuffix(".dylib") }
            .sorted()
            .map { dir + "/" + $0 }
    }

    /// The bundle's main executable: `CFBundleExecutable`, or the bundle name without
    /// its extension when the plist does not say.
    private static func bundleExecutable(_ bundlePath: String, infoPlistPath: String) throws -> String {
        var executable = ""
        if fileManager.fileExists(atPath: infoPlistPath) {
            executable = CRCInfoPlist(contentsOf: URL(fileURLWithPath: infoPlistPath)).executableName
        }
        if executable.isEmpty {
            executable = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
        }
        guard fileManager.fileExists(atPath: bundlePath + "/" + executable) else {
            throw "Executable '\(executable)' not found in \(bundlePath)"
        }
        return executable
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
