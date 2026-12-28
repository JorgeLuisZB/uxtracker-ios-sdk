import Foundation

/// Converts host-app values to JSON that the server accepts. Invalid entries are dropped with a warning,
/// long strings are truncated. Never throws.
final class JsonValues {
    static let maxProperties = 255
    static let maxKeyLength = 255
    static let maxStringLength = 8192
    static let maxDepth = 3
    static let reservedPropertyKeys: Set<String> = ["$screen_name", "$url", "$path", "$referrer", "$title"]

    private let logger: Logger

    init(logger: Logger) {
        self.logger = logger
    }

    func properties(_ values: [String: Any]?, where location: String) -> [String: Any] {
        var result: [String: Any] = [:]
        guard let values = values else { return result }
        for key in values.keys.sorted() {
            if result.count >= Self.maxProperties {
                logger.warn("\(location) has more than \(Self.maxProperties) keys; dropping the rest")
                break
            }
            guard validKey(key, location) else { continue }
            if key.hasPrefix("$") && !Self.reservedPropertyKeys.contains(key) {
                logger.warn("\(location).\(key) dropped: keys starting with $ are reserved")
                continue
            }
            if let converted = convert(values[key] as Any, depth: 1, path: "\(location).\(key)") {
                result[key] = converted
            }
        }
        return result
    }

    private func convert(_ value: Any, depth: Int, path: String) -> Any? {
        // Optionals boxed in Any: nil becomes JSON null, a value is unwrapped.
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let unwrapped = mirror.children.first?.value else { return NSNull() }
            return convert(unwrapped, depth: depth, path: path)
        }

        switch value {
        case is NSNull:
            return NSNull()
        case let string as String:
            return string.cut(to: Self.maxStringLength)
        case let number as NSNumber:
            // Booleans arrive as NSNumber from Objective-C and Flutter channels.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
            let double = number.doubleValue
            if double.isNaN || double.isInfinite {
                logger.warn("\(path) dropped: NaN and infinity can't be sent")
                return nil
            }
            return number
        case let date as Date:
            return Iso8601.format(millis: Int64(date.timeIntervalSince1970 * 1000))
        case let url as URL:
            return url.absoluteString.cut(to: Self.maxStringLength)
        case let uuid as UUID:
            return uuid.uuidString.lowercased()
        case let dictionary as [String: Any]:
            guard depth <= Self.maxDepth else { return tooDeep(path) }
            var object: [String: Any] = [:]
            for (key, child) in dictionary where validKey(key, path) {
                if let converted = convert(child, depth: depth + 1, path: "\(path).\(key)") { object[key] = converted }
            }
            return object
        case let array as [Any]:
            guard depth <= Self.maxDepth else { return tooDeep(path) }
            return array.enumerated().compactMap { convert($0.element, depth: depth + 1, path: "\(path)[\($0.offset)]") }
        default:
            logger.warn("\(path) dropped: \(type(of: value)) can't be sent; use strings, numbers, booleans, dates, dictionaries or arrays")
            return nil
        }
    }

    private func tooDeep(_ path: String) -> Any? {
        logger.warn("\(path) dropped: objects and arrays can nest at most \(Self.maxDepth) levels")
        return nil
    }

    private func validKey(_ key: String, _ location: String) -> Bool {
        guard !key.isEmpty, key.length <= Self.maxKeyLength else {
            logger.warn("A key in \(location) was dropped: keys must be 1..\(Self.maxKeyLength) characters")
            return false
        }
        return true
    }
}

extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// As the server counts it, where an emoji is two or more.
    var length: Int { utf16.count }

    /// The beginning, without a part of an emoji at the end.
    func cut(to maxLength: Int) -> String {
        guard length > maxLength else { return self }
        var size = 0
        return String(prefix { character in
            size += character.utf16.count
            return size <= maxLength
        })
    }
}
