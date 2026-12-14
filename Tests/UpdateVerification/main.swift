import Foundation
import UpdateKit

func entry(_ tag: String, draft: Bool = false, host: String = "github.com", size: Int = 12) -> [String: Any] {
    ["tag_name": tag, "prerelease": true, "draft": draft,
     "assets": [["name": "FileSight.zip", "state": "uploaded", "size": size,
                 "browser_download_url": "https://\(host)/jockerxb/FileSight/releases/download/\(tag)/FileSight.zip"]]]
}
func result(_ entries: [[String: Any]]) -> Release? {
    try! Release.latest(from: JSONSerialization.data(withJSONObject: entries))
}
let current = Release(tag: "v2.3.2")!
let newest = result([entry("v2.9"), entry("v2.10.1"), entry("v3.0", draft: true), entry("v2.3.2")])!
precondition(newest.version == "2.10.1" && newest.isNewer(than: current))
precondition(!current.isNewer(than: current))
precondition(!Release(tag: "v2.3.0")!.isNewer(than: Release(tag: "v2.3")!))
precondition(result([]) == nil)
precondition(result([entry("v2.3.3", size: 0),entry("v2.3.2")]) == nil)
precondition(result([entry("v3.0",host:"example.org")]) == nil)
precondition((try? Release.latest(from: Data("invalid".utf8))) == nil)
for invalid in ["", "2.3", "v2..1", "v2.3/other", "v3.4?x", "v3.2.1.1", "v2.-1"] {
    precondition(Release(tag: invalid) == nil)
}
print("PASS 版本比较、预览版、草稿、错误响应、无效下载包及下载地址校验")
