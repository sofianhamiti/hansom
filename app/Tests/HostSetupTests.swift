import AppKit
import Testing
@testable import Hansom

@Test func hostEditorSetupRespectsTheUsersExistingAppGrants() throws {
    let name = "hansom.tests.host.editors.\(UUID())"
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    func app(_ id: String, _ path: String, never: Bool = false, note: String? = nil) -> Access.App {
        Access.App(id: id, name: id, url: URL(fileURLWithPath: path), note: note, never: never)
    }
    let finder = app("com.apple.finder", "/System/Library/CoreServices/Finder.app")
    let editor = app("com.example.editor", "/fixture/Editor.app")
    let textEdit = app("com.apple.TextEdit", "/System/Applications/TextEdit.app")
    let terminal = app("com.apple.Terminal", "/System/Applications/Utilities/Terminal.app", note: "Terminal")
    let locked = app("com.example.locked", "/fixture/Locked.app", never: true)
    let installed = [finder, editor, terminal, locked, textEdit]

    let choices = Installed.hostChoices(installed)
    var access = Access(store)
    #expect(choices.map(\.id) == [textEdit.id, editor.id])
    let list = Installed()
    list.apps = choices
    #expect(list.shown(hostSetup: true, access: access).map(\.id) == [textEdit.id])
    #expect(list.shown(hostSetup: false, access: access).map(\.id) == [textEdit.id, editor.id])
    list.search = "EXAMPLE"
    #expect(list.shown(hostSetup: true, access: access).map(\.id) == [editor.id])
    list.search = ""
    #expect(access.allows(finder) && !choices.contains(where: access.allows))
    access.set(terminal.id, true)
    #expect(!choices.contains(where: access.allows))
    access.set(editor.id, true)
    #expect(list.shown(hostSetup: true, access: access).map(\.id) == [textEdit.id, editor.id])
    #expect(choices.contains(where: access.allows))
    #expect(!access.allows(textEdit))
    access.set(editor.id, false)
    #expect(!choices.contains(where: access.allows))
    access.every = true
    #expect(list.shown(hostSetup: true, access: access).map(\.id) == [textEdit.id])
    list.apps = [editor]
    #expect(list.shown(hostSetup: true, access: access).isEmpty)
    list.search = "editor"
    #expect(list.shown(hostSetup: true, access: access).map(\.id) == [editor.id])
    access.set(editor.id, false)
    access.set(textEdit.id, false)
    #expect(!choices.contains(where: access.allows))
    access.set(textEdit.id, true)
    #expect(choices.contains(where: access.allows))
}
