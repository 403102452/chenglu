import Foundation
import Darwin

final class Fixture {
    let root:URL
    let layout:UserRemovalLayout
    let key=UUID()
    var credentials=Set<UUID>()
    var restored=0
    var stopped=0
    var deleted=0
    var failure=""
    init()throws {
        root=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-user-removal-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        layout=UserRemovalLayout(identifier:"test",data:root.appendingPathComponent("Data"),application:root.appendingPathComponent("Client.app"),extra:[root.appendingPathComponent("Cache")],companions:[root.appendingPathComponent("Recovery.app")],work:root.appendingPathComponent("Job"))
        for url in [layout.data,layout.application,layout.extra[0],layout.companions[0],root.appendingPathComponent("Trash")] {try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);try Data("original".utf8).write(to:url.appendingPathComponent("fixture"))}
        credentials.insert(key)
    }
    deinit{try? FileManager.default.removeItem(at:root)}
    func exists(_ url:URL)->Bool{FileManager.default.fileExists(atPath:url.path)}
    var effects:UserRemovalEffects {UserRemovalEffects(restoreSystem:{self.restored+=1;if self.failure=="restore"{throw ChengluError.message("restore failed")}},stopBackgrounds:{self.stopped+=1;if self.failure=="stop"{throw ChengluError.message("stop failed")}},deleteCredential:{id in if self.failure=="key"{throw ChengluError.message("key denied")};self.deleted+=1;self.credentials.remove(id)},trash:{url in
        if self.failure=="trash"{throw ChengluError.message("trash denied")}
        let dst=self.root.appendingPathComponent("Trash/"+UUID().uuidString+"-"+url.lastPathComponent);try FileManager.default.moveItem(at:url,to:dst)
        if self.failure=="lost-ack"{throw ChengluError.message("lost callback")};return dst
    })}
}
@main struct Tests {
    static var checks=0
    static func check(_ name:String,_ value:Bool)throws{guard value else{throw ChengluError.message("FAIL "+name)};checks+=1;print("PASS "+name)}
    static func rejected(_ body:()async throws->Void)async->Bool{do{try await body();return false}catch{return true}}
    static func main()async throws {
        guard getuid() != 0 else{throw ChengluError.message("User removal tests refuse root")}
        do{let f=try Fixture(),r=try UserRemoval(f.layout);try await r.run(credentialIDs:[f.key,f.key],effects:f.effects);try check("complete removal trashes owned data/apps and deletes only selected credential",!f.exists(f.layout.data) && !f.exists(f.layout.application) && !f.exists(f.layout.companions[0]) && f.credentials.isEmpty && f.deleted==1 && !(try r.hasPendingWork()))}
        for failure in ["restore","stop"]{let f=try Fixture();f.failure=failure;let r=try UserRemoval(f.layout),denied=await rejected{try await r.run(credentialIDs:[f.key],effects:f.effects)};try check(failure+" failure preserves live data, application and credentials",denied && f.exists(f.layout.data) && f.exists(f.layout.application) && f.credentials.contains(f.key));f.failure="";try await UserRemoval(f.layout).run(credentialIDs:[],effects:f.effects);try check(failure+" failure resumes from receipt and rechecks live state",f.restored==2 && f.deleted==1 && !f.exists(f.layout.data))}
        do{let f=try Fixture();f.failure="key";let denied=await rejected{try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:f.effects)};try check("Keychain refusal retains staged data and all applications",denied && f.exists(f.layout.work.appendingPathComponent("data-0/fixture")) && f.exists(f.layout.application) && f.exists(f.layout.companions[0]));f.failure="";let resumed=try UserRemoval(f.layout);try check("retry reads original credential list after data moved",try resumed.credentialIDs()==[f.key]);try await resumed.run(credentialIDs:[],effects:f.effects);try check("Keychain retry completes without recreating data",!f.exists(f.layout.data) && f.credentials.isEmpty)}
        do{let f=try Fixture();f.failure="trash";let denied=await rejected{try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:f.effects)};try check("Trash failure keeps app and staged database for retry",denied && f.exists(f.layout.application) && f.exists(f.layout.work.appendingPathComponent("data-0/fixture")));f.failure="";try await UserRemoval(f.layout).run(credentialIDs:[],effects:f.effects);try check("Trash retry does not repeat completed Keychain removal",f.deleted==1 && !f.exists(f.layout.application))}
        do{let f=try Fixture();f.failure="lost-ack";let denied=await rejected{try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:f.effects)};f.failure="";try await UserRemoval(f.layout).run(credentialIDs:[],effects:f.effects);try check("lost Trash acknowledgement resumes from durable intent",denied && f.deleted==1 && !f.exists(f.layout.application))}
        do{let f=try Fixture();let e=f.effects;let effects=UserRemovalEffects(restoreSystem:e.restoreSystem,stopBackgrounds:{try FileManager.default.moveItem(at:f.layout.data,to:f.root.appendingPathComponent("OldData"));try FileManager.default.createDirectory(at:f.layout.data,withIntermediateDirectories:false);try Data("new".utf8).write(to:f.layout.data.appendingPathComponent("new-file"))},deleteCredential:e.deleteCredential,trash:e.trash);let denied=await rejected{try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:effects)};try check("replaced data is never mistaken for the reviewed directory",denied && f.exists(f.layout.data.appendingPathComponent("new-file")) && f.credentials.contains(f.key) && f.exists(f.layout.application))}
        do{let f=try Fixture();try FileManager.default.removeItem(at:f.layout.data);try FileManager.default.createSymbolicLink(at:f.layout.data,withDestinationURL:f.layout.extra[0]);let denied=await rejected{try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:f.effects)};try check("symlink target rejected before any system action",denied && f.restored==0 && f.exists(f.layout.extra[0].appendingPathComponent("fixture")))}
        do{let f=try Fixture();f.failure="restore";_ = await rejected{try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:f.effects)};var object=try JSONSerialization.jsonObject(with:Data(contentsOf:f.layout.receipt)) as! [String:Any];object["application"]="/another/application.app";try JSONSerialization.data(withJSONObject:object).write(to:f.layout.receipt);f.failure="";let denied=await rejected{try await UserRemoval(f.layout).run(credentialIDs:[],effects:f.effects)};try check("tampered receipt rejected without acting on changed paths",denied && f.restored==1 && f.exists(f.layout.application))}
        do{let f=try Fixture();let e=f.effects;var nestedRejected=false;let effects=UserRemovalEffects(restoreSystem:{nestedRejected=await rejected{try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:e)}},stopBackgrounds:e.stopBackgrounds,deleteCredential:e.deleteCredential,trash:e.trash);try await UserRemoval(f.layout).run(credentialIDs:[f.key],effects:effects);try check("concurrent removal cannot acquire the same job lock",nestedRejected && f.deleted==1)}
        do{let f=try Fixture();let p=Profile(id:f.key,name:"subscription",source:"fixture",updatedAt:Date(),isSubscription:true);try JSONEncoder().encode([p]).write(to:f.layout.data.appendingPathComponent("profiles.json"));let device=UUID();try Data(device.uuidString.utf8).write(to:f.layout.data.appendingPathComponent("business-device-id"));let ids=try UserRemoval(f.layout).credentialIDs();try check("credential selection contains only indexed subscription and device UUIDs",Set(ids)==Set([f.key,device]));try Data("broken".utf8).write(to:f.layout.data.appendingPathComponent("profiles.json"));let denied=await rejected{_ = try UserRemoval(f.layout).credentialIDs()};try check("damaged credential index stops cleanup instead of silently omitting keys",denied)}
        do{let f=try Fixture();let overlap=UserRemovalLayout(identifier:"test",data:f.layout.data,application:f.layout.application,extra:[],work:f.layout.data.appendingPathComponent("Job"));try check("work directory cannot be inside the data being removed",await rejected{_ = try UserRemoval(overlap)})}
        print("\(checks) user removal checks passed")
    }
}
