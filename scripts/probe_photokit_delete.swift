#!/usr/bin/env swift
// Task 2 follow-up — the deletion path that replaces the (nonexistent)
// AppleScript media-item delete.
//
//   photokit_delete delete <localIdentifier> [<localIdentifier> ...]
//
// Performs PHAssetChangeRequest.deleteAssets through the synchronous,
// throwing performChanges API and then re-fetches each identifier to report
// what PhotoKit can still see.  PhotoKit exposes no enumeration of Recently
// Deleted, so confirming the 30-day safety net is a separate human step in the
// Photos UI — this proves the item left the library and the call succeeded.
//
// Refuses to act unless every identifier is passed explicitly on the command
// line: there is no query-and-delete mode, so a probe cannot mass-delete.

import Foundation
import Photos

let logURL = URL(fileURLWithPath: "/tmp/keepers_probe/delete.log")

func emit(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
    // When launched via `open` stdout goes nowhere useful, so keep a log too.
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    } else {
        try? (line + "\n").write(to: logURL)
    }
}

guard CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "delete" else {
    emit("usage: photokit_delete delete <localIdentifier> ...")
    exit(64)
}
let ids = Array(CommandLine.arguments.dropFirst(2)).filter { !$0.isEmpty }
guard !ids.isEmpty else { emit("no identifiers"); exit(64) }

let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
emit("rw authorization: \(status.rawValue) (2=authorized 4=limited)")
if status == .denied || status == .restricted {
    emit("library write access refused")
    exit(2)
}

// Resolve first, so a typo'd identifier is reported as missing rather than
// silently deleting nothing.
let opts = PHFetchOptions()
opts.includeHiddenAssets = true
var found: [PHAsset] = []
for id in ids {
    let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: opts)
    if let asset = fetch.firstObject {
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
var changeBlockRan = false
var answered = false
var ok = false
var failure: Error? = nil

PHPhotoLibrary.shared().performChanges({
    changeBlockRan = true
    PHAssetChangeRequest.deleteAssets(found as NSFastEnumeration)
}, completionHandler: { success, error in
    ok = success
    failure = error
    answered = true
})

let waitSeconds = TimeInterval(ProcessInfo.processInfo
    .environment["KEEPERS_DELETE_TIMEOUT"] ?? "120") ?? 120
let deadline = Date().addingTimeInterval(waitSeconds)
while !answered && Date() < deadline {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
}
emit("change block ran: \(changeBlockRan)")
if !answered {
    emit("TIMEOUT: completion never delivered (answered=\(answered))")
    exit(3)
}
emit("completion: ok=\(ok) error=\(failure.map { String(describing: $0) } ?? "none")")
if let ns = failure as NSError? {
    emit("  domain=\(ns.domain) code=\(ns.code) userInfo=\(ns.userInfo)")
}
let result: Result<Void, Error> = ok ? .success(()) : .failure(failure ?? NSError(domain: "Keepers", code: -1, userInfo: nil))

switch result {
case .success:
    emit("PERFORMCHANGES: OK")
case .failure(let error):
    emit("PERFORMCHANGES: FAILED \(type(of: error)): \(error.localizedDescription)")
    exit(4)
}

// What does PhotoKit see now?
Thread.sleep(forTimeInterval: 1.0)
var stillVisible = 0
for asset in found {
    let after = PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier],
                                    options: opts)
    let present = after.firstObject != nil
    if present { stillVisible += 1 }
    emit("AFTER \(asset.localIdentifier) present=\(present)")
}
emit("summary: deleted=\(found.count - stillVisible) still_visible=\(stillVisible)")
exit(stillVisible == 0 ? 0 : 5)
