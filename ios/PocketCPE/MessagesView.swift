import SwiftUI

struct SMSConversation: Identifiable {
    let id: String
    let address: String
    var body: String
    var date: Date?
    var incomingBody: String?
}
func gatewayDate(_ value: Any?) -> Date? {
    guard let s = value as? String else { return nil }
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
}
struct SMSRecord: Identifiable {
    let id: String
    let body: String
    let type: Int
    let date: Date?
    let subID: Int?
    init(_ row: [String: Any]) {
        id = row["id"] as? String ?? UUID().uuidString
        body = row["body"] as? String ?? "正文及验证码尚未授权"
        type = row["type"] as? Int ?? 1
        date = gatewayDate(row["time"])
        subID = row["sub_id"] as? Int
    }
}
struct SMSSIM: Identifiable {
    let id: Int
    let slot: Int
    let label: String
}
struct SMSView: View {
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var contacts: ContactDirectory
    @EnvironmentObject var preferences: ConversationPreferences
    @Environment(\.scenePhase) private var phase
    @State private var search = ""
    @State private var composing = false
    @State private var renaming: SMSConversation?
    @State private var deleting: SMSConversation?
    private var allConversations: [SMSConversation] {
        var result = g.sms.map { row in
            let hidden = (row["latest_message_id"] as? String).map { preferences.isMessageHidden(gateway: g.fingerprint, messageID: $0) } ?? false
            return SMSConversation(id: row["id"] as? String ?? "thread", address: row["address"] as? String ?? "未知号码", body: hidden ? "此条信息已在本机删除" : (row["body"] as? String ?? "正文及验证码需单独授权"), date: gatewayDate(row["time"]), incomingBody: hidden ? nil : row["body"] as? String)
        }
        for draft in g.draftMessages where draft.state != .sent && draft.state != .delivered {
            if let i = result.firstIndex(where: { contactPhoneKey($0.address) == contactPhoneKey(draft.address) }) { if draft.created > (result[i].date ?? .distantPast) { result[i].body = draft.statusText; result[i].date = draft.created } }
            else { result.append(SMSConversation(id: "local:" + draft.address, address: draft.address, body: draft.statusText, date: draft.created, incomingBody: nil)) }
        }
        return result.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
    private var latestMessageDates: [String: Date] { allConversations.reduce(into: [:]) { if let date = $1.date { $0[$1.id] = date } } }
    private func title(_ address: String) -> String { preferences.alias(gateway: g.fingerprint, address: address) ?? contacts.displayName(for: address) ?? address }
    private var conversations: [SMSConversation] {
        allConversations.filter { !preferences.isDeleted(gateway: g.fingerprint, threadID: $0.id, latestMessageAt: $0.date) && (search.isEmpty || $0.address.localizedStandardContains(search) || $0.body.localizedStandardContains(search) || title($0.address).localizedStandardContains(search)) }
    }
    var body: some View {
        List {
            Section {
                if g.simulation { Label("模拟短信 · 不会真实发送", systemImage: "testtube.2").foregroundStyle(.orange) }
                else if g.capabilities["sms"] as? String != "available" { Label("先在小米“真实短信中心与授权”启用权限", systemImage: "lock.shield").foregroundStyle(.secondary) }
                else if !g.permissions.contains("sms.read") { Label(g.permissions.contains("sms.send") ? "可发送短信 · 阅读记录尚未授权" : "请在小米为此 iPhone 授予短信权限", systemImage: "lock.shield").foregroundStyle(.secondary) }
                else { Label("真实 SIM 短信 · 已授权设备可直接发送", systemImage: "simcard").foregroundStyle(.secondary) }
            }.font(.footnote)
            if contacts.entries.isEmpty {
                Section { Button(contacts.loading ? "正在读取通讯录…" : "显示通讯录姓名与头像", systemImage: "person.crop.circle") { Task { await contacts.importAuthorized() } }.disabled(contacts.loading); Text("仅匹配你允许访问的联系人，不上传姓名和照片。").font(.caption).foregroundStyle(.secondary) }
            }
            if conversations.isEmpty { ContentUnavailableView("暂无信息", systemImage: "message", description: Text(g.sectionNotice.isEmpty ? "获得授权的 SIM 短信会显示在这里。" : g.sectionNotice)) }
            ForEach(conversations) { thread in
                NavigationLink { ConversationView(recipient: thread.address, incomingBody: thread.incomingBody, incomingDate: thread.date, threadID: thread.id.hasPrefix("local:") ? nil : thread.id) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        ContactAvatar(number: thread.address, name: title(thread.address))
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text(title(thread.address)).font(.headline).foregroundStyle(.primary); Spacer(); if let date = thread.date { Text(date, style: .time).font(.caption).foregroundStyle(.secondary) } }
                            Text(thread.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }.padding(.vertical, 6).privacySensitive()
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) { Button("重命名", systemImage: "pencil") { renaming = thread }.tint(.blue) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { Button("删除", systemImage: "trash", role: .destructive) { deleting = thread } }
                .contextMenu { Button("重命名会话", systemImage: "pencil") { renaming = thread }; Button("移到最近删除", systemImage: "trash", role: .destructive) { deleting = thread } }
            }
        }.listStyle(.plain).searchable(text: $search, prompt: "搜索信息")
            .navigationTitle("信息")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SMSListMenu() }
                ToolbarItem(placement: .topBarTrailing) { Button("新信息", systemImage: "square.and.pencil") { composing = true } }
            }
            .sheet(item: $renaming) { thread in RenameConversationView(address: thread.address) }
            .confirmationDialog("移到最近删除？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("移到最近删除", role: .destructive) { if let thread = deleting { preferences.trash(gateway: g.fingerprint, threadID: thread.id, address: thread.address, latestMessageAt: thread.date) }; deleting = nil }
                Button("取消", role: .cancel) { deleting = nil }
            } message: { Text("仅在本 iPhone 的 PocketCPE 隐藏，可随时恢复。小米原短信不受影响，已发起的发送不会撤回。") }
            .onChange(of: latestMessageDates, initial: true) { _, value in preferences.revealNewMessages(gateway: g.fingerprint, latest: value) }
            .sheet(isPresented: $composing) { NavigationStack { ConversationView(recipient: "", isNew: true) } }
            .refreshable { await g.loadSMS() }
            .task(id: phase) { guard phase == .active else { return }; await g.loadSMS(); while !Task.isCancelled { do { try await Task.sleep(for: .seconds(6)) } catch { return }; if g.online { await g.loadSMS() } } }
    }
}
struct ConversationView: View {
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var contacts: ContactDirectory
    @EnvironmentObject var preferences: ConversationPreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var recipient: String
    @State private var text = ""
    @State private var chooseContact = false
    @State private var error = ""
    @State private var sending = false
    @State private var deletingMessage: SMSRecord?
    @State private var copiedCode = false
    @State private var showRename = false
    @State private var confirmTrash = false
    @State private var messages: [SMSRecord] = []
    @State private var sims: [SMSSIM] = []
    @State private var selectedSIM: Int?
    @State private var messageRevision: Int64 = -1
    @State private var beforeID = ""
    @State private var hasMore = false
    @FocusState private var focus: Field?
    private enum Field { case recipient, body }
    let incomingBody: String?
    let incomingDate: Date?
    let isNew: Bool
    let threadID: String?
    init(recipient: String, incomingBody: String? = nil, incomingDate: Date? = nil, isNew: Bool = false, threadID: String? = nil) {
        _recipient = State(initialValue: recipient); self.incomingBody = incomingBody; self.incomingDate = incomingDate; self.isNew = isNew; self.threadID = threadID
    }
    private var drafts: [MessageDraft] { g.draftMessages.filter { draft in
        guard draft.address == normalizedNumber(recipient) else { return false }
        return !(draft.state == .sent || draft.state == .delivered) || !messages.contains { $0.type != 1 && $0.body == draft.text && ($0.date ?? .distantPast) > draft.created.addingTimeInterval(-30) }
    } }
    private var visibleMessages: [SMSRecord] { messages.filter { !preferences.isMessageHidden(gateway: g.fingerprint, messageID: $0.id) } }
    private var hiddenMessageIDs: [String] { messages.filter { preferences.isMessageHidden(gateway: g.fingerprint, messageID: $0.id) }.map(\.id) }
    private var displayTitle: String { preferences.alias(gateway: g.fingerprint, address: recipient) ?? contacts.displayName(for: recipient) ?? recipient }
    private func moveToTrash() {
        guard let threadID else { return }
        var dates = messages.compactMap(\.date) + drafts.map(\.created)
        if let incomingDate { dates.append(incomingDate) }
        preferences.trash(gateway: g.fingerprint, threadID: threadID, address: recipient, latestMessageAt: dates.max())
        dismiss()
    }
    private var canSend: Bool { g.smsReady && !sending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && normalizedNumber(recipient).range(of: "^\\+?[0-9]{5,20}$", options: .regularExpression) != nil && (g.simulation || selectedSIM != nil) }
    var body: some View {
        VStack(spacing: 0) {
            if isNew {
                HStack { Text("收件人：").foregroundStyle(.secondary); TextField("姓名或号码", text: $recipient).keyboardType(.phonePad).focused($focus, equals: .recipient); Button("选择联系人", systemImage: "plus.circle.fill") { focus = nil; chooseContact = true }.labelStyle(.iconOnly) }.padding().background(Color(.secondarySystemBackground))
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 12) {
                        Text(g.simulation ? "模拟短信" : "真实 SIM 短信").font(.caption).foregroundStyle(.secondary).padding(.vertical, 12)
                        if hasMore { Button("载入更早的信息") { Task { await loadMessages(older: true) } }.font(.caption) }
                        ForEach(visibleMessages) { message in
                            VStack(spacing: 4) {
                                if let date = message.date { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary) }
                                HStack { if message.type != 1 { Spacer(minLength: 50) }; SMSBodyView(text: message.body, outgoing: message.type != 1, onDelete: { deletingMessage = message }, onCopied: { copiedCode = true }).padding(12).background(message.type == 1 ? Color(.secondarySystemGroupedBackground) : .green, in: RoundedRectangle(cornerRadius: 19)); if message.type == 1 { Spacer(minLength: 50) } }
                                if message.type == 5 { Text("系统记录：发送失败").font(.caption2).foregroundStyle(.red) }
                            }.privacySensitive()
                        }
                        if g.simulation, let incomingBody { HStack { SMSBodyView(text: incomingBody, outgoing: false, onCopied: { copiedCode = true }).padding(12).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19)); Spacer(minLength: 50) } }
                        ForEach(drafts) { draft in
                            VStack(alignment: .trailing, spacing: 5) {
                                HStack { Spacer(minLength: 50); SMSBodyView(text: draft.text, outgoing: true, onCopied: { copiedCode = true }).padding(12).background(Color.green, in: RoundedRectangle(cornerRadius: 19)) }
                                MessageSendStatus(draft: draft)
                                if !draft.error.isEmpty { Text(draft.error).font(.caption2).foregroundStyle(.secondary) }
                            }.id(draft.id).privacySensitive()
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(.horizontal).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively)
                    .onChange(of: g.draftMessages.count) { _, _ in withAnimation { reader.scrollTo("end", anchor: .bottom) } }
            }
            if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
            HStack(spacing: 10) {
                Menu { ForEach(sims) { sim in Button(sim.label) { selectedSIM = sim.id } } } label: { Text(sims.first(where: { $0.id == selectedSIM })?.label ?? "选卡").font(.caption).frame(minWidth: 42) }.disabled(sims.isEmpty)
                TextField("短信", text: $text, axis: .vertical).lineLimit(1...5).focused($focus, equals: .body).padding(.horizontal, 13).padding(.vertical, 9).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                Button { focus = nil; Task { await submit() } } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 34)).foregroundStyle(canSend ? Color.green : Color.gray) }.disabled(!canSend).accessibilityLabel("发送短信")
            }.padding(.horizontal, 12).padding(.vertical, 9).background(.bar)
            Text(g.simulation ? "模拟环境，不会发送。" : "使用已授权的 SIM 发送，费用按运营商套餐计算。").font(.caption2).foregroundStyle(.secondary).padding(.bottom, 6)
        }.background(Color(.systemBackground))
            .navigationTitle(isNew ? "新信息" : displayTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isNew { ToolbarItem(placement: .cancellationAction) { Button("完成") { focus = nil; dismiss() } } }
                else {
                    ToolbarItem(placement: .principal) { HStack(spacing: 8) { ContactAvatar(number: recipient, name: displayTitle, size: 30); VStack(alignment: .leading, spacing: 1) { Text(displayTitle).font(.headline).lineLimit(1); if displayTitle != recipient { Text(recipient).font(.caption2).foregroundStyle(.secondary).lineLimit(1) } } } }
                    ToolbarItem(placement: .topBarTrailing) { Menu { if !hiddenMessageIDs.isEmpty { Button("恢复本会话删除的信息", systemImage: "arrow.uturn.backward") { preferences.restoreMessages(gateway: g.fingerprint, messageIDs: hiddenMessageIDs) } }; Button("重命名会话", systemImage: "pencil") { showRename = true }; if threadID != nil { Button("移到最近删除", systemImage: "trash", role: .destructive) { confirmTrash = true } } } label: { Image(systemName: "ellipsis.circle") } }
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { focus = nil } }
            }
            .sheet(isPresented: $showRename) { RenameConversationView(address: recipient) }
            .confirmationDialog("移到最近删除？", isPresented: $confirmTrash, titleVisibility: .visible) { Button("移到最近删除", role: .destructive) { moveToTrash() }; Button("取消", role: .cancel) {} } message: { Text("仅在本 iPhone 隐藏，可恢复。小米原短信不受影响，已发起的发送不会撤回。") }
            .sheet(isPresented: $chooseContact) { ContactsPickerView { contact in recipient = contact.normalized } }
            .confirmationDialog("删除这条信息？", isPresented: Binding(get: { deletingMessage != nil }, set: { if !$0 { deletingMessage = nil } }), titleVisibility: .visible) {
                Button("删除信息", role: .destructive) { if let message = deletingMessage { preferences.hideMessage(gateway: g.fingerprint, messageID: message.id) }; deletingMessage = nil }
                Button("取消", role: .cancel) { deletingMessage = nil }
            } message: { Text("仅在本 iPhone 的 PocketCPE 隐藏，可从右上角菜单恢复。小米原短信不受影响。") }
            .overlay(alignment: .top) { if copiedCode { Label("验证码已复制", systemImage: "checkmark.circle.fill").font(.subheadline).padding(12).background(.regularMaterial, in: Capsule()).padding(.top, 8).allowsHitTesting(false) } }
            .task(id: copiedCode) { if copiedCode { do { try await Task.sleep(for: .seconds(2)) } catch { return }; copiedCode = false } }
            .task(id: phase) { guard phase == .active else { return }; await loadSIMs(); await loadMessages(); while !Task.isCancelled { do { try await Task.sleep(for: .seconds(4)) } catch { return }; if g.online { await checkActions(); await loadMessages() } } }
    }
    private func loadSIMs() async {
        do { try await g.refreshSMSPermissions(); let r = try await g.request("sms/sims") as? [String: Any] ?? [:]; sims = (r["items"] as? [[String: Any]] ?? []).compactMap { row in guard let id = row["id"] as? Int else { return nil }; return SMSSIM(id: id, slot: row["slot"] as? Int ?? 0, label: row["label"] as? String ?? "SIM") }; if let value = r["default_sms_sub_id"] as? Int, sims.contains(where: { $0.id == value }) { selectedSIM = value } else if sims.count == 1 { selectedSIM = sims[0].id } } catch { self.error = error.localizedDescription }
    }
    private func loadMessages(older: Bool = false) async {
        guard !g.simulation, let threadID else { return }
        do {
            let previous = g.permissions; try await g.refreshSMSPermissions(); if previous != g.permissions { messages = []; messageRevision = -1 }
            var path = "sms/messages?thread_id=" + threadID + "&revision=\(older ? -1 : messageRevision)"
            if older, !beforeID.isEmpty { path += "&before_id=" + beforeID }
            let r = try await g.request(path) as? [String: Any] ?? [:]
            if r["not_modified"] as? Bool != true {
                let values = (r["items"] as? [[String: Any]] ?? []).map(SMSRecord.init)
                if older { let existing = Set(messages.map(\.id)); messages += values.filter { !existing.contains($0.id) } } else { messages = values }
                messages.sort { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }; hasMore = r["has_more"] as? Bool ?? false; beforeID = r["before_id"] as? String ?? ""
            }
            messageRevision = (r["revision"] as? NSNumber)?.int64Value ?? messageRevision; error = ""
        } catch { messages = []; messageRevision = -1; self.error = error.localizedDescription }
    }
    private func submit() async {
        guard canSend else { return }; sending = true; defer { sending = false }
        var draft = MessageDraft(address: normalizedNumber(recipient), text: text.trimmingCharacters(in: .whitespacesAndNewlines)); draft.subID = selectedSIM
        g.draftMessages.append(draft); text = ""
        do { let r = try await g.submit(kind: "sms.send", number: draft.address, text: draft.text, subID: draft.subID, requestID: draft.id.uuidString); if let index = g.draftMessages.firstIndex(where: { $0.id == draft.id }) { g.draftMessages[index].applyBackend(r) } }
        catch { if let index = g.draftMessages.firstIndex(where: { $0.id == draft.id }) { g.draftMessages[index].state = .unknown; if case GatewayError.api(let code, _) = error, (400...499).contains(code) { g.draftMessages[index].state = .failed }; g.draftMessages[index].error = error.localizedDescription } }
    }
    private func checkActions() async {
        guard let values = try? await g.request("actions") as? [[String: Any]] else { return }
        for index in g.draftMessages.indices {
            guard let id = g.draftMessages[index].actionID, let row = values.first(where: { $0["id"] as? String == id }) else { continue }
            g.draftMessages[index].applyBackend(row)
        }
    }
}

struct RenameConversationView: View {
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var contacts: ContactDirectory
    @EnvironmentObject var preferences: ConversationPreferences
    @Environment(\.dismiss) private var dismiss
    let address: String
    @State private var name = ""
    @State private var error = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section { HStack { ContactAvatar(number: address, name: name.isEmpty ? contacts.displayName(for: address) : name, size: 52); VStack(alignment: .leading) { Text(contacts.displayName(for: address) ?? address).font(.headline); if contacts.displayName(for: address) != nil { Text(address).font(.caption).foregroundStyle(.secondary) } } }.privacySensitive() }
                Section("自定义会话名称") { TextField("留空使用通讯录姓名或号码", text: $name).focused($focused).onSubmit(save); Text("只修改本 iPhone 的 PocketCPE 显示，不修改系统通讯录。头像仍来自对应联系人。").font(.footnote).foregroundStyle(.secondary) }
                Section { Button("恢复通讯录姓名") { name = ""; save() } }
                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red) }
            }.navigationTitle("重命名会话").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) }; ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { focused = false } } }
                .onAppear { name = preferences.alias(gateway: g.fingerprint, address: address) ?? "" }
        }
    }
    private func save() { do { try preferences.rename(gateway: g.fingerprint, address: address, name: name); dismiss() } catch { self.error = error.localizedDescription } }
}

struct RecentlyDeletedConversationsView: View {
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var contacts: ContactDirectory
    @EnvironmentObject var preferences: ConversationPreferences
    @State private var restoreAll = false
    private var entries: [DeletedConversation] { preferences.recentlyDeleted(gateway: g.fingerprint) }
    var body: some View {
        List {
            Section { Text("这些会话仅在本 iPhone 隐藏，小米原短信一直保留。可随时恢复；有更新的短信到达时会重新显示会话。").font(.footnote).foregroundStyle(.secondary) }
            if entries.isEmpty { ContentUnavailableView("没有最近删除的会话", systemImage: "trash") }
            ForEach(entries) { entry in
                HStack(spacing: 12) {
                    ContactAvatar(number: entry.address, name: preferences.alias(gateway: g.fingerprint, address: entry.address))
                    VStack(alignment: .leading, spacing: 4) { Text(preferences.alias(gateway: g.fingerprint, address: entry.address) ?? contacts.displayName(for: entry.address) ?? entry.address).font(.headline); Text(entry.deletedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    Spacer(); Button("恢复") { preferences.restore(entry) }.buttonStyle(.borderless)
                }.padding(.vertical, 4).privacySensitive()
            }
        }.navigationTitle("最近删除").navigationBarTitleDisplayMode(.inline)
            .toolbar { if !entries.isEmpty { ToolbarItem(placement: .topBarTrailing) { Button("全部恢复") { restoreAll = true } } } }
            .confirmationDialog("恢复全部会话？", isPresented: $restoreAll, titleVisibility: .visible) { Button("全部恢复") { preferences.restoreAll(gateway: g.fingerprint) } }
    }
}

struct SMSListMenu: View {
    var body: some View {
        Menu {
            NavigationLink { RecentlyDeletedConversationsView() } label: { Label("最近删除", systemImage: "trash") }
            NavigationLink { SMSNotificationSettingsView() } label: { Label("短信通知", systemImage: "bell") }
        } label: { Label("信息菜单", systemImage: "ellipsis.circle") }
    }
}

struct MessageSendStatus: View {
    let draft: MessageDraft
    @State private var deadlineReached = false
    private var displayTime: Date { deadlineReached ? max(Date(), draft.created.addingTimeInterval(90)) : Date() }
    var body: some View {
        HStack {
            if draft.shouldShowProgress(at: displayTime) { ProgressView().controlSize(.mini) }
            Text(draft.statusText(at: displayTime)).font(.caption2).foregroundStyle(draft.state == .failed ? Color.red : Color.secondary)
        }.task(id: draft.state) {
            guard draft.state == .submitting || draft.state == .dispatching else { return }
            let remaining = max(0, min(90, draft.created.addingTimeInterval(90).timeIntervalSinceNow))
            if remaining > 0 { do { try await Task.sleep(for: .seconds(remaining)) } catch { return } }
            deadlineReached = true
        }
    }
}
