import AVFoundation
import StoreKit
import SwiftUI
import UIKit

@main
struct PetMemorialApp: App {
    @UIApplicationDelegateAdaptor(PetMemorialAppDelegate.self) private var appDelegate

    init() {
        #if DEBUG
        let args=ProcessInfo.processInfo.arguments
        if args.contains("-disableAnalyticsSDK") {
            if args.contains("-testLegalAccepted") { UserDefaults.standard.set(LegalPolicy.version,forKey:LegalPolicy.key) }
            if args.contains("-testLegalUnreviewed") { UserDefaults.standard.removeObject(forKey:LegalPolicy.key) }
            if args.contains("-testAnalyticsUnreviewed") { UserDefaults.standard.removeObject(forKey:AppAnalytics.consentKey) }
            if args.contains("-testAnalyticsDeclined") { UserDefaults.standard.set(false,forKey:AppAnalytics.consentKey) }
        }
        #endif
    }
    var body: some Scene {
        WindowGroup { LegalGateView().preferredColorScheme(.light) }
    }
}

enum HomeScreenAction: String, CaseIterable {
    case garden, town, photos, letters

    private static let prefix = "cn.cjym.petmemorial.shortcut."

    init?(item: UIApplicationShortcutItem) {
        guard item.type.hasPrefix(Self.prefix) else { return nil }
        self.init(rawValue: String(item.type.dropFirst(Self.prefix.count)))
    }

    var shortcutItem: UIApplicationShortcutItem {
        let title: String
        let symbol: String
        switch self {
        case .garden:
            title = L("花园")
            symbol = "leaf"
        case .town:
            title = L("爪印小镇")
            symbol = "sparkles"
        case .photos:
            title = L("相册")
            symbol = "photo.on.rectangle.angled"
        case .letters:
            title = L("信箱")
            symbol = "envelope"
        }
        return UIApplicationShortcutItem(
            type: Self.prefix + rawValue,
            localizedTitle: title,
            localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: symbol)
        )
    }
}

final class PetMemorialAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        application.shortcutItems = HomeScreenAction.allCases.map(\.shortcutItem)
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = HomeScreenActionSceneDelegate.self
        return configuration
    }
}

final class HomeScreenActionSceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published private(set) var pendingAction: HomeScreenAction?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        pendingAction = options.shortcutItem.flatMap(HomeScreenAction.init(item:))
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let action = HomeScreenAction(item: shortcutItem) else {
            completionHandler(false)
            return
        }
        pendingAction = action
        completionHandler(true)
    }

    func consumeAction() -> HomeScreenAction? {
        defer { pendingAction = nil }
        return pendingAction
    }
}

enum Palette {
    static let cream = Color(red: 0.97, green: 0.96, blue: 0.93)
    static let ink = Color(red: 0.20, green: 0.27, blue: 0.23)
    static let green = Color(red: 0.30, green: 0.43, blue: 0.34)
    static let muted = Color(red: 0.49, green: 0.53, blue: 0.48)
}
struct PillButton: ButtonStyle {
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .semibold))
            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .foregroundStyle(filled ? .white : Palette.ink)
            .background(filled ? Palette.green : Color.white.opacity(0.8), in: RoundedRectangle(cornerRadius: 20))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
extension View {
    @ViewBuilder
    func bounceOnChange<Value: Equatable>(of value: Value) -> some View {
        if #available(iOS 17.0, *) {
            symbolEffect(.bounce, value: value)
        } else {
            self
        }
    }
}

struct RootView: View {
    @ObservedObject private var analytics = AppAnalytics.shared
    @EnvironmentObject private var store: GardenStore
    @EnvironmentObject private var homeScreenActions: HomeScreenActionSceneDelegate
    @State private var tab = MainTab.garden
    @State private var townPresented = false
    @State private var townShortcutRequest = 0
    @Environment(\.scenePhase) private var scenePhase
    private var usesTabletTabs: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private enum MainTab: Int, CaseIterable {
        case garden, photos, letters, settings

        var label: (title: String, icon: String) {
            switch self {
            case .garden: (L("花园"), "leaf")
            case .photos: (L("相册"), "photo.on.rectangle.angled")
            case .letters: (L("信箱"), "envelope")
            case .settings: (L("我的"), "person.crop.circle")
            }
        }
    }

    private var reminderIdentity:String { "\(store.state.accountId ?? "guest")|\(store.garden?.id ?? "")|\(store.garden?.name ?? "")|\(store.garden?.birthday?.timeIntervalSince1970 ?? 0)|\(store.garden?.memorialDate?.timeIntervalSince1970 ?? 0)" }
    var body: some View {
        TabView(selection: $tab) {
            tabContent(HomeView(immersive: $townPresented, townShortcutRequest: townShortcutRequest,
                                isVisible: tab == .garden), for: .garden)
            tabContent(PhotosView(), for: .photos)
            tabContent(LettersView(), for: .letters)
            tabContent(SettingsView(), for: .settings)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if usesTabletTabs { tabletTabBar }
        }
        .tint(Palette.green)
        .task {
            analytics.startIfConsented()
            analytics.record(.home)
        }
        .onChange(of: tab) { value in
            analytics.record([AppAnalytics.Event.home, .photos, .letters, .settings][value.rawValue])
        }
        .task(id:reminderIdentity) { await MemorialReminders.sync(store.garden,account:store.state.accountId) }
        .onAppear { openHomeScreenAction() }
        .onChange(of: homeScreenActions.pendingAction) { _ in openHomeScreenAction() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            openHomeScreenAction()
            Task { await MemorialReminders.sync(store.garden, account: store.state.accountId) }
        }
        .task { if store.state.cloudEnabled { await store.backup() } }
        .alert(L("温馨提示"), isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button(L("知道了"), role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .overlay(alignment: .top) {
            if let notice = store.notice {
                Text(notice).font(.subheadline).padding(14).background(.regularMaterial, in: Capsule()).padding(.horizontal).padding(.top, 8)
                    .allowsHitTesting(false)
                    .task(id: notice) { try? await Task.sleep(for: .seconds(2.5)); if store.notice == notice { store.notice = nil } }
            }
        }
    }

    private func tabContent<Content: View>(_ content: Content, for destination: MainTab) -> some View {
        content
            .toolbar(usesTabletTabs ? .hidden : .automatic, for: .tabBar)
            .tabItem { Label(destination.label.title, systemImage: destination.label.icon) }
            .tag(destination)
    }

    private var tabletTabBar: some View {
        HStack(spacing: 4) {
            ForEach(MainTab.allCases, id: \.self) { destination in
                Button { tab = destination } label: {
                    VStack(spacing: 4) {
                        Image(systemName: destination.label.icon)
                            .font(.system(size: 19, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(destination.label.title)
                            .font(.caption2.weight(.semibold))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .padding(.vertical, 3)
                    .foregroundStyle(tab == destination ? Palette.green : Palette.ink)
                    .background(tab == destination ? Palette.green.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 18))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == destination ? .isSelected : [])
            }
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 23))
        .overlay {
            RoundedRectangle(cornerRadius: 23).strokeBorder(Palette.ink.opacity(0.1), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: 1136)
        .padding(.horizontal, 22)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabletBottomTabs")
    }

    private func openHomeScreenAction() {
        guard scenePhase == .active, let action = homeScreenActions.consumeAction() else { return }
        if action != .town { townPresented = false }
        switch action {
        case .garden:
            tab = .garden
        case .town:
            tab = .garden
            if !townPresented { townShortcutRequest += 1 }
        case .photos:
            tab = .photos
        case .letters:
            tab = .letters
        }
    }
}
struct HomeView: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var immersive: Bool
    let townShortcutRequest: Int
    let isVisible: Bool

    @EnvironmentObject private var store: GardenStore
    @State private var edit = false
    @State private var handledTownShortcut = 0
    @StateObject private var previewState = GardenPreviewState()
    @State private var dates = false
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let roomy = UIDevice.current.userInterfaceIdiom == .pad && geometry.size.width >= 760
                let wide = geometry.size.width >= 760 && geometry.size.width > geometry.size.height
                    && !textSize.isAccessibilitySize
                let cardHeight = wide ? min(max(geometry.size.height - 125, 360), 540)
                    : roomy ? min(geometry.size.height * 0.52, 650)
                    : min(geometry.size.width * 1.12, 470)
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("PAWS & MEMORIES").font(.system(size: 10, weight: .semibold, design: .rounded)).tracking(3).foregroundStyle(Palette.muted)
                                Text(store.garden.map { L("{0}的花园", $0.name) } ?? L("让想念，有处安放"))
                                    .font(.system(size: 29, weight: .medium, design: .serif)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                            }
                            Spacer()
                            Button { edit = true } label: { Image(systemName: store.garden == nil ? "plus" : "slider.horizontal.3").font(.title3).frame(width: 44, height: 44).background(.white, in: Circle()) }.accessibilityLabel(L("编辑纪念资料"))
                        }
                        let layout = wide
                            ? AnyLayout(HStackLayout(alignment: .top, spacing: 26))
                            : AnyLayout(VStackLayout(alignment: .leading, spacing: 22))
                        layout {
                            gardenCard(height: cardHeight)
                                .frame(maxWidth: wide || roomy ? .infinity : 620)
                                .layoutPriority(1)
                            VStack(alignment: .leading, spacing: 22) { gardenDetails }
                                .frame(width: wide ? min(400, geometry.size.width * 0.38) : nil)
                        }
                    }.padding(22).padding(.bottom, 12)
                        .frame(maxWidth: wide || roomy ? 1180 : 664)
                        .frame(maxWidth: .infinity)
                }.background(Palette.cream)
            }.toolbar(.hidden, for: .navigationBar)
                .sheet(isPresented: $edit) { GardenEditor(garden: store.garden) }
                .fullScreenCover(isPresented: $immersive) { ImmersiveGarden() }
                .sheet(isPresented:$dates) { MemorialDatesView() }
        }
        .task(id: townShortcutRequest) {
            guard handledTownShortcut != townShortcutRequest else { return }
            handledTownShortcut = townShortcutRequest
            enterTown()
        }
    }
    private func gardenCard(height: CGFloat) -> some View {
        let identity = GardenPreviewState.Identity(accountID: store.state.accountId, gardenID: store.garden?.id)
        return ZStack(alignment: .bottomLeading) {
            GardenSceneView(previewState: previewState, previewIdentity: identity,
                            isVisible: isVisible && !immersive && !edit && !dates,
                            garden: store.garden, onTap: interact)
                .id(identity)
                .frame(height: height)
                .clipped()
            VStack(alignment: .leading, spacing: 6) {
                Text(store.garden == nil ? L("一方小天地，一份长久的陪伴") : L("风会记得，你来过这里。"))
                    .font(.system(size: 17, weight: .medium, design: .serif))
                Text(L("拖动看看四周 · 走进小镇探索更多"))
                    .font(.caption).foregroundStyle(Palette.muted)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(.ultraThinMaterial)
        }.clipShape(RoundedRectangle(cornerRadius: 30))
    }

    @ViewBuilder private var gardenDetails: some View {
        if let garden = store.garden {
            HStack(spacing: 0) {
                stat("\(garden.daysTogetherInMemory)", L("想念的日子"))
                Divider().frame(height: 30)
                stat("\(garden.photos.count)", L("珍藏照片"))
                Divider().frame(height: 30)
                stat("\(garden.letters.count)", L("写给你的信"))
            }.padding(.vertical, 10)
            Button { enterTown() } label: { Label(L("走进爪印小镇，陪你一会儿"), systemImage: "sparkles") }.buttonStyle(PillButton()).accessibilityIdentifier("enterTown")
            Button { dates = true } label: {
                HStack(spacing: 14) {
                    Image(systemName: "calendar.badge.clock").font(.title2).fixedSize()
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L("值得记住的日子")).font(.headline)
                        Text(L("生日、纪念日，让想念如约而至"))
                            .font(.caption)
                            .foregroundStyle(Palette.muted)
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward").font(.caption).fixedSize()
                }
                .foregroundStyle(Palette.green)
                .padding(20)
                .background(.white, in: RoundedRectangle(cornerRadius: 22))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !garden.story.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label(L("我们的故事"), systemImage: "heart").font(.subheadline.weight(.semibold))
                    Text(garden.story).font(.subheadline).lineSpacing(5).foregroundStyle(Palette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20).background(.white, in: RoundedRectangle(cornerRadius: 22))
            }
            HStack(spacing: 12) {
                Button { store.offerFlower() } label: { Label(L("献一束花"), systemImage: "camera.macro") }.buttonStyle(PillButton(filled: false))
                Button { store.lightCandle() } label: { Label(L("点一盏灯"), systemImage: "flame") }.buttonStyle(PillButton(filled: false))
            }
        } else {
            Text(L("把照片、故事和没说完的话，\n放进只属于你们的纪念花园。"))
                .font(.subheadline).lineSpacing(6).foregroundStyle(Palette.muted)
            Button { edit = true } label: { Label(L("创建我的纪念花园"), systemImage: "plus") }.buttonStyle(PillButton())
            Button { enterTown() } label: { Label(L("先逛逛纪念园"),systemImage:"leaf") }.buttonStyle(PillButton(filled:false)).accessibilityIdentifier("enterTown")
            Text(L("默认私密 · 本机保存 · 云备份由你选择")).font(.caption).foregroundStyle(Palette.muted).frame(maxWidth: .infinity)
        }
    }

    private func enterTown() {
        immersive = true
    }
    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 5) { Text(value).font(.system(size: 25, weight: .medium, design: .serif)); Text(label).font(.caption).foregroundStyle(Palette.muted).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85) }.frame(maxWidth: .infinity)
    }
    private func interact(_ target: String) { store.notice = target == "pet" ? L("轻轻摸摸你，就像从前一样。") : L("照片里的你，一直都在。") }
}
struct GardenEditor: View {
    @EnvironmentObject private var store: GardenStore
    @Environment(\.dismiss) private var dismiss
    let original: MemorialGarden?
    @State private var name: String
    @State private var species: String
    @State private var story: String
    @State private var hasBirthday: Bool
    @State private var birthday: Date
    @State private var hasMemorial: Bool
    @State private var memorialDate: Date
    init(garden: MemorialGarden?) {
        original = garden
        _name = State(initialValue: garden?.name ?? "")
        _species = State(initialValue: garden?.species ?? "cat")
        _story = State(initialValue: garden?.story ?? "")
        _hasBirthday = State(initialValue: garden?.birthday != nil)
        _birthday = State(initialValue: garden?.birthday ?? Date())
        _hasMemorial = State(initialValue: garden?.memorialDate != nil)
        _memorialDate = State(initialValue: garden?.memorialDate ?? Date())
    }
    var body: some View {
        NavigationStack {
            Form {
                Section(L("记住你的名字")) {
                    TextField(L("宠物名字（最多 30 字）"), text: $name).onChange(of: name) { value in name = String(value.prefix(30)) }
                    Picker(L("伙伴"), selection: $species) { Text(L("猫咪")).tag("cat"); Text(L("狗狗")).tag("dog") }.pickerStyle(.segmented)
                }
                Section(L("值得记住的日子")) {
                    Toggle(L("记录生日"), isOn: $hasBirthday)
                    if hasBirthday { DatePicker(L("生日"), selection: $birthday, in: ...Date(), displayedComponents: .date) }
                    Picker(L("告别日期"), selection: $hasMemorial) {
                        Text(L("至今")).tag(false)
                        Text(L("指定日期")).tag(true)
                    }
                    .pickerStyle(.menu)
                    if hasMemorial {
                        DatePicker(L("告别日期"), selection: $memorialDate, in: ...Date(), displayedComponents: .date)
                    }
                }
                Section { TextEditor(text: $story).frame(minHeight: 120).onChange(of: story) { value in story = String(value.prefix(500)) } } header: { Text(L("我们的故事")) } footer: { Text(L("{0}/500 · 可以写下它的小习惯、喜欢的食物，或最想记住的瞬间。", story.count)) }
                Section { Text(L("资料和照片默认仅保存在本机。开启云备份前，会再次征求你的同意。此处的小动物是纪念形象，不是由照片重建的真实宠物。")) .font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle(original == nil ? L("创建纪念花园") : L("纪念资料")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(L("保存")) { save() }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                }
        }.tint(Palette.green)
    }
    private func save() {
        if hasBirthday && hasMemorial && Calendar.current.compare(birthday, to: memorialDate, toGranularity: .day) == .orderedDescending {
            store.error = L("生日不能晚于告别日期。")
            return
        }
        var garden = original ?? MemorialGarden(name: "", species: species, story: "")
        garden.name = name.trimmingCharacters(in: .whitespacesAndNewlines); garden.species = species; garden.story = story
        garden.birthday = hasBirthday ? birthday : nil; garden.memorialDate = hasMemorial ? memorialDate : nil
        store.setGarden(garden); dismiss()
    }
}
enum PlazaReviewPolicy {
    private static let requiredVisitDays = 3
    private static let cooldownSeconds: TimeInterval = 90 * 24 * 60 * 60
    private static let lastRequestKey = "plazaReview.lastRequestDate"

    static func recordVisit(gardenID: String, now: Date = .now, calendar: Calendar = .current,
                            defaults: UserDefaults = .standard) -> Bool {
        let lastVisitKey = "plazaReview.lastVisitDay.\(gardenID)"
        let visitCountKey = "plazaReview.visitDays.\(gardenID)"
        let day = calendar.startOfDay(for: now)
        if let previous = defaults.object(forKey: lastVisitKey) as? Date,
           calendar.isDate(previous, inSameDayAs: now) || previous >= day { return false }
        defaults.set(day, forKey: lastVisitKey)

        let count = min(requiredVisitDays, max(0, defaults.integer(forKey: visitCountKey)) + 1)
        defaults.set(count, forKey: visitCountKey)
        guard count == requiredVisitDays else { return false }
        if let last = defaults.object(forKey: lastRequestKey) as? Date,
           now.timeIntervalSince(last) < cooldownSeconds { return false }
        defaults.set(now, forKey: lastRequestKey)
        return true
    }
}

struct ImmersiveGarden: View {
    @AppStorage("parkAvatarStyle") private var avatarStyle: ParkAvatarStyle = .christmas
    @AppStorage("plazaSoundSelection") private var plazaSoundID = PlazaSound.defaultSound.rawValue
    @EnvironmentObject private var store: GardenStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.requestReview) private var requestReview
    @StateObject private var controls = ParkControls()
    @StateObject private var park = ParkStore()
    @StateObject private var plazaAudio = PlazaAudioPlayer()
    @State private var showMap = false
    @State private var switching = false
    @State private var boardAvatars: [Data] = []
    @State private var boardRefresh = 0
    @Environment(\.dynamicTypeSize) private var textSize

    private var plazaReviewGardenID: String? {
        guard !controls.forest, !controls.forestRequested, !switching, scenePhase == .active,
              !showMap, controls.selected == nil, controls.venue == nil, controls.forestDetail == nil,
              !controls.autoWalk, !controls.resting, !controls.petSitting, controls.petMessage == nil,
              park.loaded, !park.busy, park.error == nil, !plazaAudio.showFailure else { return nil }
        return store.garden?.id
    }
    private var plazaSound: PlazaSound? {
        guard !plazaSoundID.isEmpty else { return nil }
        return PlazaSound(rawValue: plazaSoundID) ?? .defaultSound
    }
    private var isPlazaAudible: Bool {
        scenePhase == .active && !controls.forest && !controls.forestRequested && !switching
    }
    var body: some View {
        GeometryReader { viewport in
            let wide = viewport.size.width >= 680 && !textSize.isAccessibilitySize
            parkViewport(size: viewport.size, wide: wide)
                .onChange(of: viewport.size) { _ in controls.movement = .zero }
        }
    }

    private func parkViewport(size: CGSize, wide: Bool) -> some View {
        ZStack {
            if switching {
                Palette.cream.ignoresSafeArea()
                VStack(spacing:16) { ProgressView(); Text(controls.forestRequested ? L("沿着小径，走进回忆森林…") : L("正在返回爪印小镇…")).foregroundStyle(Palette.muted) }
            } else {
                MemorialParkScene(controls: controls, garden: store.garden, plots: park.plots, boardAvatars: boardAvatars, viewportSize: size)
                    .id(controls.forest).ignoresSafeArea()
            }
            VStack(spacing: 12) {
                HStack {
                    Button { if controls.forest { controls.forestRequested=false } else { dismiss() } } label: { Image(systemName: "chevron.down").frame(width:44,height:44).background(.regularMaterial,in:Circle()) }.accessibilityLabel(controls.forest ? L("返回广场") : L("返回"))
                    if !controls.forest {
                        Menu {
                            Picker(L("广场环境音"), selection: $plazaSoundID) {
                                Text(L("关闭声音")).tag("")
                                ForEach(PlazaSound.allCases) { sound in
                                    Text(sound.title).tag(sound.rawValue)
                                }
                            }
                        } label: {
                            Image(systemName: plazaSound == nil ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .frame(width: 44, height: 44)
                                .background(.regularMaterial, in: Circle())
                        }
                        .accessibilityLabel(L("广场环境音"))
                        .accessibilityValue(plazaSound?.title ?? L("关闭声音"))
                    }
                    Spacer()
                    Menu {
                        Picker(L("人物形象"), selection: $avatarStyle) {
                            ForEach(ParkAvatarStyle.allCases, id: \.self) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        if !controls.forest { Button(L("进入回忆森林")) { controls.forestRequested=true } }
                        Button(L("刷新碑位")) { Task { await park.refresh() } }
                        Button(L("晴日")) { store.update { $0.theme="sage" } }
                        Button(L("黄昏")) { store.update { $0.theme="sunset" } }
                        Button(L("月夜")) { store.update { $0.theme="moon" } }
                    } label: { VStack(spacing:4) {
                        Text(controls.forest ? L("回忆森林") : L("爪印小镇")).font(.headline).lineLimit(1).minimumScaleFactor(0.65)
                        Text(controls.forest ? L("金秋林间 · 私密回忆") : park.loaded ? L("48 个碑位 · 已认领 {0}", park.plots.count) : L("共享园区未连接")).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
                    }.padding(.horizontal,12).padding(.vertical,10).background(.regularMaterial,in:Capsule()) }
                    Spacer()
                    Button { controls.movement = .zero; showMap = true; AppAnalytics.shared.record(.map) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: "map.fill").font(.system(size: 21, weight: .medium))
                            Text(L("地图")).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(Palette.green)
                        .frame(width: 56, height: 58)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 19))
                        .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.65), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(controls.forest ? L("森林导览") : L("纪念碑地图"))
                    .accessibilityHint(L("打开地图，选择区域或快速前往目的地"))
                }
                Text(controls.forest ? (controls.resting ? L("坐一会儿，让想念慢慢停下来") : L("点击纪念树、相框或长椅 · 木桥可以通行")) : controls.petMessage ?? L("摇杆行走 · 点击建筑进入 · 地图快捷传送")).font(.caption2).padding(9).background(.regularMaterial,in:Capsule())
                Spacer()
                if controls.forest, let near=controls.forestNearby {
                    Button { controls.forestAction=near } label: {
                        Label(forestActionTitle(near),systemImage:near == "bench" ? "chair" : near == "exit" ? "arrow.uturn.backward" : "leaf")
                            .font(.headline).padding(16).background(.regularMaterial,in:Capsule())
                    }
                }
                if !controls.forest, let place=controls.nearbyPlace {
                    Button { openPlace(place) } label: {
                        Label(L("进入{0}", place.title),systemImage:place.icon).font(.headline).padding(16).background(.regularMaterial,in:Capsule())
                    }
                }
                if !wide { companionActions }
                HStack(alignment:.bottom) {
                    ParkJoystick(controls: controls, diameter: size.height < 460 ? 88 : 116, viewportSize: size)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 12) {
                        if wide { companionActions }
                        if !controls.forest { VStack(spacing:12) {
                        Button {
                            controls.movement = .zero
                            let index = park.mine?.index ?? 0
                            controls.destination = ParkLayout.arrival(index)
                        } label: { Label(park.mine?.index == nil ? L("前往碑区") : L("我的纪念碑"),systemImage:"location.fill").padding(14).background(.regularMaterial,in:Capsule()) }
                        if let near = controls.nearest {
                            Button { controls.movement = .zero; controls.selected = near } label: { Text(L("查看 {0} 号碑", near+1)).padding(14).background(Palette.green,in:Capsule()).foregroundStyle(.white) }
                        }
                        }.font(.subheadline.weight(.medium)) }
                    }
                }
            }.padding(size.height < 460 ? 12 : 20).opacity(switching ? 0 : 1).allowsHitTesting(!switching)
        }.foregroundStyle(Palette.ink)
            .sheet(isPresented:$showMap) {
                if controls.forest {
                    ForestMapView { target in
                        controls.autoWalk=false;controls.movement = .zero
                        switch target {
                        case "tree": controls.destination=[0,0,-8.5]
                        case "bench": controls.destination=[7.3,0,0]
                        case "photos": controls.destination=[-7,0,-3.5]
                        default: controls.forestRequested=false
                        }
                    }
                } else {
                    TownMapView(park:park, position:controls.mapPosition, onForest: { controls.forestRequested=true }, onPlace: { place in
                        controls.destination=place.arrival; controls.autoWalk=false
                    }, onMonument: { index in controls.destination=ParkLayout.arrival(index) })
                }

            }
            .sheet(isPresented:Binding(get:{ controls.selected != nil },set:{ if !$0 { controls.selected = nil } })) {
                if let index = controls.selected { MonumentDetail(index:index).environmentObject(park) }
            }
            .sheet(item:$controls.venue) { place in
                if place == .board { LetterBoardView() }
                else { TownVenueView(place:place, controls:controls) }
            }
            .sheet(isPresented:Binding(get:{controls.forestDetail != nil},set:{if !$0 {controls.forestDetail=nil}})) {
                ForestMemoryView(target:controls.forestDetail ?? "tree")
            }
            .onChange(of:controls.forestDetail) { _ in syncActivity() }
            .onChange(of:controls.forestRequested) { _ in
                showMap=false; controls.venue=nil;controls.selected=nil;controls.forestDetail=nil
                controls.active=false;controls.movement = .zero;controls.autoWalk=false
                switching=true
            }
            .task(id:switching) {
                guard switching else { return }
                // Remove the old representable before allocating the next world's renderer.
                do { try await Task.sleep(for:.milliseconds(180)) } catch { return }
                controls.forest=controls.forestRequested;controls.resting=false;controls.petSitting=false
                controls.destination=nil;controls.nearest=nil;controls.nearbyPlace=nil;controls.forestNearby=nil
                controls.petMessage=nil;controls.forestAction=nil
                switching=false;syncActivity()
            }
            .onChange(of:controls.venue) { [previous = controls.venue] next in
                syncActivity()
                if next == nil && (previous == .board || previous == .plaza) { boardRefresh += 1 }
            }
            .onChange(of:scenePhase) { _ in syncActivity(); boardRefresh += 1 }
            .onChange(of:controls.selected) { _ in syncActivity() }
            .onAppear { AppAnalytics.shared.record(.town) }
            .onChange(of:controls.forest) { forest in
                AppAnalytics.shared.record(forest ? .forest : .town)
                boardRefresh += 1
            }
            .onChange(of:showMap) { _ in syncActivity() }
            .onDisappear { controls.active = false; controls.movement = .zero; plazaAudio.stop() }
            .task(id: plazaReviewGardenID) {
                guard let gardenID = plazaReviewGardenID else { return }
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                guard !Task.isCancelled, plazaReviewGardenID == gardenID,
                      controls.movement == .zero, controls.destination == nil else { return }
                if PlazaReviewPolicy.recordVisit(gardenID: gardenID) { requestReview() }
            }
            .task(id: "\(plazaSoundID):\(isPlazaAudible)") {
                plazaAudio.update(sound: plazaSound, shouldPlay: isPlazaAudible)
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
                plazaAudio.handleInterruption($0, sound: plazaSound, shouldPlay: isPlazaAudible)
            }
            .task { await park.refresh() }
            .task(id: boardRefresh) {
                guard !controls.forest, scenePhase == .active else { return }
                while !Task.isCancelled {
                    let avatars = (try? await LetterBoardClient.plazaAvatars()) ?? []
                    guard !Task.isCancelled else { return }
                    if avatars != boardAvatars { boardAvatars = avatars }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
            .alert(L("共享园区"),isPresented:Binding(get:{ park.error != nil },set:{ if !$0 { park.error=nil } })) { Button(L("重试")) { Task { await park.refresh() } }; Button(L("稍后"),role:.cancel) {} } message: { Text(park.error ?? "") }
            .alert(L("广场环境音"), isPresented: $plazaAudio.showFailure) {
                Button(L("知道了"), role: .cancel) {}
            } message: { Text(L("声音暂时无法播放，请稍后重试。")) }
    }
    @ViewBuilder private var companionActions: some View {
        if store.garden != nil {
            HStack(spacing:16) {
                Button { controls.petRequest += 1; controls.autoWalk=false;controls.movement = .zero } label: { Label(L("摸摸它"),systemImage:"hand.draw") }
                Divider().frame(height:24)
                Button { if controls.forest { controls.destination=[7.3,0,0];controls.autoWalk=false } else { controls.petSitting.toggle() } } label: { Label(controls.forest ? L("去湖边") : controls.petSitting ? L("跟我走"):L("坐一会儿"),systemImage:controls.petSitting ? "pawprint":"moon") }
                Divider().frame(height:24)
                Button { if controls.forest && !controls.autoWalk { controls.destination=ForestLayout.entry }; controls.autoWalk.toggle();controls.petSitting=false;controls.resting=false } label: { Label(controls.autoWalk ? L("停一停"):L("一起散步"),systemImage:controls.autoWalk ? "pause.fill":"leaf") }
            }.font(.system(size:13,weight:.medium)).lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center).padding(12).background(.regularMaterial,in:Capsule())
        }
    }

    private func syncActivity() {
        controls.active = scenePhase == .active && controls.selected == nil && controls.venue == nil && controls.forestDetail == nil && !showMap && !switching
        controls.movement = .zero
        if !controls.active { controls.autoWalk=false }
    }
    private func forestActionTitle(_ target:String) -> String {
        if target == "bench" { return controls.resting ? L("起身继续走走") : L("在湖边坐一会儿") }
        if target == "exit" { return L("返回广场") }
        return target == "tree" ? L("看看纪念树") : L("打开回忆相框")
    }
    private func openPlace(_ place:TownPlace) {
        controls.movement = .zero;controls.autoWalk=false;controls.venue=place
    }
}

struct MonumentDetail: View {
    @EnvironmentObject private var store: GardenStore
    @EnvironmentObject private var park: ParkStore
    @Environment(\.dismiss) private var dismiss
    let index: Int
    @State private var confirmClaim = false
    @State private var confirmRelease = false
    private var monument: PublicMonument? { park.plots.first { $0.index == index } }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:20) {
                    Image(systemName:"pawprint.fill").font(.system(size:42)).foregroundStyle(Palette.green).padding(25).background(.white,in:Circle())
                    Text(monument?.name ?? L("{0} 号空碑位", index+1)).font(.title2.bold())
                    if let monument {
                        if let photo = monument.memoryPhoto { PhotoImage(photo:photo).frame(height:220) }
                        Text(monument.story).frame(maxWidth:.infinity,alignment:.leading)
                        MonumentCommunityView(monument:monument) { Task { await park.refresh() } }
                        if monument.isMine {
                            Text(monument.photoReview?.message ?? L("我的纪念碑")).font(.caption).foregroundStyle(.secondary)
                            Button(L("更新公开资料")) { confirmClaim=true }.disabled(store.garden == nil)
                            Button(L("释放这个碑位"),role:.destructive) { confirmRelease=true }
                        } else { Text(L("一位被爱着的伙伴")).foregroundStyle(.secondary) }
                    } else {
                        Text(L("为你的伙伴认领一个位置，每人限一座纪念碑。")).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        Button(L("认领这个纪念碑")) { confirmClaim=true }.buttonStyle(PillButton()).disabled(store.garden == nil || !park.loaded)
                    }
                    if park.busy { ProgressView() }
                    if let error=park.error { Text(error).foregroundStyle(.red); Button(L("刷新园区")) { Task { await park.refresh() } } }
                    Text(L("共享园区展示主动发布的昵称和介绍，照片通过审核后才会展示。")).font(.footnote).foregroundStyle(.secondary)
                }.padding(24).disabled(park.busy)
            }.background(Palette.cream).navigationTitle(L("{0} 号纪念碑", index+1)).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button(L("关闭")) { dismiss() }.disabled(park.busy).accessibilityIdentifier("monumentClose") } }
                .confirmationDialog(L("公开宠物昵称和纪念介绍，并提交首图审核。图片审核通过后才会公开。若已有碑位，将迁至此处。"),isPresented:$confirmClaim,titleVisibility:.visible) {
                    Button(L("确认公开并认领")) {
                        guard let garden=store.garden else { return }
                        // Remember possible ownership even if the network loses the success response.
                        store.update { $0.plotIndex = index }
                        Task { if await park.claim(index,garden:garden) { dismiss() } }
                    }
                }
                .confirmationDialog(L("释放后别人可以认领。你的私密照片、信件仍保留。"),isPresented:$confirmRelease,titleVisibility:.visible) {
                    Button(L("确认释放"),role:.destructive) { Task { if await park.release() { store.update { $0.plotIndex=nil }; dismiss() } } }
                }
        }.interactiveDismissDisabled(park.busy)
    }
}

struct TownMapView: View {
    @ObservedObject var park:ParkStore
    var position:SIMD3<Float> = TownPlace.plaza.arrival
    let onForest:()->Void
    let onPlace:(TownPlace)->Void
    let onMonument:(Int)->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    Text(L("今天，想去哪里坐坐？")).font(.headline)
                    Text(L("轻点目的地即可抵达。建筑门前也可以进入。")).font(.caption).foregroundStyle(Palette.muted)
                    GeometryReader { geo in
                        let size=geo.size
                        ZStack {
                            TownAtlasArtwork().accessibilityHidden(true)
                            NavigationLink { ParkDirectoryView(park:park) { index in onMonument(index);dismiss() } } label: {
                                atlasLabel(L("共享纪念园"),"leaf.fill",Palette.green)
                            }.position(atlasPoint(0,-8,size))
                            ForEach(TownPlace.allCases) { place in
                                Button { onPlace(place);dismiss() } label: {
                                    atlasLabel(place.title,place.icon,place == .post ? Color(red:0.65,green:0.39,blue:0.32):Palette.green)
                                }.position(atlasPoint(place.center.x,place.center.z + (place == .plaza ? -3 : 3.5),size))
                            }
                            Button { onForest();dismiss() } label: {
                                atlasLabel(L("回忆森林"),"tree.fill",Color(red:0.62,green:0.40,blue:0.20))
                            }.position(atlasPoint(12,29,size))
                            Image(systemName:"location.north.circle.fill")
                                .font(.system(size:17)).foregroundStyle(.white,Color(red:0.35,green:0.56,blue:0.65))
                                .padding(3).background(.white,in:Circle())
                                .position(atlasPoint(position.x,position.z,size)).allowsHitTesting(false)
                                .accessibilityLabel(String(format:L("位置 %.2f, %.2f"),position.x,position.z))
                        }.environment(\.layoutDirection,.leftToRight)
                    }.aspectRatio(0.76, contentMode: .fit).frame(maxHeight: 610)
                        .clipShape(RoundedRectangle(cornerRadius:26))
                    NavigationLink { ParkDirectoryView(park:park) { index in onMonument(index);dismiss() } } label: {
                        Label(L("共享纪念园 · 查找伙伴与碑位"),systemImage:"magnifyingglass").font(.subheadline).padding(16).frame(maxWidth:.infinity).background(.white,in:RoundedRectangle(cornerRadius:18))
                    }
                }.padding(18).frame(maxWidth: 550).frame(maxWidth: .infinity)
            }.background(Palette.cream).navigationTitle(L("小镇导览")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button(L("返回小镇")) { dismiss() } } }
        }.tint(Palette.green)
    }
    private func atlasLabel(_ title:String,_ icon:String,_ color:Color)->some View {
        VStack(spacing:7) {
            Image(systemName:icon).font(.system(size:17,weight:.medium))
                .frame(width:38,height:38).background(.white,in:Circle())
                .overlay(Circle().stroke(color.opacity(0.12),lineWidth:1))
                .shadow(color:color.opacity(0.08),radius:5,y:2)
            Text(title).font(.system(size:11,weight:.medium)).multilineTextAlignment(.center)
                .lineLimit(3).minimumScaleFactor(0.85)
                .padding(.horizontal,4).padding(.vertical,3)
                .background(Color(red:0.97,green:0.97,blue:0.94).opacity(0.92),in:RoundedRectangle(cornerRadius:6))
        }.foregroundStyle(color).frame(width:84).contentShape(Rectangle())
    }
}

private func atlasPoint(_ x:Float,_ z:Float,_ size:CGSize)->CGPoint {
    let vertical = z <= 10 ? (CGFloat(z)+22)/32*0.43 : 0.43+(CGFloat(z)-10)/24*0.57
    return CGPoint(x:(CGFloat(x)+21)/42*size.width,y:vertical*size.height)
}

/// Static vector artwork uses the same world coordinates as the walkable town.
private struct TownAtlasArtwork: View {
    var body:some View {
        Canvas { ctx,size in
            func point(_ x:Float,_ z:Float)->CGPoint { atlasPoint(x,z,size) }
            func area(_ x:Float,_ z:Float,_ w:Float,_ h:Float)->CGRect {
                let a=point(x-w/2,z-h/2),b=point(x+w/2,z+h/2)
                return CGRect(x:a.x,y:a.y,width:b.x-a.x,height:b.y-a.y)
            }
            func block(_ x:Float,_ z:Float,_ w:Float,_ h:Float,_ color:Color,_ radius:CGFloat=8) {
                ctx.fill(Path(roundedRect:area(x,z,w,h),cornerRadius:radius),with:.color(color))
            }
            func road(_ nodes:[SIMD2<Float>],_ width:CGFloat) {
                var path=Path()
                for (i,n) in nodes.enumerated() {
                    if i==0 { path.move(to:point(n.x,n.y)) } else { path.addLine(to:point(n.x,n.y)) }
                }
                ctx.stroke(path,with:.color(Color(red:0.87,green:0.88,blue:0.83)),style:StrokeStyle(lineWidth:width+1.5,lineCap:.round,lineJoin:.round))
                ctx.stroke(path,with:.color(.white.opacity(0.95)),style:StrokeStyle(lineWidth:width,lineCap:.round,lineJoin:.round))
            }
            func oval(_ x:Float,_ z:Float,_ w:Float,_ h:Float,_ color:Color) {
                ctx.fill(Path(ellipseIn:area(x,z,w,h)),with:.color(color))
            }
            func line(_ a:SIMD2<Float>,_ b:SIMD2<Float>,_ color:Color,_ width:CGFloat=1) {
                var p=Path();p.move(to:point(a.x,a.y));p.addLine(to:point(b.x,b.y))
                ctx.stroke(p,with:.color(color),style:StrokeStyle(lineWidth:width,lineCap:.round))
            }
            func tree(_ x:Float,_ z:Float,_ gold:Bool=false) {
                oval(x+0.4,z+0.9,3.4,1.5,.black.opacity(0.05))
                line([x,z],[x,z+1.2],Color(red:0.58,green:0.45,blue:0.31),2)
                let leaf=gold ? Color(red:0.78,green:0.65,blue:0.39):Color(red:0.57,green:0.70,blue:0.52)
                oval(x-0.7,z,2.3,2.1,leaf)
                oval(x+0.7,z,2.3,2.1,leaf.opacity(0.85))
                oval(x,z-0.8,2.7,2.4,gold ? Color(red:0.86,green:0.75,blue:0.48):Color(red:0.68,green:0.78,blue:0.59))
            }
            let grass=Color(red:0.90,green:0.93,blue:0.84)
            ctx.fill(Path(CGRect(origin:.zero,size:size)),with:.color(Color(red:0.97,green:0.96,blue:0.92)))
            // A continuous lawn and winding paths read as a place, not separate tiles.
            var lawn=Path();lawn.move(to:point(-15,-19))
            lawn.addCurve(to:point(15,-18),control1:point(-8,-23),control2:point(12,-22))
            lawn.addCurve(to:point(17,29),control1:point(20,-3),control2:point(18,16))
            lawn.addCurve(to:point(-15,29),control1:point(8,33),control2:point(-12,33))
            lawn.addCurve(to:point(-15,-19),control1:point(-20,16),control2:point(-18,-8));lawn.closeSubpath()
            ctx.fill(lawn,with:.color(grass))
            road([[0,-18],[0,30]],11)
            for z:Float in [-11,-3,5] { road([[-12,z],[12,z]],4) }
            road([[-10,28],[-10,21],[0,24],[11,22],[15,26]],8)
            road([[0,13],[11,13],[11,22]],5)
            // Small rounded memorial stones on planted beds.
            for x:Float in [-8,-5,5,8] {
                for z:Float in [-15,-7,1] {
                    oval(x,z+0.7,2.4,1.5,Color(red:0.76,green:0.83,blue:0.66))
                    block(x,z,1.35,2.3,Color(red:0.99,green:0.98,blue:0.91),6)
                    line([x-0.3,z+0.2],[x+0.3,z+0.2],Color(red:0.78,green:0.80,blue:0.69))
                }
            }
            for place in [TownPlace.memories,.post] {
                let c=place.center
                let roof=place == .post ? Color(red:0.72,green:0.49,blue:0.40):Color(red:0.46,green:0.62,blue:0.54)
                block(c.x+0.4,c.z+0.6,7.5,4.6,.black.opacity(0.06),4)
                block(c.x,c.z+0.7,6.8,3.6,Color(red:0.99,green:0.96,blue:0.85),3)
                var roofPath=Path();roofPath.move(to:point(c.x-4,c.z))
                roofPath.addLine(to:point(c.x,c.z-2.8));roofPath.addLine(to:point(c.x+4,c.z));roofPath.closeSubpath()
                ctx.fill(roofPath,with:.color(roof))
                line([c.x-3.5,c.z],[c.x+3.5,c.z],roof.opacity(0.7),2)
                block(c.x,c.z+1.2,1.1,2,roof,2)
                for dx:Float in [-2,2] { block(c.x+dx,c.z+0.8,1.1,1,Color(red:0.69,green:0.82,blue:0.81),2) }
                block(c.x+2.2,c.z-2,0.7,1.8,roof,1)
            }
            oval(0,18,8,6.5,Color(red:0.90,green:0.86,blue:0.75))
            oval(0,17.8,6.4,5.2,Color(red:0.99,green:0.97,blue:0.88))
            oval(0,17.8,5,4,Color(red:0.58,green:0.77,blue:0.79))
            ctx.stroke(Path(ellipseIn:area(0,17.8,3.5,2.7)),with:.color(.white.opacity(0.7)),lineWidth:1)
            oval(0,17.6,1.1,1.2,Color(red:0.99,green:0.97,blue:0.88))
            // Short meadow fence and a bench add familiar landmarks without clutter.
            line([8,12],[15,12],.white,2)
            for x:Float in [8,10,12,14,15] { line([x,11.4],[x,12.7],.white,2) }
            block(12,16,3.5,0.8,Color(red:0.67,green:0.52,blue:0.36),2)
            line([10.6,16.4],[10.6,17.1],Color.brown.opacity(0.6),1.5)
            line([13.4,16.4],[13.4,17.1],Color.brown.opacity(0.6),1.5)
            for xy:SIMD2<Float> in [[-14,-17],[14,-15],[-14,-4],[14,2],[-16,12],[16,15],[-16,25]] { tree(xy.x,xy.y) }
            for xy:SIMD2<Float> in [[10,25],[13,24],[16,26],[11,28],[15,29]] { tree(xy.x,xy.y,true) }
            ctx.draw(Text("N ↑").font(.system(size:11,weight:.medium)).foregroundColor(Palette.muted.opacity(0.65)),at:CGPoint(x:size.width-25,y:24))
        }
    }
}

struct TownVenueView: View {
    let place:TownPlace
    @ObservedObject var controls:ParkControls
    @EnvironmentObject private var store:GardenStore
    @Environment(\.dismiss) private var dismiss
    @State private var editor=false
    @State private var composer=false
    @State private var sent=false
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    ZStack {
                        LinearGradient(colors:[Palette.green.opacity(0.85),Color(red:0.64,green:0.73,blue:0.57)],startPoint:.topLeading,endPoint:.bottomTrailing)
                        VStack(spacing:18) {
                            Image(systemName:sent ? "envelope.badge.shield.half.filled":place.icon).font(.system(size:58,weight:.ultraLight)).bounceOnChange(of: sent)
                            Text(sent ? L("信已放进你的私密信箱"):place.title).font(.system(size:28,weight:.medium,design:.serif))
                            Text(place.detail).font(.subheadline).multilineTextAlignment(.center)
                        }.foregroundStyle(.white).padding(24)
                    }.frame(height:250).clipShape(RoundedRectangle(cornerRadius:28))
                    if place == .plaza {
                        Text(L("一座小镇，几种想念的方式")).font(.title3.weight(.semibold))
                        NavigationLink { LetterBoardView(embedded: true) } label: {
                            Label(TownPlace.board.title, systemImage: TownPlace.board.icon)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 20))
                        }
                        ForEach(TownPlace.allCases.filter{$0 != .plaza && $0 != .board}) { item in
                            Button { travel(item) } label: { Label(item.title+" · "+item.detail,systemImage:item.icon).frame(maxWidth:.infinity,alignment:.leading).padding(18).background(.white,in:RoundedRectangle(cornerRadius:20)) }
                        }
                        Button(L("前往共享纪念园")) { controls.destination=ParkLayout.arrival(0);dismiss() }.buttonStyle(PillButton())
                    } else if store.garden == nil {
                        Text(L("先为你的伙伴创建一份纪念资料，就能在这里留下照片、写信和一起散步。")).foregroundStyle(Palette.muted)
                        Button(L("创建纪念资料")) { editor=true }.buttonStyle(PillButton())
                    } else if place == .memories {
                        Text(L("{0}的记忆墙", store.garden?.name ?? L("伙伴"))).font(.title3.weight(.semibold))
                        if let photo=store.garden?.photos.first { PhotoImage(photo:photo).frame(maxWidth:.infinity).frame(height:220).padding(12).background(.white,in:RoundedRectangle(cornerRadius:20)) }
                        Text(store.garden?.story.isEmpty == false ? store.garden!.story : L("把它的小习惯、喜欢的食物，或最难忘的瞬间写下来。")).lineSpacing(6)
                        NavigationLink { PhotosView() } label: { Label(L("打开相册 · 添加与浏览照片"),systemImage:"photo.on.rectangle").frame(maxWidth:.infinity).padding(18).background(.white,in:RoundedRectangle(cornerRadius:20)) }
                        Button(L("记录我们的故事")) { editor=true }.buttonStyle(PillButton())
                        NavigationLink(L("生日与纪念日")) { MemorialDatesView() }
                    } else if place == .post {
                        Label(L("这里的信件仅你可见，不会进入共享园区。"),systemImage:"lock.shield").font(.subheadline).foregroundStyle(Palette.muted)
                        Text(L("已经珍藏 {0} 封信", store.garden?.letters.count ?? 0)).font(.title3)
                        Button { composer=true } label: { Label(L("写一封信"),systemImage:"square.and.pencil") }.buttonStyle(PillButton()).disabled((store.garden?.letters.count ?? 0)>=100)
                        NavigationLink { LettersView(embedded: true) } label: { Label(L("打开我的私密信箱"),systemImage:"tray.full").frame(maxWidth:.infinity).padding(18).background(.white,in:RoundedRectangle(cornerRadius:20)) }
                    } else {
                        Text(L("不用赶路，今天只是来陪陪它。")).font(.title3)
                        Button(L("一起沿草地散步")) { controls.destination=place.arrival;controls.petSitting=false;dismiss();DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { if controls.active { controls.autoWalk=true } } }.buttonStyle(PillButton())
                        Button(L("玩一次追球")) { controls.destination=place.arrival;controls.petSitting=false;controls.ballRequest += 1;dismiss() }.buttonStyle(PillButton(filled:false))
                        Button(L("坐下来，摸摸它")) { controls.destination=place.arrival;controls.petSitting=true;controls.petRequest += 1;dismiss() }.buttonStyle(PillButton(filled:false))
                        Text(L("这是为陪伴而设计的纪念形象。")).font(.caption).foregroundStyle(Palette.muted)
                    }
                }.padding(22)
            }.background(Palette.cream).navigationTitle(place.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button(L("回到小镇")) { dismiss() } } }
        }.tint(Palette.green)
            .sheet(isPresented:$editor) { GardenEditor(garden:store.garden) }
            .sheet(isPresented:$composer) { LetterComposer() }
            .onChange(of: store.garden?.letters.count ?? 0) { [previous = store.garden?.letters.count ?? 0] count in
                if count > previous { withAnimation { sent = true } }
            }
    }
    private func travel(_ destination:TownPlace) { controls.destination=destination.arrival;dismiss() }
}

struct ForestMapView: View {
    let travel:(String)->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Text(L("慢一点，陪它走一段")).font(.title2.weight(.medium))
                    Text(L("环形小径围绕湖面，木桥连接两岸。这里的照片与故事仅自己可见。")).foregroundStyle(Palette.muted)
                    destination(L("纪念树"),L("看看它的照片与故事"),"tree.fill","tree")
                    destination(L("湖边长椅"),L("坐下来，让伙伴陪在身旁"),"chair","bench")
                    destination(L("回忆步道"),L("走近相框，重温珍藏的瞬间"),"photo.on.rectangle","photos")
                    destination(L("返回广场"),L("回到离开时的位置"),"arrow.uturn.backward","exit")
                }.padding(22)
            }.background(Palette.cream).navigationTitle(L("森林导览")).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(L("继续漫步")) { dismiss() } }
        }.tint(Palette.green)
    }
    private func destination(_ title:String,_ detail:String,_ icon:String,_ key:String)->some View {
        Button { travel(key);dismiss() } label: {
            HStack(spacing:16) {
                Image(systemName:icon).font(.title2).frame(width:44).foregroundStyle(Palette.green)
                VStack(alignment:.leading,spacing:6) { Text(title).font(.headline);Text(detail).font(.caption).foregroundStyle(Palette.muted) }
                Spacer();Image(systemName:"chevron.right")
            }.padding(20).background(.white,in:RoundedRectangle(cornerRadius:22))
        }.buttonStyle(.plain)
    }
}
struct ForestMemoryView: View {
    let target:String
    @EnvironmentObject private var store:GardenStore
    @Environment(\.dismiss) private var dismiss
    @State private var editor=false
    @State private var photoIndex=0
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    Label(L("这份回忆，仅你可见"),systemImage:"lock.shield").font(.caption).foregroundStyle(Palette.muted)
                    if let garden=store.garden {
                        if target == "tree" {
                            Image(systemName:"tree.fill").font(.system(size:60,weight:.light)).foregroundStyle(Palette.green).frame(maxWidth:.infinity).padding(24)
                            Text(L("{0}的纪念树", garden.name)).font(.title2.weight(.medium))
                            if let photo = garden.photos.first {
                                RoundedRectangle(cornerRadius: 24)
                                    .fill(.white)
                                    .frame(height: 260)
                                    .overlay { PhotoImage(photo: photo, contentMode: .fill) }
                                    .clipShape(RoundedRectangle(cornerRadius: 24))
                            }
                            Text(garden.story.isEmpty ? L("这里留着一个位置，收藏你们一起走过的日子。") : garden.story).lineSpacing(7)
                            if let birthday=garden.birthday { LabeledContent(L("生日")) { Text(birthday,style:.date) } }
                            if let date=garden.memorialDate { LabeledContent(L("纪念日")) { Text(date,style:.date) } }
                            Button(L("编辑纪念资料")) { editor=true }.buttonStyle(PillButton())
                        } else if !garden.photos.isEmpty && photoIndex < garden.photos.count {
                            let index=min(photoIndex,garden.photos.count-1)
                            let photo=garden.photos[index]
                            PhotoImage(photo:photo).frame(maxWidth:.infinity).frame(height:360).background(.white,in:RoundedRectangle(cornerRadius:24))
                            Text(photo.caption.isEmpty ? L("那些一起度过的日子") : photo.caption).font(.title3).lineSpacing(5)
                            Text(photo.createdAt,style:.date).font(.caption).foregroundStyle(Palette.muted)
                            HStack {
                                Button(L("上一张")) { photoIndex=max(0,index-1) }.disabled(index==0)
                                Spacer();Text("\(index+1) / \(garden.photos.count)").font(.caption);Spacer()
                                Button(L("下一张")) { photoIndex=min(garden.photos.count-1,index+1) }.disabled(index==garden.photos.count-1)
                            }
                        } else {
                            Label(L("相框还在等一张照片"),systemImage:"photo").font(.title2)
                            Text(L("添加珍藏的照片后，它们会出现在森林步道的相框里。")).foregroundStyle(Palette.muted)
                        }
                        NavigationLink { PhotosView() } label: { Label(L("打开我的相册"),systemImage:"photo.on.rectangle").frame(maxWidth:.infinity).padding(18).background(.white,in:RoundedRectangle(cornerRadius:20)) }
                    } else {
                        Text(L("为伙伴留一棵纪念树")).font(.title2)
                        Text(L("创建宠物资料后，名字、故事和照片会出现在这片私密森林中。现在也可以自由散步、在湖边休息。")).foregroundStyle(Palette.muted).lineSpacing(6)
                        Button(L("创建纪念资料")) { editor=true }.buttonStyle(PillButton())
                    }
                }.padding(24)
            }.background(Palette.cream).navigationTitle(target == "tree" ? L("纪念树") : L("回忆相框")).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(L("回到森林")) { dismiss() } }
                .sheet(isPresented:$editor) { GardenEditor(garden:store.garden) }
                .onAppear { photoIndex=Int(target.replacingOccurrences(of:"photo-",with:"")) ?? 0 }
        }.tint(Palette.green)
    }
}
