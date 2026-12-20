/// The current value of an editor and the values Undo and Redo return to.
struct DrawingHistory<Value: Equatable>: Equatable {
    private(set) var current: Value
    private var undoStack: [Value] = []
    private var redoStack: [Value] = []
    /// Undo steps kept; the oldest are dropped beyond it.
    let limit: Int

    init(_ initial: Value, limit: Int = 100) {
        current = initial
        self.limit = max(limit, 1)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Makes `value` current and undoable, and forgets what Redo would have restored. Returns `false`,
    /// changing nothing, when `value` equals the current value.
    @discardableResult
    mutating func commit(_ value: Value) -> Bool {
        guard value != current else { return false }
        undoStack.append(current)
        if undoStack.count > limit {
            undoStack.removeFirst(undoStack.count - limit)
        }
        redoStack.removeAll()
        current = value
        return true
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(current)
        current = previous
        return true
    }

    @discardableResult
    mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(current)
        current = next
        return true
    }
}
