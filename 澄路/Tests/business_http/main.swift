import Foundation
import Darwin

@main struct BusinessHTTPProbe {
    static func main()async {
        do {
            let value=try JSONDecoder().decode([String:String].self,from:FileHandle.standardInput.readDataToEndOfFile())
            guard let origin=value["origin"].flatMap(URL.init(string:)),let path=value["path"],let mode=value["mode"] else{exit(2)}
            let token="synthetic_business_http_bearer_0123456789"
            let start=Date();var accepted=false,correct=false
            do {
                let body:[String:Any]?=value["post"]=="yes" ? ["counter":7]:nil
                correct=true
                for _ in 0..<(value["repeat"]=="2" ? 2:1) {
                    let raw:Data
                    if mode=="blocking" {raw=try BusinessHTTP.blockingRequest(origin:origin,path:path,token:token,body:body)}
                    else{raw=try await BusinessHTTP.request(origin:origin,path:path,token:token,body:body)}
                    let decoded=try JSONSerialization.jsonObject(with:raw) as? [String:Bool]
                    correct = correct && decoded == ["ok":true]
                }
                accepted=true
            }catch{}
            let result:[String:Any]=["accepted":accepted,"correctData":correct,"elapsed":Date().timeIntervalSince(start)]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:result))
        }catch{exit(2)}
    }
}
