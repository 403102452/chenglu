import Foundation
import CryptoKit

struct TrafficSummary:Codable {
    let period:String
    let upload:Int64
    let download:Int64
    let pending:Int
    let undated:Int
}
struct TrafficEntry:Codable,Identifiable {
    var id=UUID().uuidString
    let owner:UInt32
    let session:String
    let day:String?
    let licenseID:String?
    var binding:BusinessBinding?
    var upload:Int64=0
    var download:Int64=0
    var acknowledgedUpload:Int64=0
    var acknowledgedDownload:Int64=0
    var pending:Bool{binding != nil && (upload>acknowledgedUpload || download>acknowledgedDownload)}
}
struct TrafficLedger:Codable {
    struct Counter:Codable {let epoch:String;let upload:Int64;let download:Int64}
    var counter:Counter?
    var baselineEpoch:String?=nil
    var entries:[TrafficEntry]=[]
    static let maximum:Int64=1_000_000_000_000_000
    static func day(_ date:Date)->String {
        let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.timeZone=TimeZone(secondsFromGMT:0);formatter.dateFormat="yyyy-MM-dd";return formatter.string(from:date)
    }
    mutating func observe(epoch:String,upload:Int64,download:Int64,owner:UInt32,session:String,binding:BusinessBinding?,now:Date=Date())throws->(Int64,Int64) {
        guard !epoch.isEmpty,owner>0,UUID(uuidString:session) != nil,upload>=0,download>=0,upload<=Self.maximum,download<=Self.maximum else{throw ChengluError.message("流量计数无效，未写入账本。")}
        if let binding {try binding.validate();if let license=binding.licenseID{guard UUID(uuidString:license) != nil else{throw ChengluError.message("流量计量授权归属无效。")}}}
        let previous=baselineEpoch==epoch ? Counter(epoch:epoch,upload:upload,download:download) : (counter?.epoch==epoch ? counter : nil)
        let up=previous.map{upload >= $0.upload ? upload-$0.upload : upload} ?? upload
        let down=previous.map{download >= $0.download ? download-$0.download : download} ?? download
        let date:String?=(binding != nil && binding?.licenseID==nil) ? nil : Self.day(now)
        if up>0 || down>0 {
            let index=entries.firstIndex{$0.owner==owner && $0.session==session && $0.day==date && $0.binding?.deviceID==binding?.deviceID && $0.licenseID==binding?.licenseID}
            if index==nil {guard entries.count<2000 else{throw ChengluError.message("流量账本已满，请先同步待上报记录。")};entries.append(TrafficEntry(owner:owner,session:session,day:date,licenseID:binding?.licenseID,binding:binding))}
            let i=index ?? entries.count-1
            guard entries[i].upload<=Self.maximum-up,entries[i].download<=Self.maximum-down else{throw ChengluError.message("流量累计超出范围，原账本保留。")}
            entries[i].upload+=up;entries[i].download+=down
        }
        counter=Counter(epoch:epoch,upload:upload,download:download)
        baselineEpoch=nil
        return (up,down)
    }
    mutating func acknowledge(_ sent:TrafficEntry)throws {
        guard let i=entries.firstIndex(where:{$0.id==sent.id}),entries[i].upload>=sent.upload,entries[i].download>=sent.download else{throw ChengluError.message("流量确认与待上报记录不匹配。")}
        entries[i].acknowledgedUpload=max(entries[i].acknowledgedUpload,sent.upload);entries[i].acknowledgedDownload=max(entries[i].acknowledgedDownload,sent.download)
    }
    mutating func prune(now:Date=Date()) {
        let cutoff=Self.day(now.addingTimeInterval(-400*86400))
        entries.removeAll{!$0.pending && $0.day != nil && $0.day!<cutoff}
    }
    func summary(owner:UInt32,now:Date=Date())->TrafficSummary {
        let period=String(Self.day(now).prefix(7)),rows=entries.filter{$0.owner==owner},month=rows.filter{$0.day?.hasPrefix(period)==true}
        return TrafficSummary(period:period,upload:month.reduce(Int64(0)){$0+$1.upload},download:month.reduce(Int64(0)){$0+$1.download},pending:rows.filter(\.pending).count,undated:rows.filter{$0.day==nil}.count)
    }
}

enum UsageReceipt {
    private static func matches(_ value:Any?,_ expected:Int64)->Bool {
        guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.isFinite,n.doubleValue.rounded()==n.doubleValue else{return false}
        return n.doubleValue==Double(expected)
    }
    static func verify(_ envelope:SignedEnvelope,entry:TrafficEntry,keyPEM:String)throws {
        let b64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:b64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let payload=Data(base64Encoded:envelope.payload),payload.count<=16384,let sig=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("流量回执签名格式不正确。")}
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        guard key.isValidSignature(sig,for:payload),let value=try JSONSerialization.jsonObject(with:payload) as? [String:Any],value["topic"] as? String=="usage-receipt",value["schema"] as? Int==1,value["deviceId"] as? String==entry.binding?.deviceID,value["sessionId"] as? String==entry.session,value["day"] as? String==entry.day,value["licenseId"] as? String==entry.licenseID,matches(value["upload"],entry.upload),matches(value["download"],entry.download) else{throw ChengluError.message("流量回执未验证，待上报记录保留。")}
    }
}
