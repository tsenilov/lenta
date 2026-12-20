import Foundation

/// Keep actionable error codes, never Google's free-form text: that text can
/// contain file IDs, account identifiers or values echoed by a proxy.
public struct GoogleDriveFailure: LocalizedError, Sendable, Equatable {
    public let statusCode: Int
    public let reason: String?
    private struct Response: Decodable {
        struct Detail: Decodable { let reason: String? }
        struct Failure: Decodable { let errors: [Detail]?; let details: [Detail]? }
        let error: Failure
    }
    private static let recognized: Set<String> = [
        "insufficientPermissions", "insufficientFilePermissions", "appNotAuthorizedToFile",
        "ACCESS_TOKEN_SCOPE_INSUFFICIENT", "accessNotConfigured", "SERVICE_DISABLED",
        "domainPolicy", "storageQuotaExceeded", "rateLimitExceeded", "userRateLimitExceeded",
        "dailyLimitExceeded", "downloadQuotaExceeded", "notFound", "authError"
    ]
    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        if body.count <= 1_000_000, let decoded = try? JSONDecoder().decode(Response.self, from: body) {
            reason = ((decoded.error.errors ?? []) + (decoded.error.details ?? []))
                .compactMap(\.reason).first(where: Self.recognized.contains)
        } else { reason = nil }
    }
    public var retryable: Bool {
        statusCode == 429 || (500...599).contains(statusCode)
            || (statusCode == 403 && ["rateLimitExceeded", "userRateLimitExceeded"].contains(reason ?? ""))
    }
    public var requiresReauthorization: Bool { statusCode == 401 }
    public static func retryDelay(retryAfter: String?, attempt: Int) -> TimeInterval {
        retryDelay(retryAfter: retryAfter, attempt: attempt, now: Date.init)
    }
    static func retryDelay(retryAfter: String?, attempt: Int, now: () -> Date) -> TimeInterval {
        let fallback = min(30, pow(2, Double(min(5, max(0, attempt)))))
        guard let text = retryAfter else { return fallback }
        if let value = Double(text) {
            guard value.isFinite, value >= 0 else { return fallback }
            return min(30, max(1, value))
        }
        let reference = now()
        guard let date = httpDate(text, relativeTo: reference) else { return fallback }
        return min(30, max(1, date.timeIntervalSince(reference)))
    }

    private static func httpDate(_ text: String, relativeTo now: Date) -> Date? {
        let length = text.utf8.count
        guard length == 24 || (29...33).contains(length) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.isLenient = false
        // Foundation represents the leap second at the following UTC second.
        let leap = text.contains("23:59:60")
        let stamp = leap ? text.replacingOccurrences(of: "23:59:60", with: "23:59:59") : text
        switch length {
        case 24:
            formatter.dateFormat = stamp.utf8.dropFirst(8).first == 32
                ? "EEE MMM ' 'd HH:mm:ss yyyy" : "EEE MMM dd HH:mm:ss yyyy"
        case 29:
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        default:
            formatter.dateFormat = "EEEE, dd-MMM-yy HH:mm:ss 'GMT'"
            // RFC 9110 includes the timestamp exactly 50 years ahead in the future window.
            guard let cutoff = calendar.date(byAdding: .year, value: 50, to: now) else { return nil }
            let upper = cutoff.timeIntervalSinceReferenceDate.rounded(.down) + (leap ? 0 : 1)
            guard let start = calendar.date(byAdding: .year, value: -100,
                                            to: Date(timeIntervalSinceReferenceDate: upper)) else { return nil }
            formatter.twoDigitStartDate = start
        }
        guard let date = formatter.date(from: stamp), formatter.string(from: date) == stamp else { return nil }
        return leap ? date.addingTimeInterval(1) : date
    }

    public var errorDescription: String? {
        let explanation: String
        if statusCode == 401 {
            explanation = L10n.tr("Авторизация истекла или отозвана. Подключите прежний Google-аккаунт заново в настройках синхронизации.")
        } else {
            switch reason {
            case "insufficientPermissions", "ACCESS_TOKEN_SCOPE_INSUFFICIENT":
                explanation = L10n.tr("Google не выдал нужное разрешение. Подключите прежний аккаунт заново и подтвердите запрошенный доступ; для обычной папки повторите её выбор.")
            case "insufficientFilePermissions", "appNotAuthorizedToFile":
                explanation = L10n.tr("Нет доступа к файлу или выбранной папке. Проверьте права и повторно выберите эту папку в настройках синхронизации.")
            case "accessNotConfigured", "SERVICE_DISABLED":
                explanation = L10n.tr("Drive API отключён или недоступен для OAuth-проекта приложения. Нужна проверка конфигурации проекта разработчиком.")
            case "domainPolicy":
                explanation = L10n.tr("Доступ ограничен политикой Google Workspace. Обратитесь к администратору рабочего аккаунта.")
            case "storageQuotaExceeded":
                explanation = L10n.tr("На Google Drive закончилось место. Проверьте свободное место в аккаунте.")
            case "rateLimitExceeded", "userRateLimitExceeded":
                explanation = L10n.tr("Google временно ограничил частоту запросов. Повторите синхронизацию позже.")
            case "dailyLimitExceeded", "downloadQuotaExceeded":
                explanation = L10n.tr("Достигнута квота Google Drive. Повторите позже; переподключение аккаунта квоту не сбрасывает.")
            case "notFound":
                explanation = L10n.tr("Файл или папка недоступны либо удалены. Проверьте выбранную папку в настройках синхронизации.")
            default:
                if retryable { explanation = L10n.tr("Google временно не принимает запросы. Повторите синхронизацию позже.") }
                else { explanation = L10n.tr("Google отклонил запрос. Проверьте доступ к выбранной папке и ограничения аккаунта; точная причина в ответе не указана.") }
            }
        }
        let code = reason.map { "; \($0)" } ?? ""
        return L10n.tr("Google Drive: {0}{1}. {2} Локальная история сохранена.", arguments: [String(describing: statusCode), String(describing: code), String(describing: explanation)])
    }
}
