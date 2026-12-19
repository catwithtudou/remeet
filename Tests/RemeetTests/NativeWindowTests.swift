import AppKit
import Testing
@testable import Remeet
@testable import RemeetCore

@Suite(.serialized) @MainActor
struct NativeWindowTests {
    @Test func changeDetectionProtectsDraftsAndAcceptsExactReverts() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.change-detection")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let quotes = [Quote(text: "第一条", tags: ["工作"]), Quote(text: "中间", source: "Book"),
                      Quote(text: "最后一条", tags: ["阅读"])]
        let bytes = try JSONEncoder().encode(quotes)
        try model.store.initializeIfMissing(sample: bytes)
        let editor = ContentEditorSession(model: model)
        editor.load()
        let original = editor.drafts
        for index in [0, 2] {
            editor.drafts[index].text += " 未保存"
            #expect(!editor.prepareToClose { .cancel })
            editor.drafts[index] = original[index]
            #expect(!editor.dirty)
            editor.drafts[index].source = "新来源"
            #expect(!editor.prepareToClose { .cancel })
            editor.drafts[index] = original[index]
            // Equivalent pending tags do not change the saved content.
            editor.drafts[index].tagInput = " \(original[index].tags[0])， \n"
            #expect(editor.prepareToClose { Issue.record("Unchanged tags should not ask to save"); return .cancel })
            editor.drafts[index].tagInput += "新增标签"
            #expect(!editor.prepareToClose { .cancel })
            editor.tagFilter = .tag("新增标签")
            editor.selectSearchResult()
            #expect(editor.selectedID == original[index].id)
            editor.drafts[index] = original[index]
            #expect(!editor.dirty)
        }
        editor.tagFilter = .all
        editor.searchText = " \n"
        #expect(editor.filteredDrafts.map(\.id) == original.map(\.id))
        editor.selectedID = original.last?.id
        editor.selectSearchResult()
        #expect(editor.selectedID == original.last?.id)
        editor.searchText = "book"
        editor.selectSearchResult()
        #expect(editor.selectedID == original[1].id)
        editor.addDraft()
        #expect(!editor.prepareToClose { .cancel })
        editor.deleteSelected()
        #expect(!editor.dirty)
        editor.selectedID = original[0].id
        editor.deleteSelected()
        #expect(!editor.prepareToClose { .cancel })
        editor.undoDelete()
        #expect(!editor.dirty)
        #expect(try Data(contentsOf: model.store.fileURL) == bytes)
    }

    @Test(arguments: [false, true])
    func workspaceRecoveryHonorsAllInactiveReasonsAndPause(paused: Bool) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.workspace")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "showIndicator")
        defaults.set(false, forKey: "hoverPresent")
        defaults.set(paused, forKey: "isPaused")
        defaults.set(0, forKey: "frequencyMinutes")
        defaults.set(1, forKey: "customIntervalMinutes")
        var model: RecallModel? = RecallModel(dataDirectory: directory, userDefaults: defaults)
        let isReleased = { [weak model] in model == nil }
        defer {
            model?.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try autoreleasepool {
            let model = try #require(model)
            let original = Data(#"[{"text":"保留的笔记","tags":["示例"]}]"#.utf8)
            try model.store.initializeIfMissing(sample: original)
            model.start()
            model.remindCurrent()
            #expect(model.panel.isPresented == !paused)
            let workspace = NSWorkspace.shared.notificationCenter
            // These are in-process notifications, not real sleep or lock operations.
            workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
            workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
            #expect(!model.canRemind && !model.panel.isPresented && !model.panel.windowIsVisible)
            workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
            #expect(!model.canRemind)
            workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            #expect(!model.canRemind)
            model.remindCurrent()
            #expect(!model.panel.isPresented)
            workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
            #expect(model.canRemind == !paused)
            #expect(model.settings.isPaused == paused && !model.panel.isPresented)
            #expect(try #require(model.nextRecallDate) > Date())
            model.remindCurrent()
            #expect(model.panel.isPresented == !paused)
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            #expect(!model.panel.isPresented)
            #expect(try Data(contentsOf: model.store.fileURL) == original)
            model.shutdown()
            #expect(model.nextRecallDate == nil && !model.panel.windowIsVisible)
            workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
            NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
            #expect(model.nextRecallDate == nil && !model.panel.windowIsVisible)
        }
        model = nil
        #expect(isReleased()) // Observers and timers must not retain a stopped model.
    }

    private func makeEditorFixture(_ name: String) throws -> (model: RecallModel, directory: URL, cleanUp: @MainActor () -> Void) {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite(name)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "hoverPresent")
        defaults.set(false, forKey: "showIndicator")
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        return (model, directory, {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        })
    }

    @Test(arguments: [100, 1_000, 10_000])
    func contentScaleRoundTrip(count: Int) throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.scale")
        defer { cleanUp() }
        let quotes = (0..<count).map {
            Quote(text: "示例笔记 \($0)\n" + String(repeating: "保留原文与上下文。", count: 12),
                  source: "示例来源 \($0 % 20)", tags: ["主题\($0 % 10)", "阅读"])
        }
        try model.store.initializeIfMissing(sample: JSONEncoder().encode(quotes))
        model.start()
        let due = model.nextRecallDate
        let editor = ContentEditorSession(model: model)
        let clock = ContinuousClock()
        let loadTime = clock.measure { editor.load() }
        #expect(editor.loaded && !editor.dirty && editor.drafts.map(\.quote) == quotes)

        // Measure the same derived values used by the editor, with real search and tags.
        editor.searchText = "示例笔记 \(count - 1)\n"
        editor.tagFilter = .tag("主题9")
        let searchTime = clock.measure {
            #expect(editor.filteredDrafts.map(\.quote) == [quotes[count - 1]])
            #expect(editor.availableTags.count == 11)
            #expect(!editor.dirty)
        }
        let incoming = directory.appendingPathComponent("incoming.json")
        let added = Quote(text: "新增的示例笔记", source: "新增来源", tags: ["新增"])
        try JSONEncoder().encode(quotes + [added, added, Quote(text: " \n")]).write(to: incoming)
        let previewTime = clock.measure { editor.previewImport(from: incoming) }
        let preview = try #require(editor.pendingImport?.preview)
        #expect(preview.addedCount == 1 && preview.duplicateCount == count + 1 && preview.blankCount == 1)
        let saveTime = clock.measure { #expect(editor.confirmImport()) }
        let expected = quotes + [added]
        #expect(model.store.quotes == expected && editor.drafts.map(\.quote) == expected)
        #expect(!editor.dirty && model.nextRecallDate == due && !model.panel.isPresented)
        #expect(try model.store.backups().count == 1)

        let exported = directory.appendingPathComponent("exported.json")
        let exportTime = clock.measure { editor.exportSavedContent { exported } }
        #expect(try #require(editor.savedExportResult).get() == exported)
        let bytes = try Data(contentsOf: exported)
        #expect(bytes == (try Data(contentsOf: model.store.fileURL)))
        #expect(try QuoteStore.decode(bytes) == expected)
        // A fresh editor and store must see the same saved data after reopening.
        let reopened = QuoteStore(fileURL: model.store.fileURL)
        #expect(reopened.reload() && reopened.quotes == expected)
        let reopenedEditor = ContentEditorSession(model: model)
        reopenedEditor.load()
        #expect(reopenedEditor.loaded && !reopenedEditor.dirty)
        #expect(reopenedEditor.drafts.map(\.quote) == expected)
        let beforeRepeat = try Data(contentsOf: model.store.fileURL)
        editor.previewImport(from: exported)
        #expect(editor.pendingImport?.preview.addedCount == 0)
        #expect(!editor.confirmImport())
        #expect(try Data(contentsOf: model.store.fileURL) == beforeRepeat)
        #expect(try model.store.backups().count == 1)
        print("Content scale \(count) (Debug, one sample): load=\(loadTime), search/tags/dirty=\(searchTime), preview=\(previewTime), save=\(saveTime), export=\(exportTime)")
    }

    @Test func savedExportIgnoresDraftsAndFiltersAndRoundTripsThroughImport() throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.saved-export")
        defer { cleanUp() }
        let original = Data(#"[ {"text":"第一段\n  第二段 🌱","source":"中文来源","tags":["阅读","工作"],"extra":"保留原字节"}, {"text":"未筛选的笔记"} ]"#.utf8)
        try model.store.initializeIfMissing(sample: original)
        model.start()
        let due = model.nextRecallDate
        let current = model.currentQuote
        let expected = try QuoteStore.decode(original)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.selectedID = editor.drafts.last?.id
        editor.deleteSelected()
        editor.drafts[0].text = "未保存正文"
        editor.drafts[0].tagInput = "未提交标签"
        editor.searchText = "没有匹配"
        editor.tagFilter = .tag("工作")
        editor.selectSearchResult()
        let drafts = editor.drafts.map(\.quote)
        let ids = editor.drafts.map(\.id)
        let output = directory.appendingPathComponent("export.json")
        editor.exportSavedContent { output }
        #expect(try #require(editor.savedExportResult).get() == output)
        #expect(try Data(contentsOf: output) == original)
        #expect(try Data(contentsOf: model.store.fileURL) == original)
        #expect(editor.drafts.map(\.quote) == drafts && editor.drafts.map(\.id) == ids)
        #expect(editor.drafts[0].tagInput == "未提交标签" && editor.dirty && editor.canUndoDelete)
        #expect(editor.searchText == "没有匹配" && editor.tagFilter == .tag("工作") && editor.selectedID == nil)
        #expect(model.store.quotes == expected && model.currentQuote == current && model.nextRecallDate == due)
        #expect(!model.panel.isPresented && editor.draftExportResult == nil)
        #expect(try model.store.backups().isEmpty)
        #expect(!editor.prepareToClose { .cancel })
        // A deliberate empty saved pool exports valid JSON and can receive the exported content.
        try Data("[]".utf8).write(to: model.store.fileURL)
        editor.load()
        let emptyOutput = directory.appendingPathComponent("empty.json")
        editor.exportSavedContent { emptyOutput }
        #expect(try Data(contentsOf: emptyOutput) == Data("[]".utf8))
        editor.previewImport(from: output)
        #expect(editor.pendingImport?.preview.addedCount == expected.count)
        #expect(editor.confirmImport())
        #expect(model.store.quotes == expected && editor.drafts.map(\.quote) == expected)
        let saved = try Data(contentsOf: model.store.fileURL)
        let backupCount = try model.store.backups().count
        editor.previewImport(from: output)
        #expect(editor.pendingImport?.preview.addedCount == 0)
        #expect(editor.pendingImport?.preview.duplicateCount == expected.count)
        #expect(!editor.confirmImport())
        #expect(try Data(contentsOf: model.store.fileURL) == saved)
        #expect(try model.store.backups().count == backupCount)
    }

    @Test func savedExportCancellationAndExternalChangesPreserveTheEditingBaseline() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.saved-export-conflict")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let saved = try model.saveContent([Quote(text: "原文")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.drafts[0].text = "未保存草稿"
        let ids = editor.drafts.map(\.id)
        let output = directory.appendingPathComponent("export.json")
        let previous = Data("previous export".utf8)
        try previous.write(to: output)
        editor.exportSavedContent { nil }
        #expect(editor.savedExportResult == nil)
        #expect(try Data(contentsOf: output) == previous)
        #expect(try Data(contentsOf: model.store.fileURL) == saved.fileData)
        let external = Data(#"[{"text":"选择位置期间外部更新","tags":["外部"]}]"#.utf8)
        editor.exportSavedContent {
            #expect(throws: Never.self) { try external.write(to: model.store.fileURL) }
            return output
        }
        #expect(try #require(editor.savedExportResult).get() == output)
        #expect(try Data(contentsOf: output) == external)
        #expect(editor.drafts.map(\.id) == ids && editor.drafts[0].text == "未保存草稿")
        #expect(editor.dirty && model.store.quotes == saved.quotes)
        #expect(!editor.save()) // Export must not silently accept the new file baseline.
        let failure = try #require(editor.failure)
        editor.exportSavedContent { output }
        #expect(editor.failure == failure)
        editor.exportSavedContent { nil }
        #expect(try #require(editor.savedExportResult).get() == output)
        #expect(try Data(contentsOf: model.store.fileURL) == external)
        #expect(try model.store.backups().isEmpty)
    }

    @Test(arguments: ["original", "symlink", "parent-symlink", "hardlink", "missing", "invalid-json", "invalid-encoding", "unreadable", "missing-parent", "write-denied"])
    func savedExportFailuresKeepSourceDestinationAndDrafts(reason: String) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.saved-export-failure")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: model.store.fileURL.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let saved = try model.saveContent([Quote(text: "已保存"), Quote(text: "已删除草稿")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.deleteSelected()
        let ids = editor.drafts.map(\.id)
        var output = directory.appendingPathComponent("export.json")
        let previous = Data("previous export".utf8)
        try previous.write(to: output)
        switch reason {
        case "original": output = model.store.fileURL
        case "symlink":
            output = directory.appendingPathComponent("link.json")
            try FileManager.default.createSymbolicLink(at: output, withDestinationURL: model.store.fileURL)
        case "parent-symlink":
            let alias = directory.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
            output = alias.appendingPathComponent("quotes.json")
        case "hardlink":
            output = directory.appendingPathComponent("hardlink.json")
            try FileManager.default.linkItem(at: model.store.fileURL, to: output)
        case "missing": try FileManager.default.removeItem(at: model.store.fileURL)
        case "invalid-json": try Data("bad json".utf8).write(to: model.store.fileURL)
        case "invalid-encoding": try Data([0xff]).write(to: model.store.fileURL)
        case "unreadable": try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: model.store.fileURL.path)
        case "missing-parent": output = directory.appendingPathComponent("missing/export.json")
        default: try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        }
        editor.exportSavedContent { output }
        #expect(throws: (any Error).self) { try #require(editor.savedExportResult).get() }
        #expect(editor.dirty && editor.canUndoDelete && editor.drafts.map(\.id) == ids)
        #expect(model.store.quotes == saved.quotes && editor.draftExportResult == nil)
        #expect(try Data(contentsOf: directory.appendingPathComponent("export.json")) == previous)
        #expect(try model.store.backups().isEmpty)
        if reason == "missing" { #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path)) }
        else if reason == "invalid-json" { #expect(try Data(contentsOf: model.store.fileURL) == Data("bad json".utf8)) }
        else if reason == "invalid-encoding" { #expect(try Data(contentsOf: model.store.fileURL) == Data([0xff])) }
        else {
            if reason == "unreadable" { try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: model.store.fileURL.path) }
            #expect(try Data(contentsOf: model.store.fileURL) == saved.fileData)
        }
        if reason == "missing-parent" { #expect(!FileManager.default.fileExists(atPath: output.path)) }
    }

    @Test func jsonImportCancelConfirmAndRepeatPreserveContentAndSchedule() throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.import-tests")
        defer { cleanUp() }
        let original = Data(#"[ { "text": "已有", "source": "旧来源", "tags": ["旧标签"] } ]"#.utf8)
        try model.store.initializeIfMissing(sample: original)
        model.start()
        let nextDate = model.nextRecallDate
        let selected = model.currentQuote
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.searchText = "已有"
        let ids = editor.drafts.map(\.id)
        let source = directory.appendingPathComponent("incoming.json")
        try original.write(to: source)
        editor.previewImport(from: source)
        #expect(editor.pendingImport?.preview.addedCount == 0)
        #expect(!editor.confirmImport())
        #expect(try Data(contentsOf: model.store.fileURL) == original)
        #expect(try model.store.backups().isEmpty)
        editor.cancelImport()
        let input = Data(#"[{"text":"已有","source":"不覆盖"},{"text":" 新增 ","tags":["阅读"]},{"text":"新增","source":"不保留"},{"text":" "}]"#.utf8)
        try input.write(to: source)
        editor.previewImport(from: source)
        let preview = try #require(editor.pendingImport)
        #expect(preview.preview.addedCount == 1 && preview.preview.duplicateCount == 2)
        #expect(try Data(contentsOf: model.store.fileURL) == original)
        #expect(try model.store.backups().isEmpty)
        editor.cancelImport()
        #expect(editor.pendingImport == nil && !editor.dirty)
        #expect(editor.drafts.map(\.id) == ids && editor.searchText == "已有")
        #expect(try model.store.backups().isEmpty)
        editor.previewImport(from: source)
        #expect(editor.confirmImport())
        let expected = [Quote(text: "已有", source: "旧来源", tags: ["旧标签"]), Quote(text: "新增", tags: ["阅读"])]
        #expect(model.store.quotes == expected && editor.drafts.map(\.quote) == expected)
        #expect(try QuoteStore.decode(Data(contentsOf: model.store.fileURL)) == expected)
        #expect(try Data(contentsOf: #require(model.store.backups().first).url) == original)
        #expect(try Data(contentsOf: source) == input)
        #expect(editor.pendingImport == nil && !editor.dirty)
        #expect(editor.message?.contains("已导入 1 条") == true)
        #expect(model.currentQuote == selected && model.nextRecallDate == nextDate && !model.panel.isPresented)
        let saved = try Data(contentsOf: model.store.fileURL)
        for data in [input, Data("[]".utf8), Data(#"[{"text":" "}]"#.utf8)] {
            try data.write(to: source)
            editor.previewImport(from: source)
            #expect(editor.pendingImport?.preview.addedCount == 0)
            #expect(!editor.confirmImport())
            #expect(try Data(contentsOf: model.store.fileURL) == saved)
            #expect(try model.store.backups().count == 1)
            editor.cancelImport()
        }
    }

    @Test(arguments: ["source-change", "source-delete", "target-change", "target-delete", "draft", "reload", "discard", "backup", "unreadable-target", "write-denied"])
    func jsonImportFailuresRetainPreviewDraftsAndLivePool(reason: String) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.import-failures")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "showIndicator")
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let snapshot = try model.saveContent([Quote(text: "原文")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        let source = directory.appendingPathComponent("incoming.json")
        try Data(#"[{"text":"新增"}]"#.utf8).write(to: source)
        editor.previewImport(from: source)
        let previewID = try #require(editor.pendingImport).id
        let external = Data(#"[{"text":"外部新增"}]"#.utf8)
        switch reason {
        case "source-change": try external.write(to: source)
        case "source-delete": try FileManager.default.removeItem(at: source)
        case "target-change": try external.write(to: model.store.fileURL)
        case "target-delete": try FileManager.default.removeItem(at: model.store.fileURL)
        case "draft": editor.drafts[0].tagInput = "未保存标签"
        case "reload":
            try external.write(to: model.store.fileURL)
            editor.load()
        case "discard":
            editor.drafts[0].text = "临时草稿"
            #expect(editor.prepareToClose(decide: { .discard }))
        case "backup": try Data("blocked".utf8).write(to: directory.appendingPathComponent("editor-backups"))
        case "write-denied":
            // Permit backup creation but deny the atomic replacement in the target's directory.
            try FileManager.default.createDirectory(at: directory.appendingPathComponent("editor-backups"), withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        default:
            try FileManager.default.removeItem(at: model.store.fileURL)
            try FileManager.default.createDirectory(at: model.store.fileURL, withIntermediateDirectories: false)
        }
        let drafts = editor.drafts.map(\.quote)
        let ids = editor.drafts.map(\.id)
        #expect(!editor.confirmImport())
        #expect(editor.importFailure != nil && editor.pendingImport?.id == previewID)
        #expect(editor.drafts.map(\.quote) == drafts && editor.drafts.map(\.id) == ids)
        if reason == "reload" {
            #expect(model.store.quotes == [Quote(text: "外部新增")])
        } else {
            #expect(model.store.quotes == snapshot.quotes)
        }
        if reason == "target-change" || reason == "reload" { #expect(try Data(contentsOf: model.store.fileURL) == external) }
        else if reason == "target-delete" { #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path)) }
        else if reason != "unreadable-target" { #expect(try Data(contentsOf: model.store.fileURL) == snapshot.fileData) }
        if reason == "write-denied" {
            #expect(try Data(contentsOf: #require(model.store.backups().first).url) == snapshot.fileData)
        }
        if reason == "backup" {
            try FileManager.default.removeItem(at: directory.appendingPathComponent("editor-backups"))
            #expect(editor.confirmImport())
            #expect(model.store.quotes == snapshot.quotes + [Quote(text: "新增")])
        }
    }

    @Test func jsonImportCreatesMissingTargetOnlyAfterConfirmation() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.import-create")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "showIndicator")
        let model = RecallModel(dataDirectory: directory.appendingPathComponent("data"), userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("incoming.json")
        try Data(#"[{"text":"首次导入","tags":["阅读"]}]"#.utf8).write(to: source)
        let editor = ContentEditorSession(model: model)
        editor.load()
        #expect(editor.loaded && editor.isMissing && !editor.isUnreadable)
        editor.previewImport(from: source)
        #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path))
        #expect(editor.confirmImport())
        #expect(try QuoteStore.decode(Data(contentsOf: model.store.fileURL)) == [Quote(text: "首次导入", tags: ["阅读"])])
        #expect(try model.store.backups().isEmpty)
    }

    @Test func jsonImportRejectsDirtyInvalidAndStaleInputsWithoutLosingEdits() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.import-guards")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: "showIndicator")
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let saved = try model.saveContent([Quote(text: "保留"), Quote(text: "删除草稿")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.selectedID = editor.drafts.last?.id
        editor.deleteSelected()
        editor.drafts[0].tagInput = "未提交"
        let source = directory.appendingPathComponent("incoming.json")
        try Data(#"[{"text":"新增"}]"#.utf8).write(to: source)
        editor.previewImport(from: source)
        #expect(editor.pendingImport == nil && editor.importFailure != nil)
        #expect(editor.canUndoDelete && editor.dirty && editor.drafts[0].tagInput == "未提交")
        #expect(try Data(contentsOf: model.store.fileURL) == saved.fileData)
        editor.load()
        #expect(editor.importFailure == nil) // Resolving the draft clears the stale import hint.
        let ids = editor.drafts.map(\.id)
        for invalid in ["[", #"[{"text":"新增"},{"text":null}]"#] {
            try Data(invalid.utf8).write(to: source)
            editor.previewImport(from: source)
            #expect(editor.pendingImport == nil && editor.importFailure != nil)
            #expect(editor.drafts.map(\.id) == ids && !editor.dirty)
        }
        try Data(#"[{"text":"新增"}]"#.utf8).write(to: source)
        try Data(#"[{"text":"外部更新"}]"#.utf8).write(to: model.store.fileURL)
        editor.previewImport(from: source)
        #expect(editor.pendingImport == nil && editor.importFailure != nil)
        #expect(editor.drafts.map(\.id) == ids && model.store.quotes == saved.quotes)
        #expect(try model.store.backups().isEmpty)
    }

    @Test(arguments: [false, true])
    func externalChangesDuringSaveConfirmationPreserveDrafts(removeFile: Bool) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.confirmation-conflict")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let original = try model.saveContent([Quote(text: "原文"), Quote(text: "待删除")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.selectedID = editor.drafts.last?.id
        editor.deleteSelected()
        editor.drafts.append(QuoteDraft(Quote(text: "原文", source: "重复项来源")))
        editor.drafts[1].tagInput = "未提交标签"
        let drafts = editor.drafts.map(\.quote)
        let ids = editor.drafts.map(\.id)
        let external = Data(#"[{"text":"确认期间外部写入","tags":["外部"]}]"#.utf8)
        var confirmations = 0
        let closed = editor.prepareToClose(confirmDiscarded: { _, discarded in
            confirmations += 1
            #expect(discarded == [1])
            #expect(throws: Never.self) {
                if removeFile { try FileManager.default.removeItem(at: model.store.fileURL) }
                else { try external.write(to: model.store.fileURL, options: .atomic) }
            }
            return true
        }, decide: { .save })
        #expect(!closed && confirmations == 1)
        #expect(editor.failure?.contains("内容文件已被其他操作修改") == true)
        #expect(editor.drafts.map(\.quote) == drafts && editor.drafts.map(\.id) == ids)
        #expect(editor.dirty && editor.canUndoDelete)
        #expect(model.store.quotes == original.quotes)
        #expect(try model.store.backups().isEmpty)
        editor.exportDrafts()
        let exported = try #require(editor.draftExportResult).get()
        #expect(try JSONDecoder().decode([Quote].self, from: Data(contentsOf: exported)) == drafts)
        #expect(!editor.save(confirmDiscarded: { _, _ in true }))
        if removeFile { #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path)) }
        else { #expect(try Data(contentsOf: model.store.fileURL) == external) }
    }

    @Test func saveWarningsProtectAllDraftsAndCloseUsesTheSameConfirmation() throws {
        let (model, _, cleanUp) = try makeEditorFixture("Remeet.save-warning-tests")
        defer { cleanUp() }
        let initial = try model.saveContent([Quote(text: "A"), Quote(text: "待删除")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.selectedID = editor.drafts.last?.id
        editor.deleteSelected()
        editor.drafts[0].source = "保留的来源"
        editor.drafts.append(QuoteDraft(Quote(text: " A\n", source: "被忽略的来源")))
        editor.drafts[1].tagInput = "待提交的标签"
        editor.drafts.append(QuoteDraft(Quote(text: " \n", source: "没有正文但有来源")))
        editor.searchText = "无匹配结果"
        editor.selectSearchResult()
        let before = editor.drafts.map(\.quote)
        let ids = editor.drafts.map(\.id)
        var warnings = 0
        let canceled = editor.save { quotes, discarded in
            warnings += 1
            #expect(quotes == before)
            #expect(discarded == [1, 2])
            #expect(quotes[1].tags == ["待提交的标签"])
            return false
        }
        #expect(!canceled)
        #expect(warnings == 1)
        #expect(editor.drafts.map(\.id) == ids && editor.drafts.map(\.quote) == before)
        #expect(editor.dirty && editor.canUndoDelete)
        #expect(editor.searchText == "无匹配结果" && editor.selectedID == nil)
        #expect(try Data(contentsOf: model.store.fileURL) == initial.fileData)
        #expect(model.store.quotes == initial.quotes)
        #expect(try model.store.backups().isEmpty)
        #expect(!editor.prepareToClose(confirmDiscarded: { _, _ in false }, decide: { .save }))
        #expect(editor.dirty)
        // Confirming an older preview must not save changes made while its modal loop was running.
        #expect(!editor.save { _, _ in editor.drafts[0].source = "确认期间变化"; return true })
        #expect(try Data(contentsOf: model.store.fileURL) == initial.fileData)
        #expect(editor.failure?.contains("草稿已变化") == true)
        let closed = editor.prepareToClose(confirmDiscarded: { _, discarded in
            #expect(discarded == [1, 2])
            return true
        }, decide: { .save })
        #expect(closed)
        let saved = try model.store.editorSnapshot()
        #expect(saved.quotes == [Quote(text: "A", source: "确认期间变化")])
        #expect(!editor.dirty && !editor.canUndoDelete)
        #expect(try Data(contentsOf: #require(model.store.backups().first).url) == initial.fileData)
        editor.drafts[0].text = "普通编辑"
        #expect(editor.save { _, _ in Issue.record("不丢弃条目的保存不应要求确认"); return false })
        #expect(model.store.quotes.first?.text == "普通编辑")
    }

    @Test func conflictingDraftExportPreservesAllEntriesAndDoesNotResolveTheConflict() throws {
        let (model, _, cleanUp) = try makeEditorFixture("Remeet.draft-export-tests")
        defer { cleanUp() }
        let original = [Quote(text: "原文"), Quote(text: "待删除")]
        _ = try model.saveContent(original, expectedFileData: nil)
        model.start()
        let due = model.nextRecallDate
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.selectedID = editor.drafts[1].id
        editor.deleteSelected()
        editor.drafts[0].text = "  中文草稿\n  保留缩进 🌱\n"
        editor.drafts[0].source = "来源一"
        editor.drafts[0].tagInput = "阅读，工作"
        editor.drafts.append(QuoteDraft(Quote(text: editor.drafts[0].text, source: "来源二", tags: ["另一标签"])))
        editor.drafts.append(QuoteDraft(Quote(text: " \n", source: "仅来源", tags: ["待补正文"])))
        editor.searchText = "无匹配结果"
        editor.selectSearchResult()
        #expect(editor.filteredDrafts.isEmpty)
        let expected = editor.drafts.map(\.quote)
        let ids = editor.drafts.map(\.id)
        let external = Data(#"[{"text":"外部新增","tags":["新标签"]}]"#.utf8)
        try external.write(to: model.store.fileURL)
        #expect(!editor.save(confirmDiscarded: { _, _ in true }))
        let conflict = try #require(editor.failure)

        editor.exportDrafts()
        let url = try #require(editor.draftExportResult).get()
        let exported = try Data(contentsOf: url)
        // Use the raw decoder: QuoteStore.decode intentionally filters blank and duplicate bodies.
        #expect(try JSONDecoder().decode([Quote].self, from: exported) == expected)
        #expect(url.deletingLastPathComponent().lastPathComponent == "draft-exports")
        #expect(editor.drafts.map(\.id) == ids)
        #expect(editor.drafts[0].tagInput == "阅读，工作")
        #expect(editor.selectedID == nil && editor.searchText == "无匹配结果")
        #expect(editor.dirty && editor.canUndoDelete)
        #expect(editor.failure == conflict)
        #expect(try Data(contentsOf: model.store.fileURL) == external)
        #expect(model.store.quotes == original)
        #expect(model.nextRecallDate == due && !model.panel.isPresented)
        #expect(try model.store.backups().isEmpty)
        #expect(!editor.prepareToClose { .cancel })
        #expect(!editor.save(confirmDiscarded: { _, _ in true })) // Export must not replace the file baseline.

        editor.exportDrafts()
        let secondURL = try #require(editor.draftExportResult).get()
        #expect(secondURL != url)
        #expect(try Data(contentsOf: url) == exported)
        editor.load()
        #expect(!editor.dirty)
        #expect(editor.drafts.map(\.text) == ["外部新增"])
        #expect(try Data(contentsOf: secondURL) == exported)
        #expect(try #require(editor.draftExportResult).get() == secondURL)
    }

    @Test func draftExportFailureKeepsDraftUndoAndExistingFile() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.draft-export-failure")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let original = try model.saveContent([Quote(text: "保留")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.deleteSelected() // Exporting a deliberate empty draft must remain possible.
        let blocked = directory.appendingPathComponent("draft-exports")
        try Data("not a directory".utf8).write(to: blocked)
        editor.exportDrafts()
        let failedExport = try #require(editor.draftExportResult)
        #expect(throws: (any Error).self) { try failedExport.get() }
        #expect(editor.dirty && editor.canUndoDelete)
        #expect(editor.drafts.isEmpty)
        #expect(try Data(contentsOf: model.store.fileURL) == original.fileData)
        #expect(model.store.quotes == original.quotes)
        #expect(try Data(contentsOf: blocked) == Data("not a directory".utf8))
        try FileManager.default.removeItem(at: blocked)
        editor.exportDrafts()
        let url = try #require(editor.draftExportResult).get()
        #expect(try JSONDecoder().decode([Quote].self, from: Data(contentsOf: url)).isEmpty)
        #expect(editor.dirty && editor.canUndoDelete)
        editor.undoDelete()
        #expect(editor.drafts.map(\.quote) == original.quotes)
    }

    @Test func deletedDraftsUndoInOrderAndBackupRecoveryRemainsAnExplicitSave() throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.recovery-tests")
        defer { cleanUp() }
        let original = [Quote(text: "A", source: "来源", tags: ["阅读"]), Quote(text: "B"), Quote(text: "C")]
        _ = try model.saveContent(original, expectedFileData: nil)
        model.start()
        let due = model.nextRecallDate
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.drafts[1].tagInput = "未提交标签"
        let deletedID = editor.drafts[1].id
        editor.selectedID = deletedID
        editor.deleteSelected() // B, then C.
        editor.deleteSelected()
        editor.drafts[0].source = "保留其他编辑"
        editor.undoDelete()
        editor.searchText = "不匹配"
        editor.tagFilter = .tag("阅读")
        editor.undoDelete()
        #expect(editor.drafts.map(\.text) == ["A", "B", "C"])
        #expect(editor.drafts[0].source == "保留其他编辑")
        #expect(editor.selectedID == deletedID)
        #expect(editor.selectedDraft?.tagInput == "未提交标签")
        #expect(editor.searchText.isEmpty && editor.tagFilter == .all)
        #expect(!editor.canUndoDelete)
        editor.deleteSelected()
        let blockedBackups = directory.appendingPathComponent("editor-backups")
        try Data("blocked".utf8).write(to: blockedBackups)
        #expect(!editor.save())
        #expect(editor.dirty && editor.canUndoDelete)
        #expect(model.store.quotes == original)
        try FileManager.default.removeItem(at: blockedBackups)
        #expect(editor.save())
        #expect(!editor.canUndoDelete)
        let changed = try model.store.editorSnapshot()
        let backup = try #require(model.store.backups().first)
        #expect(editor.loadBackup(backup))
        #expect(editor.drafts.map(\.quote) == original)
        #expect(editor.dirty)
        #expect(editor.message == "备份已载入为草稿，检查后点击“保存并生效”。")
        editor.addTag("临时")
        #expect(editor.message == nil)
        editor.removeTag("临时")
        #expect(try model.store.editorSnapshot().fileData == changed.fileData)
        #expect(model.store.quotes == changed.quotes)
        #expect(model.nextRecallDate == due)
        #expect(!model.panel.isPresented)
        #expect(!editor.prepareToClose { .cancel })
        #expect(editor.save())
        #expect(model.store.quotes == original)
        // Recovery itself saves a backup of the content it replaces.
        let recoveryBackup = try #require(model.store.backups().first)
        #expect(try Data(contentsOf: recoveryBackup.url) == changed.fileData)
        #expect(!editor.dirty)
        #expect(model.nextRecallDate == due)
        // Read through a new store so a successful in-memory update cannot hide a failed disk restore.
        let reopened = QuoteStore(fileURL: model.store.fileURL)
        #expect(try reopened.editorSnapshot().quotes == original)

        editor.drafts[0].text = "保留草稿"
        editor.selectedID = editor.drafts.last?.id
        editor.deleteSelected()
        let draftBeforeFailure = editor.drafts.map(\.quote)
        let selectionBeforeFailure = editor.selectedID
        try Data("[".utf8).write(to: backup.url)
        #expect(!editor.loadBackup(backup))
        #expect(editor.drafts.map(\.quote) == draftBeforeFailure)
        #expect(editor.selectedID == selectionBeforeFailure)
        #expect(editor.canUndoDelete)
        #expect(editor.failure != nil)
        // A backup can disappear while the picker is open; failure must also preserve the draft.
        try FileManager.default.removeItem(at: backup.url)
        #expect(!editor.loadBackup(backup))
        #expect(editor.drafts.map(\.quote) == draftBeforeFailure)
        #expect(editor.selectedID == selectionBeforeFailure)
        #expect(editor.canUndoDelete)
        #expect(editor.loadBackup(recoveryBackup))
        #expect(!editor.canUndoDelete)
        let external = Data(#"[{"text":"外部导入"}]"#.utf8)
        try external.write(to: model.store.fileURL)
        #expect(!editor.save())
        #expect(editor.dirty)
        #expect(try Data(contentsOf: model.store.fileURL) == external)
        #expect(editor.drafts.map(\.quote) == changed.quotes)
        #expect(model.store.quotes == original)
    }

    @Test func tagsOrganizeDraftsWithoutFilteringTheRecallPool() throws {
        let (model, _, cleanUp) = try makeEditorFixture("Remeet.tag-tests")
        defer { cleanUp() }
        _ = try model.saveContent([Quote(text: "A", source: "Book", tags: ["工作"]), Quote(text: "B")], expectedFileData: nil)
        model.start()
        let due = model.nextRecallDate
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.tagFilter = .untagged
        editor.selectSearchResult()
        #expect(editor.filteredDrafts.map(\.text) == ["B"])
        editor.tagFilter = .tag("工作")
        editor.searchText = "book"
        editor.selectSearchResult()
        #expect(editor.filteredDrafts.map(\.text) == ["A"])
        editor.searchText = "不存在"
        editor.selectSearchResult()
        #expect(editor.selectedID == nil)
        editor.searchText = "工作"
        editor.selectSearchResult()
        #expect(editor.selectedDraft?.text == "A")
        #expect(!editor.dirty)
        // Only A is visible, but alternating manual recall still reaches B.
        model.remindNext()
        let first = model.currentQuote?.text
        model.remindNext()
        #expect(Set([first, model.currentQuote?.text]) == Set(["A", "B"]))
        #expect(model.nextRecallDate == due)
        editor.drafts[0].tagInput = " 阅读 ，工作, 阅读,🌱 "
        #expect(editor.dirty)
        #expect(editor.availableTags == ["工作"])
        editor.searchText = ""
        editor.tagFilter = .untagged
        editor.selectSearchResult()
        #expect(editor.selectedDraft?.text == "B")
        #expect(editor.drafts[0].tagInput.contains("阅读"))
        // Save pending tag input even without pressing Add.
        #expect(editor.save())
        #expect(model.store.quotes[0].tags == ["工作", "阅读", "🌱"])
        #expect(editor.selectedDraft?.text == "B")
        editor.addTag("阅读")
        #expect(editor.selectedDraft?.tags == ["阅读"])
        #expect(editor.filteredDrafts.isEmpty)
        editor.removeTag("阅读")
        #expect(editor.filteredDrafts.map(\.text) == ["B"])
        #expect(!editor.dirty)
        editor.tagFilter = .tag("工作")
        editor.searchText = ""
        editor.selectSearchResult()
        editor.removeTag("工作")
        #expect(editor.filteredDrafts.isEmpty)
        #expect(editor.selectedDraft?.text == "A") // Editing does not eject the draft.
        #expect(editor.save())
        #expect(editor.selectedID == nil)
        editor.addDraft()
        #expect(editor.tagFilter == .all)
        #expect(editor.selectedDraft?.tags == [])
        editor.deleteSelected()
        #expect(!editor.dirty)
        editor.load()
        #expect(editor.drafts[0].tags == ["阅读", "🌱"])
    }

    @Test func nativeEditingMenuHandlesSelectAll() throws {
        _ = NSApplication.shared
        let menu = RemeetApp.makeMainMenu()
        let edit = try #require(menu.items.first(where: { $0.title == "编辑" })?.submenu)
        let expected = ["z": "undo:", "x": "cut:", "c": "copy:", "v": "paste:", "a": "selectAll:"]
        for (key, action) in expected {
            let item = try #require(edit.items.first(where: {
                $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command
            }))
            #expect(item.action == Selector(action))
            #expect(item.target == nil)
        }
        #expect(edit.items.contains { $0.action == Selector(("redo:")) && $0.keyEquivalentModifierMask == [.command, .shift] })
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
        editor.string = "笔记内容 🌱"
        let selectAll = try #require(edit.items.first(where: { $0.keyEquivalent == "a" }))
        // Offscreen routing uses an explicit responder; full app focus remains a UI check.
        selectAll.target = editor
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        #expect(edit.performKeyEquivalent(with: event))
        #expect(editor.selectedRange() == NSRange(location: 0, length: (editor.string as NSString).length))
    }

    @Test func contentSearchKeepsDraftsAndPreviewDoesNotChangeRecallSelection() throws {
        let (model, _, cleanUp) = try makeEditorFixture("Remeet.content-browser-tests")
        defer { cleanUp() }
        _ = try model.saveContent([Quote(text: "阅读笔记", source: "Book"), Quote(text: "工作想法", source: "Idea")], expectedFileData: nil)
        model.start()
        let editor = ContentEditorSession(model: model)
        editor.load()
        let first = try #require(editor.selectedID)
        editor.drafts[0].text = "阅读笔记草稿"
        editor.searchText = "idea"
        editor.selectSearchResult()
        #expect(editor.filteredDrafts.count == 1)
        #expect(editor.selectedDraft?.text == "工作想法")
        #expect(editor.drafts.first { $0.id == first }?.text == "阅读笔记草稿")
        editor.previewSelected()
        #expect(!model.panel.isPresented) // Any unsaved draft requires saving first.
        #expect(editor.save())
        #expect(editor.selectedDraft?.text == "工作想法")
        let current = model.currentQuote
        let due = model.nextRecallDate
        editor.previewSelected()
        #expect(model.panel.displayedQuote?.text == "工作想法")
        #expect(model.currentQuote == current)
        #expect(model.nextRecallDate == due)
        model.panel.collapse(immediately: true)
        model.remindCurrent()
        #expect(model.panel.displayedQuote == current)
        model.panel.collapse(immediately: true)
        editor.searchText = "不存在"
        editor.selectSearchResult()
        #expect(editor.selectedID == nil)
        editor.addDraft()
        #expect(editor.searchText.isEmpty)
        #expect(editor.selectedDraft?.text == "")
        editor.deleteSelected()
        #expect(editor.drafts.count == 2)
        #expect(!editor.dirty)
        model.updateSettings { $0.isPaused = true }
        editor.previewSelected()
        #expect(!model.panel.isPresented)
        editor.searchText = "book"
        editor.selectSearchResult()
        editor.deleteSelected()
        #expect(editor.filteredDrafts.isEmpty)
        #expect(editor.selectedID == nil)
        #expect(editor.dirty)
    }

    @Test func previewUsesSavedContentAfterEmptySourceAndReload() throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.preview-source-reload")
        defer { cleanUp() }
        _ = try model.saveContent([Quote(text: "已有内容")], expectedFileData: nil)
        model.start()
        let editor = ContentEditorSession(model: model)
        editor.load()
        let incoming = directory.appendingPathComponent("incoming.json")
        try Data(#"[{"text":"空来源笔记","source":""}]"#.utf8).write(to: incoming)
        editor.previewImport(from: incoming)
        #expect(editor.pendingImport?.preview.addedCount == 1)
        #expect(editor.confirmImport())
        editor.searchText = "空来源笔记"
        editor.selectSearchResult()
        editor.previewSelected()
        #expect(model.panel.displayedQuote?.text == "空来源笔记")
        #expect(model.panel.displayedQuote?.source == "")
        model.panel.collapse(immediately: true)
        let current = model.currentQuote
        let due = model.nextRecallDate

        try Data(#"[{"text":"已有内容"},{"text":"空来源笔记","source":""},{"text":"外部新增","source":"外部"}]"#.utf8)
            .write(to: directory.appendingPathComponent("quotes.json"))
        editor.load()
        #expect(model.currentQuote == current)
        #expect(model.nextRecallDate == due)
        #expect(!model.panel.isPresented)
        editor.searchText = "外部新增"
        editor.selectSearchResult()
        editor.previewSelected()
        #expect(model.panel.displayedQuote?.text == "外部新增")
        #expect(model.panel.displayedQuote?.source == "外部")
    }

    @Test func firstEditorLoadSyncsContentChangedAfterAppLaunch() throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.preview-first-load")
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("quotes.json")
        try Data(#"[{"text":"启动时内容"}]"#.utf8).write(to: file)
        model.start()
        let current = model.currentQuote
        let due = model.nextRecallDate
        try Data(#"[{"text":"启动时内容"},{"text":"外部新增"}]"#.utf8).write(to: file)
        let editor = ContentEditorSession(model: model)
        editor.load()
        editor.searchText = "外部新增"
        editor.selectSearchResult()
        #expect(model.currentQuote == current)
        #expect(model.nextRecallDate == due)
        #expect(!model.panel.isPresented)
        editor.previewSelected()
        #expect(model.panel.displayedQuote?.text == "外部新增")
    }

    @Test(arguments: ["missing", "invalid"])
    func unreadableContentDoesNotLookLikeAnEmptyPool(kind: String) throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.unreadable-\(kind)")
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("quotes.json")
        if kind == "missing" {
            try? FileManager.default.removeItem(at: file)
        } else {
            try Data(#"[{"text":"完整内容"}]"#.utf8).write(to: file)
        }
        model.start()
        let current = model.currentQuote
        let due = model.nextRecallDate
        let editor = ContentEditorSession(model: model)
        if kind == "missing" {
            try? FileManager.default.removeItem(at: file)
        } else {
            try Data("{".utf8).write(to: file)
        }
        editor.load()
        #expect(kind == "missing" ? editor.isMissing : editor.isUnreadable)
        #expect(editor.drafts.isEmpty)
        #expect(kind == "missing" ? editor.failure == nil : editor.failure != nil)
        if kind == "invalid" {
            #expect(try Data(contentsOf: file) == Data("{".utf8))
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        #expect(model.currentQuote == current)
        #expect(model.nextRecallDate == due)
        #expect(!model.panel.isPresented)
    }

    @Test func reloadAfterLoadedContentCorruptionDoesNotLookLikeAnEmptyPool() throws {
        let (model, directory, cleanUp) = try makeEditorFixture("Remeet.unreadable-reload")
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("quotes.json")
        try Data("[]".utf8).write(to: file)
        model.start()
        let editor = ContentEditorSession(model: model)
        editor.load()
        #expect(editor.loaded && !editor.isUnreadable && editor.drafts.isEmpty)
        try Data("{".utf8).write(to: file)
        editor.load()
        #expect(editor.isUnreadable)
        #expect(editor.drafts.isEmpty)
        #expect(editor.failure != nil)
        #expect(try Data(contentsOf: file) == Data("{".utf8))
        #expect(!model.panel.isPresented)
    }

    @Test func panelResizesHostedContentExactlyAndNeverBecomesKey() throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else {
            Issue.record("Native window checks require a logged-in graphical Mac session.")
            return
        }
        let panel = NotchPanelController(reduceMotion: { true })
        defer { panel.shutdown() }
        panel.configure(quote: Quote(text: "中文 🌱\n第二行", source: "示例"),
                        active: true, hoverEnabled: true, showIndicator: false, screen: "auto")
        let collapsed = panel.windowFrame
        // Prewarming renders offscreen only; the panel stays collapsed and unchanged.
        panel.prewarm()
        #expect(panel.windowFrame == collapsed && !panel.isPresented && panel.headerFrames.isEmpty)
        #expect(panel.windowFrame.height == 8)
        #expect(panel.hostedFrame == nil)
        panel.present(duration: 10)
        #expect(panel.isPresented)
        #expect(panel.hostedFrame?.width == panel.windowFrame.width)
        #expect(panel.hostedFrame?.height == panel.windowFrame.height - panel.contentInset)
        #expect(panel.hostedFrame?.origin == .zero)
        #expect(!panel.isAnimating)
        #expect(!panel.canBecomeKey)
        #expect(panel.headerIsVisible)
        #expect(panel.headerFrames.count == 2)
        for frame in panel.headerFrames {
            #expect(panel.windowFrame.contains(frame))
            #expect(!frame.intersects(panel.physicalNotchFrame))
            #expect(frame.maxY == panel.windowFrame.maxY)
            #expect(frame.minY >= panel.windowFrame.minY + (panel.hostedFrame?.maxY ?? 0))
        }
        panel.collapse()
        #expect(panel.windowFrame.height == 8)
        #expect(panel.hostedFrame == nil)
        #expect(panel.headerFrames.isEmpty)
        #expect(!panel.headerIsVisible)
        panel.configure(quote: Quote(text: String(repeating: "长文段落 🌱\n", count: 100)),
                        active: true, hoverEnabled: true, showIndicator: false, screen: "auto")
        panel.present(duration: 10)
        #expect(panel.hostedFrame?.width == panel.windowFrame.width)
        #expect(panel.hostedFrame?.height == panel.windowFrame.height - panel.contentInset)
        #expect(panel.windowFrame.height <= 332 + panel.notchInset)
    }

    @Test(arguments: [false, true])
    func motionKeepsTopAnchoredAndCanReverseWithoutJumping(indicator: Bool) {
        _ = NSApplication.shared
        let panel = NotchPanelController(reduceMotion: { false })
        defer { panel.shutdown() }
        panel.configure(quote: Quote(text: "从刘海展开的内容"), active: true, hoverEnabled: true, showIndicator: indicator, screen: "auto")
        panel.present(duration: 10)
        let start = panel.windowFrame
        #expect(panel.isAnimating)
        #expect(panel.contentOpacity == 0)
        #expect(!panel.headerIsVisible)
        panel.advanceAnimationForTesting(to: 0.5)
        let middle = panel.windowFrame
        #expect(middle.width > start.width)
        #expect(middle.height > start.height)
        #expect(abs(middle.maxY - start.maxY) < 1)
        #expect(panel.contentOpacity > 0 && panel.contentOpacity < 1)
        panel.collapse()
        #expect(panel.windowFrame == middle)
        panel.advanceAnimationForTesting(to: 0.5)
        let shrinking = panel.windowFrame
        #expect(shrinking.height < middle.height)
        #expect(abs(shrinking.maxY - start.maxY) < 1)
        panel.present(duration: 10)
        #expect(panel.windowFrame == shrinking)
        panel.advanceAnimationForTesting(to: 1)
        #expect(panel.isPresented)
        #expect(!panel.isAnimating)
        #expect(panel.contentOpacity == 1)
        #expect(panel.headerIsVisible)
        for frame in panel.headerFrames {
            #expect(!frame.intersects(panel.physicalNotchFrame))
        }
        #expect(abs(panel.windowFrame.maxY - start.maxY) < 1)
        #expect(panel.hostedFrame?.maxY == panel.windowFrame.height - panel.contentInset)
        panel.collapse()
        panel.advanceAnimationForTesting(to: 1)
        #expect(!panel.isAnimating)
        #expect(!panel.surfaceIsVisible)
        #expect(panel.headerFrames.isEmpty)
        #expect(panel.hostedFrame == nil)
        #expect(panel.windowFrame.height == (indicator ? max(24, panel.notchInset) : 8))
        #expect(panel.indicatorIsVisible == indicator)
    }

    @Test func hidingOrRelocatingDuringMotionCancelsSurfaceImmediately() {
        _ = NSApplication.shared
        let panel = NotchPanelController(reduceMotion: { false })
        defer { panel.shutdown() }
        let quote = Quote(text: "暂停和屏幕变化不能留下正在播放的卡片")
        panel.configure(quote: quote, active: true, hoverEnabled: true, showIndicator: false, screen: "auto")
        panel.present(duration: 10)
        panel.advanceAnimationForTesting(to: 0.5)
        panel.configure(quote: quote, active: false, hoverEnabled: true, showIndicator: false, screen: "auto")
        #expect(!panel.isAnimating)
        #expect(!panel.surfaceIsVisible)
        panel.advanceAnimationForTesting(to: 1)
        #expect(panel.hostedFrame == nil)
        panel.configure(quote: quote, active: true, hoverEnabled: true, showIndicator: false, screen: "auto")
        panel.present(duration: 10)
        panel.advanceAnimationForTesting(to: 0.5)
        panel.relocate()
        #expect(!panel.isPresented)
        #expect(!panel.isAnimating)
        #expect(!panel.surfaceIsVisible)
        #expect(panel.windowFrame.height == 8)
    }

    @Test func indicatorLayerSettingsAndYielding() {
        _ = NSApplication.shared
        let panel = NotchPanelController(reduceMotion: { true })
        defer { panel.shutdown() }
        let quote = Quote(text: "默认标识与展开层级")
        panel.configure(quote: quote, active: true, hoverEnabled: true, screen: "auto")
        #expect(panel.indicatorIsVisible)
        #expect(panel.hostedFrame == nil)
        #expect(panel.windowFrame.height == (panel.notchInset > 0 ? panel.notchInset : 24))
        if panel.notchInset > 0 {
            #expect(panel.windowFrame.maxY == panel.physicalNotchFrame.maxY)
            #expect(panel.windowFrame.minY == panel.physicalNotchFrame.minY)
            #expect(!panel.indicatorSymbolFrame.intersects(panel.physicalNotchFrame))
            #expect(panel.windowFrame.contains(panel.indicatorSymbolFrame))
        }
        panel.present(duration: 10)
        #expect(!panel.indicatorIsVisible)
        #expect(panel.windowLevel.rawValue > NSWindow.Level.statusBar.rawValue)
        #expect(panel.windowLevel.rawValue < NSWindow.Level.popUpMenu.rawValue)
        #expect(!panel.canBecomeKey)
        var settingsRequests = 0
        panel.onOpenSettings = { settingsRequests += 1 }
        panel.openSettings()
        #expect(settingsRequests == 1)
        #expect(!panel.isPresented)
        #expect(panel.indicatorIsVisible)
        panel.configure(quote: quote, active: true, hoverEnabled: false, showIndicator: false, screen: "auto")
        #expect(!panel.windowIsVisible)
        panel.present(duration: 10)
        #expect(panel.isPresented)
        panel.configure(quote: quote, active: false, hoverEnabled: true, screen: "auto")
        #expect(!panel.windowIsVisible)
        panel.configure(quote: nil, active: true, hoverEnabled: true, screen: "auto")
        #expect(panel.indicatorIsVisible)
        panel.present(duration: 10)
        #expect(!panel.isPresented)
    }

    @Test func geometryFollowsNotchAcrossScreenOrigins() {
        for origin in [NSPoint.zero, NSPoint(x: -1728, y: 400), NSPoint(x: 200, y: -1200)] {
            let top = origin.y + 1117
            let geometry = NotchGeometry(anchor: NSPoint(x: origin.x + 864, y: top - 32), width: 185, depth: 32)
            #expect(geometry.indicatorFrame.maxY == top)
            #expect(geometry.indicatorFrame.minY == geometry.cameraFrame.minY)
            #expect(geometry.indicatorFrame.midX == geometry.cameraFrame.midX)
            #expect(geometry.indicatorFrame.contains(geometry.symbolFrame))
            #expect(geometry.symbolFrame.maxX < geometry.cameraFrame.minX)
            #expect(geometry.symbolFrame.minX - geometry.indicatorFrame.minX >= 6)
            #expect(geometry.cameraFrame.minX - geometry.symbolFrame.maxX >= 6)
            #expect(geometry.cameraFrame.minX - geometry.indicatorFrame.minX == NotchGeometry.compactWing)
            #expect(geometry.indicatorFrame.maxX - geometry.cameraFrame.maxX == NotchGeometry.compactWing)
            #expect(geometry.symbolFrame.midX == geometry.indicatorFrame.minX + NotchGeometry.compactWing / 2)
            #expect(geometry.symbolFrame.midY == geometry.indicatorFrame.midY)
        }
        let fallback = NotchGeometry(anchor: NSPoint(x: 1000, y: 900), width: 160, depth: 0)
        #expect(fallback.indicatorFrame.maxY == 900)
        #expect(fallback.indicatorFrame.width == 28)
        #expect(fallback.indicatorFrame.contains(fallback.symbolFrame))
        #expect(fallback.symbolFrame.midX == fallback.indicatorFrame.midX)
    }

    @Test func editorCloseProtectsDraftAndRequiresSuccessfulSave() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.editor-tests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer { model.shutdown() }
        _ = try model.saveContent([Quote(text: "原文")], expectedFileData: nil)
        let editor = ContentEditorSession(model: model)
        editor.load()
        var prompted = false
        #expect(editor.prepareToClose { prompted = true; return .cancel })
        #expect(!prompted)
        editor.drafts[0].text = "未保存的中文草稿"
        #expect(!editor.prepareToClose { .cancel })
        #expect(editor.dirty)
        #expect(try model.store.editorSnapshot().quotes.first?.text == "原文")
        #expect(editor.prepareToClose { .save })
        #expect(!editor.dirty)
        #expect(try model.store.editorSnapshot().quotes.first?.text == "未保存的中文草稿")

        editor.drafts[0].text = "发生冲突时仍保留的草稿"
        try Data("[{\"text\":\"外部导入\"}]".utf8).write(to: model.store.fileURL)
        #expect(!editor.prepareToClose { .save })
        #expect(editor.dirty)
        #expect(editor.failure != nil)
        #expect(editor.drafts[0].text == "发生冲突时仍保留的草稿")
        #expect(try model.store.editorSnapshot().quotes.first?.text == "外部导入")
        #expect(editor.prepareToClose { .discard })
        #expect(!editor.dirty)
        #expect(!editor.loaded)
        editor.load()
        #expect(editor.drafts[0].text == "外部导入")

        // A filesystem failure also leaves the app open with the draft intact.
        let fresh = directory.appendingPathComponent("unwritable-parent")
        try Data("not a directory".utf8).write(to: fresh)
        let broken = RecallModel(dataDirectory: fresh, userDefaults: defaults)
        defer { broken.shutdown() }
        let failedEditor = ContentEditorSession(model: broken)
        failedEditor.load()
        failedEditor.drafts.append(QuoteDraft(Quote(text: "写入失败仍保留")))
        #expect(!failedEditor.prepareToClose { .save })
        #expect(failedEditor.dirty)
        #expect(failedEditor.failure != nil)
    }

    @Test func readingAppearanceResizesWithoutMovingNotchOrOpeningCollapsedCard() {
        _ = NSApplication.shared
        let panel = NotchPanelController(reduceMotion: { true })
        defer { panel.shutdown() }
        let quote = Quote(text: String(repeating: "长笔记需要更舒适的阅读空间。\n", count: 100), source: "示例")
        panel.configure(quote: quote, active: true, hoverEnabled: false, screen: "auto",
                        fontSize: 14, panelWidth: 420, maxTextHeight: 160)
        #expect(!panel.isPresented)
        panel.present(duration: 10)
        let before = panel.windowFrame
        #expect(panel.displayedFontSize == 14)
        #expect(panel.displayedTextHeight == 160)
        panel.configure(quote: quote, active: true, hoverEnabled: false, screen: "auto",
                        fontSize: 22, panelWidth: 620, maxTextHeight: 400)
        #expect(panel.displayedFontSize == 22)
        #expect((panel.displayedTextHeight ?? 0) <= 400)
        #expect(panel.windowFrame.width > before.width)
        #expect(panel.windowFrame.height > before.height)
        #expect(panel.windowFrame.maxY == before.maxY)
        for frame in panel.headerFrames {
            #expect(!frame.intersects(panel.physicalNotchFrame))
        }
        panel.collapse()
        panel.configure(quote: quote, active: true, hoverEnabled: false, screen: "auto",
                        fontSize: 17, panelWidth: 537, maxTextHeight: 289)
        #expect(!panel.isPresented)
        panel.present(duration: 10)
        #expect(panel.displayedFontSize == 17)
        #expect(panel.displayedTextHeight == 289)
        #expect(panel.windowFrame.width >= 537)
    }

    @Test func headerKeepsReadableControlsOutsideDifferentCameraSizes() {
        for cameraWidth: CGFloat in [0, 160, 185, 240, 300] {
            for depth: CGFloat in [0, 32, 38] {
                let width = max(420, cameraWidth + 224)
                let height = max(32, depth)
                let layout = NotchHeaderLayout(size: NSSize(width: width, height: height), cameraWidth: cameraWidth)
                let camera = NSRect(x: (width - cameraWidth) / 2, y: height - depth,
                                    width: cameraWidth, height: depth)
                #expect(layout.fits)
                #expect(layout.left.width >= 88)
                #expect(layout.right.width >= 88) // Three 24 pt hit targets and two 8 pt gaps.
                #expect(layout.left.maxX <= camera.minX)
                #expect(layout.right.minX >= camera.maxX)
                #expect(!layout.left.intersects(camera))
                #expect(!layout.right.intersects(camera))
                #expect(layout.left.maxY == height && layout.right.maxY == height)
            }
        }
        // An unusually narrow display must not squeeze controls into the camera area.
        #expect(!NotchHeaderLayout(size: NSSize(width: 300, height: 32), cameraWidth: 185).fits)
    }

    @Test func manualActionsPauseReloadAndScheduledRecovery() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = testDefaultsSuite("Remeet.native-tests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("quotes.json")
        try Data(#"[{"text":"A"},{"text":"B"}]"#.utf8).write(to: file)
        let model = RecallModel(dataDirectory: directory, userDefaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        model.start()
        #expect(!model.panel.isPresented)
        let beforeEdit = try model.store.editorSnapshot()
        let beforeDue = model.nextRecallDate
        _ = try model.saveContent([Quote(text: "自定义 A"), Quote(text: "自定义 B")], expectedFileData: beforeEdit.fileData)
        #expect(model.store.quotes.contains(try #require(model.currentQuote)))
        #expect(!model.panel.isPresented)
        #expect(model.nextRecallDate == beforeDue)
        let initial = model.currentQuote
        let due = model.nextRecallDate
        model.remindCurrent()
        #expect(model.currentQuote == initial)
        #expect(model.panel.isPresented)
        model.remindNext()
        #expect(model.currentQuote != initial)
        #expect(model.nextRecallDate == due)
        model.updateSettings { $0.isPaused = true }
        #expect(!model.panel.isPresented)
        let before = model.currentQuote
        model.remindNext()
        #expect(model.currentQuote == before)
        model.handleScheduledEvent(.scheduled)
        #expect(model.currentQuote != before)
        #expect(!model.panel.isPresented)
        model.updateSettings { $0.isPaused = false; $0.autoPresent = false; $0.hoverPresent = false }
        #expect(!model.panel.isPresented)
        model.remindCurrent()
        #expect(model.panel.isPresented)
        model.handleScheduledEvent(.recovered)
        #expect(!model.panel.isPresented)
        let retained = model.currentQuote
        try Data("bad json".utf8).write(to: file)
        model.reload()
        #expect(model.currentQuote == retained)
        #expect(model.errorMessage != nil)
        try Data("[]".utf8).write(to: file)
        model.reload()
        #expect(model.currentQuote == nil)
        #expect(!model.canRemind)
        model.remindCurrent()
        #expect(!model.panel.isPresented)
        #expect(model.errorMessage == nil)
    }
}
