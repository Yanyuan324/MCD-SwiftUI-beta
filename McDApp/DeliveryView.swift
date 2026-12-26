import SwiftUI
import CoreLocation

struct DeliveryAddress: Identifiable {
    let id: String
    let fullAddress: String
    let contactName: String
    let phone: String
    var latitude: Double? = nil
    var longitude: Double? = nil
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
    var nearAddresses: [DeliveryAddress] {
        store.addresses.filter { (distanceMeters($0) ?? 0) <= 5000 }
    }
    var farAddresses: [DeliveryAddress] {
        store.addresses.filter { (distanceMeters($0) ?? 0) > 5000 }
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
