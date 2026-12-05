import Foundation

enum LinePolicy {
    static func acceptsExit(expected:String?,observed:String)->Bool {
        guard IPv4.isAddress(observed) else{return false}
        guard let expected,!expected.isEmpty else{return true}
        return IPv4.isAddress(expected) && expected==observed
    }
    static func improvesAutomatic(current:Int,candidate:Int,lastSwitch:Date,now:Date)->Bool {
        current>0 && candidate>0 && candidate+80<current && now.timeIntervalSince(lastSwitch)>=180
    }
}
