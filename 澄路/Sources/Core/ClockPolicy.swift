import Foundation

struct ClockCalibration:Codable {
    let correctedAt:Date
    let previousOffset:Double
    let residual:Double
    let uncertainty:Double
    let sources:[String]
}

struct ClockSample:Codable {
    let source:String
    let serverDate:Date
    let receivedAt:Date
    let roundTrip:Double
    var lowerOffset:Double {serverDate.timeIntervalSince(receivedAt)}
    var upperOffset:Double {lowerOffset+1+roundTrip}
}

struct ClockReference:Codable {
    let measuredAt:Date
    let referenceAt:Date
    let continuousAt:Double
    let uncertainty:Double
    let sources:[String]
    var offset:Double {referenceAt.timeIntervalSince(measuredAt)}
    func projected(at continuous:Double)throws->Date {
        let elapsed=continuous-continuousAt
        guard elapsed.isFinite,elapsed>=0,elapsed<=15 else{throw ChengluError.message("时间测量已过期，请重新检查。")}
        return referenceAt.addingTimeInterval(elapsed)
    }
}

enum ClockPolicy {
    static let sources=["cloudflare","google"]
    static func arguments(source:String,proxyPort:Int,nonce:String)throws->[String] {
        let origins=["cloudflare":"https://www.cloudflare.com/cdn-cgi/trace","google":"https://www.google.com/generate_204"]
        guard let origin=origins[source],(1024...65535).contains(proxyPort),UUID(uuidString:nonce) != nil else{throw ChengluError.message("时间来源或本机代理参数无效。")}
        return ["-q","-4","--http1.1","--max-filesize","65536","--silent","--show-error","--fail","--proto","=https","--max-time","4","--connect-timeout","3","--max-redirs","0","--header","Cache-Control: no-cache, no-store","--dump-header","-","--output","/dev/null","--noproxy","","--proxy","http://127.0.0.1:\(proxyPort)",origin+"?chenglu_time="+nonce]
    }
    static func sample(source:String,headers:String,startedAt:Date,receivedAt:Date,roundTrip:Double)throws->ClockSample {
        guard sources.contains(source),headers.utf8.count<=65536,roundTrip.isFinite,roundTrip>=0,roundTrip<=4,abs(receivedAt.timeIntervalSince(startedAt)-roundTrip)<=0.5 else{throw ChengluError.message("时间请求耗时异常，或测量期间系统时间发生变化。")}
        let blocks=headers.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n\n").filter{$0.hasPrefix("HTTP/")}
        guard let last=blocks.last else{throw ChengluError.message("时间来源没有返回HTTP响应头。")}
        let lines=last.components(separatedBy:"\n"),status=lines[0].split(separator:" ")
        guard status.count>=2,let code=Int(status[1]),(200...299).contains(code) else{throw ChengluError.message("时间来源重定向或响应失败。")}
        var fields=[String:[String]]()
        for line in lines.dropFirst() where !line.isEmpty {
            guard !line.hasPrefix(" "),!line.hasPrefix("\t"),let split=line.firstIndex(of:":") else{throw ChengluError.message("时间响应头格式异常。")}
            fields[String(line[..<split]).lowercased(),default:[]].append(String(line[line.index(after:split)...]).trimmingCharacters(in:.whitespaces))
        }
        guard let dates=fields["date"],dates.count==1,fields["location"]==nil else{throw ChengluError.message("时间来源缺少唯一Date响应头。")}
        if let ages=fields["age"] {guard ages==["0"] else{throw ChengluError.message("时间来源返回缓存响应，未用于校准。")}}
        let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX");formatter.calendar=Calendar(identifier:.gregorian);formatter.timeZone=TimeZone(secondsFromGMT:0);formatter.dateFormat="EEE, dd MMM yyyy HH:mm:ss 'GMT'";formatter.isLenient=false
        guard dates[0].utf8.count==29,let date=formatter.date(from:dates[0]),formatter.string(from:date)==dates[0] else{throw ChengluError.message("时间来源的Date格式无效。")}
        return ClockSample(source:source,serverDate:date,receivedAt:receivedAt,roundTrip:roundTrip)
    }
    static func combine(_ samples:[ClockSample],now:Date,continuous:Double)throws->ClockReference {
        guard samples.count==2,Set(samples.map{$0.source})==Set(sources),continuous.isFinite,samples.allSatisfy({now.timeIntervalSince($0.receivedAt)>=0 && now.timeIntervalSince($0.receivedAt)<=12 && $0.roundTrip.isFinite && (0...4).contains($0.roundTrip)}) else{throw ChengluError.message("需要两个不同来源的新鲜时间测量。")}
        let lower=samples.map{$0.lowerOffset}.max()!,upper=samples.map{$0.upperOffset}.min()!
        guard lower.isFinite,upper.isFinite,lower<=upper else{throw ChengluError.message("两个时间来源不一致，未校准系统时间。")}
        let offset=(lower+upper)/2,uncertainty=(upper-lower)/2
        guard abs(offset)<=86400,uncertainty<=2.5 else{throw ChengluError.message("时差超过24小时或测量误差过大，请先在系统设置中核对日期。")}
        return ClockReference(measuredAt:now,referenceAt:now.addingTimeInterval(offset),continuousAt:continuous,uncertainty:uncertainty,sources:sources)
    }
}
