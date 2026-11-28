// SPDX-License-Identifier: GPL-3.0-only

import Foundation

struct AgyReleaseManifest: Codable {
    let version: String
    let url: String
    let sha512: String

    var validatedDownloadURL: URL? {
        let versionBytes = version.utf8
        guard (1...96).contains(versionBytes.count),
              let first = versionBytes.first, (48...57).contains(first),
              versionBytes.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                      || $0 == 45 || $0 == 46 || $0 == 43
              }),
              sha512.utf8.count == 128,
              sha512.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let download = URL(string: url), download.scheme?.lowercased() == "https",
              let host = download.host, !host.isEmpty, download.user == nil, download.password == nil else {
            return nil
        }
        return download
    }
}
