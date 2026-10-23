#!/usr/bin/env swift
// Task 12a — PhotoKit live-state verifier (Decision 8).
//
// Reads UUIDs (argv, or one per line on stdin), fetches each from the Photos
// library the app currently has open, and prints one JSON object **per line on
// stdout**:
//
//     {"uuid":"...","favorite":true,"isEdited":true,"exists":true}
//
// Diagnostics/errors go to stderr, so stdout stays a clean data channel.
//
// Exit codes: 0 = every uuid answered; 1 = at least one uuid could not be
// found (still printed, with exists:false); 2 = Photos access unavailable.
//
// Hidden assets ARE included: this helper's job is to report the truth about a
// uuid, and "hidden" is a state the caller must see, not an absence.
//
// Build: swiftc -O keepers/verifier.swift -o <data-dir>/keepers-verifier
// The Keepers app refuses to commit when this helper is unavailable — there is
// no silent fallback (Decision 8).

import Foundation
import Photos

struct Result: Codable {
    let uuid: String
    let favorite: Bool
    let isEdited: Bool
    let exists: Bool
}

private func emitStdout(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

private func emitStderr(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

private func fail(_ message: String) -> Never {
    emitStderr(message)
    exit(2)
}

private func readUUIDs(_ args: [String]) -> [String] {
    let fromArgs = args.dropFirst().filter { !$0.isEmpty }
    if !fromArgs.isEmpty { return Array(fromArgs) }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let text = String(data: data, encoding: .utf8) else {
        fail("stdin not utf8")
    }
    return text.split(whereSeparator: \.isWhitespace).map(String.init)
}

/// PhotoKit authorization.  A bundled app gets a TCC prompt here; a bare CLI
/// binary never does, so the wait is bounded by KEEPERS_PHOTO_AUTH_TIMEOUT.
private func ensureAuthorized() {
    let status = PHPhotoLibrary.authorizationStatus()
    if status == .authorized { return }
    guard status == .notDetermined else {
        fail("Photos access denied (status \(status.rawValue))")
    }
    let timeout = TimeInterval(ProcessInfo.processInfo
        .environment["KEEPERS_PHOTO_AUTH_TIMEOUT"] ?? "120") ?? 120
    let gate = DispatchSemaphore(value: 0)
    var granted = false
    PHPhotoLibrary.requestAuthorization { newStatus in
        granted = (newStatus == .authorized)
        gate.signal()
    }
    if gate.wait(timeout: .now() + timeout) == .timedOut {
        fail("Photos authorization prompt unanswered after \(Int(timeout))s")
    }
    if !granted { fail("Photos authorization refused") }
}

func run() -> Int32 {
    let uuids = readUUIDs(CommandLine.arguments)
    if uuids.isEmpty { fail("no uuids") }

    ensureAuthorized()

    let options = PHFetchOptions()
    options.includeHiddenAssets = true

    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes

    var anyMissing = false
    for uuid in uuids {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [uuid], options: options)
        let result: Result
        if let asset = fetch.firstObject {
            result = Result(uuid: uuid,
                            favorite: asset.isFavorite,
                            isEdited: asset.hasAdjustments,
                            exists: true)
        } else {
            result = Result(uuid: uuid, favorite: false, isEdited: false, exists: false)
            anyMissing = true
        }
        if let data = try? encoder.encode(result),
           let line = String(data: data, encoding: .utf8) {
            emitStdout(line)
        }
    }
    return anyMissing ? 1 : 0
}

exit(run())