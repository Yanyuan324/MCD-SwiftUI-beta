import SwiftUI
import CoreLocation
import McdPayKit

struct DeliveryAddress: Identifiable, Codable {
    let id: String
    let fullAddress: String
    let contactName: String
    let phone: String
    var latitude: Double? = nil
    var longitude: Double? = nil
    var detailAddress: String? = nil

    // 菜单地址栏只显示详细地址：优先接口给的详细地址字段，
    // 没有就从完整地址里剥掉省/市/区/街道等前缀。
    var detailOnly: String {
        let candidate = (detailAddress?.isEmpty == false) ? detailAddress! : fullAddress
        let stripped = Self.stripRegionPrefix(candidate)
        return stripped.isEmpty ? candidate : stripped
    }

    private static func stripRegionPrefix(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 有空格/逗号分隔时，先丢掉以省/市/区/县/街道/镇/乡结尾的段
        let separators = CharacterSet(charactersIn: " ,，、")
        if s.rangeOfCharacter(from: separators) != nil {
            let parts = s.components(separatedBy: separators).filter { !$0.isEmpty }
            let kept = parts.drop(while: { part in
                ["省", "自治区", "市", "区", "县", "街道", "镇", "乡"].contains(where: { part.hasSuffix($0) })
                    && !part.contains("小区")
            })
            if !kept.isEmpty && kept.count < parts.count {
                s = kept.joined()
            }
        }
        // 无分隔时逐段剥前缀：段里出现数字/路/号/小区等说明已到详细地址，停
        let markers = ["自治区", "省", "市", "区", "县", "街道", "镇", "乡"]
        let detailHints = ["小区", "路", "大道", "巷", "号", "栋", "幢", "单元", "大厦", "广场", "花园", "苑", "村", "组"]
        while true {
            var best: (marker: String, end: String.Index)? = nil
            for marker in markers {
                if let range = s.range(of: marker) {
                    if best == nil || range.upperBound < best!.end {
                        best = (marker, range.upperBound)
                    }
                }
            }
            guard let hit = best else { break }
            let prefix = String(s[..<hit.end])
            if prefix.count < 2 || prefix.count > 12 { break }
            if prefix.contains(where: { $0.isNumber }) { break }
            if detailHints.contains(where: { prefix.contains($0) }) { break }
            let rest = String(s[hit.end...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.isEmpty { break }
            s = rest
        }
        return s
    }
}

struct DeliveryAddressView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var onSelected: () -> Void = {}
    @State private var loading = true
    @State private var showAdd = false
    @State private var city = ""
    @State private var contactName = ""
    @State private var gender = "先生"
    @State private var phone = ""
    @State private var address = ""
    @State private var addressDetail = ""
    @State private var saving = false
    @State private var showFar = false


    func distanceMeters(_ addr: DeliveryAddress) -> Double? {
        guard let lat = addr.latitude, let lng = addr.longitude, lat != 0, lng != 0 else { return nil }
        let target = CLLocation(latitude: lat, longitude: lng)
        if let s = store.selectedStore, let slat = s.latitude, let slng = s.longitude, slat != 0, slng != 0 {
            return CLLocation(latitude: slat, longitude: slng).distance(from: target)
        }
        guard let loc = store.currentLocation else { return nil }
        return loc.distance(from: target)
    }
    var candidateAddresses: [DeliveryAddress] {
        if let ids = store.matchedDeliveryAddressIDs, !ids.isEmpty {
            return store.addresses.filter { ids.contains($0.id) }
        }
        return store.addresses
    }
    var nearAddresses: [DeliveryAddress] {
        candidateAddresses.filter { (distanceMeters($0) ?? 0) <= 5000 }
    }
    var farAddresses: [DeliveryAddress] {
        candidateAddresses.filter { (distanceMeters($0) ?? 0) > 5000 }
    }
    @ViewBuilder
    func addressRow(_ addr: DeliveryAddress) -> some View {
        Button {
            Task {
                if await store.selectDeliveryAddress(addr) {
                    onSelected()
                    dismiss()
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(addr.fullAddress).foregroundStyle(.primary)
                let sub = [addr.contactName, addr.phone].filter { !$0.isEmpty }.joined(separator: " ")
                if !sub.isEmpty {
                    Text(sub).font(.caption).foregroundStyle(.secondary)
                }
                if let d = distanceMeters(addr) {
                    Text(d < 1000 ? "距餐厅约 \(Int(d)) 米" : String(format: "距餐厅约 %.1f 公里", d / 1000))
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    HStack { ProgressView(); Text("加载配送地址…") }
                } else if store.addresses.isEmpty {
                    Section {
                        Text("还没有配送地址，先新增一个").foregroundStyle(.secondary)
                    }
                } else {
                    Section("选配送地址") {
                        if nearAddresses.isEmpty {
                            Text("附近没有可配送地址，超出配送距离的地址在下面").foregroundStyle(.secondary)
                        }
                        ForEach(nearAddresses) { addr in
                            addressRow(addr)
                        }
                    }
                    if !farAddresses.isEmpty {
                        Section {
                            DisclosureGroup("超出配送距离（\(farAddresses.count)）", isExpanded: $showFar) {
                                ForEach(farAddresses) { addr in
                                    addressRow(addr)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button(showAdd ? "收起" : "新增配送地址") { showAdd.toggle() }
                }
                if showAdd {
                    Section("新增地址") {
                        TextField("城市，如：湛江市", text: $city)
                        TextField("联系人姓名", text: $contactName)
                        Picker("称呼", selection: $gender) {
                            Text("先生").tag("先生")
                            Text("女士").tag("女士")
                        }
                        TextField("手机号（11位）", text: $phone)
                            .keyboardType(.phonePad)
                        TextField("配送地址，如：人民大道南34号", text: $address)
                        TextField("门牌号，如：2单元508", text: $addressDetail)
                        Button(saving ? "保存中…" : "保存地址") {
                            saving = true
                            Task {
                                defer { saving = false }
                                if await store.createAddress(city: city, contactName: contactName,
                                                             gender: gender, phone: phone,
                                                             address: address, addressDetail: addressDetail) {
                                    showAdd = false
                                }
                            }
                        }
                        .disabled(saving || city.isEmpty || contactName.isEmpty || phone.count != 11 || address.isEmpty || addressDetail.isEmpty)
                    }
                }
            }
            .navigationTitle("麦乐送地址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("关闭") { dismiss() }
            }
            .task {
                await store.loadAddresses()
                loading = false
            }
        }
    }
}


struct AddressManageView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var wallet = McdNativeWalletBridge.shared
    @AppStorage(LoginMode.addressesKey) private var cloudAddressSwitch = false
    @State private var loading = true
    @State private var showForm = false
    @State private var editing: DeliveryAddress? = nil
    @State private var city = ""
    @State private var contactName = ""
    @State private var gender = "先生"
    @State private var phone = ""
    @State private var address = ""
    @State private var addressDetail = ""
    @State private var saving = false
    @State private var showHidden = false
    // 登录模式真修改/真删除
    @State private var editingCloud: McdCloudAddress? = nil
    @State private var cloudName = ""
    @State private var cloudGender = 1
    @State private var cloudDetail = ""
    @State private var cloudTags = ""
    @State private var cloudSaving = false
    @State private var deletingCloud: McdCloudAddress? = nil
    @State private var cloudError: String? = nil
    @State private var deleteError: String? = nil

    var hidden: [DeliveryAddress] {
        store.allAddresses.filter { store.hiddenAddressIDs.contains($0.id) }
    }

    /// 登录模式地址开关开且官方账号已登录时，地址管理走云端真修改/真删除；
    /// 否则保持 MCP 本地隐藏那套不变。
    var cloudMode: Bool { cloudAddressSwitch && wallet.configured }

    func maskedPhone(_ raw: String) -> String {
        guard raw.count >= 7 else { return raw }
        return raw.prefix(3) + "****" + raw.suffix(4)
    }

    func cloudRow(_ addr: McdCloudAddress) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(addr.displayText.isEmpty
                     ? [addr.cityName, addr.address, addr.detail].filter { !$0.isEmpty }.joined()
                     : addr.displayText)
                if addr.isDefault {
                    Text("默认")
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Design.brandYellow)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                }
            }
            let sub = [addr.name, maskedPhone(addr.phone),
                       addr.tags.isEmpty ? "" : addr.tags]
                .filter { !$0.isEmpty }.joined(separator: " ")
            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
        }
    }

    var body: some View {
        List {
            if cloudMode {
                Section {
                    Text("登录模式：这里显示官方账号的地址，修改和删除会直接同步到官方账号。新增地址仍走 MCP。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if loading {
                    HStack { ProgressView(); Text("加载地址…") }
                } else if wallet.cloudAddresses.isEmpty {
                    Section { Text("官方账号里还没有配送地址").foregroundStyle(.secondary) }
                } else {
                    Section("我的地址（官方账号）") {
                        ForEach(wallet.cloudAddresses) { addr in
                            cloudRow(addr)
                                .swipeActions {
                                    Button("删除", role: .destructive) {
                                        deletingCloud = addr
                                    }
                                    Button("修改") {
                                        editingCloud = addr
                                        cloudName = addr.name
                                        cloudGender = addr.gender == 2 ? 2 : 1
                                        cloudDetail = addr.detail
                                        cloudTags = addr.tags
                                        cloudError = nil
                                    }.tint(.orange)
                                }
                        }
                    }
                }
                if let target = editingCloud {
                    Section("修改地址") {
                        Text([target.cityName, target.address].filter { !$0.isEmpty }.joined())
                            .font(.caption).foregroundStyle(.secondary)
                        TextField("联系人姓名", text: $cloudName)
                        Picker("称呼", selection: $cloudGender) {
                            Text("先生").tag(1)
                            Text("女士").tag(2)
                        }
                        TextField("门牌号，如：2单元508", text: $cloudDetail)
                        TextField("标签，如：家/公司（可空）", text: $cloudTags)
                        HStack {
                            Text("手机号").foregroundStyle(.secondary)
                            Spacer()
                            Text(maskedPhone(target.phone)).foregroundStyle(.secondary)
                        }
                        Text("手机号不能在这里改，要改去官方 App。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let cloudError {
                            Text(cloudError).font(.caption).foregroundStyle(.red)
                        }
                        Button(cloudSaving ? "保存中…" : "保存修改") {
                            cloudSaving = true
                            Task {
                                defer { cloudSaving = false }
                                if let error = await wallet.updateCloudAddress(
                                    original: target, fullName: cloudName,
                                    gender: cloudGender, detail: cloudDetail,
                                    tags: cloudTags) {
                                    cloudError = error
                                } else {
                                    editingCloud = nil
                                    cloudError = nil
                                    await store.loadAddresses()
                                }
                            }
                        }
                        .disabled(cloudSaving || cloudName.isEmpty || cloudDetail.isEmpty)
                        Button("取消修改", role: .cancel) {
                            editingCloud = nil
                            cloudError = nil
                        }
                    }
                }
            } else {
                Section {
                    Text("隐藏只在本 App 生效，官方账号里还在；修改会新增一个新地址并隐藏旧地址，下单用新地址。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if loading {
                    HStack { ProgressView(); Text("加载地址…") }
                } else if store.addresses.isEmpty {
                    Section { Text("还没有配送地址").foregroundStyle(.secondary) }
                } else {
                    Section("我的地址") {
                        ForEach(store.addresses) { addr in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(addr.fullAddress)
                                let sub = [addr.contactName, addr.phone].filter { !$0.isEmpty }.joined(separator: " ")
                                if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                            }
                            .swipeActions {
                                Button("隐藏") { store.hideAddress(addr.id) }.tint(.gray)
                                Button("修改") {
                                    editing = addr
                                    contactName = addr.contactName
                                    phone = addr.phone
                                    address = addr.fullAddress
                                    showForm = true
                                }.tint(.orange)
                            }
                        }
                    }
                }
                if !hidden.isEmpty {
                    Section {
                        DisclosureGroup("已隐藏（\(hidden.count)）", isExpanded: $showHidden) {
                            Text("这些地址只在本 App 隐藏，官方账号里还在。")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(hidden) { addr in
                                HStack {
                                    Text(addr.fullAddress).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("恢复") { store.restoreAddress(addr.id) }
                                }
                            }
                        }
                    }
                }
            }
            Section {
                Button(showForm ? "收起" : "新增地址") {
                    editing = nil
                    showForm.toggle()
                }
            }
            if showForm {
                Section(editing == nil ? "新增地址" : "修改地址（保存为新地址）") {
                    TextField("城市，如：湛江市", text: $city)
                    TextField("联系人姓名", text: $contactName)
                    Picker("称呼", selection: $gender) {
                        Text("先生").tag("先生")
                        Text("女士").tag("女士")
                    }
                    TextField("手机号（11位）", text: $phone).keyboardType(.phonePad)
                    TextField("配送地址，如：人民大道南34号", text: $address)
                    TextField("门牌号，如：2单元508", text: $addressDetail)
                    Button(saving ? "保存中…" : "保存地址") {
                        saving = true
                        Task {
                            defer { saving = false }
                            if await store.createAddress(city: city, contactName: contactName,
                                                         gender: gender, phone: phone,
                                                         address: address, addressDetail: addressDetail) {
                                if let old = editing { store.hideAddress(old.id) }
                                editing = nil
                                showForm = false
                            }
                        }
                    }
                    .disabled(saving || city.isEmpty || contactName.isEmpty || phone.count != 11 || address.isEmpty || addressDetail.isEmpty)
                    if editing != nil {
                        Text("保存后会新增一个新地址并隐藏旧地址，下单用新地址；旧地址在官方账号里还在。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("地址管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") {
                Task {
                    if cloudMode { await wallet.loadCloudAddresses(force: true) }
                    await store.loadAddresses()
                }
            }
        }
        .confirmationDialog(
            "删除这个地址？",
            isPresented: Binding(
                get: { deletingCloud != nil },
                set: { if !$0 { deletingCloud = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                guard let target = deletingCloud else { return }
                deletingCloud = nil
                Task {
                    if let error = await wallet.deleteCloudAddress(id: target.id) {
                        deleteError = error
                    } else {
                        if editingCloud?.id == target.id { editingCloud = nil }
                        await store.loadAddresses()
                    }
                }
            }
            Button("取消", role: .cancel) { deletingCloud = nil }
        } message: {
            Text("会从官方账号里真的删掉这个地址，删了恢复不了。")
        }
        .alert("删除失败", isPresented: Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )) {
            Button("知道了", role: .cancel) { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
        .task {
            await wallet.loadConfiguration()
            if cloudMode { await wallet.loadCloudAddresses() }
            await store.loadAddresses()
            loading = false
        }
        .onChange(of: cloudAddressSwitch) { _, _ in
            Task {
                await wallet.loadConfiguration()
                if cloudMode { await wallet.loadCloudAddresses() }
                await store.loadAddresses()
            }
        }
    }
}
