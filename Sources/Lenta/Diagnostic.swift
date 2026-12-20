import Foundation
import LentaCore
import Sparkle

/// System errors can contain file names, URLs and request fields in both the
/// description and the domain. Export only known categories and numeric codes.
enum Diagnostic {
    static func version(_ value: String) -> String {
        value.utf8.count <= 17 && ReleaseVersion(value) != nil ? value : "unknown"
    }

    static func errorCodes(_ error: Error) -> String {
        var current: NSError? = error as NSError
        var codes: [String] = []
        while let cause = current, codes.count < 4 {
            let category: String
            switch cause.domain {
            case SUSparkleErrorDomain: category = "sparkle"
            case NSURLErrorDomain: category = "url"
            case NSCocoaErrorDomain: category = "cocoa"
            case NSPOSIXErrorDomain: category = "posix"
            default: category = "other"
            }
            codes.append("\(category)/\(cause.code)")
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return codes.joined(separator: ",")
    }
}
