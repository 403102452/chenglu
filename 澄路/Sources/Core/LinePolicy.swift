import Foundation

enum LinePolicy {
    /// A missing preference means the first admitted line, never automatic mode.
    static func selection(_ requested:String?, names:[String])throws->String {
        guard let first=names.first else{throw ChengluError.message("没有通过筛选的线路。")}
        guard let requested else{return first}
        guard requested==ConfigFactory.automatic || names.contains(requested) else{throw ChengluError.message("固定线路已从当前出口池移除。请手动选择线路；不会自动切换。")}
        return requested
    }
    static func permitsAutomaticSwitch(_ selected:String)->Bool {selected==ConfigFactory.automatic}
    static func restoredSelection(selected:String,preferred:String?,recorded:String?,names:[String])throws->String {
        // Old journals defaulted to automatic without user consent. Only a
        // recorded selection in the new format preserves that automatic mode.
        try selection(preferred ?? recorded ?? (selected==ConfigFactory.automatic ? nil : selected),names:names)
    }
    static func acceptsExit(expected:String?,observed:String)->Bool {
        guard IPv4.isAddress(observed) else{return false}
        guard let expected,!expected.isEmpty else{return true}
        return IPv4.isAddress(expected) && expected==observed
    }
    static func improvesAutomatic(current:Int,candidate:Int,lastSwitch:Date,now:Date)->Bool {
        current>0 && candidate>0 && candidate+80<current && now.timeIntervalSince(lastSwitch)>=180
    }
}
