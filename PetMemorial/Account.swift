import SwiftUI
import Security

struct AccountSession: Codable, Equatable {
    let userId: String
    let phone: String
    let token: String
    var maskedPhone: String { phone.count == 11 ? String(phone.prefix(3)) + "****" + String(phone.suffix(4)) : phone }
}
enum AccountVault {
    private static var query: [String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"cn.cjym.petmemorial.account",kSecAttrAccount as String:"session"] }
    static func read() throws -> AccountSession? {
        var q=query; q[kSecReturnData as String]=true; q[kSecMatchLimit as String]=kSecMatchLimitOne
        var result:CFTypeRef?; let status=SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,let data=result as? Data else { throw MemorialError(message:L("暂时无法读取登录信息，请解锁设备后重试")) }
        return try JSONDecoder().decode(AccountSession.self,from:data)
    }
    static func save(_ session: AccountSession) throws {
        let data=try JSONEncoder().encode(session)
        let status=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound {
            var q=query; q[kSecValueData as String]=data; q[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw MemorialError(message:L("无法保存登录状态，本机资料未被清除")) }
        } else if status != errSecSuccess { throw MemorialError(message:L("无法更新登录状态")) }
    }
    static func clear() throws {
        let status=SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MemorialError(message:L("退出失败，请解锁设备后重试")) }
    }
}
struct AccountAPI {
    var network: URLSession = .shared
    static func validPhone(_ phone:String)->Bool { phone.range(of:"^1[0-9]{10}$",options:.regularExpression) != nil }
    func post(_ path:String,_ body:[String:Any],token:String?=nil,guestKey:String?=nil) async throws -> [String:Any] {
        let host = path.hasPrefix("/api/petmemorial") ? "https://www.cjym123.cn:8066" : "https://www.cjym123.cn"
        var request=URLRequest(url:URL(string:host+path)!); request.httpMethod="POST"; request.timeoutInterval=20
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if let token { request.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization") }
        if let guestKey { request.setValue(guestKey,forHTTPHeaderField:"X-Guest-Key") }
        request.httpBody=try JSONSerialization.data(withJSONObject:body)
        let (data,response)=try await network.data(for:request)
        guard let http=response as? HTTPURLResponse, let json=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else { throw MemorialError(message:L("服务器响应格式异常，请稍后重试")) }
        let success=(200...299).contains(http.statusCode) && (json["code"] == nil || (json["code"] as? Int)==0 || (json["code"] as? String)=="0")
        guard success else { throw MemorialError(message:AppLocalization.serverMessage((json["msg"] as? String) ?? (json["message"] as? String), fallback:L("操作失败，请稍后重试"))) }
        return json
    }
    func sendCode(phone:String) async throws { _=try await post("/im/bot/login-code",["phone":phone]) }
    func setPassword(phone: String, code: String, password: String) async throws {
        _ = try await post("/im/bot/set-password", ["phone": phone, "code": code, "password": password])
    }
    func login(phone:String,credential:String,passwordMode:Bool) async throws -> (phone:String,token:String) {
        let device=await MainActor.run { (UIDevice.current.model,UIDevice.current.systemVersion) }
        var body:[String:Any]=["phone":phone,"deviceModel":device.0,"osVersion":device.1,"appName":"PetMemorial"]
        let path:String
        if passwordMode { path="/im/bot/login-by-password";body["password"]=credential }
        else { path="/im/bot/login-by-code";body["code"]=credential }
        let json=try await post(path,body); let result=json["data"] as? [String:Any] ?? [:]
        let token=[result["accessToken"],result["token"],json["accessToken"],json["token"]].compactMap { $0 as? String }.first { !$0.isEmpty }
        guard let token else { throw MemorialError(message:L("登录接口未返回有效凭证，无法关联纪念园。请稍后重试")) }
        return ((result["phone"] as? String).flatMap { $0.isEmpty ? nil:$0 } ?? phone,token)
    }
    func deleteAccount(_ session: AccountSession, code: String, requestID: String) async throws {
        guard let userID = Int64(session.userId) else { throw MemorialError(message: L("注销请求无效，请重试")) }
        let result = try await post("/api/petmemorial/account/delete", [
            "userId": userID, "phone": session.phone, "code": code, "requestId": requestID
        ], token: session.token)
        guard result["deleted"] as? Bool == true else { throw MemorialError(message: L("注销暂未完成，请稍后重新获取验证码再试")) }
    }
    func bind(token:String,guestKey:String,attach:Bool) async throws -> (session:AccountSession,adopted:Bool) {
        let json=try await post("/api/petmemorial/account/bind",["attachGuest":attach],token:token,guestKey:guestKey)
        guard let id=json["userId"] as? String,id.range(of:"^[0-9]+$",options:.regularExpression) != nil,let phone=json["phone"] as? String,let adopted=json["adoptedGuest"] as? Bool else { throw MemorialError(message:L("账号关联结果不完整，请重试")) }
        return (AccountSession(userId:id,phone:phone,token:token),adopted)
    }
}
@MainActor final class AccountStore: ObservableObject {
    @Published private(set) var session: AccountSession? = try? AccountVault.read()
    @Published var busy=false
    @Published var error:String?
    func signIn(phone:String,credential:String,passwordMode:Bool,attach:Bool,garden:GardenStore) async -> Bool {
        guard !busy,!garden.isSyncing,!needsDeletionCleanup else { error=L("资料正在同步，请稍后登录");return false }
        busy=true;error=nil;defer { busy=false }
        do {
            let login=try await AccountAPI().login(phone:phone,credential:credential,passwordMode:passwordMode)
            let identity=try await AccountAPI().bind(token:login.token,guestKey:BackupKey.read(),attach:attach)
            try await garden.activateAccount(identity.session,adoptGuest:identity.adopted)
            session=identity.session
            return true
        } catch { self.error=error.localizedDescription;return false }
    }
    func setPassword(phone: String, code: String, password: String) async -> Bool {
        guard !busy, !needsDeletionCleanup else { return false }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await AccountAPI().setPassword(phone: phone, code: code, password: password)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private static let confirmedDeletionKey = "accountDeletionConfirmedID"

    func deleteAccount(code: String, garden: GardenStore) async -> Bool {
        guard !busy, !garden.isSyncing, let session else { return false }
        busy = true
        error = nil
        defer { busy = false }
        let defaults = UserDefaults.standard
        let requestKey = "accountDeletionRequest.\(session.userId)"
        let requestID = defaults.string(forKey: requestKey)
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(requestID, forKey: requestKey)
        do {
            if defaults.string(forKey: Self.confirmedDeletionKey) != session.userId {
                try await garden.requestAccountDeletion(session, code: code, requestID: requestID)
                defaults.set(session.userId, forKey: Self.confirmedDeletionKey)
            }
            try finishDeletion(session, garden: garden)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    var needsDeletionCleanup: Bool {
        guard let session else { return false }
        return UserDefaults.standard.string(forKey: Self.confirmedDeletionKey) == session.userId
    }

    func resumeDeletionCleanup(garden: GardenStore) {
        guard needsDeletionCleanup, !busy, let session else { return }
        do { try finishDeletion(session, garden: garden) }
        catch { self.error = error.localizedDescription }
    }

    private func finishDeletion(_ session: AccountSession, garden: GardenStore) throws {
        try garden.finishAccountDeletion(session)
        UserDefaults.standard.removeObject(forKey: "accountDeletionRequest.\(session.userId)")
        UserDefaults.standard.removeObject(forKey: Self.confirmedDeletionKey)
        self.session = nil
        error = nil
    }

    func signOut(garden:GardenStore) {
        if needsDeletionCleanup { resumeDeletionCleanup(garden: garden); return }
        guard !busy,!garden.isSyncing else { error=L("资料正在同步，请稍后退出");return }
        do { try garden.deactivateAccount();session=nil;error=nil }
        catch { self.error=error.localizedDescription }
    }
}

struct AccountLoginView: View {
    @EnvironmentObject private var account:AccountStore
    @EnvironmentObject private var garden:GardenStore
    @Environment(\.dismiss) private var dismiss
    private enum Field:Hashable { case phone,code,password }
    @FocusState private var focusedField:Field?
    @State private var phone=""
    @State private var code=""
    @State private var password=""
    @State private var confirmation = ""
    @State private var mode=0
    @State private var accepted=false
    @State private var showConsentReminder = false
    @State private var attach=true
    @State private var sending=false
    @State private var notice:String?
    @AppStorage("accountCodeDeadline") private var deadline=0.0
    private var credentialsReady: Bool {
        AccountAPI.validPhone(phone) && (mode == 1 ? password.count >= 6 : code.count == 6 && (mode != 2 || (password.count >= 6 && password == confirmation)))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    Image(systemName:"pawprint.fill").font(.system(size:35)).foregroundStyle(Palette.green).padding(23).background(.white,in:Circle())
                    Text(mode == 2 ? L("找回熟悉的陪伴") : L("让想念，与你相随")).font(.system(size:28,weight:.medium,design:.serif)).foregroundStyle(Palette.ink)
                    Text(L("使用手机号登录，找回属于你和它的纪念。")).font(.subheadline).foregroundStyle(Palette.muted).lineSpacing(4)
                    if mode != 2 { Picker(L("登录方式"),selection:$mode) { Text(L("验证码登录")).tag(0);Text(L("密码登录")).tag(1) }.pickerStyle(.segmented).disabled(account.busy || sending) }
                    VStack(spacing:18) {
                        TextField(L("手机号（中国大陆 +86）"),text:$phone).accessibilityIdentifier("loginPhone").environment(\.layoutDirection,.leftToRight).focused($focusedField,equals:.phone).keyboardType(.phonePad).textContentType(.telephoneNumber).onChange(of:phone) { value in phone=String(AppLocalization.asciiDigits(value).prefix(11)) }.padding(16).background(.white,in:RoundedRectangle(cornerRadius:16))
                        if mode != 1 {
                            HStack {
                                TextField(L("6 位验证码"),text:$code).environment(\.layoutDirection,.leftToRight).focused($focusedField,equals:.code).keyboardType(.numberPad).textContentType(.oneTimeCode).onChange(of:code) { value in code=String(AppLocalization.asciiDigits(value).prefix(6)) }
                                TimelineView(.periodic(from:.now,by:1)) { context in
                                    let seconds=max(0,Int(ceil(deadline-context.date.timeIntervalSince1970)))
                                    Button(seconds>0 ? L("{0} 秒",seconds) : L("获取验证码")) { sendCode() }.font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75).fixedSize(horizontal:true,vertical:false)
                                        .disabled(seconds > 0 || sending || account.busy || (accepted && !AccountAPI.validPhone(phone)))
                                        .accessibilityIdentifier("loginSendCode")
                                }
                            }.padding(16).background(.white,in:RoundedRectangle(cornerRadius:16))
                        }
                        if mode != 0 { SecureField(mode == 2 ? L("设置新密码（至少 6 位）") : L("密码（至少 6 位）"),text:$password).environment(\.layoutDirection,.leftToRight).focused($focusedField,equals:.password).textContentType(mode == 2 ? .newPassword:.password).padding(16).background(.white,in:RoundedRectangle(cornerRadius:16)) }
                        if mode == 2 {
                            SecureField(L("再次输入新密码"), text: $confirmation)
                                .textContentType(.newPassword)
                                .padding(16).background(.white,in:RoundedRectangle(cornerRadius:16))
                            if !confirmation.isEmpty && password != confirmation {
                                Text(L("两次输入的密码不一致")).font(.footnote).foregroundStyle(.red)
                            }
                        }
                    }.disabled(account.busy || sending)
                    if garden.garden != nil && account.session == nil {
                        Toggle(L("关联本机纪念资料和碑位"),isOn:$attach).font(.subheadline)
                        Text(L("账号尚无纪念园时才会关联。若已有云端资料，将优先进入该账号；本机游客资料保留，退出后可继续查看。登录不会自动公开信件或开启云备份。")).font(.caption).foregroundStyle(Palette.muted)
                    }
                    Toggle(isOn:$accepted) { Text(L("我已阅读并同意用户协议和隐私政策")).font(.footnote) }.tint(Palette.green)
                    HStack { NavigationLink(L("用户协议")) { LegalDocumentView(document:.agreement) }; NavigationLink(L("隐私政策")) { LegalDocumentView(document:.privacy) } }.font(.footnote)
                    if let error=account.error { Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("loginError") }
                    if let notice { Text(notice).font(.footnote).foregroundStyle(Palette.green) }
                    Button {
                        guard requireConsent(), credentialsReady, !account.busy, !sending else { return }
                        notice = nil
                        Task {
                            if mode == 2 {
                                if await account.setPassword(phone: phone, code: code, password: password) {
                                    code = ""
                                    password = ""
                                    confirmation = ""
                                    mode = 1
                                    notice = L("密码已保存，可使用新密码登录。")
                                }
                            } else if await account.signIn(phone: phone, credential: mode == 1 ? password : code,
                                                           passwordMode: mode == 1, attach: attach && garden.garden != nil,
                                                           garden: garden) {
                                dismiss()
                            }
                        }
                    } label: { HStack { if account.busy { ProgressView().tint(.white) }; Text(mode == 2 ? L("保存密码") : L("登录")) } }.buttonStyle(PillButton())
                        .disabled(account.busy || sending || (accepted && !credentialsReady))
                        .accessibilityIdentifier("loginSubmit")
                    HStack {
                        Button(mode == 2 ? L("返回验证码登录") : L("设置或修改密码")) {
                            mode = mode == 2 ? 0 : 2
                            account.error = nil
                            notice = nil
                            password = ""
                            confirmation = ""
                        }.font(.footnote).disabled(account.busy || sending)
                        Spacer()
                        Text(L("验证码验证成功后，未注册账号将自动注册。")).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }.padding(26).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }.scrollDismissesKeyboard(.interactively).background(Palette.cream).navigationTitle(L("账号登录")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItemGroup(placement:.keyboard) { Spacer(); Button(L("完成")) { focusedField=nil } }; ToolbarItem(placement:.cancellationAction) { Button(L("暂不登录")) { dismiss() }.disabled(account.busy || sending) } }
        }.tint(Palette.green).interactiveDismissDisabled(account.busy || sending)
            .alert(L("用户协议与隐私保护"), isPresented: $showConsentReminder) {
                Button(L("知道了"), role: .cancel) { }
            } message: {
                Text(L("请先阅读并勾选同意《用户协议》和《隐私政策》。"))
            }
            .onChange(of:mode) { _ in account.error=nil;focusedField=nil }
    }
    private func requireConsent() -> Bool {
        if accepted { return true }
        focusedField = nil
        showConsentReminder = true
        return false
    }

    private func sendCode() {
        guard requireConsent(), AccountAPI.validPhone(phone), !sending, !account.busy,
              deadline <= Date().timeIntervalSince1970 else { return }
        sending=true;account.error=nil;notice=nil
        Task {
            defer { sending=false }
            do { try await AccountAPI().sendCode(phone:phone);deadline=Date().timeIntervalSince1970+60;notice=L("验证码已发送，请查看短信") }
            catch { account.error=error.localizedDescription }
        }
    }
}


struct AccountPasswordView: View {
    let session: AccountSession
    @EnvironmentObject private var account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("accountCodeDeadline") private var deadline = 0.0
    @State private var code = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var sending = false
    @State private var saved = false

    private var busy: Bool { sending || account.busy }
    private var canSave: Bool { code.count == 6 && password.count >= 6 && password == confirmation }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(L("手机号"), value: session.maskedPhone)
                    HStack {
                        TextField(L("6 位验证码"), text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .onChange(of: code) { value in
                                code = String(AppLocalization.asciiDigits(value).prefix(6))
                            }
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let seconds = max(0, Int(ceil(deadline - context.date.timeIntervalSince1970)))
                            Button(seconds > 0 ? L("{0} 秒", seconds) : L("获取验证码")) {
                                Task { await sendCode() }
                            }
                            .disabled(seconds > 0)
                        }
                    }
                    SecureField(L("设置新密码（至少 6 位）"), text: $password)
                        .textContentType(.newPassword)
                    SecureField(L("再次输入新密码"), text: $confirmation)
                        .textContentType(.newPassword)
                } footer: {
                    Text(L("请使用当前手机号收到的短信验证码。"))
                }
                .disabled(busy)

                if !confirmation.isEmpty && password != confirmation {
                    Text(L("两次输入的密码不一致")).foregroundStyle(.red)
                }
                if let error = account.error {
                    Text(error).foregroundStyle(.red)
                }
                Button {
                    Task { await savePassword() }
                } label: {
                    HStack {
                        Text(L("保存密码"))
                        if account.busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy || !canSave || saved)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L("设置或修改密码"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("取消")) { dismiss() }.disabled(busy)
                }
            }
            .alert(L("密码已保存，可使用新密码登录。"), isPresented: $saved) {
                Button(L("完成")) { dismiss() }
            }
        }
        .tint(Palette.green)
        .interactiveDismissDisabled(busy)
    }

    private func sendCode() async {
        guard !busy, deadline <= Date().timeIntervalSince1970, account.session == session else { return }
        sending = true
        account.error = nil
        defer { sending = false }
        do {
            try await AccountAPI().sendCode(phone: session.phone)
            deadline = Date().timeIntervalSince1970 + 60
        } catch {
            account.error = error.localizedDescription
        }
    }

    private func savePassword() async {
        guard !busy, canSave, account.session == session else { return }
        if await account.setPassword(phone: session.phone, code: code, password: password) {
            code = ""
            password = ""
            confirmation = ""
            saved = true
        }
    }
}

struct AccountDeletionView: View {
    let session: AccountSession
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var garden: GardenStore
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var sending = false
    @State private var deadline = Date.distantPast
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(L("注销后，共用手机号账号将永久失效。爪印花园的云备份、照片、信件、公开纪念碑、投稿和本机账号资料将删除。使用同一账号登录的其他应用也会退出。"))
                    LabeledContent(L("手机号"), value: session.maskedPhone)
                }
                if !account.needsDeletionCleanup {
                    Section {
                        HStack {
                            TextField(L("6 位验证码"), text: $code)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .onChange(of: code) { value in
                                    let sanitized = String(AppLocalization.asciiDigits(value).prefix(6))
                                    if sanitized != value { code = sanitized }
                                }
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let seconds = max(0, Int(ceil(deadline.timeIntervalSince(context.date))))
                                Button(seconds > 0 ? L("{0} 秒", seconds) : L("获取验证码")) {
                                    Task { await sendCode() }
                                }
                                .disabled(seconds > 0 || sending || account.busy)
                            }
                        }
                    }
                }
                if let error = account.error { Text(error).foregroundStyle(.red) }
                Section {
                    Button(role: .destructive) { confirm = true } label: {
                        if account.busy { ProgressView() }
                        else { Text(L(account.needsDeletionCleanup ? "重试本机清理" : "注销账号")) }
                    }
                    .disabled(sending || account.busy || garden.isSyncing || (!account.needsDeletionCleanup && code.count != 6))
                }
            }
            .navigationTitle(L("注销账号"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("取消")) { dismiss() }.disabled(account.busy || sending)
                }
            }
            .alert(L("确认永久注销账号？"), isPresented: $confirm) {
                Button(L("取消"), role: .cancel) { }
                Button(L("确认注销"), role: .destructive) {
                    Task {
                        if await account.deleteAccount(code: code, garden: garden) { dismiss() }
                    }
                }
            } message: {
                Text(L("注销无法撤销。请确认你已保存需要保留的照片和信件。"))
            }
        }
        .tint(Palette.green)
        .interactiveDismissDisabled(account.busy || sending)
    }

    private func sendCode() async {
        guard !sending, !account.busy, deadline <= .now else { return }
        sending = true
        account.error = nil
        defer { sending = false }
        do {
            try await AccountAPI().sendCode(phone: session.phone)
            deadline = .now.addingTimeInterval(120)
        } catch {
            account.error = error.localizedDescription
        }
    }
}
