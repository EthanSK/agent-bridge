import Carbon
import Foundation

func keyCode(for baseCharacter: String) -> UInt16? {
    guard let input = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let rawLayout = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(rawLayout).takeUnretainedValue()
    guard let bytes = CFDataGetBytePtr(data) else { return nil }
    let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)

    // Resolve the unmodified base key before posting saved modifiers. In
    // Dvorak–QWERTY ⌘, resolving with Command would choose a different key.
    for code in UInt16(0)..<128 {
        var dead: UInt32 = 0
        var count = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdLast()),
                                    UInt32(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &count, &characters)
        if status == noErr && dead == 0 && count > 0 && String(utf16CodeUnits: characters, count: count).lowercased() == baseCharacter {
            return code
        }
    }
    return nil
}

guard CommandLine.arguments.count == 2,
      let code = keyCode(for: CommandLine.arguments[1]) else { exit(2) }
print(code)
