import Foundation

enum DiagnosticRedactor {
    static func redact(_ input:String)->String {
        var text=input.replacingOccurrences(of:#"https?://[^\s\"<>]+"#,with:"[URL已隐藏]",options:.regularExpression)
        // IPv6 first: mixed IPv4-in-IPv6 addresses must be treated as one value.
        if let regex=try? NSRegularExpression(pattern:#"(?i)(?<![\w:])(?:[0-9a-f]{0,4}:){2,}[0-9a-f:.]*(?:%[\w.-]+)?"#) {
            for match in regex.matches(in:text,range:NSRange(text.startIndex...,in:text)).reversed() {
                guard let range=Range(match.range,in:text) else{continue}
                let value=String(text[range]).split(separator:"%").first.map(String.init) ?? ""
                if IPv6.isAddress(value){text.replaceSubrange(range,with:"[IPv6已隐藏]")}
            }
        }
        return text.replacingOccurrences(of:#"\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b"#,with:"[IP已隐藏]",options:.regularExpression)
    }
}
