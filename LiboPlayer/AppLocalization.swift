import Foundation

enum AppLocalization {
    static let locale = Locale(identifier: "ru_RU")

    static func string(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }
}
