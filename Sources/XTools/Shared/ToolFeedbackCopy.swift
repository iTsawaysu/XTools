import Foundation

enum ToolFeedbackCopy {
    static let copied = "已复制"
    static let clipboardWriteFailure = "剪贴板写入失败。"
    static func copied(glyph: String) -> String {
        "已复制 \(glyph)"
    }
    static func copiedAll(noun: String) -> String {
        "已复制全部 \(noun)"
    }
    static func saved(fileName: String) -> String {
        "已保存 · \(fileName)"
    }
    static let savedOutput = "输出已保存"
    static let savedFile = "文件已保存"
    static func saved(count: Int, noun: String = "文件") -> String {
        "已保存 \(count) 个\(noun)"
    }
}
