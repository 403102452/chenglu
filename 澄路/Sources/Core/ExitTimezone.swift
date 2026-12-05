import Foundation

enum ExitTimezone {
    static func matches(_ identifier:String,system:TimeZone=TimeZone.autoupdatingCurrent,at:Date=Date())->Bool? {
        guard let zone=TimeZone(identifier:identifier) else{return nil}
        // Compare the current UTC offset, including daylight saving. Matching
        // clocks do not establish a user's actual physical location.
        return zone.secondsFromGMT(for:at)==system.secondsFromGMT(for:at)
    }
}
