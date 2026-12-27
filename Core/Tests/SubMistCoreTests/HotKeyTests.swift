import Foundation
import SubMistCore
import Testing

@Test func modifierSymbolsFollowMacOSOrder() {
  #expect(HotKeyModifiers([.command, .option, .control, .shift]).symbols == "⌃⌥⇧⌘")
  #expect(HotKeyModifiers([.option, .shift]).symbols == "⌥⇧")
  #expect(HotKeyModifiers([]).symbols == "")
}

@Test func hotKeyValidationRequiresPrimaryModifierOrFunctionKey() {
  #expect(HotKey(keyCode: 11, modifiers: [.option, .shift]).isValid)
  #expect(HotKey(keyCode: 49, modifiers: [.command]).isValid)
  #expect(HotKey(keyCode: 122, modifiers: []).isValid)  // F1
  #expect(HotKey(keyCode: 100, modifiers: []).isValid)  // F8
  #expect(!HotKey(keyCode: 11, modifiers: []).isValid)  // bare B
  #expect(!HotKey(keyCode: 11, modifiers: [.shift]).isValid)  // Shift+B only
  #expect(!HotKey(keyCode: 49, modifiers: [.shift]).isValid)  // Shift+Space only
}

@Test func standardBindingsAreValidAndDistinct() {
  let bindings = HotKeyBindings.standard
  let toggle = bindings.toggleBlur
  let peek = bindings.peek
  #expect(toggle != nil && toggle!.isValid)
  #expect(peek != nil && peek!.isValid)
  #expect(toggle != peek)
  #expect(bindings.conflictingAction(for: toggle!, excluding: .toggleBlur) == nil)
  #expect(bindings.conflictingAction(for: peek!, excluding: .peek) == nil)
}

@Test func bindingsDetectDuplicatesAndRoundTripCodable() throws {
  let shared = HotKey(keyCode: 4, modifiers: [.option, .shift])
  var bindings = HotKeyBindings(toggleBlur: shared, peek: shared)
  #expect(bindings.conflictingAction(for: shared, excluding: .toggleBlur) == .peek)
  #expect(bindings.conflictingAction(for: shared, excluding: .peek) == .toggleBlur)

  bindings[.peek] = nil
  #expect(bindings.peek == nil)
  #expect(bindings.conflictingAction(for: shared, excluding: .toggleBlur) == nil)

  let data = try JSONEncoder().encode(bindings)
  let decoded = try JSONDecoder().decode(HotKeyBindings.self, from: data)
  #expect(decoded == bindings)
}
