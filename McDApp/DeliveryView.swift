import SwiftUI

struct DeliveryAddress: Identifiable {
    let id: String
    let fullAddress: String
    let contactName: String
    let phone: String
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
                        ForEach(store.addresses) { addr in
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
