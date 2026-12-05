import Foundation
import Darwin

final class GuardClock {
    private var latest:ClockReference?
    private var generation:String?
    private var attemptedAt=Double(-100)
    func measure(port:Int,generation:String,force:Bool=false)throws->ClockReference {
        let continuous=CaptivePolicy.continuousSeconds()
        if !force,let latest,self.generation==generation,continuous-latest.continuousAt<60,abs(Date().timeIntervalSince(latest.measuredAt)-(continuous-latest.continuousAt))<0.5{return latest}
        guard force || continuous-attemptedAt>=15 else{throw ChengluError.message("时间来源暂不可用，请稍后重新检查。")}
        latest=nil;attemptedAt=continuous
        let start=Date();var samples=[ClockSample]()
        for source in ClockPolicy.sources {
            let arguments=try ClockPolicy.arguments(source:source,proxyPort:port,nonce:UUID().uuidString)
            let before=Date(),beforeContinuous=CaptivePolicy.continuousSeconds()
            let response=try SystemCommand.run("/usr/bin/curl",arguments,timeout:5)
            let afterContinuous=CaptivePolicy.continuousSeconds(),after=Date()
            guard response.code==0 else{throw ChengluError.message("未能通过代理取得 \(source) 的有效HTTPS时间（传输代码 \(response.code)）；不会绕过证书校验或切换直连。")}
            samples.append(try ClockPolicy.sample(source:source,headers:response.output,startedAt:before,receivedAt:after,roundTrip:afterContinuous-beforeContinuous))
        }
        let end=Date(),endContinuous=CaptivePolicy.continuousSeconds()
        guard abs(end.timeIntervalSince(start)-(endContinuous-continuous))<=0.5 else{throw ChengluError.message("测量期间系统时间发生变化，请重新检查。")}
        let reference=try ClockPolicy.combine(samples,now:end,continuous:endContinuous)
        latest=reference;self.generation=generation;return reference
    }
    func apply(_ reference:ClockReference)throws->Double {
        guard getuid()==0,geteuid()==0 else{throw ChengluError.message("校准系统时间需要管理员授权。")}
        let target=try reference.projected(at:CaptivePolicy.continuousSeconds()).timeIntervalSince1970
        guard target.isFinite,target>=0,target<4_102_444_800,abs(target-Date().timeIntervalSince1970)<=86400 else{throw ChengluError.message("校准目标已失效，请重新检查时间。")}
        var value=timeval(tv_sec:Int(target),tv_usec:Int32((target-floor(target))*1_000_000))
        guard settimeofday(&value,nil)==0 else{throw ChengluError.message("系统拒绝校准时间；原时区及自动时间设置未更改。")}
        latest=nil;attemptedAt = -100
        let expected=try reference.projected(at:CaptivePolicy.continuousSeconds())
        let residual=Date().timeIntervalSince(expected)
        guard abs(residual)<=max(2,reference.uncertainty) else{throw ChengluError.message("已请求校准，但读回时间不一致；请检查系统自动时间设置。")}
        return residual
    }
}
