import AppKit

/// Windows editing commands that differ from the standard macOS text bindings.
final class EditorTextView: NSTextView {
  private var keyboardAnchor: Int?

  override func setSelectedRanges(
    _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
  ) {
    keyboardAnchor = nil
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
  }

  func handleEditingKey(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.control, .shift, .option, .command])
    let extending = modifiers.contains(.shift)
    let control = modifiers.contains(.control)
    guard modifiers.isSubset(of: [.control, .shift]), !hasMarkedText() else { return false }
    switch event.keyCode {
    case 114 where modifiers == .control: copy(nil)
    case 114 where modifiers == .shift: paste(nil)
    case 117 where modifiers == .shift: cut(nil)
    case 51, 117:
      guard modifiers == .control else { return false }
      if selectedRange().length == 0 {
        move(
          to: wordBoundary(from: selectedRange().location, forward: event.keyCode == 117),
          extending: true)
      }
      if selectedRange().length > 0 { insertText("", replacementRange: selectedRange()) }
    case 123, 124, 125, 126, 115, 119:
      let forward = [124, 125, 119].contains(event.keyCode)
      let cursor = activeCursor()
      let text = string as NSString
      let destination: Int
      switch event.keyCode {
      case 123, 124:
        guard control else { return false }
        destination = wordBoundary(from: cursor, forward: forward)
      case 125, 126:
        guard control else { return false }
        let line = text.lineRange(for: NSRange(location: cursor, length: 0))
        if forward {
          destination = NSMaxRange(line)
        } else if cursor == line.location && cursor > 0 {
          destination = text.lineRange(for: NSRange(location: cursor - 1, length: 0)).location
        } else {
          destination = line.location
        }
      default:
        if control {
          destination = forward ? text.length : 0
        } else {
          if forward {
            if extending { moveToEndOfLineAndModifySelection(nil) } else { moveToEndOfLine(nil) }
          } else {
            if extending {
              moveToBeginningOfLineAndModifySelection(nil)
            } else {
              moveToBeginningOfLine(nil)
            }
          }
          return true
        }
      }
      move(to: destination, extending: extending)
    default: return false
    }
    return true
  }

  private func activeCursor() -> Int {
    let range = selectedRange()
    if let anchor = keyboardAnchor, range.length > 0 {
      return anchor == range.location ? NSMaxRange(range) : range.location
    }
    if range.length > 0 && selectionAffinity == .upstream { return range.location }
    return NSMaxRange(range)
  }

  private func move(to destination: Int, extending: Bool) {
    let range = selectedRange()
    let cursor = activeCursor()
    let anchor = keyboardAnchor ?? (cursor == range.location ? NSMaxRange(range) : range.location)
    let start = extending ? anchor : destination
    let selection = NSRange(location: min(start, destination), length: abs(start - destination))
    setSelectedRange(
      selection, affinity: destination < start ? .upstream : .downstream, stillSelecting: false)
    keyboardAnchor = extending ? anchor : nil
    scrollRangeToVisible(NSRange(location: destination, length: 0))
  }

  private func wordBoundary(from cursor: Int, forward: Bool) -> Int {
    // Windows stops at the start of the next word, including intervening spaces
    // in a forward selection. AppKit's double-click ranges respect Unicode.
    guard let storage = textStorage else { return cursor }
    let text = storage.mutableString
    var pos = cursor
    func isSpace(_ index: Int) -> Bool {
      guard let scalar = UnicodeScalar(text.character(at: index)) else { return false }
      return CharacterSet.whitespaces.contains(scalar)
    }
    if forward {
      guard pos < text.length else { return pos }
      if !isSpace(pos) { pos = NSMaxRange(storage.doubleClick(at: pos)) }
      while pos < text.length && isSpace(pos) { pos += 1 }
    } else {
      while pos > 0 && isSpace(pos - 1) { pos -= 1 }
      if pos > 0 { pos = storage.doubleClick(at: pos - 1).location }
    }
    return pos
  }
}

/// The rules of automatic indentation and bullet lists, apart from the view so they can be tested.
enum Indentation {
  static let key = "autoIndent"
  static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
  static let bullets: Set<Character> = ["-", "*", "+", "•"]
  /// Shift-Tab takes away one tab or up to this many spaces.
  static let spaces = 4

  private static func isBlank(_ c: Character) -> Bool { c == " " || c == "\t" }

  /// The spaces and tabs a line starts with.
  static func indent(of line: String) -> String { String(line.prefix(while: isBlank)) }

  /// The bullet a line starts with after its indentation, with the blanks that follow it.
  static func bullet(of line: String) -> String? {
    let rest = line.drop(while: isBlank)
    guard let mark = rest.first, bullets.contains(mark) else { return nil }
    let blanks = rest.dropFirst().prefix(while: isBlank)
    return blanks.isEmpty ? nil : String(mark) + blanks
  }

  /// What Return does, given the text of the line before the caret and whether the caret is at
  /// the end of the line: how many characters before the caret go away and what is typed. The
  /// new line repeats the indentation, and at the end of a bullet line also the bullet. Return
  /// on a bullet with nothing after it removes the bullet, which ends the list.
  static func onReturn(before: String, atEnd: Bool) -> (deleting: Int, inserting: String) {
    let indent = indent(of: before)
    guard atEnd, let bullet = bullet(of: before) else { return (0, "\n" + indent) }
    if before == indent + bullet { return (bullet.utf16.count, "") }
    return (0, "\n" + indent + bullet)
  }

  /// A block of whole lines one level further in, or one level back. Empty lines stay empty.
  static func shifted(_ block: String, inward: Bool) -> String {
    block.components(separatedBy: "\n").map { line -> String in
      if inward { return line.isEmpty ? line : "\t" + line }
      if line.hasPrefix("\t") { return String(line.dropFirst()) }
      return String(line.dropFirst(min(spaces, line.prefix { $0 == " " }.count)))
    }.joined(separator: "\n")
  }
}

extension EditorTextView {
  override func insertNewline(_ sender: Any?) {
    guard Indentation.enabled, !hasMarkedText() else { return super.insertNewline(sender) }
    let text = string as NSString
    let selection = selectedRange()
    let start = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
    let end = NSMaxRange(selection)
    let before = text.substring(with: NSRange(location: start, length: selection.location - start))
    let step = Indentation.onReturn(
      before: before, atEnd: end == text.length || text.character(at: end) == 10)
    insertText(
      step.inserting,
      replacementRange: NSRange(
        location: selection.location - step.deleting, length: selection.length + step.deleting))
  }

  /// Tab indents the selected block: a selection that spans lines or covers a whole line.
  /// Any other selection is replaced by a tab, as before.
  override func insertTab(_ sender: Any?) {
    let text = string as NSString
    let selection = selectedRange()
    guard Indentation.enabled, !hasMarkedText(), selection.length > 0 else {
      return super.insertTab(sender)
    }
    let lines = selectedLines()
    var contentsEnd = 0
    text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: lines)
    let spansLines = text.substring(with: lines).dropLast().contains("\n")
    guard spansLines || (selection.location == lines.location && NSMaxRange(selection) >= contentsEnd)
    else { return super.insertTab(sender) }
    shiftLines(inward: true)
  }

  /// Shift-Tab takes one level of indentation from the selected lines, or from the caret's line.
  override func insertBacktab(_ sender: Any?) {
    guard Indentation.enabled, !hasMarkedText() else { return super.insertBacktab(sender) }
    shiftLines(inward: false)
  }

  /// The whole lines the selection touches. A selection that ends right after a line break
  /// does not reach into the next line.
  private func selectedLines() -> NSRange {
    let text = string as NSString
    var selection = selectedRange()
    if selection.length > 0 && text.character(at: NSMaxRange(selection) - 1) == 10 {
      selection.length -= 1
    }
    return text.lineRange(for: selection)
  }

  private func shiftLines(inward: Bool) {
    let text = string as NSString
    let selection = selectedRange()
    let lines = selectedLines()
    let old = text.substring(with: lines)
    let new = Indentation.shifted(old, inward: inward)
    guard new != old, shouldChangeText(in: lines, replacementString: new) else { return }
    textStorage?.replaceCharacters(in: lines, with: new)
    didChangeText()
    if selection.length > 0 {
      setSelectedRange(NSRange(location: lines.location, length: (new as NSString).length))
    } else {
      let moved = selection.location + (new as NSString).length - lines.length
      setSelectedRange(NSRange(location: max(lines.location, moved), length: 0))
    }
  }
}
