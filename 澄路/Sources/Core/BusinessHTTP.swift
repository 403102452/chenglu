import Foundation

/// Native device credentials are sent only to the configured loopback listener.
/// A local response must never turn this request into a browser or remote hop.
private final class BusinessNoRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
}

private final class BusinessHTTPCompletion:@unchecked Sendable {
    private let lock=NSLock()
    private var result:(Data?,URLResponse?,Error?)?
    func store(_ data:Data?,_ response:URLResponse?,_ error:Error?){lock.lock();defer{lock.unlock()};result=(data,response,error)}
    func read()->(Data?,URLResponse?,Error?)? {lock.lock();defer{lock.unlock()};return result}
}

enum BusinessHTTP {
    private static func makeRequest(origin:URL,path:String,token:String?,body:[String:Any]?)throws->URLRequest {
        guard origin.scheme=="http",origin.host=="127.0.0.1",origin.user==nil,origin.password==nil,
              origin.query==nil,origin.fragment==nil,["","/"].contains(origin.path),
              let port=origin.port,(1...65535).contains(port),path.hasPrefix("/"),
              path.range(of:"^/[A-Za-z0-9/_-]+$",options:.regularExpression) != nil,
              !path.contains("//") else{throw ChengluError.message("本机业务地址无效。")}
        var request=URLRequest(url:origin.appendingPathComponent("api"+path))
        request.timeoutInterval=path=="/health" ? 2 : path=="/device/ai-accounts/login/poll" ? 25 : 8
        if let body{request.httpMethod="POST";request.setValue("application/json",forHTTPHeaderField:"Content-Type");request.httpBody=try JSONSerialization.data(withJSONObject:body,options:.withoutEscapingSlashes)}
        if let token{request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")}
        return request
    }
    private static func makeSession()->URLSession {
        let config=URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0]
        config.httpCookieStorage=nil;config.urlCredentialStorage=nil;config.urlCache=nil
        return URLSession(configuration:config,delegate:BusinessNoRedirect(),delegateQueue:nil)
    }
    static func request(origin:URL,path:String,token:String?=nil,body:[String:Any]?=nil)async throws->Data {
        let request=try makeRequest(origin:origin,path:path,token:token,body:body)
        let session=makeSession();defer{session.invalidateAndCancel()}
        let (data,response)=try await session.data(for:request)
        return try decode(data,response:response,path:path)
    }
    /// The root guard has a synchronous service loop. Keep its existing four
    /// second request / five second overall limit, without sharing credentials,
    /// cookies or redirects with either the UI or another local listener.
    static func blockingRequest(origin:URL,path:String,token:String,body:[String:Any]?=nil)throws->Data {
        var request=try makeRequest(origin:origin,path:path,token:token,body:body)
        request.timeoutInterval=4
        let session=makeSession();defer{session.invalidateAndCancel()}
        let completion=BusinessHTTPCompletion(),semaphore=DispatchSemaphore(value:0)
        session.dataTask(with:request){data,response,error in completion.store(data,response,error);semaphore.signal()}.resume()
        guard semaphore.wait(timeout:.now()+5) == .success,let (data,response,error)=completion.read(),error==nil,
              let data,let response,(response as? HTTPURLResponse)?.statusCode==200
        else{throw ChengluError.message("设备授权请求未完成。")}
        return try decode(data,response:response,path:path)
    }
    private static func decode(_ data:Data,response:URLResponse,path:String)throws->Data {
        guard let http=response as? HTTPURLResponse,(200...299).contains(http.statusCode) || (400...599).contains(http.statusCode),
              data.count<=4*1024*1024,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any]
        else{throw ChengluError.message("业务服务响应无效。")}
        guard (200...299).contains(http.statusCode),let value=object["data"] else{
            if (path.hasPrefix("/device/ai-accounts") || path=="/device/web-login"),let reason=object["error"] as? String,reason.count<=200,!reason.contains("://"),!reason.contains("@"),!reason.contains("sk-ant") {throw ChengluError.message(reason)}
            throw ChengluError.message("本机业务服务拒绝请求，请检查登录、授权到期或设备状态。")
        }
        return try JSONSerialization.data(withJSONObject:value,options:.withoutEscapingSlashes)
    }
}
