#!/usr/bin/env swift
// Task 12a — PhotoKit live-state verifier (Decision 8).
//
// Reads UUIDs (one per line on stdin, or as argv), fetches each from the
// Photos app the user currently has open, and prints one JSON object per
// line:
//
//     {"uuid":"...","favorite":true,"isEdited":true,"exists":true}
//
// Exit codes: 0 = all queries answered; 1 = a query failed (the line is
// still printed, with exists:false); 2 = Photos is not authorised or the
// library is not open.
//
// Compiled at first run with `swiftc -O keepers-verifier.swift -o <bin>`
// and cached in the app data dir.  The Keepers app refuses to commit when
// this helper is unavailable — there is no silent fallback.

import Foundation
import Photos

struct Result: Codable {
    let uuid: String
    let favorite: Bool
    let isEdited: Bool
    let exists: Bool
}

private let stderrHandle = FileHandle.standardError

private func emit(_ line: String) {
    if let data = line.data(using: .utf8) {
        stderrHandle.write(data)
    }
}

private func readUUIDs(_ args: [String]) -> [String] {
    if args.count > 1 {
        return args.dropFirst().filter { !$0.isEmpty }
    }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let text = String(data: data, encoding: .utf8) else {
        emit("{\"error\":\"stdin not utf8\"}")
        exit(2)
    }
    return text.split(whereSeparator: \.isWhitespace).map(String.init)
}

func main() {
    let uuids = readUUIDs(CommandLine.arguments)
    guard !uuids.isEmpty else {
        emit("{\"error\":\"no uuids\"}")
        exit(2)
    }

    switch PHPhotoLibrary.authorizationStatus() {
    case .authorized: break
    case .notDetermined:
        emit("{\"error\":\"Photos authorization not determined\"}")
        exit(2)
    default:
        emit("{\"error\":\"Photos not authorized\"}")
        exit(2)
    }

    let options = PHFetchOptions()
    options.includeHiddenAssets = false

    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes

    var anyFailure = false
    for uuid in uuids {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [uuid], options: options)
        guard let asset = fetch.firstObject else {
            let r = Result(uuid: uuid, favorite: false, isEdited: false, exists: false)
            if let data = try? encoder.encode(r),
               let line = String(data: data, encoding: .utf8) {
                emit(line)
            }
            anyFailure = true
            continue
        }
        let r = Result(uuid: uuid,
                       favorite: asset.isFavorite,
                       isEdited: asset.hasAdjustments,
                       exists: true)
        if let data = try? encoder.encode(r),
           let line = String(data: data, encoding: .utf8) {
            emit(line)
        }
    }

    exit(anyFailure ? 1 : 0)
}

main()