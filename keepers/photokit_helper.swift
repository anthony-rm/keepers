#!/usr/bin/env swift
// Task 12a/12b — the single Photos-bridge helper.
//
// Built as a *bundled* .app (not a bare CLI binary): only a signed bundle gets
// PhotoKit access.  A bare `swiftc` output reports "Photos access denied" no
// matter what, so the verifier and the deleter must share one bundle.
//
//   verify <uuid> [<uuid> ...]   -> one JSON line per uuid, stdout
//   delete <uuid> [<uuid> ...]  -> one JSON line per uuid, stdout
//
// Exit codes: 0 ok, 1 at least one uuid unanswerable, 2 Photos access refused,
// 3 usage, 4 delete failed.
//
// The delete path resolves every identifier first (a typo reports as missing
// rather than silently deleting nothing), then performs the change block and
// re-fetches each uuid to report what PhotoKit can still see.  This is the
// replacement for the AppleScript media-item delete, which Photos' sdef
// restricts to albums and folders and which fails with -10000 on media items.

import Foundation
import Photos

let logURL = URL(fileURLWithPath: "/tmp/keepers_helper.log")

func emit(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    } else {
        try? (line + "\n").data(using: .utf8)?.write(to: logURL)
    }
}

guard CommandLine.arguments.count >= 3 else {
    emit("usage: photokit_helper verify|delete <uuid> [<uuid> ...]")
    exit(3)
}
let mode = CommandLine.arguments[1]
let ids = Array(CommandLine.arguments.dropFirst(2)).filter { !$0.isEmpty }
guard !ids.isEmpty else { emit("no identifiers"); exit(3) }

let opts = PHFetchOptions()
opts.includeHiddenAssets = true

/// The JSON line the Python side parses.  The field names must match
/// `keepers/live_state.py` (`isEdited` -> `edited`, `exists`).
struct Result: Codable {
    let uuid: String
    let favorite: Bool
    let isEdited: Bool
    let exists: Bool
}

func fetch(_ id: String) -> PHAsset? {
    PHAsset.fetchAssets(withLocalIdentifiers: [id], options: opts).firstObject
}

// -- verify -------------------------------------------------------------
if mode == "verify" {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    if status != .authorized && status != .limited {
        emit("error Photos authorization \(status.rawValue)")
        exit(2)
    }
    let enc = JSONEncoder()
    enc.outputFormatting = .withoutEscapingSlashes
    var anyMissing = false
    for id in ids {
        if let asset = fetch(id) {
            let r = Result(uuid: id, favorite: asset.isFavorite,
                            isEdited: asset.hasAdjustments, exists: true)
            if let data = try? enc.encode(r),
               let line = String(data: data, encoding: .utf8) { emit(line) }
        } else {
            emit("{\"uuid\":\"\(id)\",\"favorite\":false,\"isEdited\":false,\"exists\":false}")
            anyMissing = true
        }
    }
    exit(anyMissing ? 1 : 0)
}

// -- delete -------------------------------------------------------------
if mode != "delete" {
    emit("unknown mode: \(mode)")
    exit(3)
}

let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
emit("rw authorization: \(status.rawValue) (2=authorized 4=limited)")
if status == .denied || status == .restricted {
    emit("library write access refused")
    exit(2)
}

// Resolve first, so a typo'd identifier is reported as missing rather than
// silently deleting nothing.
var found: [PHAsset] = []
for id in ids {
    if let asset = fetch(id) {
        found.append(asset)
        emit("RESOLVED \(id) favorite=\(asset.isFavorite) edited=\(asset.hasAdjustments)")
    } else {
        emit("MISSING \(id)")
    }
}
guard !found.isEmpty else { emit("nothing to delete"); exit(1) }

// performChanges delivers its completion handler on the *main queue*.  A CLI
// helper has no run loop, and blocking the main thread on a semaphore
// deadlocks the delivery, so pump the main run loop until it answers.
var answered = false
var ok = false
var failure: Error? = nil
PHPhotoLibrary.shared().performChanges({
    PHAssetChangeRequest.deleteAssets(found as NSFastEnumeration)
}, completionHandler: { success, error in
    ok = success
    failure = error
    answered = true
})
let deadline = Date().addingTimeInterval(120)
while !answered && Date() < deadline {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
}
emit("change block answered: \(answered) ok=\(ok) error=\(failure.map { String(describing: $0) } ?? "none")")
if let ns = failure as NSError? {
    emit("  domain=\(ns.domain) code=\(ns.code)")
}
if !answered { exit(3) }
if !ok { exit(4) }

// What does PhotoKit see now?
Thread.sleep(forTimeInterval: 1.0)
var stillVisible = 0
for asset in found {
    let present = fetch(asset.localIdentifier) != nil
    if present { stillVisible += 1 }
    emit("AFTER \(asset.localIdentifier) present=\(present)")
}
emit("summary: deleted=\(found.count - stillVisible) still_visible=\(stillVisible)")
exit(stillVisible == 0 ? 0 : 5)
