/// Hub 分段枚举的共享契约：rawValue 即 分段控件 的 item id
/// 与偏好存储键值，label 供分段控件展示，subtitle 随分段切换写入页面壳。
protocol HubSegmentIdentifier: Hashable, RawRepresentable, CaseIterable, Sendable
where RawValue == String {
    var id: String { get }
    var label: String { get }
    var subtitle: String { get }
}

extension HubSegmentIdentifier {
    var id: String { rawValue }
}
