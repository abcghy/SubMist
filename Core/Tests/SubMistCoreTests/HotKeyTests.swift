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
  #expect(HotKey(keyCode: 2, modifiers: [.option, .shift]).isValid(for: .drawArea))
  #expect(HotKey(keyCode: 1, modifiers: [.option, .shift]).isValid(for: .detectSubtitles))
  // Bare function keys are allowed for one-shot actions, but not for hold-to-peek which needs a modifier for release checks.
  #expect(HotKey(keyCode: 122, modifiers: []).isValid(for: .toggleBlur))  // F1
  #expect(HotKey(keyCode: 64, modifiers: []).isValid(for: .toggleBlur))  // F17
  #expect(HotKey(keyCode: 122, modifiers: []).isValid(for: .drawArea))  // F1
  #expect(HotKey(keyCode: 122, modifiers: []).isValid(for: .detectSubtitles))  // F1
  #expect(!HotKey(keyCode: 122, modifiers: []).isValid(for: .peek))
  #expect(!HotKey(keyCode: 64, modifiers: []).isValid(for: .peek))
  #expect(HotKey(keyCode: 64, modifiers: [.option]).isValid(for: .peek))
  // Bare or Shift-only non-function keys are always rejected.
  #expect(!HotKey(keyCode: 11, modifiers: []).isValid(for: .toggleBlur))
  #expect(!HotKey(keyCode: 11, modifiers: [.shift]).isValid(for: .toggleBlur))
  #expect(!HotKey(keyCode: 2, modifiers: []).isValid(for: .drawArea))
  #expect(!HotKey(keyCode: 2, modifiers: [.shift]).isValid(for: .drawArea))
  #expect(!HotKey(keyCode: 1, modifiers: []).isValid(for: .detectSubtitles))
  #expect(!HotKey(keyCode: 1, modifiers: [.shift]).isValid(for: .detectSubtitles))
  #expect(!HotKey(keyCode: 49, modifiers: [.shift]).isValid(for: .peek))
}

@Test func standardBindingsAreValidAndDistinct() {
  let bindings = HotKeyBindings.standard
  let toggle = bindings.toggleBlur
  let peek = bindings.peek
  let drawArea = bindings.drawArea
  let detect = bindings.detectSubtitles
  #expect(toggle != nil && toggle!.isValid(for: .toggleBlur))
  #expect(peek != nil && peek!.isValid(for: .peek))
  #expect(drawArea != nil && drawArea!.isValid(for: .drawArea))
  #expect(detect != nil && detect!.isValid(for: .detectSubtitles))
  #expect(Set([toggle!, peek!, drawArea!, detect!]).count == 4)
  #expect(bindings.conflictingAction(for: toggle!, excluding: .toggleBlur) == nil)
  #expect(bindings.conflictingAction(for: peek!, excluding: .peek) == nil)
  #expect(bindings.conflictingAction(for: drawArea!, excluding: .drawArea) == nil)
  #expect(bindings.conflictingAction(for: detect!, excluding: .detectSubtitles) == nil)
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

  // Clearing a binding succeeds and round-trips through Codable (including drawArea).
  let cleared = bindings.update(nil, for: .peek)
  #expect(cleared == nil)
  #expect(bindings.peek == nil)
  let clearedDraw = bindings.update(nil, for: .drawArea)
  #expect(clearedDraw == nil)
  #expect(bindings.drawArea == nil)

  let data = try JSONEncoder().encode(bindings)
  let decoded = try JSONDecoder().decode(HotKeyBindings.self, from: data)
  #expect(decoded == bindings)
}

@Test func legacyBindingsWithoutNewActionsInheritDefaultsUnlessConflicting() throws {
  let legacy = Data(#"{"toggleBlur":{"keyCode":11,"modifiers":10},"peek":{"keyCode":49,"modifiers":10}}"#.utf8)
  let decoded = try JSONDecoder().decode(HotKeyBindings.self, from: legacy)
  #expect(decoded.drawArea == HotKeyBindings.standard.drawArea)
  #expect(decoded.detectSubtitles == HotKeyBindings.standard.detectSubtitles)

  // If the user previously assigned ⌥⇧D (keyCode 2) to toggleBlur and ⌥⇧S (keyCode 1) to peek,
  // both new actions stay nil instead of duplicating.
  let conflictingLegacy = Data(
    #"{"toggleBlur":{"keyCode":2,"modifiers":10},"peek":{"keyCode":1,"modifiers":10}}"#.utf8)
  let decodedConflicting = try JSONDecoder().decode(HotKeyBindings.self, from: conflictingLegacy)
  #expect(decodedConflicting.drawArea == nil)
  #expect(decodedConflicting.detectSubtitles == nil)

  // Preferences written with drawArea but before detectSubtitles inherit ⌥⇧S unless drawArea uses it.
  let v2Legacy = Data(
    #"{"toggleBlur":{"keyCode":11,"modifiers":10},"peek":{"keyCode":49,"modifiers":10},"drawArea":{"keyCode":1,"modifiers":10}}"#.utf8)
  let decodedV2 = try JSONDecoder().decode(HotKeyBindings.self, from: v2Legacy)
  #expect(decodedV2.detectSubtitles == nil)
}

@Test func rejectsReservedCommonCommandShortcuts() {
  var bindings = HotKeyBindings.standard
  let original = bindings
  for keyCode: UInt32 in [12, 13, 8, 9, 7, 6, 0, 1, 4, 46, 43] {  // Q, W, C, V, X, Z, A, S, H, M, ,
    let reserved = HotKey(keyCode: keyCode, modifiers: [.command])
    #expect(reserved.isReservedCommonShortcut)
    let issue = bindings.update(reserved, for: .toggleBlur)
    #expect(issue?.kind == .reserved)
    #expect(bindings == original)
  }
  // Adding Option or Shift with Command is allowed.
  let cmdOptW = HotKey(keyCode: 13, modifiers: [.command, .option])
  #expect(!cmdOptW.isReservedCommonShortcut)
  #expect(bindings.validate(cmdOptW, for: .toggleBlur) == nil)
}
