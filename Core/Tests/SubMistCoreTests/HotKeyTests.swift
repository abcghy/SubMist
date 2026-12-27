import Foundation
import SubMistCore
import Testing

@Test func modifierSymbolsFollowMacOSOrder() {
  #expect(HotKeyModifiers([.command, .option, .control, .shift]).symbols == "⌃⌥⇧⌘")
  #expect(HotKeyModifiers([.option, .shift]).symbols == "⌥⇧")
  #expect(HotKeyModifiers([]).symbols == "")
}

@Test func hotKeyValidationRulesMatchActionNeeds() {
  #expect(HotKey(keyCode: 11, modifiers: [.option, .shift]).isValid(for: .toggleBlur))
  #expect(HotKey(keyCode: 49, modifiers: [.command]).isValid(for: .peek))
  // Bare function keys are allowed for one-shot toggle, but not for hold-to-peek which needs a modifier for release checks.
  #expect(HotKey(keyCode: 122, modifiers: []).isValid(for: .toggleBlur))  // F1
  #expect(HotKey(keyCode: 64, modifiers: []).isValid(for: .toggleBlur))  // F17
  #expect(!HotKey(keyCode: 122, modifiers: []).isValid(for: .peek))
  #expect(!HotKey(keyCode: 64, modifiers: []).isValid(for: .peek))
  #expect(HotKey(keyCode: 64, modifiers: [.option]).isValid(for: .peek))
  // Bare or Shift-only non-function keys are always rejected.
  #expect(!HotKey(keyCode: 11, modifiers: []).isValid(for: .toggleBlur))
  #expect(!HotKey(keyCode: 11, modifiers: [.shift]).isValid(for: .toggleBlur))
  #expect(!HotKey(keyCode: 49, modifiers: [.shift]).isValid(for: .peek))
}

@Test func standardBindingsAreValidAndDistinct() {
  let bindings = HotKeyBindings.standard
  let toggle = bindings.toggleBlur
  let peek = bindings.peek
  #expect(toggle != nil && toggle!.isValid(for: .toggleBlur))
  #expect(peek != nil && peek!.isValid(for: .peek))
  #expect(toggle != peek)
  #expect(bindings.conflictingAction(for: toggle!, excluding: .toggleBlur) == nil)
  #expect(bindings.conflictingAction(for: peek!, excluding: .peek) == nil)
}

@Test func bindingsPreserveExistingShortcutsOnDuplicateAndRoundTripCodable() throws {
  var bindings = HotKeyBindings.standard
  let original = bindings
  let peekKey = bindings.peek!

  // Assigning toggleBlur to peek's key is rejected and must not overwrite or persist the conflicting binding.
  let duplicate = bindings.update(peekKey, for: .toggleBlur)
  #expect(duplicate?.kind == .duplicate(.peek))
  #expect(bindings == original)

  // Bare function key for peek is rejected without overwriting.
  let bareF17 = HotKey(keyCode: 64, modifiers: [])
  let invalidPeek = bindings.update(bareF17, for: .peek)
  #expect(invalidPeek?.kind == .invalid)
  #expect(bindings == original)

  // Clearing a binding succeeds and round-trips through Codable.
  let cleared = bindings.update(nil, for: .peek)
  #expect(cleared == nil)
  #expect(bindings.peek == nil)

  let data = try JSONEncoder().encode(bindings)
  let decoded = try JSONDecoder().decode(HotKeyBindings.self, from: data)
  #expect(decoded == bindings)
}
