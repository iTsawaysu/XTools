enum IndexEmptyStateCopy {
    static func autoCalculate(_ source: String) -> String { "输入\(source)后自动换算" }
    static func autoShow(_ source: String) -> String { "输入\(source)后自动显示" }
    static func autoGenerate(_ what: String) -> String { "选择\(what)后自动生成" }
    static func autoParse(_ source: String) -> String { "输入\(source)后自动解析" }
    static let noResults = "暂无匹配结果"
    static let noParsedResult = "暂无解析结果"
    static let noRecords = "暂无记录"
    static let outputWillShowHere = "输出将显示在这里"
    static let notAvailable = "暂无数据"
}
