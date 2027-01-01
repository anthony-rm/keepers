import AppKit
import KeepersCore
import KeepersPhotoKit
import SwiftUI

/// Interactive mini group on onboarding / "How Keepers works": generated
/// artwork (never a real photo), tap-to-mark so the unusual default — kept,
/// tap to delete — is learned before the library opens.
@MainActor
final class SampleDemoModel: ObservableObject {
    @Published var marked: Set<Int> = []

    func toggle(_ index: Int) {
        if marked.contains(index) { marked.remove(index) } else { marked.insert(index) }
    }

    func reset() { marked = [] }
}

struct SampleArtworkView: View {
    let variant: Int

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                LinearGradient(colors: palette, startPoint: .top, endPoint: .bottom)
                Circle()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: size.width * 0.28, height: size.width * 0.28)
                    .position(x: size.width * (variant == 1 ? 0.68 : 0.32),
                              y: size.height * 0.30)
                Path { path in
                    let base = size.height * 0.72
                    path.move(to: CGPoint(x: 0, y: base))
                    path.addLine(to: CGPoint(x: size.width * 0.34, y: size.height * 0.36))
                    path.addLine(to: CGPoint(x: size.width * 0.60, y: size.height * 0.64))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * 0.42))
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.addLine(to: CGPoint(x: 0, y: size.height))
                    path.closeSubpath()
                }
                .fill(landColor)
                Rectangle()
                    .fill(Color.white.opacity(0.16))
                    .frame(height: size.height * 0.18)
                    .offset(y: size.height * 0.41)
            }
        }
    }

    private var palette: [Color] {
        switch variant {
        case 0: return [Color(red: 0.97, green: 0.62, blue: 0.38), Color(red: 0.99, green: 0.84, blue: 0.58)]
        case 1: return [Color(red: 0.25, green: 0.55, blue: 0.86), Color(red: 0.68, green: 0.85, blue: 0.95)]
        default: return [Color(red: 0.42, green: 0.30, blue: 0.68), Color(red: 0.90, green: 0.52, blue: 0.68)]
        }
    }

    private var landColor: Color {
        switch variant {
        case 0: return Color(red: 0.34, green: 0.18, blue: 0.22).opacity(0.85)
        case 1: return Color(red: 0.10, green: 0.28, blue: 0.42).opacity(0.85)
        default: return Color(red: 0.18, green: 0.12, blue: 0.34).opacity(0.88)
        }
    }
}

struct SampleGroupCard: View {
    @StateObject private var demo = SampleDemoModel()

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { index in
                    sampleTile(index)
                }
            }
            HStack(spacing: 8) {
                Text(demo.marked.isEmpty
                     ? "Tap a photo to mark it. The rest stay."
                     : "Marked photos go to Recently Deleted in Photos.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if !demo.marked.isEmpty {
                    Button("Reset") { demo.reset() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
            }
            .frame(minHeight: 20)
            .animation(.easeInOut(duration: 0.2), value: demo.marked.isEmpty)
        }
        .padding(16)
        .nativeGlassCard(cornerRadius: DesignRadius.bar)
        .shadow(color: .black.opacity(0.11), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sample group. Tap a photo to mark it for deletion")
    }

    private func sampleTile(_ index: Int) -> some View {
        let marked = demo.marked.contains(index)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        return Button {
            demo.toggle(index)
        } label: {
            SampleArtworkView(variant: index)
                .frame(width: 104, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: DesignRadius.medium))
                .saturation(marked ? 0.15 : 1)
                .opacity(marked ? 0.78 : 1)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignRadius.medium)
                        .stroke(marked ? Color.red : Color.clear, lineWidth: 2)
                )
                .overlay(alignment: .topTrailing) {
                    if marked {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.red)
                            .padding(5)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                }
                .scaleEffect(marked && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil
                           : .spring(response: 0.28, dampingFraction: 0.68),
                           value: marked)
        }
        .buttonStyle(.plain)
        // The sample tiles explain the gesture; they are not a keyboard
        // target. Focusable, the first one took the window's initial focus
        // under Full Keyboard Access and its ring read as "this photo is
        // selected" before the user had done anything.
        .focusable(false)
        .accessibilityLabel(localized(marked ? "Sample photo, marked for deletion" : "Sample photo"))
        .accessibilityHint("Marks or keeps this sample photo")
    }
}

/// A generated "photo" for the demo mode (never reads the user's library).
enum DemoArtwork {
    static func image(identifier: String, pixelSize: CGFloat, fit: ThumbnailFit) -> NSImage? {
        let size = max(200, min(1800, pixelSize))
        let width = Int(size)
        let height = Int(size * (fit == .fill ? 1.0 : 0.75))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        drawScene(identifier: identifier, size: NSSize(width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    private static func drawScene(identifier: String, size: NSSize) {
        // Photos in one demo group share a base name ("demo-lake") and differ
        // only by a trailing number: same scene, slightly different framing.
        let parts = identifier.split(separator: "-")
        let isNumbered = parts.last.flatMap { Int($0) } != nil
        let base = isNumbered ? parts.dropLast().joined(separator: "-") : identifier
        let variation = CGFloat(stableHash(identifier) % 100) / 100.0
        var seed = stableHash(base)
        func next() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFFFF) / 65535.0
        }
        let palette: [(NSColor, NSColor, NSColor)] = [
            (NSColor(calibratedRed: 0.97, green: 0.60, blue: 0.36, alpha: 1),
             NSColor(calibratedRed: 0.99, green: 0.85, blue: 0.58, alpha: 1),
             NSColor(calibratedRed: 0.35, green: 0.20, blue: 0.24, alpha: 1)),
            (NSColor(calibratedRed: 0.22, green: 0.52, blue: 0.84, alpha: 1),
             NSColor(calibratedRed: 0.70, green: 0.86, blue: 0.96, alpha: 1),
             NSColor(calibratedRed: 0.10, green: 0.28, blue: 0.42, alpha: 1)),
            (NSColor(calibratedRed: 0.42, green: 0.30, blue: 0.68, alpha: 1),
             NSColor(calibratedRed: 0.90, green: 0.54, blue: 0.68, alpha: 1),
             NSColor(calibratedRed: 0.18, green: 0.12, blue: 0.34, alpha: 1)),
            (NSColor(calibratedRed: 0.16, green: 0.58, blue: 0.50, alpha: 1),
             NSColor(calibratedRed: 0.72, green: 0.90, blue: 0.78, alpha: 1),
             NSColor(calibratedRed: 0.08, green: 0.28, blue: 0.25, alpha: 1)),
        ]
        let pick = palette[Int(seed % UInt64(palette.count))]
        NSGradient(starting: pick.0, ending: pick.1)?.draw(in: NSRect(origin: .zero, size: size), angle: 90)
        let sunSize = size.width * (0.16 + next() * 0.08)
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: size.width * (0.18 + next() * 0.55 + (variation - 0.5) * 0.04),
                                    y: size.height * 0.62,
                                    width: sunSize, height: sunSize)).fill()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: size.height * 0.18))
        path.line(to: NSPoint(x: size.width * (0.25 + next() * 0.15 + (variation - 0.5) * 0.03),
                              y: size.height * (0.42 + next() * 0.16)))
        path.line(to: NSPoint(x: size.width * 0.58, y: size.height * 0.34))
        path.line(to: NSPoint(x: size.width, y: size.height * (0.48 + next() * 0.18)))
        path.line(to: NSPoint(x: size.width, y: 0))
        path.line(to: NSPoint(x: 0, y: 0))
        path.close()
        pick.2.withAlphaComponent(0.88).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.16).setFill()
        NSRect(x: 0, y: 0, width: size.width, height: size.height * 0.16).fill()
    }

    private static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

/// Help > How Keepers works: the onboarding explainer in sheet form.
struct HowItWorksView: View {
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("How Keepers works")
                .font(.title2.weight(.semibold))
            SampleGroupCard()
            VStack(alignment: .leading, spacing: 10) {
                point("hand.tap", "Tap a photo to mark it for deletion.")
                point("arrow.uturn.backward.circle", "Marked photos go to Recently Deleted in Photos for 30 days.")
                point("lock.shield", "Favorites, edited and hidden photos need a second tap.")
                point("checkmark.shield", "Nothing moves until you press Move. Photos makes the change, not Keepers.")
            }
            HStack {
                Spacer()
                Button("Done") { onClose() }
                    .nativeButton()
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(minWidth: 500, minHeight: 480)
        .accessibilityElement(children: .contain)
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(KeepersBrand.color)
                .frame(width: 20)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// File > Move History: the append-only DeletionLog.json in plain words.
struct HistoryView: View {
    @ObservedObject var model: KeepersFlow
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move History")
                .font(.title2.weight(.semibold))
            if model.historyEntries.isEmpty {
                Text("No photos moved yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(model.historyEntries.enumerated()), id: \.offset) { _, entry in
                            historyRow(entry)
                        }
                    }
                }
            }
            HStack {
                Text("Photos moved here are in Recently Deleted in Photos for 30 days.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { onClose() }
                    .nativeButton()
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(minWidth: 520, minHeight: 380)
        .accessibilityElement(children: .contain)
        .onAppear { model.loadHistory() }
    }

    private func historyRow(_ entry: DeletionLogEntry) -> some View {
        let skipped = Array(Set(entry.skippedPhrases.values)).sorted()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.deleted.isEmpty
                     ? localized("Nothing moved")
                     : (entry.deleted.count == 1
                        ? localized("Moved 1 photo")
                        : localized("Moved %d photos", entry.deleted.count)))
                    .font(.callout.weight(.medium))
                Spacer()
                Text(entry.committedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if entry.deleted.isEmpty {
                Text("Protected photos stayed in your library.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !skipped.isEmpty {
                Text(localized("Left in place: %@", skipped.joined(separator: ", ")))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeScrollCard(cornerRadius: DesignRadius.medium)
        .accessibilityElement(children: .combine)
    }
}

/// File > Progress…: total photos moved and the space they took, summed from
/// the append-only deletion log, plus a rough estimate of what keeping one
/// photo per group would save from the current groups.
struct StatsView: View {
    @ObservedObject var model: KeepersFlow
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Progress")
                .font(.title2.weight(.semibold))
            if model.stats.hasMovedPhotos {
                HStack(alignment: .top, spacing: 48) {
                    stat(localized("Photos moved"), "\(model.stats.photosMoved)", size: 36)
                    stat(localized("Space freed"), freedText, size: 36)
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nativeGlassCard(cornerRadius: DesignRadius.card)
            } else {
                Text("Nothing moved yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            }
            if !model.groups.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("If you kept one photo per group")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if model.isEstimatingSavings {
                        ProgressView()
                            .controlSize(.small)
                            .frame(minHeight: 43, alignment: .leading)
                    } else {
                        Text(savingsText)
                            .font(.system(size: 36, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .nativeNumericTextTransition()
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .nativeGlassCard(cornerRadius: DesignRadius.card)
                .accessibilityElement(children: .combine)
            }
            if !footnote.isEmpty {
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Done") { onClose() }
                    .nativeButton()
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(minWidth: 480)
        .accessibilityElement(children: .contain)
        .onAppear { model.loadStats() }
        .task { await model.loadPotentialSavings() }
    }

    private var freedText: String {
        guard model.stats.hasSizeData else { return "—" }
        return ByteCountFormatter.string(fromByteCount: model.stats.bytesFreed, countStyle: .file)
    }

    private var savingsText: String {
        guard model.potentialSavings.hasEstimate else { return "—" }
        let bytes = ByteCountFormatter.string(
            fromByteCount: model.potentialSavings.bytesSavable, countStyle: .file
        )
        return localized("~ %@", bytes)
    }

    private var footnote: String {
        var parts: [String] = []
        if model.stats.hasMovedPhotos {
            parts.append(localized("Photos moved here are in Recently Deleted in Photos for 30 days."))
            if model.stats.hasSizeData, model.stats.sizedPhotos < model.stats.photosMoved {
                parts.append(localized("Space is estimated."))
            }
        }
        if !model.groups.isEmpty, model.potentialSavings.measuredPhotos > 0,
           model.potentialSavings.unmeasuredPhotos > 0 {
            parts.append(localized("Space is estimated from the photos Photos could measure."))
        }
        return parts.joined(separator: " ")
    }

    private func stat(_ label: String, _ value: String, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .nativeNumericTextTransition()
        }
        .frame(minWidth: 130, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
