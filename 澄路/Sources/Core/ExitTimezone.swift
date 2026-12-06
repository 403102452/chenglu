import Foundation

enum ExitTimezone {
    static func displayName(_ identifier:String)->String {
        ["Asia/Shanghai", "Asia/Chongqing", "Asia/Chungking", "PRC"].contains(identifier) ? "北京时间（UTC+08:00）" : identifier
    }
    static func parseLookup(_ data:Data,expectedIP:String)throws->String {
        guard let value=try JSONSerialization.jsonObject(with:data) as? [String:Any],value["success"] as? Bool == true,
              value["ip"] as? String == expectedIP,let timezone=value["timezone"] as? [String:Any],
              let zone=timezone["id"] as? String,TimeZone(identifier:zone) != nil else {
            throw ChengluError.message("出口时区未确认，或查询出口与当前连接不一致。")
        }
        return zone
    }
    static func matches(_ identifier:String,system:TimeZone=TimeZone.autoupdatingCurrent,at:Date=Date())->Bool? {
        guard let zone=TimeZone(identifier:identifier) else{return nil}
        // Compare the current UTC offset, including daylight saving. Matching
        // clocks do not establish a user's actual physical location.
        return zone.secondsFromGMT(for:at)==system.secondsFromGMT(for:at)
    }
}
