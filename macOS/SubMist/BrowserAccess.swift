import AppKit
import SubMistCore

struct BrowserAccess: Sendable {
  var supports: @Sendable (String) -> Bool = { id in
    [
      "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta",
      "com.google.Chrome.dev", "com.google.Chrome.canary", "company.thebrowser.Browser", "com.brave.Browser",
      "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ].contains(id)
  }

  var permission: @Sendable (pid_t, Bool) -> Bool = { pid, prompt in
    let target = NSAppleEventDescriptor(processIdentifier: pid)
    return withExtendedLifetime(target) {
      AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, prompt) == noErr
    }
  }

  var read: @Sendable (pid_t, String) -> WebsiteRead = { pid, id in
    let event = NSAppleEventDescriptor(
      eventClass: kAECoreSuite, eventID: kAEGetData,
      targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid), returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(urlQuery(id), forKeyword: keyDirectObject)
    guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract, .dontRecord], timeout: 0.25),
      (reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0) == 0,
      let value = reply.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, !value.isEmpty
    else { return .failed }
    guard
      value.prefix(8).lowercased() == "https://" || value.prefix(7).lowercased() == "http://"
    else { return .page(nil) }
    return .page(WebsiteDomain(value))
  }

  static func urlQuery(_ id: String) -> NSAppleEventDescriptor {
    // Use the running process, never launch a browser or compile scripts against its dictionary.
    let safari = id.hasPrefix("com.apple.Safari")
    let window = object(
      code(id == "company.thebrowser.Browser" ? "WiND" : "cwin"), OSType(formAbsolutePosition), NSAppleEventDescriptor(int32: 1), .null())
    let tab = object(OSType(typeProperty), OSType(formPropertyID), NSAppleEventDescriptor(typeCode: code(safari ? "cTab" : "acTa")), window)
    return object(OSType(typeProperty), OSType(formPropertyID), NSAppleEventDescriptor(typeCode: code(safari ? "pURL" : "URL ")), tab)
  }

  private static func code(_ text: String) -> OSType {
    text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
  }

  private static func object(_ kind: OSType, _ form: OSType, _ key: NSAppleEventDescriptor, _ container: NSAppleEventDescriptor)
    -> NSAppleEventDescriptor
  {
    let record = NSAppleEventDescriptor.record()
    record.setDescriptor(NSAppleEventDescriptor(typeCode: kind), forKeyword: AEKeyword(keyAEDesiredClass))
    record.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
    record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
    record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
    return record.coerce(toDescriptorType: typeObjectSpecifier)!
  }
}
