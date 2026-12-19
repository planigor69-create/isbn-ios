import Foundation
import CryptoKit

/// m.nlc.cn 请求体与签名，对齐 Sign.kt / Python 版 sign_headers
enum Sign {
    static func postBody(isbn: String) -> String {
        "{\"pageNum\":\"1\",\"pageSize\":\"10\",\"base\":\"NLC01S\",\"adjacent\":\"Y\",\"params\":[{\"key\":\"\(isbn)\",\"code\":\"ISB\"}]}"
    }

    private static func sortedBody(isbn: String) -> String {
        "{\"adjacent\":\"Y\",\"base\":\"NLC01S\",\"pageNum\":\"1\",\"pageSize\":\"10\",\"params\":{\"0\":{\"code\":\"ISB\",\"key\":\"\(isbn)\"}}}"
    }

    static func headers(isbn: String) -> [String: String] {
        let ts = String(Int64(Date().timeIntervalSince1970 * 1000))
        let plain = sortedBody(isbn: isbn) + ts
        let digest = Insecure.MD5.hash(data: Data(plain.utf8))
        let hex = digest.map { String(format: "%02X", $0) }.joined()
        return ["sign": hex, "signTime": ts]
    }
}
