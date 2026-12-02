import Foundation

public extension Int64 {
    var bytesString: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

public extension UInt64 {
    var bytesString: String { Int64(clamping: self).bytesString }
}
