#!/usr/bin/env swift
// Does a *bundled* helper get real PhotoKit access, where a bare CLI binary
// does not?  This is the gate for every write path (and for live-state reads),
// so it is probed before anything is built on top of it.
//
// Prints one line per step so the probe is readable in a log.

import Foundation
import Photos

func label(_ s: PHAuthorizationStatus) -> String {
    switch s {
    case .notDetermined: return "notDetermined"
    case .restricted: return "restricted"
    case .denied: return "denied"
    case .authorized: return "authorized"
    case .limited: return "limited"
    @unknown default: return "unknown(\(s.rawValue))"
    }
}

let bundle = Bundle.main
print("executable : \(CommandLine.arguments.first ?? "?")")
print("bundleId   : \(bundle.bundleIdentifier ?? "<none>")")
print("bundlePath : \(bundle.bundlePath)")
print("usage desc : \(bundle.infoDictionary?["NSPhotoLibraryUsageDescription"] as? String ?? "<missing>")")

let before = PHPhotoLibrary.authorizationStatus()
print("status     : \(label(before))")

if before != .authorized {
    let gate = DispatchSemaphore(value: 0)
    var after = before
    PHPhotoLibrary.requestAuthorization { s in
        after = s
        gate.signal()
    }
    if gate.wait(timeout: .now() + 60) == .timedOut {
        print("request    : TIMEOUT (prompt unanswered)")
        exit(2)
    }
    print("request    : \(label(after))")
    if after != .authorized { exit(2) }
}

// Prove the grant is real by actually reading the library.
let all = PHAsset.fetchAssets(with: nil)
print("assets     : \(all.count)")
var shown = 0
var listed = ""
all.enumerateObjects { asset, _, stop in
    let flag = asset.isFavorite ? "fav" : "-"
    let edit = asset.hasAdjustments ? "edit" : "-"
    listed += "  \(asset.localIdentifier) \(flag) \(edit)\n"
    shown += 1
    if shown >= 3 { stop.pointee = true }
}
print(listed)
exit(0)
