#if os(iOS)
import Foundation
import PencilKit
import XRCKit

/// Keeps the last drawing on disk, editable (PencilKit's data, not a flattened image), with its settings: one
/// JSON file, `{"drawingData", "lineWidth", "isInverted"}`. Each app keeps its own, in its own container.
///
/// A file in format 2, written by earlier development builds (`{"format": 2, …}`), is read too
/// (``LegacyCanvasDrawing``): its drawing becomes PencilKit strokes that light the same screen pixels. Before
/// the first save over such a file, it is copied next to it (``preserveCanvasFile()``), so that it is never lost.
/// Other files in the folder are never touched.
///
/// A file that exists but can't be read as a drawing is never overwritten: ``load()`` moves it aside, next to
/// it, and says so; if it can't be moved, nothing is saved until the next launch.
struct ScreenDrawingStore: Sendable {
    struct Snapshot: Codable, Equatable, Sendable {
        /// `PKDrawing.dataRepresentation()`.
        var drawingData: Data
        /// In screen pixels.
        var lineWidth: Int
        var isInverted: Bool
    }

    enum Loaded {
        /// No file: nothing was saved yet.
        case nothing
        case drawing(PKDrawing, Snapshot)
        /// A drawing in format 2, converted; the snapshot saves it in this format. The file
        /// must be preserved (``preserveCanvasFile()``) before it is saved over.
        case convertedFromCanvas(PKDrawing, Snapshot)
        /// The file wasn't a drawing; it was moved to `movedTo`, and the next save writes a new file.
        case setAside(movedTo: URL, reason: String)
        /// The file couldn't be read or moved aside: it is left as it is, and must not be overwritten.
        case unreadable(reason: String)
    }

    /// The file.
    let url: URL

    /// `Application Support/ScreenDrawing.json`, in the app's container.
    static var standard: ScreenDrawingStore {
        ScreenDrawingStore(url: .applicationSupportDirectory.appending(path: "ScreenDrawing.json"))
    }

    /// Where ``preserveCanvasFile()`` copies a file in format 2: `ScreenDrawing.canvas.json`,
    /// or `ScreenDrawing.canvas-2.json`, `-3`… when a different file already has that name.
    func canvasCopyURL(index: Int = 1) -> URL {
        let suffix = index == 1 ? "canvas" : "canvas-\(index)"
        return url.deletingLastPathComponent()
            .appending(path: "\(url.deletingPathExtension().lastPathComponent).\(suffix).\(url.pathExtension)")
    }

    /// Reads the file. It is only read, never written: a file that isn't a drawing is moved aside.
    func load() -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return .nothing }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .unreadable(reason: "The saved drawing couldn't be read: \(error.localizedDescription)")
        }
        if let format = LegacyCanvasDrawing.declaredFormat(of: data) {
            guard format == LegacyCanvasDrawing.format else {
                return setAside(because: "it was saved in an unknown format, \(format)")
            }
            return loadCanvasFile(data)
        }
        let reason: String
        do {
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            do {
                return .drawing(try PKDrawing(data: snapshot.drawingData), snapshot)
            } catch {
                reason = "its drawing data isn't a drawing"
            }
        } catch {
            reason = "it isn't a saved drawing"
        }
        return setAside(because: reason)
    }

    /// Writes the snapshot atomically, creating the folder if needed.
    func save(_ snapshot: Snapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Copies the file, in format 2, to ``canvasCopyURL(index:)`` unless a byte-identical copy
    /// is already there; a different file of that name is never replaced: the next free name is taken. Called
    /// before the first save over the file; if it throws, the file must not be saved over.
    /// - Returns: The copy, new or found; `nil` if there is no file left to preserve.
    @discardableResult
    func preserveCanvasFile() throws -> URL? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        let original = try Data(contentsOf: url)
        var index = 1
        while true {
            let copy = canvasCopyURL(index: index)
            if FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)) {
                if (try? Data(contentsOf: copy)) == original { return copy }
                index += 1
                continue
            }
            // `copyItem` never replaces a file; the copy is read back before the original may be saved over.
            try FileManager.default.copyItem(at: url, to: copy)
            guard try Data(contentsOf: copy) == original else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: copy.path(percentEncoded: false)])
            }
            return copy
        }
    }

    /// A file in format 2, converted; set aside if it isn't a valid one.
    private func loadCanvasFile(_ data: Data) -> Loaded {
        let file: LegacyCanvasDrawing.File
        do {
            file = try JSONDecoder().decode(LegacyCanvasDrawing.File.self, from: data)
        } catch {
            return setAside(because: "it isn't a saved drawing")
        }
        let image: XRCScreenImage
        do throws(LegacyCanvasDrawing.Failure) {
            image = try LegacyCanvasDrawing.inkImage(of: file)
        } catch {
            switch error {
            case .invalidBackground:
                return setAside(because: "its background isn't a picture of the canvas")
            case .rendering:
                // A valid file that couldn't be drawn now: left as it is, and not saved over.
                return .unreadable(reason: "The saved drawing couldn't be converted.")
            }
        }
        let drawing = LegacyCanvasDrawing.drawing(lighting: image)
        let snapshot = Snapshot(drawingData: drawing.dataRepresentation(), lineWidth: file.lineWidth,
                                isInverted: file.isInverted)
        return .convertedFromCanvas(drawing, snapshot)
    }

    /// Moves an unrecognised file aside, under a name that is free: `ScreenDrawing.unreadable-<date>.json`.
    private func setAside(because reason: String) -> Loaded {
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
            .dateTimeSeparator(.standard).timeSeparator(.omitted).dateSeparator(.omitted))
        let name = url.deletingPathExtension().lastPathComponent
        let directory = url.deletingLastPathComponent()
        var destination = directory.appending(path: "\(name).unreadable-\(stamp).\(url.pathExtension)")
        var index = 2
        while FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
            destination = directory.appending(path: "\(name).unreadable-\(stamp)-\(index).\(url.pathExtension)")
            index += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            return .setAside(movedTo: destination, reason: reason)
        } catch {
            return .unreadable(reason: "The saved drawing couldn't be used (\(reason)) or moved aside: \(error.localizedDescription)")
        }
    }
}
#endif
