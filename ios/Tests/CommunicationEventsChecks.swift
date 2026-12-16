import Foundation
@main struct CommunicationEventsChecks {
 static func main(){
  var count=0
  func check(_ v:@autoclosure()->Bool,_ label:String){precondition(v(),label);count+=1}
  check(MessageDraft.backendState("sent") == .sent,"direct send immediately sent")
  check(MessageDraft.backendState("dispatching") == .dispatching,"dispatch response waits for receipt")
  check(MessageDraft.backendState("awaiting_local_confirmation") == .cancelled,"legacy request never remains in review")
  check(MessageDraft.backendState(nil) == .unknown,"missing result not treated as sent")
  var pending = MessageDraft(address:"+15550100000", text:"synthetic")
  pending.state = .dispatching
  let deadline = pending.created.addingTimeInterval(91)
  check(!pending.shouldShowProgress(at: deadline), "no infinite spinner without callbacks")
  check(pending.statusText(at: deadline).contains("未收到系统发送结果"), "timeout is uncertainty not cancellation")
  pending.applyBackend(["state":"cancelled","error":"send_cancelled_by_system"])
  check(pending.state == .cancelled && !pending.shouldShowProgress(at: Date()), "system cancel stops spinner")
  pending.applyBackend(["state":"status_unknown","error":"system_result_timeout_do_not_retry"])
  check(!pending.error.isEmpty && !pending.shouldShowProgress(at: Date()), "timeout description and no spinner")
  pending.applyBackend(["state":"delivered"])
  check(pending.state == .delivered && pending.error.isEmpty, "late receipt corrects uncertain status")
  let now=Date(timeIntervalSince1970:100000)
  var tracker=SMSArrivalTracker()
  check(tracker.ingest([SMSArrival(id:10,threadID:"1",date:now)],now:now).isEmpty,"no historical notification")
  check(tracker.ingest([SMSArrival(id:11,threadID:"1",date:now)],now:now).count==1,"real new incoming")
  check(tracker.ingest([SMSArrival(id:11,threadID:"1",date:now)],now:now).isEmpty,"no replay")
  check(tracker.ingest([SMSArrival(id:12,threadID:"1",date:now,incoming:false)],now:now).isEmpty,"no sent notification")
  check(tracker.ingest([SMSArrival(id:13,threadID:"1",date:now,read:true)],now:now).isEmpty,"read suppressed")
  check(tracker.ingest([SMSArrival(id:14,threadID:"1",date:now.addingTimeInterval(-3600))],now:now).isEmpty,"no stale restore alert")
  check(tracker.ingest([SMSArrival(id:15,threadID:"1",date:now.addingTimeInterval(1000))],now:now).isEmpty,"future timestamp suppressed")
  let fresh=SMSArrival(id:16,threadID:"2",date:now)
  check(tracker.ingest([fresh,fresh],now:now).count==1,"duplicate rows suppressed")
  check(tracker.ingest([],now:now).isEmpty&&tracker.cursor==16,"transient empty doesn't reset")
  var restarted=SMSArrivalTracker(cursor:tracker.cursor)
  check(restarted.ingest([fresh],now:now).isEmpty,"cursor persistence")
  check(SMSArrival(["id":"2","type":1,"date_ms":100000])==nil,"legacy rows no guessed ID")
  check(SMSArrival(["latest_message_id":"17","thread_id":"2","type":1,"date_ms":100000,"read":false])?.id==17,"actual message ID")
  check(SystemDialEntry.number("+86 (138) 0013-8000")=="+8613800138000","formatted dial input")
  for value in ["110","112","911","+112","123\n456","abc123","*100#",String(repeating:"1",count:100)]{check(SystemDialEntry.number(value)==nil,"unsafe/emergency input")}
  check(SystemDialEntry.number(from:URL(string:"pocketcpe://dial?number=13800138000")!)=="13800138000","dial entry")
  for value in ["https://dial?number=123456","pocketcpe://pair?number=123456","pocketcpe://dial?number=123456&number=765432","pocketcpe://dial?number=112"]{check(SystemDialEntry.number(from:URL(string:value)!)==nil,"wrong/ambiguous URL")}
  print("Communication events: \(count) synthetic checks passed; no real SMS, contacts or calls accessed.")
 }
}
