private extension RegexMatcher.Preset {
    init(id: String, title: String, pattern: String, flags: String = "gm",
         matching: [String], nonmatching: [String]) {
        let examples = matching.map { RegexMatcher.Example($0, shouldMatch: true) }
            + nonmatching.map { RegexMatcher.Example($0, shouldMatch: false) }
        self.init(id: id, title: title, pattern: pattern, flags: flags, examples: examples)
    }
}

public extension RegexMatcher {
    static let presets: [Preset] = [
        Preset(
            id: "mainland-mobile",
            title: "手机号",
            pattern: #"^1[3-9][0-9]{9}$"#,
            matching: ["13812345678", "19988887777"],
            nonmatching: ["12012345678", "1381234567", "138123456789"]
        ),
        Preset(
            id: "email",
            title: "邮箱",
            pattern: #"^[A-Za-z0-9_%+-]+(?:\.[A-Za-z0-9_%+-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}$"#,
            matching: ["test.user@example.com", "info@my-school.edu.cn"],
            nonmatching: ["bad_email@com", "@missinguser.com", "bad..email@example.com", "user@example-.com"]
        ),
        Preset(
            id: "url",
            title: "URL",
            pattern: #"^https?:\/\/(?:localhost|(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}|(?:(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\.){3}(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9]))(?::(?:[1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5]))?(?:[\/?#][^\s]*)?$"#,
            matching: [
                "https://it-tools.tech/regex-tester",
                "http://example.com?a=1",
                "http://localhost:3000",
                "https://127.0.0.1:8443/path?q=1#frag"
            ],
            nonmatching: [
                "ftp://example.com",
                "https://missing-tld",
                "https://example.com:70000",
                "https://-example.com"
            ]
        ),
        Preset(
            id: "html-tag-content",
            title: "HTML 标签",
            pattern: #"<([A-Za-z][A-Za-z0-9-]*)(?:\s[^<>]*)?>([\s\S]*?)<\/\1>"#,
            flags: "g",
            matching: [
                "<div>欢迎来到正则世界</div>",
                "<span>测试文本</span>",
                "<h1>标题</h1>",
                #"<a href="https://example.com">链接</a>"#
            ],
            nonmatching: ["<div>标签不匹配</span>", "<1div>非法标签</1div>"]
        ),
        Preset(
            id: "ipv4",
            title: "IPv4",
            pattern: #"^(?:(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\.){3}(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$"#,
            matching: ["192.168.1.1", "127.0.0.1", "0.0.0.0", "255.255.255.255"],
            nonmatching: ["256.1.1.1", "192.168.1", "192.168.01.1"]
        ),
        Preset(
            id: "strong-password",
            title: "强密码",
            pattern: #"^(?=.*[a-z])(?=.*[A-Z])(?=.*[0-9])[A-Za-z0-9]{8,}$"#,
            matching: ["Password123"],
            nonmatching: ["p12345678", "PASSWORD123", "Ab1", "Password 123"]
        ),
        Preset(
            id: "date-ymd",
            title: "日期",
            pattern: #"^(?!0000-)(?:(?:[0-9]{4})-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12][0-9]|3[01])|(?:0[469]|11)-(?:0[1-9]|[12][0-9]|30)|02-(?:0[1-9]|1[0-9]|2[0-8]))|(?:[02468][048]00|[13579][26]00|[0-9]{2}(?:0[48]|[2468][048]|[13579][26]))-02-29)$"#,
            matching: ["2023-05-20", "1998-12-31", "2024-02-29", "2000-02-29", "2400-02-29"],
            nonmatching: ["2023-13-01", "2023-01-32", "2023-02-29", "1900-02-29", "2100-02-29", "0000-01-01"]
        ),
        Preset(
            id: "duplicate-word",
            title: "重复单词",
            pattern: #"\b([A-Za-z]+)\s+\1\b"#,
            flags: "gi",
            matching: ["I love the the game.", "This is is a test.", "The the answer."],
            nonmatching: ["The theory is sound.", "area real"]
        ),
        Preset(
            id: "uuid",
            title: "UUID",
            pattern: #"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[1-5][0-9A-Fa-f]{3}-[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}$"#,
            matching: ["550e8400-e29b-41d4-a716-446655440000", "6ba7b810-9dad-11d1-80b4-00c04fd430c8"],
            nonmatching: ["550e8400e29b41d4a716446655440000", "550e8400-e29b-61d4-a716-446655440000"]
        ),
        Preset(
            id: "hex-color",
            title: "Hex 颜色",
            pattern: #"^#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$"#,
            matching: ["#fff", "#1A2b3C", "#11223344"],
            nonmatching: ["123456", "#12", "#ggg"]
        )
    ]
}
