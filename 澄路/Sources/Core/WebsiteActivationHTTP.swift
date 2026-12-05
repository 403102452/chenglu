import Foundation

/// Idle-state activation goes directly to the configured TLS authority. It does
/// not disclose the code or response token to a loopback gateway listener.
enum WebsiteActivationHTTP {
    static func activate(_ intent:WebsiteActivationIntent,allowLoopback:Bool=false)async throws->WebsiteActivationCredentials {
        try intent.validate(allowLoopback:allowLoopback)
        let configuration=URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest=10;configuration.timeoutIntervalForResource=12
        configuration.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0]
        configuration.httpCookieStorage=nil;configuration.urlCredentialStorage=nil;configuration.urlCache=nil
        let session=URLSession(configuration:configuration);defer{session.invalidateAndCancel()}
        var request=URLRequest(url:URL(string:intent.origin.trimmingCharacters(in:CharacterSet(charactersIn:"/"))+"/api/client/activate")!)
        request.httpMethod="POST";request.httpShouldHandleCookies=false
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody=try JSONSerialization.data(withJSONObject:["code":intent.code,"installation":intent.installation,"requestKey":intent.requestKey])
        let (bytes,response)=try await session.bytes(for:request,delegate:NoRedirect())
        guard let http=response as? HTTPURLResponse,(200...299).contains(http.statusCode),response.expectedContentLength<=16384 else{throw ChengluError.message("官网激活未完成。请在五分钟内用同一激活码重试；已绑定或已停用的授权请联系商家核实。")}
        var data=Data()
        for try await byte in bytes {
            guard data.count<16384 else{throw ChengluError.message("官网激活响应过大，未保存设备凭据。")}
            data.append(byte)
        }
        guard let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],let value=raw["data"] else{throw ChengluError.message("官网激活响应无效。")}
        return try intent.verify(JSONSerialization.data(withJSONObject:value),allowLoopback:allowLoopback)
    }
    private final class NoRedirect:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
    }
}
