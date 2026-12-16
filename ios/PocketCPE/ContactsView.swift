import SwiftUI
import Contacts
import ContactsUI
import Combine
import UIKit

struct PhoneContact: Identifiable, Hashable, Sendable {
    let id: String
    let contactID: String
    let name: String
    let label: String
    let number: String
    let thumbnailData: Data?
    var normalized: String { normalizedNumber(number) }
    init(id: String, name: String, label: String, number: String, contactID: String? = nil, thumbnailData: Data? = nil) {
        self.id = id; self.contactID = contactID ?? id; self.name = name; self.label = label; self.number = number
        self.thumbnailData = thumbnailData.flatMap { $0.count <= 262144 ? $0 : nil }
    }
}

@MainActor final class ContactDirectory: ObservableObject {
    @Published var entries: [PhoneContact] = []
    @Published var loading = false
    @Published var notice = "通讯录姓名和头像仅在此 iPhone 使用，不上传到小米。"
    private var index: [String: PhoneContact] = [:]
    private var images: [String: UIImage] = [:]
    private var changes: AnyCancellable?
    init() {
        changes = NotificationCenter.default.publisher(for: .CNContactStoreDidChange)
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification))
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor in await self?.reloadIfAuthorized() } }
        Task { await reloadIfAuthorized() }
    }
    private func rebuild() {
        index = [:]; images = [:]; var ambiguous = Set<String>()
        for entry in entries {
            let key = contactPhoneKey(entry.number)
            if ambiguous.contains(key) { continue }
            if let old = index[key], old.contactID != entry.contactID { index.removeValue(forKey: key); ambiguous.insert(key) }
            else { index[key] = entry }
        }
    }
    func add(_ contact: PhoneContact) {
        entries.removeAll { $0.id == contact.id }; entries.append(contact)
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }; rebuild()
    }
    func displayName(for number: String) -> String? { guard let name = index[contactPhoneKey(number)]?.name, !name.isEmpty else { return nil }; return name }
    func avatar(for number: String) -> UIImage? {
        guard let contact = index[contactPhoneKey(number)], let data = contact.thumbnailData else { return nil }
        if let cached = images[contact.contactID] { return cached }
        guard let image = UIImage(data: data) else { return nil }; images[contact.contactID] = image; return image
    }
    func clear() { entries = []; rebuild() }
    func reloadIfAuthorized() async {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized || status == .limited else { clear(); notice = "允许通讯录后，可显示真实姓名和头像；也可只选择单个联系人。"; return }
        await fetchAuthorized()
    }
    func importAuthorized() async {
        guard !loading else { return }
        do {
            guard try await CNContactStore().requestAccess(for: .contacts) else { clear(); notice = "未获得通讯录权限；可以使用系统选择器选择单个联系人。"; return }
            await fetchAuthorized()
        } catch { notice = "通讯录暂时无法读取。可以使用系统联系人选择器。" }
    }
    private func fetchAuthorized() async {
        guard !loading else { return }; loading = true; defer { loading = false }
        do {
            let values = try await Task.detached(priority: .userInitiated) { () -> [PhoneContact] in
                let store = CNContactStore()
                let request = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor, CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactThumbnailImageDataKey as CNKeyDescriptor])
                request.sortOrder = .userDefault
                var result: [PhoneContact] = []
                try store.enumerateContacts(with: request) { contact, _ in
                    let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
                    for phone in contact.phoneNumbers {
                        result.append(PhoneContact(id: contact.identifier + ":" + phone.identifier, name: name,
                            label: phone.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "电话", number: phone.value.stringValue,
                            contactID: contact.identifier, thumbnailData: contact.thumbnailImageData))
                    }
                }
                return result
            }.value
            let status = CNContactStore.authorizationStatus(for: .contacts)
            guard status == .authorized || status == .limited else { clear(); return }
            entries = values; rebuild()
            notice = status == .limited ? "只匹配你允许访问的联系人姓名和头像；仅本机使用。" : "姓名和头像已同步，仅本机使用；通讯录变更后自动更新。"
        } catch { clear(); notice = "通讯录暂时无法读取，请检查授权。" }
    }
}

struct ContactAvatar: View {
    @EnvironmentObject var directory: ContactDirectory
    let number: String
    var name: String? = nil
    var size: CGFloat = 44
    private var initials: String { let value = name ?? directory.displayName(for: number) ?? ""; return String(value.split(separator: " ").prefix(2).compactMap { $0.first }) }
    var body: some View {
        Group {
            if let image = directory.avatar(for: number) { Image(uiImage: image).resizable().scaledToFill() }
            else { ZStack { Circle().fill(Color.gray.gradient); if !initials.isEmpty { Text(initials).font(.system(size: size * 0.36, weight: .medium)).foregroundStyle(.white) } else { Image(systemName: "person.fill").font(.system(size: size * 0.45)).foregroundStyle(.white) } } }
        }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
}

struct SystemContactPicker: UIViewControllerRepresentable {
    let onSelect: (PhoneContact) -> Void
    let onCancel: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect, onCancel: onCancel) }
    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        picker.predicateForSelectionOfProperty = NSPredicate(value: true)
        return picker
    }
    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}
    final class Coordinator: NSObject, CNContactPickerDelegate {
        let onSelect: (PhoneContact) -> Void
        let onCancel: () -> Void
        init(onSelect: @escaping (PhoneContact) -> Void, onCancel: @escaping () -> Void) { self.onSelect = onSelect; self.onCancel = onCancel }
        func contactPickerDidCancel(_ picker: CNContactPickerViewController) { onCancel() }
        func contactPicker(_ picker: CNContactPickerViewController, didSelect property: CNContactProperty) {
            guard let phone = property.value as? CNPhoneNumber else { return }
            let contact = property.contact
            onSelect(PhoneContact(id: contact.identifier + ":" + (property.identifier ?? phone.stringValue), name: CNContactFormatter.string(from: contact, style: .fullName) ?? "未命名联系人",
                                  label: property.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "电话", number: phone.stringValue, contactID: contact.identifier, thumbnailData: contact.isKeyAvailable(CNContactThumbnailImageDataKey) ? contact.thumbnailImageData : nil))
        }
    }
}

struct ContactsPickerView: View {
    @EnvironmentObject var directory: ContactDirectory
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var systemPicker = false
    let onSelect: (PhoneContact) -> Void
    var filtered: [PhoneContact] {
        directory.entries.filter { query.isEmpty || $0.name.localizedStandardContains(query) || $0.number.localizedStandardContains(query) }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("从系统通讯录选择", systemImage: "person.crop.circle.badge.plus") { systemPicker = true }
                    Button(directory.loading ? "正在导入…" : "导入已授权的通讯录", systemImage: "person.2.crop.square.stack") { Task { await directory.importAuthorized() } }.disabled(directory.loading)
                }
                if filtered.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "选择联系人" : "没有匹配的联系人", systemImage: "person.crop.circle", description: Text(query.isEmpty ? "可选择单个联系人，或授权导入以便在此搜索。" : "试试姓名或电话号码。"))
                }
                ForEach(filtered) { contact in
                    Button { onSelect(contact); dismiss() } label: {
                        HStack { ContactAvatar(number: contact.number, name: contact.name, size: 38); VStack(alignment: .leading, spacing: 5) { Text(contact.name.isEmpty ? contact.number : contact.name).foregroundStyle(.primary); Text(contact.label + " · " + contact.number).font(.subheadline).foregroundStyle(.secondary) } }
                    }
                }
                Section { Text(directory.notice).font(.footnote).foregroundStyle(.secondary) }
            }
            .searchable(text: $query, prompt: "姓名或电话号码")
            .navigationTitle("通讯录")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
            .sheet(isPresented: $systemPicker) {
                SystemContactPicker { contact in directory.add(contact); systemPicker = false; onSelect(contact); dismiss() } onCancel: { systemPicker = false }
            }
        }
    }
}
