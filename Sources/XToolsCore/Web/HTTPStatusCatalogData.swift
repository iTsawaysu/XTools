private extension HTTPStatusEntry {
    init(_ code: Int, _ name: String, _ meaning: String, _ detail: String) {
        self.init(code: code, name: name, meaning: meaning, detail: detail, family: code / 100)
    }
}

extension HTTPStatusCatalog {
    public static let entries: [HTTPStatusEntry] = [
        // 1xx 信息
        .init(100, "Continue", "继续", "服务器已收到请求头，告诉客户端可以继续发送请求体（常用于上传大文件前的确认），避免白白传输会被拒绝的数据。"),
        .init(101, "Switching Protocols", "切换协议", "服务器同意按客户端要求切换协议，最常见于 HTTP 升级为 WebSocket 连接时的握手。"),
        .init(102, "Processing", "处理中", "WebDAV 扩展：服务器已收到请求并在处理中，但还没有结果，用来防止客户端等待超时。"),
        .init(103, "Early Hints", "早期提示", "在最终响应前先发送部分响应头（如 Link），让浏览器提前预加载 CSS、字体等资源，加快页面打开速度。"),

        // 2xx 成功
        .init(200, "OK", "请求成功", "最常见的成功响应。GET 时响应体是请求的资源，POST/PUT 时是操作结果。"),
        .init(201, "Created", "已创建资源", "请求成功并创建了新资源（如新用户、新订单），响应头 Location 通常指向新资源的地址。"),
        .init(202, "Accepted", "已接受", "请求已被接受但尚未处理完成，常用于异步任务（如排队的后台作业），不保证最终一定成功。"),
        .init(203, "Non-Authoritative Information", "非权威信息", "请求成功，但返回的内容被中间代理修改过，不一定与源服务器完全一致。"),
        .init(204, "No Content", "成功但无内容", "请求成功，但没有响应体。常见于删除操作或表单保存后，页面无需刷新。"),
        .init(205, "Reset Content", "重置内容", "请求成功，并要求客户端清空刚提交的表单，方便用户输入新内容。"),
        .init(206, "Partial Content", "部分内容", "服务器只返回了资源的一部分（按 Range 请求），用于断点续传和视频流的分段加载。"),
        .init(207, "Multi-Status", "多状态", "WebDAV：响应体（XML）中包含多个资源各自的状态码，一次请求可报告多个结果。"),
        .init(208, "Already Reported", "已报告", "WebDAV：在 207 响应中避免重复列出同一资源的状态。"),
        .init(226, "IM Used", "已使用实例操作", "服务器返回的是对资源做增量更新的结果（delta 编码），只传变化部分以节省带宽。"),

        // 3xx 重定向
        .init(300, "Multiple Choices", "多种选择", "请求的资源有多个可选版本（如不同格式或语言），由客户端或用户选择其一。"),
        .init(301, "Moved Permanently", "永久重定向", "资源已永久迁移到 Location 指向的新地址，浏览器和搜索引擎会更新链接。适合永久修改 URL。"),
        .init(302, "Found", "临时重定向", "资源暂时在另一个地址，客户端这次去新地址，但以后仍用原地址。"),
        .init(303, "See Other", "查看其他位置", "让客户端用 GET 去访问另一个地址，常用于表单提交后跳转结果页，防止刷新重复提交。"),
        .init(304, "Not Modified", "资源未修改", "资源自上次缓存以来没有变化，服务器不返回内容，浏览器直接用缓存，节省带宽。"),
        .init(305, "Use Proxy", "使用代理", "已废弃。原本要求通过指定代理访问资源，因安全问题被弃用。"),
        .init(307, "Temporary Redirect", "临时重定向", "类似 302，但保证请求方法不变（POST 仍是 POST）。"),
        .init(308, "Permanent Redirect", "永久重定向", "类似 301，但保证请求方法不变，适合永久迁移会接收 POST 的接口。"),

        // 4xx 客户端错误
        .init(400, "Bad Request", "请求语法错误", "请求格式有问题（语法错误、JSON 非法、缺少字段），需要客户端修正后重试。"),
        .init(401, "Unauthorized", "未认证", "名为未授权，实为未认证：没提供凭证或凭证无效。带 WWW-Authenticate 头说明如何登录。"),
        .init(402, "Payment Required", "需要付费", "保留状态码，部分 API 用它表示需要付费套餐或额度才能继续。"),
        .init(403, "Forbidden", "拒绝访问", "已认证但没有权限访问该资源。与 401 不同，重新登录也没用。"),
        .init(404, "Not Found", "资源不存在", "服务器上没有该地址的资源，可能被删、被移动或从未存在。最常见的网页错误。"),
        .init(405, "Method Not Allowed", "方法不允许", "地址存在但不支持该请求方法（如只接受 GET 的接口收到 POST），响应头 Allow 列出允许的方法。"),
        .init(406, "Not Acceptable", "不可接受", "服务器无法返回符合 Accept 头要求的格式（如向只支持 JSON 的接口要 XML）。"),
        .init(407, "Proxy Authentication Required", "需要代理认证", "类似 401，但需要先通过代理服务器的身份验证。"),
        .init(408, "Request Timeout", "请求超时", "客户端发送请求太慢，服务器等待超时主动断开，可重试。"),
        .init(409, "Conflict", "请求冲突", "请求与资源当前状态冲突（如注册已被占用的用户名、基于过期版本的编辑），需解决后重试。"),
        .init(410, "Gone", "已永久删除", "类似 404，但服务器明确知道资源已被永久删除，告诉客户端别再请求。"),
        .init(411, "Length Required", "需要长度", "服务器要求请求带 Content-Length 头声明请求体大小。"),
        .init(412, "Precondition Failed", "前置条件失败", "请求头中的条件（如 If-Match）未满足，常用于乐观锁防止覆盖他人修改。"),
        .init(413, "Content Too Large", "请求内容过大", "请求内容超过服务器愿意或能够处理的大小，常见于上传文件或请求体超过限制；若限制是临时的，响应可能通过 Retry-After 告知重试时间。"),
        .init(414, "URI Too Long", "地址过长", "请求 URL 太长，通常是查询字符串塞了太多数据，应改用请求体（如改成 POST）。"),
        .init(415, "Unsupported Media Type", "不支持的媒体类型", "请求体格式服务器不支持（如向只读 JSON 的接口发 XML），需设置正确的 Content-Type。"),
        .init(416, "Range Not Satisfiable", "范围无法满足", "请求的字节范围超出文件实际大小，常见于断点续传偏移信息过期。"),
        .init(417, "Expectation Failed", "期望失败", "服务器无法满足请求 Expect 头的要求（通常是 100-continue）。"),
        .init(418, "I'm a Teapot", "我是茶壶", "当前 IANA 注册表标为 unused（未使用）；它源自 RFC 2324 的愚人节 HTCPCP 茶壶玩笑，不代表现行通用 HTTP 语义。"),
        .init(421, "Misdirected Request", "请求定向错误", "请求被发到无法响应它的服务器，常见于 HTTP/2 连接复用，客户端可换新连接重试。"),
        .init(422, "Unprocessable Content", "无法处理的内容", "服务器能识别请求内容类型且语法正确，但无法处理其中的指令或语义；例如 JSON/XML 格式正确，但字段值或业务规则不满足。"),
        .init(423, "Locked", "已锁定", "WebDAV：目标资源被锁定，需先解锁才能修改。"),
        .init(424, "Failed Dependency", "依赖失败", "WebDAV：因为它依赖的前一个请求失败，所以本请求也无法执行。"),
        .init(425, "Too Early", "过早", "服务器不愿处理可能被重放的请求（与 TLS 1.3 的 0-RTT 早期数据相关）。"),
        .init(426, "Upgrade Required", "需要升级", "服务器拒绝当前协议，要求客户端升级（如改用 TLS 或更新的 HTTP 版本）。"),
        .init(428, "Precondition Required", "需要前置条件", "服务器要求请求带条件头（如 If-Match），防止两个客户端互相覆盖修改。"),
        .init(429, "Too Many Requests", "请求过于频繁", "限流：客户端在一段时间内请求过多，响应头 Retry-After 通常说明多久后可重试。"),
        .init(431, "Request Header Fields Too Large", "请求头过大", "请求头太大超出服务器限制，常因 Cookie 过大，减小后重试。"),
        .init(451, "Unavailable For Legal Reasons", "因法律原因不可用", "因法律要求（如法院命令或审查）被屏蔽。编号致敬小说《华氏 451》。"),

        // 5xx 服务器错误
        .init(500, "Internal Server Error", "服务器内部错误", "服务器端兜底错误，通常是未处理的异常或 bug，客户端没做错，需服务器修复。"),
        .init(501, "Not Implemented", "未实现", "服务器不支持该请求方法或功能。与 405 不同，是功能根本没做，而非这里不允许。"),
        .init(502, "Bad Gateway", "网关错误", "服务器作为网关/反向代理，从上游服务器收到了无效响应，常见于后端服务挂了。"),
        .init(503, "Service Unavailable", "服务不可用", "服务器暂时无法处理（过载或维护中），是临时状态，Retry-After 可能说明恢复时间。"),
        .init(504, "Gateway Timeout", "网关超时", "服务器作为网关/代理，等待上游服务器响应超时，通常是后端太慢或无响应。"),
        .init(505, "HTTP Version Not Supported", "不支持的 HTTP 版本", "服务器不支持请求使用的 HTTP 协议版本，现代环境少见。"),
        .init(506, "Variant Also Negotiates", "变体协商错误", "服务器内容协商配置出错导致循环引用，属服务器配置错误。"),
        .init(507, "Insufficient Storage", "存储空间不足", "WebDAV：服务器没有足够空间完成请求，通常是磁盘满了。"),
        .init(508, "Loop Detected", "检测到循环", "WebDAV：处理请求时（如深度复制）陷入死循环被中止。"),
        .init(510, "Not Extended", "未扩展", "当前 IANA 注册表标为 obsolete（已废弃）；它源自 RFC 2774 的 HTTP 扩展框架，表示请求未满足扩展策略，不应作为普通现行状态使用。"),
        .init(511, "Network Authentication Required", "需要网络认证", "强制门户（酒店、机场、咖啡馆 Wi-Fi 登录页）返回，需先登录才能上网。"),
    ]
}
