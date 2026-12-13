import XCTest
import AVFoundation
import UIKit
import RealityKit
import simd
import UserNotifications
@testable import PetMemorial

final class PetMemorialTests: XCTestCase {
    @MainActor
    func testGardenPreviewRejectsBlankFramesAndKeepsImageForOnlyTheSameGarden() {
        let bounds = CGRect(x: 0, y: 0, width: 80, height: 80)
        let renderer = UIGraphicsImageRenderer(size: bounds.size)
        let blank = renderer.image { context in
            UIColor(red: 0.89, green: 0.92, blue: 0.86, alpha: 1).setFill()
            context.fill(bounds)
        }
        let transparent = renderer.image { _ in }
        let rendered = renderer.image { context in
            UIColor.white.setFill()
            context.fill(bounds)
            UIColor.brown.setFill()
            context.fill(CGRect(x: 16, y: 16, width: 48, height: 48))
        }

        XCTAssertFalse(GardenPreviewState.isRendered(blank))
        XCTAssertFalse(GardenPreviewState.isRendered(transparent))
        XCTAssertTrue(GardenPreviewState.isRendered(rendered))

        let cache = GardenPreviewState()
        let owner = GardenPreviewState.Identity(accountID: "owner", gardenID: "garden")
        let other = GardenPreviewState.Identity(accountID: "other", gardenID: "garden")
        XCTAssertNil(cache.previousImage(for: owner))
        let canvas = GardenCanvas()
        let coordinator = GardenSceneView.Coordinator(onTap: { _ in }, previewState: cache, previewIdentity: owner)
        coordinator.attach(canvas)
        XCTAssertNil(canvas.preview.image)

        cache.keep(rendered, for: owner)
        XCTAssertTrue(cache.previousImage(for: owner) === rendered)
        XCTAssertNil(cache.previousImage(for: other))
        cache.keep(rendered, for: owner)
        XCTAssertNil(cache.previousImage(for: other))
    }

    @MainActor
    func testHomeScreenQuickActionsRegistrationAndDelivery() throws {
        let expected: [HomeScreenAction] = [.garden, .town, .photos, .letters]
        let items = try XCTUnwrap(UIApplication.shared.shortcutItems)
        XCTAssertEqual(items.compactMap(HomeScreenAction.init(item:)), expected)
        XCTAssertTrue(items.allSatisfy { !$0.localizedTitle.isEmpty && $0.icon != nil })

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let delegate = HomeScreenActionSceneDelegate()
        for (item, action) in zip(items, expected) {
            delegate.windowScene(scene, performActionFor: item) { XCTAssertTrue($0) }
            XCTAssertEqual(delegate.consumeAction(), action)
            XCTAssertNil(delegate.consumeAction())
        }
        let unknown = UIApplicationShortcutItem(type: "unknown", localizedTitle: "Unknown")
        delegate.windowScene(scene, performActionFor: unknown) { XCTAssertFalse($0) }
        XCTAssertNil(delegate.consumeAction())
    }

    func testPlazaSoundsAreBundledAndPlayableInCatalogOrder() throws {
        let sounds = PlazaSound.allCases
        XCTAssertEqual(sounds.map(\.id), ["01", "02", "03", "04", "05", "06", "07", "08", "09", "10"])
        XCTAssertEqual(sounds.first, PlazaSound.defaultSound)
        for sound in sounds {
            let url = try XCTUnwrap(sound.resourceURL)
            let file = try AVAudioPlayer(contentsOf: url)
            XCTAssertEqual(file.duration, 30, accuracy: 0.2, sound.id)
            XCTAssertGreaterThan(file.numberOfChannels, 0, sound.id)
        }
    }
    func testForestPathsAndLakeBoundary() {
        XCTAssertTrue(ForestLayout.isWalkable(ForestLayout.entry))
        for p:SIMD3<Float> in [[0,0,-8.5],[7.3,0,0],[-7,0,-3.5],[0,0,2],[-4,0,2],[4,0,2]] {
            XCTAssertTrue(ForestLayout.isWalkable(p))
        }
        for p:SIMD3<Float> in [[0,0,0],[0,0,-4],[18,0,0],ForestLayout.tree,ForestLayout.bench] {
            XCTAssertFalse(ForestLayout.isWalkable(p))
        }
    }
    @MainActor func testForestTeardownReleasesSceneAndKeepsOnlyPose() {
        let controls=ParkControls();controls.forest=true
        let view=ARView(frame:.zero,cameraMode:.nonAR,automaticallyConfigureSession:false)
        var scene:MemorialParkScene.Coordinator? = MemorialParkScene.Coordinator(controls, avatarStyle: .christmas)
        weak var released=scene
        scene!.attach(view)
        scene!.player.position=[7.3,0,0];scene!.yaw=0.7;scene!.distance=6
        scene!.activateForest("bench")
        XCTAssertTrue(controls.resting)
        MemorialParkScene.dismantleUIView(view,coordinator:scene!)
        XCTAssertTrue(view.scene.anchors.isEmpty)
        XCTAssertNil(scene!.subscription)
        XCTAssertEqual(controls.forestPose?.position,SIMD3<Float>(7.3,0,0))
        XCTAssertEqual(controls.forestPose?.yaw,0.7)
        scene=nil
        XCTAssertNil(released)
    }

    @MainActor func testAppearanceSwitchPreservesPlayerAndDoesNotAccumulateGeometry() {
        let scene = MemorialParkScene.Coordinator(ParkControls(), avatarStyle: .classic)
        scene.makePlayer()
        scene.player.position = [2,0,24]
        let originalCount = scene.player.children.count
        scene.updateAvatar(.female)
        XCTAssertGreaterThan(scene.player.children.count, originalCount)
        XCTAssertEqual(scene.player.position, SIMD3<Float>(2,0,24))
        XCTAssertEqual(scene.limbs.count, 4)
        scene.updateAvatar(.male)
        XCTAssertEqual(scene.player.children.count, originalCount)
        scene.updateAvatar(.christmas)
        XCTAssertEqual(scene.avatarStyle, .christmas)
        let christmasCount = scene.player.children.count
        XCTAssertGreaterThan(christmasCount, originalCount)
        XCTAssertEqual(scene.limbs.count, 4)
        XCTAssertEqual(scene.player.position, SIMD3<Float>(2,0,24))
        scene.updateAvatar(.classic)
        XCTAssertEqual(scene.player.children.count, originalCount)
        scene.updateAvatar(.christmas)
        XCTAssertEqual(scene.player.children.count, christmasCount)
        scene.makePet("cat")
        let catCount = scene.pet.children.count
        scene.makePet("dog")
        XCTAssertNotEqual(scene.pet.children.count, catCount)
        scene.makePet("cat")
        XCTAssertEqual(scene.pet.children.count, catCount)
        XCTAssertEqual(scene.petLegs.count, 4)
    }

    func testTownEntrancesAndExistingPlotsStayWalkable() {
        for place in TownPlace.allCases { XCTAssertTrue(ParkLayout.isWalkable(place.arrival), place.title) }
        XCTAssertFalse(ParkLayout.isWalkable(TownPlace.memories.center))
        XCTAssertFalse(ParkLayout.isWalkable(TownPlace.post.center))
        XCTAssertFalse(ParkLayout.isWalkable(TownPlace.plaza.center))
        for i in 0..<48 { XCTAssertTrue(ParkLayout.isWalkable(ParkLayout.arrival(i)));XCTAssertFalse(ParkLayout.isWalkable(ParkLayout.position(i))) }
        for z in 12...28 { XCTAssertTrue(ParkLayout.isWalkable([11,0,Float(z)])) }
    }

    @MainActor func testAuthorizedNotificationsScheduleAndCancelOnLogout() async throws {
        let center=UNUserNotificationCenter.current()
        let status=await center.notificationSettings().authorizationStatus
        guard status == .authorized else { throw XCTSkip("Run the reminder permission UI test first on this dedicated simulator") }
        var garden=MemorialGarden(name:"通知验收QA",species:"cat",story:"")
        garden.birthday=Date();garden.memorialDate=Date()
        let key=MemorialReminders.preferenceKey(garden,account:"qa-account")
        UserDefaults.standard.set(true,forKey:key)
        defer { UserDefaults.standard.removeObject(forKey:key) }
        let failure=await MemorialReminders.sync(garden,account:"qa-account");XCTAssertNil(failure)
        let pending=await center.pendingNotificationRequests().filter{$0.identifier.hasPrefix("petmemorial.")}
        XCTAssertEqual(pending.count,2)
        XCTAssertTrue(pending.allSatisfy{($0.trigger as? UNCalendarNotificationTrigger)?.repeats==true})
        XCTAssertTrue(pending.allSatisfy{$0.content.body.contains("通知验收QA")})
        await MemorialReminders.sync(nil,account:nil)
        let after=await center.pendingNotificationRequests().filter{$0.identifier.hasPrefix("petmemorial.")}
        XCTAssertTrue(after.isEmpty)
    }
    @MainActor func testAnnualRemindersAndAccountIsolation() {
        var calendar=Calendar(identifier:.gregorian);calendar.timeZone=TimeZone(secondsFromGMT:0)!
        let leap=calendar.date(from:DateComponents(year:2024,month:2,day:29))!
        let c=MemorialReminders.components(leap,calendar:calendar)
        XCTAssertEqual(c.month,2);XCTAssertEqual(c.day,28);XCTAssertEqual(c.hour,9);XCTAssertNil(c.year)
        let now=calendar.date(from:DateComponents(year:2026,month:3,day:1))!
        let next=MemorialReminders.next(leap,now:now,calendar:calendar)!
        XCTAssertEqual(calendar.component(.year,from:next),2027)
        let garden=MemorialGarden(name:"团子",species:"cat",story:"")
        XCTAssertNotEqual(MemorialReminders.preferenceKey(garden,account:"1"),MemorialReminders.preferenceKey(garden,account:"2"))
        XCTAssertNotEqual(MemorialReminders.preferenceKey(garden,account:nil),MemorialReminders.preferenceKey(garden,account:"1"))
    }
    func testOlderParkResponsesRemainCompatible() throws {
        let data=Data("[{\"index\":0,\"name\":\"团子\",\"story\":\"\",\"photo\":\"\",\"isMine\":false}]".utf8)
        let cards=try JSONDecoder().decode([PublicMonument].self,from:data)
        XCTAssertNil(cards.first?.publicId);XCTAssertNil(cards.first?.flowers)
    }
    @MainActor
    func testAccountBackupRestoresNewerCloudDataAndKeepsLocalPhotos() throws {
        var local = MemorialGarden(id: "garden", name: "Old name", species: "cat", story: "")
        let localFirst = MemoryPhoto(id: "photo", imageBase64: "aW1hZ2U=", caption: "Old caption")
        let localOnly = MemoryPhoto(id: "second", imageBase64: "YW5vdGhlcg==", caption: "Only on this phone")
        local.photos = [localFirst, localOnly]
        var cloud = local
        cloud.name = "Cloud name"
        cloud.letters = [MemoryLetter(text: "Letter from another phone")]
        cloud.photos = [MemoryPhoto(id: localFirst.id, imageBase64: "Y2xvdWQ=", caption: "Cloud caption")]
        let cached = SavedState(accountId: "42", garden: local, version: 2, cloudEnabled: true, hasUnbackedChanges: false)
        let restored = try GardenStore.restoredAccountState(from: BackupEnvelope(version: 3, garden: cloud), cached: cached)
        XCTAssertEqual(restored.version, 3)
        XCTAssertEqual(restored.garden?.name, cloud.name)
        XCTAssertEqual(restored.garden?.letters, cloud.letters)
        XCTAssertEqual(restored.garden?.photos.map(\.id), [localFirst.id, localOnly.id])
        XCTAssertEqual(restored.garden?.photos.first?.imageData, localFirst.imageData)
        XCTAssertEqual(restored.garden?.photos.first?.caption, "Cloud caption")
    }

    @MainActor
    func testAccountBackupRestoresOnNewPhoneAndRespectsCachedEdits() throws {
        let cloud = MemorialGarden(id: "garden", name: "Backed up name", species: "cat", story: "")
        let envelope = BackupEnvelope(version: 3, garden: cloud)
        let recovered = try GardenStore.restoredAccountState(from: envelope, cached: SavedState())
        XCTAssertEqual(recovered.garden, cloud)
        XCTAssertTrue(recovered.cloudEnabled)

        var edited = cloud
        edited.name = "Unbacked local edit"
        var cached = SavedState(accountId: "42", garden: edited, version: 3, cloudEnabled: true, hasUnbackedChanges: true)
        XCTAssertEqual(try GardenStore.restoredAccountState(from: envelope, cached: cached).garden, edited)
        cached.version = 2
        XCTAssertThrowsError(try GardenStore.restoredAccountState(from: envelope, cached: cached))
        cached.hasUnbackedChanges = nil
        XCTAssertThrowsError(try GardenStore.restoredAccountState(from: envelope, cached: cached))
    }

    func testBackupRoundTripPreservesChineseLettersPhotosAndDates() throws {
        var garden = MemorialGarden(name: "团子", species: "cat", story: "一起看过的每一次日落。")
        garden.memorialDate = Date(timeIntervalSince1970: 1_700_000_000)
        garden.photos = [MemoryPhoto(imageBase64: "test", caption: "回家的那一天")]
        garden.letters = [MemoryLetter(text: "想你了。\n愿你每天都有小鱼干。")]
        garden.flowerCount = 5
        let original = BackupEnvelope(version: 3, garden: garden)
        let data = try MemorialCoding.encoder.encode(original)
        let decoded = try MemorialCoding.decoder.decode(BackupEnvelope.self, from: data)
        XCTAssertEqual(decoded.version, 3)
        XCTAssertEqual(decoded.garden.name, garden.name)
        XCTAssertEqual(decoded.garden.photos[0].imageBase64, garden.photos[0].imageBase64)
        XCTAssertEqual(decoded.garden.photos[0].caption, garden.photos[0].caption)
        XCTAssertEqual(decoded.garden.photos[0].createdAt.timeIntervalSince1970, garden.photos[0].createdAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(decoded.garden.letters[0].text, garden.letters[0].text)
        XCTAssertEqual(decoded.garden.memorialDate, garden.memorialDate)
        XCTAssertEqual(decoded.garden.flowerCount, 5)
    }
    @MainActor
    func testLocalPhotoLetterPersistenceAndDeletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("garden.json")
        let store = GardenStore(fileURL: url)
        store.setGarden(MemorialGarden(name: "测试伙伴", species: "cat", story: "我们的故事"))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { context in
            UIColor.orange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let data = try XCTUnwrap(image.pngData())
        for _ in 0..<9 { try store.addPhoto(data: data, caption: "记忆") }
        store.addLetter("我很想你。")
        store.offerFlower(); store.lightCandle()
        let reopened = GardenStore(fileURL: url)
        XCTAssertEqual(reopened.garden?.photos.count, 9)
        XCTAssertEqual(reopened.garden?.letters.first?.text, "我很想你。")
        XCTAssertEqual(reopened.garden?.flowerCount, 1)
        let photos = try XCTUnwrap(reopened.garden?.photos)
        let compressed = try XCTUnwrap(photos[0].imageData)
        let photoFiles = photos.compactMap(\.imageFileURL)
        XCTAssertEqual(photoFiles.count, 9)
        XCTAssertTrue(photos.allSatisfy { $0.imageBase64.isEmpty })
        XCTAssertNotNil(UIImage(data: compressed))
        XCTAssertLessThanOrEqual(compressed.count, 145000)
        let payload = try ParkClient.publication(XCTUnwrap(reopened.garden), index: 2)
        let published = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(published["photo"] as? String, compressed.base64EncodedString())
        let body = try BackupClient().backupBody(BackupEnvelope(version: 0, garden: XCTUnwrap(reopened.garden)))
        let uploaded = try MemorialCoding.decoder.decode(BackupEnvelope.self, from: body)
        XCTAssertEqual(uploaded.garden.photos.count, 1)
        XCTAssertEqual(uploaded.garden.archivedPhotoCaptions?.map(\.id), photos.prefix(6).map(\.id))
        XCTAssertEqual(uploaded.garden.photos.first?.imageBase64, compressed.base64EncodedString())
        XCTAssertNil(uploaded.garden.photos.first?.localImageID)
        reopened.update { $0.photos.removeLast() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: photoFiles[8].path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: photoFiles[0].path))
        await reopened.deleteGarden()
        XCTAssertNil(GardenStore(fileURL: url).garden)
        XCTAssertTrue(photoFiles.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @MainActor
    func testInlinePhotoMigratesWithoutChangingIdentityOrCaption() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("garden.json")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.green.setFill(); context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        let legacy = MemoryPhoto(imageBase64: jpeg.base64EncodedString(), caption: "旧照片")
        var garden = MemorialGarden(name: "旧花园", species: "cat", story: "")
        garden.photos = [legacy]
        try MemorialCoding.encoder.encode(SavedState(garden: garden)).write(to: file)
        let migrated = try XCTUnwrap(GardenStore(fileURL: file).garden?.photos.first)
        XCTAssertEqual(migrated.id, legacy.id)
        XCTAssertEqual(migrated.caption, legacy.caption)
        XCTAssertEqual(migrated.createdAt.timeIntervalSince1970, legacy.createdAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(migrated.imageData, jpeg)
        XCTAssertTrue(migrated.imageBase64.isEmpty)
        let reopened = try XCTUnwrap(GardenStore(fileURL: file).garden?.photos.first)
        XCTAssertEqual(reopened.imageFileURL, migrated.imageFileURL)
        XCTAssertEqual(reopened.imageData, jpeg)
    }

    func testParkPathsAndMemorialCollisions() {
        XCTAssertTrue(ParkLayout.isWalkable([0,0,8]))
        XCTAssertTrue(ParkLayout.isWalkable([0,0,-15]))
        for index in 0..<ParkLayout.count {
            let arrival=ParkLayout.arrival(index)
            XCTAssertTrue(ParkLayout.isWalkable(arrival))
            let nearest=(0..<ParkLayout.count).min { simd_distance(arrival,ParkLayout.position($0)) < simd_distance(arrival,ParkLayout.position($1)) }
            XCTAssertEqual(nearest,index)
            XCTAssertFalse(ParkLayout.isWalkable(ParkLayout.position(index)))
            XCTAssertTrue(ParkLayout.isWalkable(ParkLayout.position(index) + [0,0,1.5]))
        }
        XCTAssertFalse(ParkLayout.isWalkable([13,0,0]))
        XCTAssertFalse(ParkLayout.isWalkable([0,0,-20]))
    }
    func testPublicPayloadExcludesLettersAndOtherPhotos() throws {
        var garden = MemorialGarden(name:"团子",species:"cat",story:"回忆")
        garden.letters=[MemoryLetter(text:"绝不能公开的私信")]
        let payload=try ParkClient.publication(garden,index:2)
        let json=try XCTUnwrap(JSONSerialization.jsonObject(with:payload) as? [String:Any])
        XCTAssertEqual(Set(json.keys),Set(["index","name","story","photo"]))
        XCTAssertFalse(String(decoding:payload,as:UTF8.self).contains("私信"))
    }
    func testOldBackupWithoutPlotStillDecodes() throws {
        let data=try MemorialCoding.encoder.encode(MemorialGarden(name:"旧资料",species:"cat",story:""))
        let decoded=try MemorialCoding.decoder.decode(MemorialGarden.self,from:data)
        XCTAssertNil(decoded.plotIndex)
    }

    func testFutureDateNeverShowsNegativeMemorialDays() {
        var garden = MemorialGarden(name: "豆豆", species: "dog", story: "")
        garden.memorialDate = Date().addingTimeInterval(86400 * 10)
        XCTAssertEqual(garden.daysTogetherInMemory, 0)
    }
}

@MainActor
final class AnalyticsConsentTests: XCTestCase {
    final class Spy: AnalyticsClient {
        var starts=0
        var enabled:[Bool]=[]
        var events:[String]=[]
        func start() { starts += 1 }
        func setEnabled(_ value:Bool) { enabled.append(value) }
        func event(_ name:String) { events.append(name) }
    }
    func testConsentGatesSDKAndEventsAndPersistsRevocation() {
        let name="analytics-test-\(UUID().uuidString)"
        let defaults=UserDefaults(suiteName:name)!
        defaults.set(LegalPolicy.version,forKey:LegalPolicy.key)
        defer { defaults.removePersistentDomain(forName:name) }
        let spy=Spy(), analytics=AppAnalytics(defaults:defaults,client:Spy(),sdkAllowed:true)
        XCTAssertNil(analytics.decision)
        let subject=AppAnalytics(defaults:defaults,client:spy,sdkAllowed:true)
        subject.startIfConsented();subject.record(.town);subject.decide(false)
        XCTAssertEqual(spy.starts,0);XCTAssertTrue(spy.events.isEmpty);XCTAssertTrue(spy.enabled.isEmpty)
        subject.decide(true);subject.startIfConsented();subject.record(.forest)
        XCTAssertEqual(spy.starts,1);XCTAssertEqual(spy.events,["enter_forest"])
        subject.decide(false);subject.record(.photos)
        XCTAssertEqual(spy.enabled,[false]);XCTAssertEqual(spy.events.count,1)
        let restarted=AppAnalytics(defaults:defaults,client:spy,sdkAllowed:true)
        restarted.startIfConsented();XCTAssertFalse(restarted.enabled);XCTAssertEqual(spy.starts,1)
        subject.decide(true);subject.record(.map)
        XCTAssertEqual(spy.enabled,[false,true]);XCTAssertEqual(spy.starts,1)
        XCTAssertEqual(spy.events.last,"open_map")
    }
    func testPreviouslyConsentedLaunchInitializesOnce() {
        let name="analytics-test-\(UUID().uuidString)"
        let defaults=UserDefaults(suiteName:name)!
        defaults.set(LegalPolicy.version,forKey:LegalPolicy.key)
        defer { defaults.removePersistentDomain(forName:name) }
        defaults.set(true,forKey:AppAnalytics.consentKey)
        let spy=Spy(), subject=AppAnalytics(defaults:defaults,client:Spy(),sdkAllowed:false)
        subject.startIfConsented();XCTAssertFalse(subject.started)
        let active=AppAnalytics(defaults:defaults,client:spy,sdkAllowed:true)
        active.startIfConsented();active.startIfConsented();XCTAssertEqual(spy.starts,1)
    }
}

extension AnalyticsConsentTests {
    func testAnalyticsCannotStartBeforeGeneralAgreement() {
        let name="analytics-test-\(UUID().uuidString)"
        let defaults=UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        defaults.set(true,forKey:AppAnalytics.consentKey)
        let spy=Spy(),subject=AppAnalytics(defaults:defaults,client:Spy(),sdkAllowed:true)
        subject.startIfConsented();XCTAssertFalse(subject.started)
        let guarded=AppAnalytics(defaults:defaults,client:spy,sdkAllowed:true)
        guarded.record(.town);guarded.decide(true)
        XCTAssertEqual(spy.starts,0);XCTAssertTrue(spy.events.isEmpty)
        defaults.set(LegalPolicy.version,forKey:LegalPolicy.key)
        guarded.record(.town)
        XCTAssertEqual(spy.starts,1);XCTAssertEqual(spy.events,["enter_town"])
    }
}

final class LocalizationTests: XCTestCase {
    func testArgumentsCanReorderWithoutChangingUserContent() {
        XCTAssertEqual(AppLocalization.format("{1} — {0} — {1}",arguments:["Milo {1}","猫🐾"]),"猫🐾 — Milo {1} — 猫🐾")
        XCTAssertEqual(AppLocalization.format("{0}: {1}",arguments:["%02d / 🐈",12]),"%02d / 🐈: 12")
    }
    func testArabicAndFullWidthDigitsBecomeAPICompatible() {
        XCTAssertEqual(AppLocalization.asciiDigits("١٣٨٠٠٠٠٠٠٠٠"),"13800000000")
        XCTAssertEqual(AppLocalization.asciiDigits("۱۲۳۴۵۶"),"123456")
        XCTAssertEqual(AppLocalization.asciiDigits("１２３ 456abc"),"123456")
    }
    func testEveryLanguageIsPackagedAndResolvesCriticalCopy() throws {
        let bundle=Bundle(for:GardenPreviewState.self)
        for language in AppLocalization.supportedLanguages {
            let path=try XCTUnwrap(bundle.path(forResource:language,ofType:"lproj"),language)
            let localized=try XCTUnwrap(Bundle(path:path))
            for key in ["花园","同意并进入","回忆森林","验证码错误或已过期"] {
                let value=localized.localizedString(forKey:key,value:"MISSING",table:nil)
                XCTAssertNotEqual(value,"MISSING",language+" "+key)
                if ["en","de","fr","es","ar","ko"].contains(language) { XCTAssertNotEqual(value,key,language+" "+key) }
            }
        }
    }
}
