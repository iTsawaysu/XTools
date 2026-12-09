import Foundation

struct TimezoneInfo: Identifiable, Hashable {
    var id: String { "\(region)|\(name)|\(timezone.identifier)" }

    let timezone: TimeZone
    let name: String
    let region: String
}

struct TimezoneRegion: Identifiable {
    var id: String { region }

    let region: String
    let timezones: [TimezoneInfo]
}

struct VisibleTimezoneRegion: Identifiable {
    var id: String { region }
    var cityCount: Int { groups.reduce(0) { $0 + $1.cities.count } }

    let region: String
    let groups: [TimezoneGroup]
}

struct TimezoneGroup: Identifiable, Hashable {
    var id: Int { offsetSeconds }
    var favoriteKeys: Set<String> { Set(cities.map { $0.timezone.identifier }) }

    let offsetSeconds: Int
    let cities: [TimezoneInfo]

    var offsetString: String {
        let totalMinutes = offsetSeconds / 60
        let sign = totalMinutes >= 0 ? "+" : "-"
        let absoluteMinutes = abs(totalMinutes)
        let hours = absoluteMinutes / 60
        let minutes = absoluteMinutes % 60

        if minutes == 0 {
            return "UTC\(sign)\(hours)"
        }
        return String(format: "UTC%@%d:%02d", sign, hours, minutes)
    }

    var cityNames: String {
        cities.map { $0.name }.joined(separator: " / ")
    }
}

enum TimezoneCityCatalog {
    private static func region(_ name: String, _ cities: [(String, String)]) -> TimezoneRegion {
        TimezoneRegion(region: name, timezones: cities.map { city, identifier in
            TimezoneInfo(timezone: TimeZone(identifier: identifier)!, name: city, region: name)
        })
    }

    static let defaultRegions = [
        region("亚洲", [
            ("北京", "Asia/Shanghai"),
            ("东京", "Asia/Tokyo"),
            ("首尔", "Asia/Seoul"),
            ("新加坡", "Asia/Singapore"),
            ("香港", "Asia/Hong_Kong"),
            ("曼谷", "Asia/Bangkok"),
            ("加尔各答", "Asia/Kolkata"),
            ("迪拜", "Asia/Dubai")
        ]),
        region("欧洲", [
            ("伦敦", "Europe/London"),
            ("巴黎", "Europe/Paris"),
            ("柏林", "Europe/Berlin"),
            ("莫斯科", "Europe/Moscow"),
            ("罗马", "Europe/Rome"),
            ("马德里", "Europe/Madrid"),
            ("阿姆斯特丹", "Europe/Amsterdam")
        ]),
        region("北美", [
            ("纽约", "America/New_York"),
            ("洛杉矶", "America/Los_Angeles"),
            ("芝加哥", "America/Chicago"),
            ("多伦多", "America/Toronto"),
            ("墨西哥城", "America/Mexico_City"),
            ("温哥华", "America/Vancouver")
        ]),
        region("南美", [
            ("圣保罗", "America/Sao_Paulo"),
            ("布宜诺斯艾利斯", "America/Buenos_Aires"),
            ("利马", "America/Lima"),
            ("波哥大", "America/Bogota")
        ]),
        region("非洲", [
            ("开罗", "Africa/Cairo"),
            ("约翰内斯堡", "Africa/Johannesburg"),
            ("拉各斯", "Africa/Lagos"),
            ("内罗毕", "Africa/Nairobi")
        ]),
        region("大洋洲", [
            ("悉尼", "Australia/Sydney"),
            ("墨尔本", "Australia/Melbourne"),
            ("奥克兰", "Pacific/Auckland"),
            ("斐济", "Pacific/Fiji")
        ])
    ]
}

struct TimezoneViewerProjection {
    let favoriteGroups: [TimezoneGroup]
    let visibleRegions: [VisibleTimezoneRegion]

    init(
        regions: [TimezoneRegion] = TimezoneCityCatalog.defaultRegions,
        favoriteKeys: Set<String>,
        date: Date = Date()
    ) {
        var favoriteCities: [TimezoneInfo] = []
        var visibleRegions: [VisibleTimezoneRegion] = []

        for region in regions {
            var visibleCities: [TimezoneInfo] = []

            for city in region.timezones {
                if favoriteKeys.contains(city.timezone.identifier) {
                    favoriteCities.append(city)
                } else {
                    visibleCities.append(city)
                }
            }

            let groups = TimezoneViewerLogic.groupByOffset(visibleCities, date: date)
            if !groups.isEmpty {
                visibleRegions.append(VisibleTimezoneRegion(region: region.region, groups: groups))
            }
        }

        self.favoriteGroups = TimezoneViewerLogic.groupByOffset(favoriteCities, date: date)
        self.visibleRegions = visibleRegions
    }
}

enum TimezoneViewerLogic {
    static func groupByOffset(_ timezones: [TimezoneInfo], date: Date = Date()) -> [TimezoneGroup] {
        let grouped = Dictionary(grouping: timezones) { info in
            info.timezone.secondsFromGMT(for: date)
        }
        return grouped.map { offset, cities in
            TimezoneGroup(offsetSeconds: offset, cities: cities.sorted { $0.name < $1.name })
        }.sorted { $0.offsetSeconds < $1.offsetSeconds }
    }

    static func favoriteGroups(
        _ regions: [TimezoneRegion],
        favoriteKeys: Set<String>,
        date: Date = Date()
    ) -> [TimezoneGroup] {
        TimezoneViewerProjection(regions: regions, favoriteKeys: favoriteKeys, date: date).favoriteGroups
    }

    static func visibleRegionGroups(
        _ regions: [TimezoneRegion],
        favoriteKeys: Set<String>,
        date: Date = Date()
    ) -> [VisibleTimezoneRegion] {
        TimezoneViewerProjection(regions: regions, favoriteKeys: favoriteKeys, date: date).visibleRegions
    }
}
