import Foundation
import Darwin

@main struct PreactivationTests {
    @MainActor static func main()async throws {
        var checks=0
        func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};checks+=1;print("PASS "+name)}
        func rejects(_ name:String,_ operation:()throws->Void){do{try operation();fatalError(name)}catch{checks+=1;print("PASS "+name)}}
        let uid=getuid(),hash=Data(repeating:9,count:20),grant=PreactivationGrant(uid:uid,codeHash:hash)
        check("exact console identity accepted",grant.permits(uid:uid,console:uid,codeHash:hash))
        check("different app build rejected",!grant.permits(uid:uid,console:uid,codeHash:Data(repeating:8,count:20)))
        check("other user rejected",!grant.permits(uid:uid+1,console:uid+1,codeHash:hash))
        check("inactive console rejected",!grant.permits(uid:uid,console:uid+1,codeHash:hash))
        let request:[String:Any]=["action":"preactivation-set","enabled":true]
        func validate(_ r:[String:Any],trusted:Bool=true,owner:UInt32?=nil,desired:String="idle")throws->Bool {
            try PreactivationControlPolicy.validate(r,uid:uid,console:uid,owner:owner ?? uid,desired:desired,trusted:trusted)
        }
        check("trusted idle can enable",try validate(request))
        check("trusted preactivation can disable",try !validate(["action":"preactivation-set","enabled":false],desired:"preactivation"))
        rejects("untrusted app cannot mutate"){_ = try validate(request,trusted:false)}
        rejects("cannot stop protected connection"){_ = try validate(request,desired:"protected")}
        rejects("cannot replace another owner"){_ = try validate(request,owner:uid+1,desired:"preactivation")}
        rejects("caller cannot inject uid"){var r=request;r["uid"]=0;_ = try validate(r)}
        rejects("caller cannot inject shell or provider"){var r=request;r["provider"]="shell";_ = try validate(r)}
        rejects("only exact boolean accepted"){_ = try validate(["action":"preactivation-set","enabled":1])}
        rejects("other root action rejected"){_ = try validate(["action":"restore","enabled":false])}
        rejects("malformed audit token rejected"){_ = try PreactivationAuthorization.runningHash(auditToken:Data(repeating:0,count:31))}
        rejects("forged audit token rejected"){_ = try PreactivationAuthorization.runningHash(auditToken:Data(repeating:0,count:32))}
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-preactivation-"+UUID().uuidString)
        try PrivateFiles.directory(folder);defer{try? FileManager.default.removeItem(at:folder)}
        let file=folder.appendingPathComponent("grant.json")
        try PrivateFiles.write(JSONEncoder().encode(grant),to:file)
        check("protected grant roundtrip",try PreactivationGrant.read(file,owner:uid).codeHash==hash)
        rejects("nonroot grant rejected by daemon default"){_ = try PreactivationGrant.read(file)}
        try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:file.path)
        rejects("world readable grant rejected"){_ = try PreactivationGrant.read(file,owner:uid)}
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        let link=folder.appendingPathComponent("symlink");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        rejects("symlink grant rejected"){_ = try PreactivationGrant.read(link,owner:uid)}
        let selfHash=try PreactivationAuthorization.installedAppHash(URL(fileURLWithPath:CommandLine.arguments[0]))
        var pair=[Int32](repeating:0,count:2)
        guard socketpair(AF_UNIX,SOCK_STREAM,0,&pair)==0 else{fatalError("socketpair")}
        defer{close(pair[0]);close(pair[1])}
        check("kernel audit token resolves exact hardened running code",try PreactivationAuthorization.peerHash(socket:pair[0])==selfHash)
        var trusted=true,installs=0,mutations=0,reads=0,legacy=0,progress=[String](),failMutation=false,badReply=false
        let transport:([String:Any])async throws->[String:Any] = { value in
            if value["action"] as? String=="preactivation-access"{reads+=1;return ["trusted":trusted]}
            mutations+=1
            if failMutation{throw ChengluError.message("fixture timeout")}
            var status=GuardStatus();status.installed=true;status.owner=uid
            if value["enabled"] as? Bool==true && !badReply{status.mode="preactivation";status.phase="preactivation";status.firewallLoaded=true;status.ipv6Blocked=true}
            return try JSONSerialization.jsonObject(with:JSONEncoder().encode(status)) as! [String:Any]
        }
        func run(_ enabled:Bool)async throws->GuardStatus {
            try await PreactivationClient.set(enabled,request:transport,install:{installs+=1;trusted=true},legacyStop:{legacy+=1;return GuardStatus()},progress:{progress.append($0)})
        }
        _ = try await run(true);_ = try await run(false)
        check("daily toggles never request admin",installs==0 && legacy==0 && mutations==2 && reads==2)
        check("progress explicitly reports restoring",progress.contains("正在关闭阻断并恢复网络…"))
        trusted=false;_ = try await run(true)
        check("new build uses one setup authorization",installs==1 && mutations==3)
        _ = try await run(false);_ = try await run(true)
        check("later toggles reuse exact build grant",installs==1 && mutations==5)
        failMutation=true
        do{_ = try await run(false);fatalError("timeout ignored")}catch{}
        check("uncertain result is not automatically replayed",mutations==6 && installs==1)
        failMutation=false;badReply=true
        do{_ = try await run(true);fatalError("false success accepted")}catch{}
        check("state must confirm actual firewall activation",mutations==7)
        trusted=false;_ = try await run(false)
        check("old helper can restore once without replacement while active",legacy==1 && installs==1 && mutations==7)
        print("\(checks) preactivation authorization and control checks passed")
    }
}
