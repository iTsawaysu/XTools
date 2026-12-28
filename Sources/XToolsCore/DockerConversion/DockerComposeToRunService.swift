import Foundation

public enum DockerComposeToRunError: Error, Equatable, Sendable, LocalizedError {
    case invalidYAML(FormatDiagnostic)
    case missingServicesSection
    case noServices
    case unresolvedInterpolation(String)
    case configurationTooDeep

    public var errorDescription: String? {
        DockerComposeToRunDiagnostics.message(for: self)
    }
}

public struct DockerComposeToRunResult: Equatable, Sendable {
    public let commands: [String]
    public let warnings: [String]
    public let warningDetails: [String]

    public init(commands: [String], warnings: [String], warningDetails: [String] = []) {
        self.commands = commands
        self.warnings = warnings
        self.warningDetails = warningDetails
    }
}

public enum DockerComposeToRunDiagnostics {
    static let invalidYAMLMessage = "无法解析 YAML：缩进或语法不合法。"
    static let missingServicesMessage = "未找到 services 段：Compose 文件需要顶级 services 键。"
    static let noServicesMessage = "services 段为空：至少需要一个服务定义。"

    private static let maximumMessageCharacters = 180
    private static let collapsedFieldPreviewCount = 5

    static func safeFieldName(_ field: String) -> String {
        let suffixes = ["(结构无法映射)", "(exec-form 无法等价映射)", "(无法映射空命令)", "(值冲突)", "(无法无损转换为整数秒)"]
        let suffix = suffixes.first(where: field.hasSuffix) ?? ""
        let path = suffix.isEmpty ? field : String(field.dropLast(suffix.count))
        guard path.utf8.count <= 96,
              path.range(of: #"^[A-Za-z0-9_.:/\[\]-]+$"#, options: .regularExpression) != nil else {
            return "未知字段"
        }
        return path + suffix
    }

    static func boundedDetails(_ details: [String]) -> [String] {
        var seen = Set<String>()
        let unique = details.filter { seen.insert($0).inserted }
        var visible = Array(unique.prefix(256))
        if unique.count > visible.count {
            visible.append("另有 \(unique.count - visible.count) 项转换提示，未展开显示。")
        }
        return visible
    }

    static func unmappedFieldsMessage(service: String, fields: [String]) -> String {
        let lead = "服务 \(service) 未映射字段（无对应）："
        let list = fields.joined(separator: "、")
        if lead.count + list.count <= maximumMessageCharacters {
            return lead + list
        }

        let previewFields = Array(fields.prefix(collapsedFieldPreviewCount))
        let showsAll = previewFields.count == fields.count
        let previewList = previewFields.joined(separator: "、") + (showsAll ? "" : "…")
        let preview = "服务 \(service) 有 \(fields.count) 个未映射字段（无对应）：\(previewList)"
        if preview.count <= maximumMessageCharacters {
            return preview
        }
        return "服务 \(service) 有 \(fields.count) 个未映射字段（无对应）。"
    }

    public static let invalidYAMLFallbackDiagnostic = FormatDiagnostic(
        formatName: "Compose 转换",
        message: invalidYAMLMessage,
        suggestion: "检查缩进、冒号后的空格、列表括号和引号是否闭合。"
    )

    public static func message(for error: DockerComposeToRunError) -> String {
        switch error {
        case .invalidYAML(let diagnostic):
            return diagnostic.workspaceMessage
        case .missingServicesSection:
            return missingServicesMessage
        case .noServices:
            return noServicesMessage
        case .unresolvedInterpolation(let field):
            return "`\(field)` 包含尚未求值的 Compose 插值，无法等价转换。"
        case .configurationTooDeep:
            return "Compose 配置嵌套超过 64 层，未进行转换。"
        }
    }

    public static func diagnostic(for error: DockerComposeToRunError) -> FormatDiagnostic {
        switch error {
        case .invalidYAML(let diagnostic):
            return diagnostic
        case .missingServicesSection:
            return FormatDiagnostic(
                formatName: "Compose 转换",
                message: missingServicesMessage,
                suggestion: "确认 YAML 包含合法的 version 或 services 服务定义块。"
            )
        case .noServices:
            return FormatDiagnostic(
                formatName: "Compose 转换",
                message: noServicesMessage,
                suggestion: "在 services 下至少定义一个服务，例如 web: {image: nginx}。"
            )
        case .unresolvedInterpolation, .configurationTooDeep:
            return FormatDiagnostic(
                formatName: "Compose 转换",
                message: message(for: error),
                suggestion: error == .configurationTooDeep
                    ? "请减少配置嵌套后重试。"
                    : "使用已解析的配置，或将需要保留的字面美元写成 $$；转换器不会读取本机环境。"
            )
        }
    }

    public static func warningMessage(for warnings: [String]) -> String? {
        guard !warnings.isEmpty else { return nil }
        if warnings.count == 1 {
            return warnings[0]
        }

        let prefix = "转换提示（\(warnings.count) 项）："
        var included: [String] = []
        for warning in warnings {
            let omittedCount = warnings.count - included.count - 1
            let suffix = omittedCount > 0 ? "；其余 \(omittedCount) 项已省略。" : ""
            let candidate = prefix + (included + [warning]).joined(separator: "；") + suffix
            guard candidate.count <= maximumMessageCharacters else { break }
            included.append(warning)
        }

        let omittedCount = warnings.count - included.count
        guard omittedCount > 0 else {
            return prefix + included.joined(separator: "；")
        }
        if included.isEmpty {
            return warnings[0]
        }
        return prefix + included.joined(separator: "；") + "；其余 \(omittedCount) 项已省略。"
    }
}

public enum DockerComposeToRunService {
    public static func convert(_ yamlText: String) throws -> DockerComposeToRunResult {
        try StructuredTextExecution.validateInput(yamlText, format: "YAML")
        try StructuredTextExecution.checkCancellation()
        guard !yamlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DockerComposeToRunError.missingServicesSection
        }
        let document: Any?
        let jsonRes = RustCoreBridge.yamlToJSON(yamlText)
        if jsonRes.code == -1 {
            throw CancellationError()
        }
        if jsonRes.code == 4 {
            throw StructuredTextResourceError(
                format: "YAML",
                reason: jsonRes.text.isEmpty ? "超过处理容量上限" : jsonRes.text
            )
        }
        guard jsonRes.code == 0,
              let jsonData = jsonRes.text.data(using: .utf8) else {
            throw DockerComposeToRunError.invalidYAML(
                YAMLPrettifier.diagnosticFromRustPayload(jsonRes.text, input: yamlText)
            )
        }
        do {
            document = try JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed])
        } catch {
            throw DockerComposeToRunError.invalidYAML(
                DockerComposeToRunDiagnostics.invalidYAMLFallbackDiagnostic
            )
        }

        try StructuredTextExecution.checkCancellation()
        guard let root = document as? [String: Any] else {
            throw DockerComposeToRunError.missingServicesSection
        }
        guard let services = root["services"] as? [String: Any] else {
            throw DockerComposeToRunError.missingServicesSection
        }
        guard !services.isEmpty else {
            throw DockerComposeToRunError.noServices
        }

        var warnings: [String] = []
        var details: [String] = []
        var commands: [String] = []

        let definitionNotes = ["networks", "volumes", "configs", "secrets"].filter { root[$0] != nil }
        if !definitionNotes.isEmpty {
            warnings.append("顶层 \(definitionNotes.joined(separator: "、")) 定义不会写入命令（服务内引用已映射，需预先创建）")
            details.append(contentsOf: warnings)
        }
        let ignoredTopLevel = root.keys
            .filter { !["services", "version", "name"].contains($0) && !definitionNotes.contains($0) }
            .filter { !$0.hasPrefix("x-") }
            .sorted()
        if !ignoredTopLevel.isEmpty {
            warnings.append("有 \(ignoredTopLevel.count) 个顶层字段未映射。")
            details.append(contentsOf: ignoredTopLevel.map { "顶层 \(DockerComposeToRunDiagnostics.safeFieldName($0))：未映射。" })
        }

        for (name, body) in services.sorted(by: { $0.key < $1.key }) {
            let safeName = DockerComposeToRunDiagnostics.safeFieldName(name)
            guard var service = body as? [String: Any] else {
                let warning = "服务 \(safeName) 结构无效"
                warnings.append(warning)
                details.append(warning)
                continue
            }
            let ignoredInterpolationPaths = inactiveInterpolationPaths(in: service)
            for key in service.keys.sorted() where handledKeys.contains(key) {
                if let value = service[key] {
                    service[key] = try DockerComposeInterpolation.literalValues(value, field: key, ignoredPaths: ignoredInterpolationPaths)
                }
            }
            guard let image = scalarString(service["image"]), !image.isEmpty else {
                let warning = "服务 \(safeName) 缺少 image"
                warnings.append(warning)
                details.append(warning)
                continue
            }
            commands.append(buildCommand(name: safeName, image: image, service: service, warnings: &warnings, details: &details))
        }

        guard !commands.isEmpty else {
            throw DockerComposeToRunError.noServices
        }

        var seen = Set<String>()
        warnings.removeAll { !seen.insert($0).inserted }
        return DockerComposeToRunResult(
            commands: commands,
            warnings: warnings,
            warningDetails: DockerComposeToRunDiagnostics.boundedDetails(details)
        )
    }

    private static func inactiveInterpolationPaths(in service: [String: Any]) -> Set<String> {
        var paths = Set<String>()
        if scalarString(service["network_mode"]) != nil { paths.insert("networks") }
        if scalarString(service["mem_limit"]) != nil { paths.insert("memory") }
        if scalarString(service["cpuset"]) != nil { paths.insert("cpuset_cpus") }
        if scalarString(service["restart"]) == nil { paths.insert("deploy.restart_policy") }
        if scalarString(service["gpus"]) != nil { paths.insert("deploy.resources.reservations.devices") }
        if let healthcheck = service["healthcheck"] as? [String: Any] {
            if healthcheck["disable"] as? Bool == true || healthcheck["disabled"] as? Bool == true {
                paths.insert("healthcheck")
            } else if let test = healthcheck["test"] as? [Any],
                      let kind = test.first as? String, kind == "CMD" || (kind == "NONE" && test.count == 1) {
                paths.insert("healthcheck")
            }
        }
        return paths
    }

    static let handledKeys: Set<String> = [
        "image", "platform", "container_name", "hostname", "domainname", "entrypoint", "command",
        "environment", "env_file", "ports", "expose", "volumes", "tmpfs",
        "network_mode", "networks", "mac_address", "dns", "dns_opt", "dns_search",
        "extra_hosts", "links", "labels", "cap_add", "cap_drop", "security_opt",
        "privileged", "userns_mode", "group_add", "cpus", "mem_limit", "memory", "mem_reservation",
        "cpu_shares", "cpu_period", "cpu_quota", "cpuset", "cpuset_cpus",
        "memswap_limit", "mem_swappiness", "oom_score_adj", "shm_size",
        "pids_limit", "blkio_config", "sysctls", "ulimits", "pid", "uts", "ipc",
        "healthcheck", "logging", "devices", "gpus", "stop_signal",
        "stop_grace_period", "init", "read_only", "stdin_open", "tty",
        "oom_kill_disable", "restart", "user", "working_dir", "deploy"
    ]
}
