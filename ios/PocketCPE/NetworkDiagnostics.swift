import Foundation
import SwiftUI

private final class ProbeMetrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
 private let lock=NSLock()
 private var value="unknown"
 var protocolName:String {lock.lock();defer{lock.unlock()};return value}
 func urlSession(_ session:URLSession, task:URLSessionTask, didFinishCollecting metrics:URLSessionTaskMetrics){
  lock.lock();value=metrics.transactionMetrics.last?.networkProtocolName ?? "unknown";lock.unlock()
 }
}

@MainActor final class NetworkDiagnostics:ObservableObject {
 @Published var running=false
 @Published var rows:[[String:String]]=[]
 func run(gateway:GatewayModel?=nil,verifyNodeControl:Bool=false) async {
  guard !running else{return};running=true;defer{running=false}
  rows=[]
  let tests:[(String,String,Bool)]=[
   ("Google","https://www.google.com/generate_204",false),
   ("百度","https://www.baidu.com/",false),
   ("IPv4 出口","https://api4.ipify.org/",false),
   ("IPv6 出口","https://api6.ipify.org/",false),
   ("QUIC / HTTP3","https://cloudflare-quic.com/cdn-cgi/trace",true)
  ]
  for (name,address,h3) in tests {
   let config=URLSessionConfiguration.ephemeral
   config.timeoutIntervalForRequest=9;config.timeoutIntervalForResource=12
   config.waitsForConnectivity=false;config.allowsCellularAccess=false
   config.connectionProxyDictionary=[:]
   let session=URLSession(configuration:config)
   let metrics=ProbeMetrics()
   var request=URLRequest(url:URL(string:address)!)
   request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
   if name == "百度" {request.httpMethod="HEAD"}
   if h3 {request.assumesHTTP3Capable=true}
   var row=["test":name,"status":"failed","protocol":"unknown"]
   do {
    let (data,response)=try await session.data(for:request,delegate:metrics)
    let status=(response as? HTTPURLResponse)?.statusCode ?? 0
    row["http_status"]=String(status);row["protocol"]=metrics.protocolName
    row["status"]=(200..<300).contains(status) ? "passed":"failed"
    if name.contains("出口"), data.count<128 {row["detail"]=String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines)}
    if h3,let trace=String(data:data,encoding:.utf8),let ip=trace.split(separator:"\n").first(where:{$0.hasPrefix("ip=")}){row["detail"]=String(ip.dropFirst(3))}
    if h3 && metrics.protocolName != "h3" {row["status"]="not_verified";row["detail"]="可访问，但未观测到 HTTP/3"}
   } catch {row["detail"]="网络错误 \((error as NSError).code)"}
   session.invalidateAndCancel();rows.append(row)
  }
  if let gateway,gateway.connected {
   do {
    let result=try await gateway.request("status") as? [String:Any] ?? [:]
    rows.append(["test":"PocketCPE 安全管理连接","status":result["product"] as? String == "PocketCPE" ? "passed":"failed","protocol":"HTTPS · 固定证书"])
    let nodes=try await gateway.request("network/nodes") as? [[String:Any]] ?? []
    rows.append(["test":"独立 Mihomo 节点管理","status":nodes.isEmpty ? "failed":"passed","detail":nodes.isEmpty ? "尚无可用配置":"已通过设备授权读取独立核心节点列表"])

   }catch{rows.append(["test":"PocketCPE 安全管理连接","status":"failed","detail":error.localizedDescription])}
  }
  let document:[String:Any] = ["time":ISO8601DateFormatter().string(from:Date()),"source":"iphone_real_wifi","cellular_fallback_allowed":false,"checks":rows,"dns_leak_status":"not_verified"]
  if let data=try? JSONSerialization.data(withJSONObject:document,options:[.prettyPrinted,.sortedKeys]) {
   let path=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("network-check.json")
   try? data.write(to:path,options:[.atomic,.completeFileProtectionUnlessOpen])
  }
 }
}

struct NetworkDiagnosticsView:View {
 @EnvironmentObject var gateway:GatewayModel
 @StateObject private var checks=NetworkDiagnostics()
 var body:some View {
  List {
   Section {Text("从这台 iPhone 的 Wi-Fi 发起少量真实请求，禁止蜂窝回退。此结果与小米自身的代理检查分开显示。").font(.footnote)
    Button(checks.running ? "正在检查…":"开始检查"){Task{await checks.run(gateway:gateway)}}.disabled(checks.running)
   }
   ForEach(Array(checks.rows.enumerated()),id:\.offset){_,row in
    VStack(alignment:.leading,spacing:6){HStack{Text(row["test"] ?? "");Spacer();Text(row["status"] == "passed" ? "通过":row["status"] == "not_verified" ? "未验证":"失败").foregroundStyle(row["status"] == "passed" ? .green:.orange)};Text([row["protocol"],row["detail"]].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)}
   }
   Section {Text("HTTP 成功不代表 DNS 无泄漏；HTTP/3 仅在实际观测到 h3 时通过。出口地址属于网络信息，请勿公开检查文件。").font(.footnote).foregroundStyle(.secondary)}
  }.navigationTitle("热点连接检查")
 }
}
