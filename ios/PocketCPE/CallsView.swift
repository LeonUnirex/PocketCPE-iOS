import SwiftUI

struct CallsView: View {
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var contacts: ContactDirectory
    @EnvironmentObject var phone: CellularPhoneModel
    @EnvironmentObject var voice: CallVoiceModel
    @State private var section = 0
    @State private var number = ""
    @State private var contactsPicker = false
    @State private var repeatingDelete: Task<Void, Never>?
    @State private var dialProposal: DialProposal?
    @FocusState private var keyboard: Bool
    private struct DialProposal { let number: String; let account: String; let label: String }
    private let digits: [(String, String)] = [("1", ""), ("2", "ABC"), ("3", "DEF"), ("4", "GHI"), ("5", "JKL"), ("6", "MNO"), ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"), ("*", ""), ("0", "+"), ("#", "")]
    private var canDial: Bool { phone.ready && !phone.submitting && phone.calls.isEmpty && phone.selectedAccount != nil && SystemDialEntry.number(number) != nil && normalizedNumber(number).count >= 5 }
    var body: some View {
        VStack(spacing: 0) {
            if let call = phone.calls.first(where: { $0.state != "disconnected" }) { callBanner(call) }
            Picker("电话页面", selection: $section) { Text("拨号键盘").tag(0); Text("通话记录").tag(1) }.pickerStyle(.segmented).padding(.horizontal, 24).padding(.top, 8)
            if section == 0 { dialer } else { recentCalls }
        }.background(Color(.systemBackground)).navigationTitle("电话").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("通讯录", systemImage: "person.crop.circle") { keyboard = false; contactsPicker = true }.labelStyle(.iconOnly) }
                ToolbarItem(placement: .topBarTrailing) { NavigationLink { VoiceSettingsView() } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("通话与音频设置") }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { keyboard = false } }
            }
            .sheet(isPresented: $contactsPicker) { ContactsPickerView { contact in number = contact.normalized; section = 0 } }
            .fullScreenCover(isPresented: $voice.showCallScreen) { NativeCallScreen() }
            .confirmationDialog("使用小米 SIM 拨号？", isPresented: Binding(get: { dialProposal != nil }, set: { if !$0 { dialProposal = nil } }), titleVisibility: .visible) {
                if let proposal = dialProposal { Button("拨打 " + proposal.number) { dialProposal = nil; Task { phone.lastDialActionID = nil; await phone.perform("call.dial", g: g, number: proposal.number, accountID: proposal.account); voice.armOutgoing(actionID: phone.lastDialActionID); if !phone.calls.isEmpty { voice.showCallScreen = true } } } }
                Button("取消", role: .cancel) { dialProposal = nil }
            } message: { Text("\(dialProposal?.label ?? "SIM") · 按运营商套餐计费。" + (voice.useIPhoneForNextCall ? "接通后尝试连接 iPhone 音频；请保持 App 前台。" : "声音在小米，可在接通后连接 iPhone 音频。")) }
            .task { await phone.refresh(g, history: true) }
            .onAppear { acceptSystemNumber() }
            .onChange(of: g.requestedDialNumber) { _, _ in acceptSystemNumber() }
            .onChange(of: section) { _, value in if value == 1 { Task { await phone.refresh(g, history: true) } } }
            .onDisappear { repeatingDelete?.cancel(); repeatingDelete = nil; keyboard = false }
    }
    private var dialer: some View {
        GeometryReader { geometry in
            let size: CGFloat = geometry.size.height < 560 ? 68 : 78
            VStack(spacing: geometry.size.height < 560 ? 12 : 18) {
                Spacer(minLength: 8)
                VStack(spacing: 6) {
                    TextField("电话号码", text: $number).font(.system(size: 36, weight: .regular)).multilineTextAlignment(.center).keyboardType(.phonePad).textContentType(.telephoneNumber).focused($keyboard).lineLimit(1).minimumScaleFactor(0.5).accessibilityIdentifier("dialNumber")
                    Text(contacts.displayName(for: number) ?? "小米蜂窝线路").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.horizontal, 25).frame(minHeight: 72)
                if !keyboard {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(size), spacing: 25), count: 3), spacing: 14) {
                    ForEach(digits, id: \.0) { digit, letters in
                        Button { keyboard = false; number.append(digit) } label: {
                            VStack(spacing: 0) { Text(digit).font(.system(size: 34, weight: .regular)); Text(letters.isEmpty ? " " : letters).font(.system(size: 9, weight: .semibold)).tracking(2) }.foregroundStyle(.primary).frame(width: size, height: size).background(Color(.tertiarySystemFill), in: Circle())
                        }.accessibilityLabel(digit).accessibilityIdentifier("dialKey" + digit)
                        .onLongPressGesture(minimumDuration: 0.6) { if digit == "0" { if number.last == "0" { number.removeLast() }; number.append("+") } }
                    }
                }
                HStack(spacing: 25) {
                    Color.clear.frame(width: size, height: size)
                    Button { prepareDial() } label: { Image(systemName: "phone.fill").font(.system(size: 30, weight: .medium)).foregroundStyle(.white).frame(width: size, height: size).background(canDial ? Color.green : Color(.systemGray3), in: Circle()) }.disabled(!canDial).accessibilityLabel("使用小米拨号").accessibilityIdentifier("dialCall")
                    Button { deleteDigit() } label: { Image(systemName: "delete.left.fill").font(.system(size: 23)).frame(width: size, height: size).foregroundStyle(.primary) }.disabled(number.isEmpty).opacity(number.isEmpty ? 0 : 1).accessibilityLabel("删除最后一位").accessibilityIdentifier("dialDelete")
                        .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 32, pressing: { pressed in if !pressed { repeatingDelete?.cancel(); repeatingDelete = nil } }) { repeatingDelete?.cancel(); repeatingDelete = Task { while !Task.isCancelled && !number.isEmpty { deleteDigit(); try? await Task.sleep(for: .milliseconds(85)) } } }
                        .contextMenu { Button("清空号码", role: .destructive) { number = "" } }
                }
                }
                accountPicker
                if !phone.notice.isEmpty { Text(phone.notice).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3).padding(.horizontal, 28) }
                Spacer(minLength: 8)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private var accountPicker: some View {
        Menu { ForEach(phone.accounts) { account in Button(account.label) { phone.selectedAccount = account.id } } } label: {
            Label(phone.accounts.first(where: { $0.id == phone.selectedAccount })?.label ?? "选择 SIM", systemImage: "simcard").font(.subheadline).foregroundStyle(.secondary)
        }.disabled(phone.accounts.isEmpty)
    }
    private var recentCalls: some View {
        List {
            if phone.recent.isEmpty { ContentUnavailableView("暂无通话记录", systemImage: "clock", description: Text("在小米授予通话记录权限后下拉刷新。")) }
            ForEach(phone.recent) { item in
                Button { number = item.number; section = 0 } label: {
                    HStack(spacing: 12) {
                        ContactAvatar(number: item.number, name: contacts.displayName(for: item.number), size: 42)
                        VStack(alignment: .leading, spacing: 5) { Text(contacts.displayName(for: item.number) ?? item.number).font(.headline).foregroundStyle(item.type == 3 ? Color.red : .primary); Label(item.label, systemImage: item.type == 2 ? "phone.arrow.up.right" : "phone.arrow.down.left").font(.caption).foregroundStyle(.secondary) }
                        Spacer(); if let date = item.date { Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary) }
                    }.padding(.vertical, 5)
                }.buttonStyle(.plain).privacySensitive()
            }
            if !phone.recent.isEmpty { Text("最近60条小米原厂通话记录。点选仅填入拨号盘。").font(.caption).foregroundStyle(.secondary) }
        }.listStyle(.plain).refreshable { await phone.refresh(g, history: true) }
    }
    private func callBanner(_ call: CellularCall) -> some View {
        Button { keyboard = false; voice.showCallScreen = true } label: {
            HStack(spacing: 12) { Image(systemName: "phone.fill").foregroundStyle(.green); VStack(alignment: .leading, spacing: 3) { Text(contacts.displayName(for: call.number) ?? call.number).font(.subheadline.weight(.semibold)); Text(call.label + (voice.connected ? " · iPhone 音频" : " · 声音在小米")).font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }.padding(14).background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain).padding(.horizontal, 20).padding(.top, 6).privacySensitive()
    }
    private func prepareDial() { keyboard = false; guard canDial, let value = SystemDialEntry.number(number), let account = phone.accounts.first(where: { $0.id == phone.selectedAccount }) else { return }; dialProposal = DialProposal(number: value, account: account.id, label: account.label) }
    private func deleteDigit() { keyboard = false; if !number.isEmpty { number.removeLast() } }
    private func acceptSystemNumber() { if !g.requestedDialNumber.isEmpty { number = g.requestedDialNumber; g.requestedDialNumber = ""; section = 0; keyboard = false } }
}
