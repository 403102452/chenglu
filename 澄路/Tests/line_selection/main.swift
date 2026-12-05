import Foundation

if CommandLine.arguments.contains("--catalog-stdin") {
    let data=FileHandle.standardInput.readDataToEndOfFile()
    let catalog=try SubscriptionCatalog.make(NodeScreeningPolicy.rawNodes(data))
    let result:[String:Any]=["entries":catalog.count,"candidates":catalog.filter{$0.exclusion==nil}.count,"lines":catalog.map{["name":$0.name,"protocol":$0.protocolName,"excluded":$0.exclusion ?? ""]}]
    print(String(decoding:try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]),as:UTF8.self));exit(0)
}

var count=0
func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};count+=1;print("PASS "+name)}
func rejects(_ name:String,_ block:()throws->Void){do{try block();fatalError(name)}catch{count+=1;print("PASS "+name)}}
let names=["节点 / 美国 Hy2","节点 / 美国 Reality"]
check("first connection defaults to a fixed line",try LinePolicy.selection(nil,names:names)==names[0])
check("fixed line survives pool reordering",try LinePolicy.selection(names[1],names:names.reversed())==names[1])
check("automatic selection requires explicit preference",try LinePolicy.selection(ConfigFactory.automatic,names:names)==ConfigFactory.automatic)
check("fixed line failure cannot enter automatic switching",!LinePolicy.permitsAutomaticSwitch(names[0]) && !LinePolicy.permitsAutomaticSwitch("") && LinePolicy.permitsAutomaticSwitch(ConfigFactory.automatic))
rejects("removed fixed line blocks rather than choosing another"){_ = try LinePolicy.selection(names[1],names:[names[0]])}
rejects("empty pool never falls back direct"){_ = try LinePolicy.selection(nil,names:[])}
let nodes:[[String:Any]]=[ ["name":"美国 Hy2","type":"hysteria2","server":"8.8.8.8","port":443,"password":"fixture"], ["name":"美国 Reality","type":"vless","server":"1.1.1.1","port":443,"uuid":UUID().uuidString] ]
func choice(_ preference:String?)throws->[String]{var options=GuardOptions();options.selectedLine=preference
    let data=try GuardConfig.make(nodes:nodes,endpoints:[GuardEndpoint(address:"8.8.8.8",port:443,transport:"udp")],options:options,secret:String(repeating:"x",count:40),interface:"en0")
    let root=try JSONSerialization.jsonObject(with:data) as! [String:Any]
    return (root["proxy-groups"] as! [[String:Any]])[0]["proxies"] as! [String]
}
check("startup config selects fixed first before controller becomes ready",try choice(nil).first==names[0])
check("restart config initializes the exact chosen line",try choice(names[1]).first==names[1])
check("automatic startup remains opt-in",try choice(ConfigFactory.automatic).first==ConfigFactory.automatic)
rejects("missing preference fails config generation before engine launch"){_ = try choice("节点 / 已移除")}
let catalog=try SubscriptionCatalog.make(nodes)
check("two different protocols remain two candidate lines",catalog.count==2 && catalog.allSatisfy{$0.exclusion==nil} && Set(catalog.map(\.identity)).count==2)
var metadata=nodes[0];metadata["name"]="剩余流量：340.51 GB"
var expired=nodes[0];expired["name"]="套餐到期：长期有效"
var note=nodes[0];note["name"]="过滤掉14条线路"
let withNotes=try SubscriptionCatalog.make(nodes+[metadata,expired,note,nodes[0]])
check("metadata and duplicates excluded without discarding actual lines",withNotes.count==6 && withNotes.filter{$0.exclusion==nil}.count==2)
check("ordinary descriptive names are not mistaken for metadata",!SubscriptionCatalog.metadata("美国剩余流量优化") && !SubscriptionCatalog.metadata("过滤掉线路-美国") && !SubscriptionCatalog.metadata("套餐到期节点"))
let profile=Profile(id:UUID(),name:"fixture",source:"fixture",updatedAt:Date(),isSubscription:true,selectedLine:names[1])
let restored=try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(profile))
check("fixed preference survives profile serialization",restored.selectedLine==names[1])
var legacy=try JSONSerialization.jsonObject(with:JSONEncoder().encode(profile)) as! [String:Any];legacy.removeValue(forKey:"selectedLine")
check("legacy profiles migrate to fixed default",try JSONDecoder().decode(Profile.self,from:JSONSerialization.data(withJSONObject:legacy)).selectedLine==nil)
let metaID=try NodeScreeningPolicy.identity(metadata),source=Data("fixture".utf8)
let report=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(source),target:.claude,measuredAt:Date(),results:[NodeScreeningResult(id:metaID,name:metadata["name"] as! String,verdict:.passed,reason:"fixture",ipv4:"8.8.8.8",country:"US",latencies:[0.1,0.1,0.1],httpStatus:200)])
rejects("placeholder cannot enter connection pool even with passed report row"){_ = try NodeScreeningPolicy.filtered([metadata],report:report,source:source,profileID:profile.id,exit:"8.8.8.8")}
var ws:[String:Any]=["name":"WS fixture","type":"vmess","server":"example.com","port":443,"uuid":UUID().uuidString,"alterId":0,"cipher":"auto","network":"ws","ws-path":"/route","ws-headers":["Host":"example.com"]]
func cleanWS(_ node:[String:Any])throws->[String:Any]{try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[node]]))[0]}
let standard=try cleanWS(ws)
check("legacy WS aliases normalize to standard options",standard["ws-path"]==nil && standard["ws-headers"]==nil && (standard["ws-opts"] as? [String:Any])?["path"] as? String=="/route")
check("legacy and standard WS identity is stable",try NodeScreeningPolicy.identity(ws)==NodeScreeningPolicy.identity(standard))
ws["ws-opts"]=standard["ws-opts"]
check("matching duplicate WS aliases remain usable",try SubscriptionCatalog.make([ws])[0].exclusion==nil)
var bad=ws;bad["ws-path"]="/different"
rejects("conflicting old/new WS path rejected"){_ = try cleanWS(bad)}
bad=ws;bad["ws-headers"]=["Host":"different.example"]
rejects("conflicting old/new WS headers rejected"){_ = try cleanWS(bad)}
bad=ws;bad.removeValue(forKey:"ws-opts");bad["ws-headers"]=["Host":"example.com\r\nInjected: yes"]
rejects("legacy WS header injection still rejected"){_ = try cleanWS(bad)}
bad=ws;bad["skip-cert-verify"]=true
rejects("legacy compatibility cannot disable certificate checks"){_ = try cleanWS(bad)}
bad=ws;bad["dialer-proxy"]="DIRECT"
rejects("unknown routing extension still rejected"){_ = try cleanWS(bad)}
bad=ws;bad["network"]="tcp"
rejects("legacy WS aliases cannot silently change transport"){_ = try cleanWS(bad)}
check("legacy implicit automatic journal migrates to fixed",try LinePolicy.restoredSelection(selected:ConfigFactory.automatic,preferred:nil,recorded:nil,names:names)==names[0])
check("new explicit automatic choice survives restart",try LinePolicy.restoredSelection(selected:ConfigFactory.automatic,preferred:nil,recorded:ConfigFactory.automatic,names:names)==ConfigFactory.automatic)
check("old fixed fallback restores requested original line",try LinePolicy.restoredSelection(selected:names[0],preferred:names[1],recorded:nil,names:names)==names[1])
rejects("removed original fixed line cannot silently retain old fallback"){_ = try LinePolicy.restoredSelection(selected:names[0],preferred:names[1],recorded:nil,names:[names[0]])}
print("\(count) line selection and subscription catalog checks passed")
