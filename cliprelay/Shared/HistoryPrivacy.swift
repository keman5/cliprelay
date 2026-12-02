import Foundation

enum HistoryPrivacy {
    static func masksSummary(_ text: String, sensitive: Bool, codes: Bool) -> Bool {
        if (codes || sensitive) && isVerificationCode(text) { return true }
        return sensitive && text.range(
            of: #"(?:密码|口令|password|passcode|api[_ -]?key|access[_ -]?token)\s*[:：=]\s*\S+"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func masksDetail(_ text: String, codes: Bool) -> Bool {
        codes && isVerificationCode(text)
    }

    private static func isVerificationCode(_ text: String) -> Bool {
        text.range(of: #"^\s*[0-9]{4,8}\s*$|(?:验证码|verification code|one.time code|\bOTP\b)[^0-9]{0,16}[0-9]{4,8}\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}
