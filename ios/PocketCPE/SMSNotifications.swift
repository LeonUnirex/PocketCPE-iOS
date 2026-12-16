import SwiftUI
import UserNotifications
import CryptoKit
import UIKit

@MainActor final class SMSNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = SMSNotifications()
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "pocketcpe.sms.notifications.enabled")
    @Published private(set) var authorization = "未检查"
    @Published private(set) var notice = ""
    @Published var openMessages = false
    private let center = UNUserNotificationCenter.current()
    private var polling = false
    private var activeScope: String?
    override init() { super.init(); center.delegate = self }
    private func scope(_ gateway: GatewayModel) -> String {
        SHA256.hash(data: Data((gateway.fingerprint.lowercased() + "|" + gateway.deviceID).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func cursorKey(_ scope: String) -> String { "pocketcpe.sms.notifications.cursor." + scope }
    func refreshAuthorization() async {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: authorization = "已允许"
        case .denied: authorization = "系统已关闭，请到设置中允许"
        default: authorization = "尚未授权"
        }
    }
    func setEnabled(_ value: Bool) async {
        if value {
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { notice = "请到 iPhone 设置中允许 PocketCPE 通知。"; await refreshAuthorization(); return }
            } catch { notice = "暂时无法申请通知权限。"; return }
        }
        enabled = value; UserDefaults.standard.set(value, forKey: "pocketcpe.sms.notifications.enabled")
        if !value { await clearDelivered(); if let activeScope { UserDefaults.standard.removeObject(forKey: cursorKey(activeScope)) } }
        notice = value ? "已开启：App 运行并连接网关时提醒新短信；历史短信不会弹出。" : "新短信提醒已关闭。"
        await refreshAuthorization()
    }
    private func clearDelivered() async {
        let ids = await center.deliveredNotifications().filter { $0.request.identifier.hasPrefix("pocketcpe.sms.") }.map { $0.request.identifier }
        center.removeDeliveredNotifications(withIdentifiers: ids)
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("pocketcpe.sms.") }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }
    func poll(gateway: GatewayModel) async {
        guard enabled, !polling, gateway.online, gateway.foreground, !gateway.simulation else { return }
        polling = true; defer { polling = false }
        do { try await gateway.refreshSMSPermissions() } catch { return }
        let current = scope(gateway)
        if let old = activeScope, old != current { await clearDelivered() }
        activeScope = current
        guard gateway.permissions.contains("sms.read") else {
            UserDefaults.standard.removeObject(forKey: cursorKey(current)); await clearDelivered(); notice = "短信权限已撤销，提醒已暂停。"; return
        }
        guard gateway.capabilities["sms"] as? String == "available" else { return }
        let settings = await center.notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
        await gateway.loadSMS()
        guard gateway.online, gateway.foreground, enabled, scope(gateway) == current, gateway.permissions.contains("sms.read") else { return }
        // A failed read must not seed an empty baseline and replay old records.
        guard gateway.smsLoadSucceeded else { return }
        let rows = gateway.sms.compactMap(SMSArrival.init)
        var tracker = SMSArrivalTracker(cursor: UserDefaults.standard.string(forKey: cursorKey(current)).flatMap(UInt64.init))
        let arrivals = tracker.ingest(rows)
        if let cursor = tracker.cursor { UserDefaults.standard.set(String(cursor), forKey: cursorKey(current)) }
        for arrival in arrivals.suffix(8) {
            let content = UNMutableNotificationContent()
            content.title = "小米收到新短信"
            content.body = "打开 PocketCPE 查看获准访问的短信。"
            content.sound = .default; content.threadIdentifier = "pocketcpe.sms." + current
            // No sender, body or verification code is placed in the system notification.
            content.userInfo = ["kind": "sms", "gateway": current]
            let request = UNNotificationRequest(identifier: "pocketcpe.sms." + current + "." + String(arrival.id), content: content, trigger: nil)
            do { try await center.add(request) } catch { notice = "系统暂未接受新短信提醒。" }
        }
    }
    func sendLocalTest() async {
        guard enabled else { notice = "请先开启新短信提醒。"; return }
        let content = UNMutableNotificationContent(); content.title = "PocketCPE 提醒测试"
        content.body = "这是一条本机通知测试，不是真实短信，也不会发送短信。"; content.sound = .default
        do { try await center.add(UNNotificationRequest(identifier: "pocketcpe.sms.test", content: content, trigger: nil)); notice = "测试提醒已提交给系统。" } catch { notice = "测试提醒未能提交，请检查通知权限。" }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in completionHandler(self.enabled ? [.banner, .list, .sound] : []) }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let kind = response.notification.request.content.userInfo["kind"] as? String
        Task { @MainActor in if kind == "sms" { self.openMessages = true }; completionHandler() }
    }
}
struct SMSNotificationSettingsView: View {
    @EnvironmentObject var reminders: SMSNotifications
    var body: some View {
        Form {
            Section("新短信提醒") {
                Toggle("允许本机提醒", isOn: Binding(get: { reminders.enabled }, set: { value in Task { await reminders.setEnabled(value) } }))
                LabeledContent("系统通知权限", value: reminders.authorization)
                Text("App 运行并连接小米时，自动检查真实新短信。提醒不显示号码、正文或验证码；点击后进入信息页。").font(.footnote).foregroundStyle(.secondary)
                Button("发送本机测试提醒") { Task { await reminders.sendLocalTest() } }.disabled(!reminders.enabled)
                Button("打开 iPhone 通知设置") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) } }
                if !reminders.notice.isEmpty { Text(reminders.notice).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("后台推送") {
                LabeledContent("锁屏 / 退出 App 推送", value: "尚不可用")
                Text("当前签名没有苹果推送权限。App 被系统挂起后无法持续查询小米，重新打开后才会恢复检查；本机提醒不等同于 APNs 后台推送。").font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("短信通知").task { await reminders.refreshAuthorization() }
    }
}
