import SwiftUI
import McdPayKit

/// 全部徽章页：已点亮彩色、未点亮灰色，点任意徽章看详情。
struct BadgesView: View {
    @ObservedObject var wallet = McdNativeWalletBridge.shared
    @State private var loading = false
    @State private var selected: McdCloudBadge?
    @State private var filter: BadgeFilter = .all

    enum BadgeFilter: String, CaseIterable {
        case all = "全部"
        case unlocked = "已点亮"
        case locked = "未点亮"
    }

    private var badges: [McdCloudBadge] {
        let all = wallet.cloudBadges?.badges ?? []
        switch filter {
        case .all: return all
        case .unlocked: return all.filter(\.unlocked)
        case .locked: return all.filter { !$0.unlocked }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let summary = wallet.cloudBadges {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("已点亮 \(summary.activatedCount) / \(summary.totalCount)")
                                .font(.title3.bold())
                            Text("点徽章可以看详情")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if loading { ProgressView() }
                    }
                }
                Picker("筛选", selection: $filter) {
                    ForEach(BadgeFilter.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if badges.isEmpty && !loading {
                    Text(wallet.configured ? "还没有徽章数据，下拉刷新试试" : "先在设置 → 登录模式里登录官方账号")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 14)], spacing: 18) {
                        ForEach(badges) { badge in
                            Button { selected = badge } label: {
                                VStack(spacing: 6) {
                                    AsyncImage(url: URL(string: normalizeImageURL(badge.imageURL))) { img in
                                        img.resizable().scaledToFit()
                                    } placeholder: {
                                        Image(systemName: "rosette")
                                            .font(.largeTitle).foregroundStyle(.gray)
                                    }
                                    .frame(width: 64, height: 64)
                                    .grayscale(badge.unlocked ? 0 : 1)
                                    .opacity(badge.unlocked ? 1 : 0.45)
                                    Text(badge.name)
                                        .font(.caption)
                                        .foregroundStyle(badge.unlocked ? .primary : .secondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.center)
                                    Text(badge.unlocked ? "已点亮" : "未点亮")
                                        .font(.caption2)
                                        .foregroundStyle(badge.unlocked ? .orange : .secondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("我的徽章")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $selected) { badge in
            VStack(spacing: 14) {
                AsyncImage(url: URL(string: normalizeImageURL(badge.imageURL))) { img in
                    img.resizable().scaledToFit()
                } placeholder: {
                    Image(systemName: "rosette").font(.system(size: 64)).foregroundStyle(.gray)
                }
                .frame(width: 140, height: 140)
                .grayscale(badge.unlocked ? 0 : 1)
                .opacity(badge.unlocked ? 1 : 0.5)
                Text(badge.name).font(.title3.bold())
                Text(badge.unlocked ? "已点亮" : "未点亮")
                    .font(.subheadline.bold())
                    .foregroundStyle(badge.unlocked ? .orange : .secondary)
                if !badge.subtitle.isEmpty {
                    Text(badge.subtitle)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding(.top, 36)
            .padding(.horizontal, 24)
            .presentationDetents([.medium])
        }
    }

    private func load() async {
        guard LoginMode.enabled(LoginMode.badgesKey) else { return }
        loading = true
        defer { loading = false }
        await wallet.loadConfiguration()
        if wallet.configured { await wallet.loadCloudBadges() }
    }
}
