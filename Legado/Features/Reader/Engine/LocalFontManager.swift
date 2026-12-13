import CoreText
import Foundation
import UIKit
import UniformTypeIdentifiers

/// 本机已安装系统字体描述模型（运行时从 UIFont.familyNames 真实检测，绝不包含缺失字体）
public struct SystemFontOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let postScriptName: String

    public init(displayName: String, postScriptName: String) {
        self.id = postScriptName
        self.displayName = displayName
        self.postScriptName = postScriptName
    }
}

/// 已导入的本地字体描述模型
public struct ImportedFont: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let displayName: String
    public let postScriptName: String
    public let fileName: String

    public init(
        id: String,
        displayName: String,
        postScriptName: String,
        fileName: String) {
        self.id = id
        self.displayName = displayName
        self.postScriptName = postScriptName
        self.fileName = fileName
    }
}

/// 本地字体导入错误定义
public enum LocalFontImportError: LocalizedError, Sendable {
    case unsupportedFormat(String)
    case unreadableFile
    case invalidFontFile
    case registrationFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(ext):
            return "暂不支持 .\(ext) 格式，请选择 TTF / OTF / TTC 字体文件"

        case .unreadableFile:
            return "无法读取所选字体文件"

        case .invalidFontFile:
            return "无法解析字体信息，请确认文件为有效的字体文件"

        case let .registrationFailed(reason):
            return "注册字体失败: \(reason)"
        }
    }
}

/// 本地自定义字体管理器（持久化存于 Documents/Fonts，支持通过文件 App 或系统选择器导入）
public final class LocalFontManager: @unchecked Sendable {
    public static let shared = LocalFontManager()

    private static let supportedExtensions: Set<String> = ["ttf", "otf", "ttc", "otc"]
    private static let maxFontFileBytes = 64 * 1024 * 1024
    private static let systemFontsLock = NSLock()
    private nonisolated(unsafe) static var cachedSystemFonts: [SystemFontOption]?

    public static var allowedContentTypes: [UTType] {
        var types: [UTType] = [.font, .data]
        for ext in ["ttf", "otf", "ttc"] {
            if let utType = UTType(filenameExtension: ext) {
                types.insert(utType, at: 0)
            }
        }
        return types
    }

    private struct CachedFontEntry {
        let fileSize: Int
        let modificationDate: Date?
        let fonts: [ImportedFont]
    }

    private let fileManager: FileManager
    private let fontsDirectory: URL
    private let scanLock = NSLock()
    private let registeredLock = NSLock()
    private var registeredFontsByPath: [String: CachedFontEntry] = [:]
    private var hasScannedDirectory = false

    public init(
        fileManager: FileManager = .default,
        fontsDirectory: URL? = nil) {
        self.fileManager = fileManager
        if let fontsDirectory {
            self.fontsDirectory = fontsDirectory
        } else {
            let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.fontsDirectory = docs.appendingPathComponent("Fonts", isDirectory: true)
        }
    }

    /// 确保 Documents/Fonts 目录存在（同时暴露于 iOS 文件 App）
    public func ensureFontsDirectoryExists() {
        if !fileManager.fileExists(atPath: fontsDirectory.path) {
            try? fileManager.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
        }
    }

    /// 启动时自动扫描并注册 Documents/Fonts 下全部字体文件
    @discardableResult
    public func registerAllStoredFonts() -> [ImportedFont] {
        scanLock.lock()
        defer { scanLock.unlock() }
        ensureFontsDirectoryExists()
        guard let urls = try? fileManager.contentsOfDirectory(
            at: fontsDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]) else {
            return []
        }

        var loaded: [ImportedFont] = []
        var activePaths = Set<String>()
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }
            activePaths.insert(url.path)
            loaded.append(contentsOf: registerFontFile(at: url))
        }
        pruneStaleCacheEntries(keeping: activePaths)
        registeredLock.lock()
        hasScannedDirectory = true
        registeredLock.unlock()
        return loaded.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// 获取全部已导入字体列表（自动发现通过文件 App 拖入的新字体）
    public func listImportedFonts() -> [ImportedFont] {
        registerAllStoredFonts()
    }

    /// 是否已完成至少一次字体目录磁盘扫描
    public var hasScannedStoredFonts: Bool {
        registeredLock.lock()
        defer { registeredLock.unlock() }
        return hasScannedDirectory
    }

    /// 零磁盘 I/O 读取内存中已缓存的导入字体列表（用于主线程首屏瞬间渲染）
    public func cachedImportedFonts() -> [ImportedFont] {
        registeredLock.lock()
        let snapshot = registeredFontsByPath.values.flatMap(\.fonts)
        registeredLock.unlock()
        return snapshot.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// 实时枚举当前设备真实存在的内置字体（进程内缓存，优先排布常用中文/衬线字体）
    public func listAvailableSystemFonts() -> [SystemFontOption] {
        Self.systemFontsLock.lock()
        defer { Self.systemFontsLock.unlock() }
        if let cached = Self.cachedSystemFonts {
            return cached
        }
        let options = buildSystemFontOptions()
        Self.cachedSystemFonts = options
        return options
    }

    private func buildSystemFontOptions() -> [SystemFontOption] {
        let preferredFamilies = [
            "PingFang SC", "Hiragino Sans", "Heiti SC", "Songti SC", "Kaiti SC",
            "STSong", "STKaiti", "Georgia", "Baskerville", "Palatino",
            "Charter", "Avenir Next", "Helvetica Neue",
        ]
        let allFamilyNames = UIFont.familyNames
        let installedSet = Set(allFamilyNames)
        var orderedFamilies = preferredFamilies.filter { installedSet.contains($0) }
        let addedSet = Set(orderedFamilies)
        let remaining = allFamilyNames
            .filter { !addedSet.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        orderedFamilies.append(contentsOf: remaining)

        var options: [SystemFontOption] = []
        var seenPostScript = Set<String>()
        for family in orderedFamilies {
            let fontNames = UIFont.fontNames(forFamilyName: family)
            guard let regularName = pickRegularFontName(from: fontNames),
                  !seenPostScript.contains(regularName),
                  UIFont(name: regularName, size: 16) != nil else {
                continue
            }
            seenPostScript.insert(regularName)
            options.append(SystemFontOption(
                displayName: localizedFamilyLabel(family),
                postScriptName: regularName))
        }
        return options
    }

    private func pickRegularFontName(from names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        if let exact = names.first(where: {
            $0.hasSuffix("-Regular") || $0.hasSuffix("Regular") || $0.hasSuffix("-W3")
        }) {
            return exact
        }
        if let nonBoldItalic = names.first(where: {
            let lower = $0.lowercased()
            return !lower.contains("bold") && !lower.contains("italic") && !lower.contains("oblique")
                && !lower.contains("light") && !lower.contains("thin") && !lower.contains("ultralight")
        }) {
            return nonBoldItalic
        }
        return names.first
    }

    private func localizedFamilyLabel(_ family: String) -> String {
        switch family {
        case "PingFang SC": return "苹方简体 (PingFang SC)"
        case "Hiragino Sans": return "冬青黑体 (Hiragino Sans)"
        case "Heiti SC": return "华文黑体 (Heiti SC)"
        case "Songti SC": return "华文宋体 (Songti SC)"
        case "Kaiti SC": return "华文楷体 (Kaiti SC)"
        default: return family
        }
    }

    /// 导入并立即注册本地字体文件（TTF / OTF / TTC，支持 TTC/OTC 多字重集合）
    public func importFonts(from sourceUrl: URL) throws -> [ImportedFont] {
        try importFonts(from: sourceUrl, cleanupStaging: true)
    }

    /// 批量导入字体时可通过 `cleanupStaging: false` 保留暂存目录，并在循环结束后统一清理
    public func importFonts(from sourceUrl: URL, cleanupStaging: Bool) throws -> [ImportedFont] {
        let ext = sourceUrl.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw LocalFontImportError.unsupportedFormat(ext)
        }

        let accessing = sourceUrl.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                sourceUrl.stopAccessingSecurityScopedResource()
            }
            if cleanupStaging {
                cleanupStagingFile(at: sourceUrl)
            }
        }

        ensureFontsDirectoryExists()
        let fileName = sourceUrl.lastPathComponent
        guard let destUrl = safeFontUrl(fileName: fileName) else {
            throw LocalFontImportError.unreadableFile
        }
        if let fileSize = (try? sourceUrl.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           fileSize > Self.maxFontFileBytes {
            throw LocalFontImportError.unreadableFile
        }

        let descriptors = try copyAndReplaceFontFile(from: sourceUrl, to: destUrl)
        try registerFontProcessScope(at: destUrl)

        let importedList = descriptors.map { meta in
            ImportedFont(
                id: "\(fileName)#\(meta.postScriptName)",
                displayName: meta.displayName,
                postScriptName: meta.postScriptName,
                fileName: fileName)
        }
        let attrs = fileAttributes(for: destUrl)
        registeredLock.lock()
        registeredFontsByPath[destUrl.path] = CachedFontEntry(
            fileSize: attrs.fileSize,
            modificationDate: attrs.modificationDate,
            fonts: importedList)
        registeredLock.unlock()
        return importedList
    }

    /// 批量清理暂存字体文件及其空暂存目录
    public func cleanupStagingFiles(for urls: [URL]) {
        for url in urls {
            cleanupStagingFile(at: url)
        }
    }

    /// 兼容单字体导入调用签名
    public func importFont(from sourceUrl: URL) throws -> ImportedFont {
        guard let first = try importFonts(from: sourceUrl).first else {
            throw LocalFontImportError.invalidFontFile
        }
        return first
    }

    /// 删除已导入字体并取消注册（校验单层文件名防止路径穿越删库）
    @discardableResult
    public func deleteFont(_ font: ImportedFont) throws -> Set<String> {
        guard let fileUrl = safeFontUrl(fileName: font.fileName) else { return [] }
        registeredLock.lock()
        let removedEntry = registeredFontsByPath.removeValue(forKey: fileUrl.path)
        registeredLock.unlock()
        let removedFonts = removedEntry?.fonts ?? [font]
        if fileManager.fileExists(atPath: fileUrl.path) {
            CTFontManagerUnregisterFontsForURL(fileUrl as CFURL, .process, nil)
            try fileManager.removeItem(at: fileUrl)
        }
        return Set(removedFonts.map(\.postScriptName))
    }
}

private extension LocalFontManager {
    func registerFontProcessScope(at destUrl: URL) throws {
        var cfError: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(destUrl as CFURL, .process, &cfError)
        if !registered, let error = cfError?.takeRetainedValue() {
            let code = CFErrorGetCode(error)
            // kCTFontManagerErrorAlreadyRegistered == 105 视为已注册成功
            if code != CTFontManagerError.alreadyRegistered.rawValue {
                try? fileManager.removeItem(at: destUrl)
                throw LocalFontImportError.registrationFailed(CFErrorCopyDescription(error) as String)
            }
        }
    }

    func safeFontUrl(fileName: String) -> URL? {
        guard !fileName.isEmpty,
              fileName != ".",
              fileName != "..",
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("\0"),
              !fileName.contains("..") else {
            return nil
        }
        let candidate = fontsDirectory.appendingPathComponent(fileName)
        let dirPath = fontsDirectory.standardizedFileURL.path
        let targetPath = candidate.standardizedFileURL.path
        guard targetPath.hasPrefix(dirPath + "/") else { return nil }
        return candidate
    }

    func copyAndReplaceFontFile(
        from sourceUrl: URL,
        to destUrl: URL) throws -> [(postScriptName: String, displayName: String)] {
        let tempDir = fontsDirectory.appendingPathComponent(".staging_\(UUID().uuidString)", isDirectory: true)
        let tempUrl = tempDir.appendingPathComponent(destUrl.lastPathComponent)
        defer { try? fileManager.removeItem(at: tempDir) }

        do {
            try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try fileManager.copyItem(at: sourceUrl, to: tempUrl)
        } catch {
            throw LocalFontImportError.unreadableFile
        }

        let attrs = fileAttributes(for: tempUrl)
        guard attrs.fileSize > 0, attrs.fileSize <= Self.maxFontFileBytes else {
            throw LocalFontImportError.unreadableFile
        }

        let descriptors = extractFontDescriptors(from: tempUrl)
        guard !descriptors.isEmpty else {
            throw LocalFontImportError.invalidFontFile
        }

        if fileManager.fileExists(atPath: destUrl.path) {
            CTFontManagerUnregisterFontsForURL(destUrl as CFURL, .process, nil)
            _ = try fileManager.replaceItemAt(destUrl, withItemAt: tempUrl)
        } else {
            try fileManager.moveItem(at: tempUrl, to: destUrl)
        }
        return descriptors
    }

    func cleanupStagingFile(at sourceUrl: URL) {
        guard sourceUrl.path.contains("LegadoImportStaging") else { return }
        try? fileManager.removeItem(at: sourceUrl)
        let parentDir = sourceUrl.deletingLastPathComponent()
        if parentDir.lastPathComponent != "LegadoImportStaging",
           let remaining = try? fileManager.contentsOfDirectory(atPath: parentDir.path),
           remaining.isEmpty {
            try? fileManager.removeItem(at: parentDir)
        }
    }

    func fileAttributes(for url: URL) -> (fileSize: Int, modificationDate: Date?) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return (values?.fileSize ?? 0, values?.contentModificationDate)
    }

    func registerFontFile(at url: URL) -> [ImportedFont] {
        let attrs = fileAttributes(for: url)
        registeredLock.lock()
        let existing = registeredFontsByPath[url.path]
        if let cached = existing,
           cached.fileSize == attrs.fileSize,
           cached.modificationDate == attrs.modificationDate {
            registeredLock.unlock()
            return cached.fonts
        }
        registeredLock.unlock()

        if existing != nil {
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        }
        let metas = extractFontDescriptors(from: url)
        guard !metas.isEmpty else { return [] }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        let fileName = url.lastPathComponent
        let fonts = metas.map { meta in
            ImportedFont(
                id: "\(fileName)#\(meta.postScriptName)",
                displayName: meta.displayName,
                postScriptName: meta.postScriptName,
                fileName: fileName)
        }
        registeredLock.lock()
        registeredFontsByPath[url.path] = CachedFontEntry(
            fileSize: attrs.fileSize,
            modificationDate: attrs.modificationDate,
            fonts: fonts)
        registeredLock.unlock()
        return fonts
    }

    func pruneStaleCacheEntries(keeping activePaths: Set<String>) {
        var removedPaths: [String] = []
        registeredLock.lock()
        for cachedPath in registeredFontsByPath.keys where !activePaths.contains(cachedPath) {
            registeredFontsByPath.removeValue(forKey: cachedPath)
            removedPaths.append(cachedPath)
        }
        registeredLock.unlock()

        for stalePath in removedPaths {
            CTFontManagerUnregisterFontsForURL(URL(fileURLWithPath: stalePath) as CFURL, .process, nil)
        }
    }

    func extractFontDescriptors(from url: URL) -> [(postScriptName: String, displayName: String)] {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return []
        }
        var results: [(postScriptName: String, displayName: String)] = []
        var seenPostScript = Set<String>()
        for descriptor in descriptors {
            guard let psName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
                  !psName.isEmpty,
                  !seenPostScript.contains(psName) else {
                continue
            }
            seenPostScript.insert(psName)
            let display = (CTFontDescriptorCopyLocalizedAttribute(
                descriptor,
                kCTFontDisplayNameAttribute,
                nil) as? String)
                ?? (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String)
                ?? url.deletingPathExtension().lastPathComponent
            results.append((psName, display))
        }
        return results
    }
}
