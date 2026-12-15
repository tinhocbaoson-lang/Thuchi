import SwiftUI
import UIKit
import Charts
import UniformTypeIdentifiers
import LocalAuthentication
import UserNotifications
import VisionKit
import Vision
import PhotosUI
import Security

let green = Color(red: 0.12, green: 0.54, blue: 0.36)
let vi = Locale(identifier: "vi_VN")
func vnd(_ v: Int) -> String { v.formatted(.number.locale(vi)) + " ₫" }
func sum(_ a: [Tx], income: Bool) -> Int { a.filter { $0.isIncome == income }.reduce(0) { $0 + $1.amount } }

let palette: [Color] = [.orange, .blue, .brown, .yellow, .pink, .indigo, .red, .purple, .mint, .teal, .cyan, .gray, green]

struct Cat: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var icon: String
    var colorIndex: Int
    var isIncome: Bool
    var color: Color { palette[colorIndex % palette.count] }
}

let defaultCats: [Cat] = {
    func c(_ n: String, _ i: String, _ k: Int, _ inc: Bool = false) -> Cat { Cat(name: n, icon: i, colorIndex: k, isIncome: inc) }
    return [c("Ăn uống", "fork.knife", 0), c("Đi lại", "car.fill", 1), c("Nhà cửa", "house.fill", 2),
            c("Hoá đơn", "bolt.fill", 3), c("Mua sắm", "bag.fill", 4), c("Quần áo", "tshirt.fill", 5),
            c("Sức khoẻ", "cross.case.fill", 6), c("Giáo dục", "book.fill", 7), c("Con cái", "figure.and.child.holdinghands", 8),
            c("Giải trí", "gamecontroller.fill", 9), c("Giao lưu", "gift.fill", 10), c("Khác", "ellipsis.circle.fill", 11),
            c("Lương", "banknote.fill", 12, true), c("Thưởng", "star.fill", 0, true), c("Bán hàng", "storefront.fill", 1, true),
            c("Được cho", "gift.fill", 4, true), c("Khác", "ellipsis.circle.fill", 11, true)]
}()

@MainActor func cat(_ name: String, income: Bool) -> Cat {
    Store.shared.list(income).first { $0.name == name } ?? Cat(name: name, icon: "tag.fill", colorIndex: 11, isIncome: income)
}

func persist<T: Encodable>(_ v: T, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key) }
func load<T: Decodable>(_ key: String) -> T? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
}

struct Rule: Codable, Identifiable {
    var id = UUID()
    var tx: Tx
    var day: Int
    var next: Date
}

struct Backup: Codable { var items: [Tx]; var cats: [Cat]; var budgets: [String: Int]; var rules: [Rule]; var photos: [String: Data]? = nil }

func nextMonth(_ d: Date, day: Int) -> Date {
    let cal = Calendar.current
    let start = cal.date(from: cal.dateComponents([.year, .month], from: d)) ?? d
    let m = cal.date(byAdding: .month, value: 1, to: start) ?? d
    let n = cal.range(of: .day, in: .month, for: m)?.count ?? 28
    return cal.date(byAdding: .day, value: min(day, n) - 1, to: m) ?? m
}

struct Tx: Identifiable, Codable, Equatable {
    var id = UUID()
    var isIncome: Bool
    var amount: Int
    var category: String
    var note: String
    var date: Date
    var photo: String? = nil
}

@MainActor final class Store: ObservableObject {
    static let shared = Store()
    private let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("tx.json")
    @Published var items: [Tx] = [] { didSet { save() } }
    @Published var budgets: [String: Int] = [:] {
        didSet { persist(budgets, "budgets") }
    }
    @Published var cats: [Cat] = defaultCats { didSet { persist(cats, "cats") } }
    @Published var rules: [Rule] = [] { didSet { persist(rules, "rules") } }
    @Published var month = Date()

    init() {
        if let d = try? Data(contentsOf: url), let v = try? JSONDecoder().decode([Tx].self, from: d) { items = v }
        if let d = UserDefaults.standard.data(forKey: "budgets"), let b = try? JSONDecoder().decode([String: Int].self, from: d) { budgets = b }
        let old = UserDefaults.standard.integer(forKey: "budget")
        if budgets["_total"] == nil && old > 0 { budgets["_total"] = old }
        if let v: [Cat] = load("cats") { cats = v }
        if let v: [Rule] = load("rules") { rules = v }
    }
    private func save() {
        let snap = items, url = url
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(snap) { try? d.write(to: url, options: .atomic) }
        }
    }
    var monthItems: [Tx] { items.filter { Calendar.current.isDate($0.date, equalTo: month, toGranularity: .month) } }
    func shift(_ n: Int) { month = Calendar.current.date(byAdding: .month, value: n, to: month) ?? month }
    func upsert(_ t: Tx) {
        if let i = items.firstIndex(where: { $0.id == t.id }) { items[i] = t } else { items.append(t) }
    }
    func delete(_ ids: [UUID]) {
        items.filter { ids.contains($0.id) }.forEach { deletePhoto($0.photo) }
        items.removeAll { ids.contains($0.id) }
    }
    func list(_ income: Bool) -> [Cat] { cats.filter { $0.isIncome == income } }
    var yearItems: [Tx] { items.filter { Calendar.current.isDate($0.date, equalTo: month, toGranularity: .year) } }

    func moveCat(income: Bool, from: IndexSet, to: Int) {
        var sub = list(income)
        sub.move(fromOffsets: from, toOffset: to)
        cats = cats.filter { $0.isIncome != income } + sub
    }

    func saveCat(_ c: Cat, oldName: String) {
        var c = c
        c.name = c.name.trimmingCharacters(in: .whitespaces)
        guard let i = cats.firstIndex(where: { $0.id == c.id }) else { cats.append(c); return }
        cats[i] = c
        if !oldName.isEmpty && oldName != c.name {
            var all = items
            for j in all.indices where all[j].isIncome == c.isIncome && all[j].category == oldName { all[j].category = c.name }
            items = all
            if !c.isIncome { budgets[c.name] = budgets[oldName]; budgets[oldName] = nil }
        }
    }

    func applyRules() {
        let now = Date()
        var rs = rules, added: [Tx] = []
        for i in rs.indices {
            while rs[i].next <= now {
                var t = rs[i].tx
                t.id = UUID(); t.date = rs[i].next; t.photo = nil
                added.append(t)
                rs[i].next = nextMonth(rs[i].next, day: rs[i].day)
            }
        }
        if !added.isEmpty { items += added; rules = rs }
    }

    func backupFile() -> URL? {
        var photos: [String: Data] = [:]
        for t in items {
            if let n = t.photo, let d = try? Data(contentsOf: photoDir.appendingPathComponent(n)) { photos[n] = d }
        }
        guard let d = try? JSONEncoder().encode(Backup(items: items, cats: cats, budgets: budgets, rules: rules, photos: photos)) else { return nil }
        let f = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThuChi-saoluu-" + Date().formatted(.iso8601.year().month().day()) + ".json")
        return (try? d.write(to: f)) != nil ? f : nil
    }

    func restore(_ d: Data) -> Bool {
        guard let b = try? JSONDecoder().decode(Backup.self, from: d) else { return false }
        for (n, d) in b.photos ?? [:] { try? d.write(to: photoDir.appendingPathComponent(n)) }
        items = b.items; cats = b.cats; budgets = b.budgets; rules = b.rules
        return true
    }
}

@main
struct ThuChiApp: App {
    @StateObject var store = Store.shared
    @Environment(\.scenePhase) var phase
    @AppStorage("lock") var lockOn = false
    @State var locked = UserDefaults.standard.bool(forKey: "lock")

    var body: some Scene {
        WindowGroup {
            TabView {
                EntryView().tabItem { Label("Nhập vào", systemImage: "square.and.pencil") }
                CalendarView().tabItem { Label("Lịch", systemImage: "calendar") }
                ReportView().tabItem { Label("Báo cáo", systemImage: "chart.pie.fill") }
                BudgetView().tabItem { Label("Ngân sách", systemImage: "wallet.pass.fill") }
                OtherView().tabItem { Label("Khác", systemImage: "ellipsis") }
            }
            .tint(green)
            .environmentObject(store)
            .environment(\.locale, vi)
            .overlay { if locked { LockView { locked = false } } }
            .onAppear { store.applyRules() }
            .onChange(of: phase) { p in
                if p == .background && lockOn { locked = true }
                if p == .active { store.applyRules() }
            }
        }
    }
}

// MARK: - Thành phần dùng chung

struct MonthBar: View {
    @EnvironmentObject var store: Store
    var yearly = false
    var body: some View {
        HStack {
            Button { store.shift(yearly ? -12 : -1) } label: { Image(systemName: "chevron.left").padding(8) }
            Spacer()
            Text(yearly ? "Năm " + store.month.formatted(.dateTime.year()) : store.month.formatted(.dateTime.month(.twoDigits).year()))
                .font(.headline.monospacedDigit())
            Spacer()
            Button { store.shift(yearly ? 12 : 1) } label: { Image(systemName: "chevron.right").padding(8) }
        }
        .buttonStyle(.borderless)
        .background(Color.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct CatIcon: View {
    let c: Cat
    var size: CGFloat = 36
    var body: some View {
        Image(systemName: c.icon)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(c.color)
            .frame(width: size, height: size)
            .background(c.color.opacity(0.15), in: Circle())
    }
}

struct Stat: View {
    let title: String; let value: Int; let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(vnd(value)).font(.subheadline.bold().monospacedDigit()).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Nhập vào (cũng dùng để sửa)

struct EntryView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    var editing: Tx? = nil
    @State private var isIncome = false
    @State private var date = Date()
    @State private var note = ""
    @State private var amount = ""
    @State private var category = "Ăn uống"
    @State private var repeatMonthly = false
    @State private var scanning = false
    @State private var pickingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var busy = false
    @State private var scanMsg: String?
    @State private var photo: UIImage?
    @State private var photoChanged = false
    @State private var ocr = true
    @State private var viewingPhoto = false
    @State private var aiText = ""
    @State private var aiBusy = false
    @State private var saved = false
    @FocusState private var focused: Bool

    var value: Int { Int(amount.filter(\.isNumber)) ?? 0 }
    var cats: [Cat] { store.list(isIncome) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if editing == nil {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles").foregroundStyle(.orange)
                            TextField("Nhập nhanh: trưa nay ăn phở 55k", text: $aiText)
                                .submitLabel(.send).onSubmit { runAI() }
                            if aiBusy {
                                ProgressView()
                            } else if !aiText.isEmpty {
                                Button { runAI() } label: { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                            }
                        }
                        .padding(10)
                        .background(Color.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Picker("Loại", selection: $isIncome) {
                        Text("Tiền chi").tag(false)
                        Text("Tiền thu").tag(true)
                    }.pickerStyle(.segmented)
                    if let m = scanMsg {
                        Label(m, systemImage: "doc.text.viewfinder").font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(Color.yellow.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                    }
                    HStack {
                        Text("Ngày").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        Button { date = Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date } label: { Image(systemName: "chevron.left") }
                        DatePicker("Ngày", selection: $date, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                        Button { date = Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date } label: { Image(systemName: "chevron.right") }
                        Spacer()
                    }
                    HStack {
                        Text("Ghi chú").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        TextField("Chưa nhập", text: $note)
                    }
                    HStack {
                        Text(isIncome ? "Tiền thu" : "Tiền chi").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        TextField("0", text: $amount)
                            .keyboardType(.numberPad).focused($focused)
                            .font(.title.bold().monospacedDigit())
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                            .onChange(of: amount) { v in
                                let n = Int(v.filter(\.isNumber)) ?? 0
                                let f = n > 0 ? n.formatted(.number.locale(vi)) : ""
                                if f != v { amount = f }
                            }
                        Text("₫").font(.title3.bold())
                    }
                    HStack(spacing: 12) {
                        Text("Ảnh").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        if let p = photo {
                            Image(uiImage: p).resizable().scaledToFill()
                                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                                .onTapGesture { viewingPhoto = true }
                            Button(role: .destructive) { photo = nil; photoChanged = true } label: { Image(systemName: "trash") }
                        }
                        Menu {
                            Button {
                                ocr = false
                                if VNDocumentCameraViewController.isSupported { scanning = true }
                            } label: { Label("Chụp ảnh", systemImage: "camera") }
                            Button { ocr = false; pickingPhoto = true } label: { Label("Chọn từ thư viện", systemImage: "photo") }
                        } label: { Label(photo == nil ? "Đính kèm ảnh" : "Đổi ảnh", systemImage: "paperclip") }
                        Spacer()
                    }
                    Divider()
                    Text("Danh mục").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(cats, id: \.name) { c in
                            Button { category = c.name } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: c.icon).font(.title2).foregroundStyle(c.color)
                                    Text(c.name).font(.caption).foregroundStyle(Color.primary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, minHeight: 72)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(category == c.name ? green : Color.clear, lineWidth: 2.5))
                            }
                        }
                        NavigationLink { CategoryList(income: isIncome) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: "slider.horizontal.3").font(.title2).foregroundStyle(Color.secondary)
                                Text("Chỉnh sửa").font(.caption).foregroundStyle(Color.primary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 72)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                        }
                    }
                    if editing == nil {
                        Toggle("Lặp lại hằng tháng", isOn: $repeatMonthly).tint(green)
                    }
                    Button(action: save) {
                        Text(editing == nil ? (isIncome ? "Nhập khoản thu" : "Nhập khoản chi") : "Lưu thay đổi")
                            .font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(value > 0 ? green : Color.gray.opacity(0.4), in: Capsule())
                    }
                    .disabled(value == 0).padding(.top, 6)
                    if saved {
                        Label("Đã lưu", systemImage: "checkmark.circle.fill").foregroundStyle(green).transition(.opacity)
                    }
                }.padding()
            }
            .navigationTitle(editing == nil ? "Nhập vào" : "Sửa giao dịch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if editing != nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                }
                if editing == nil {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Menu {
                            Button {
                                ocr = true
                                if VNDocumentCameraViewController.isSupported { scanning = true } else { scanMsg = "Máy này không hỗ trợ quét tài liệu." }
                            } label: { Label("Chụp hoá đơn", systemImage: "camera") }
                            Button { ocr = true; pickingPhoto = true } label: { Label("Chọn ảnh hoá đơn", systemImage: "photo") }
                        } label: { Label("Quét", systemImage: "doc.text.viewfinder").labelStyle(.titleAndIcon) }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Xong") { focused = false } }
            }
            .fullScreenCover(isPresented: $scanning) {
                DocScanner { imgs in
                    scanning = false
                    Task { await process(imgs) }
                }.ignoresSafeArea()
            }
            .sheet(isPresented: $viewingPhoto) { PhotoViewer(image: photo) }
            .photosPicker(isPresented: $pickingPhoto, selection: $photoItem, matching: .images)
            .onChange(of: photoItem) { item in
                guard let item else { return }
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { await process([img]) }
                    photoItem = nil
                }
            }
            .overlay {
                if busy {
                    ProgressView("Đang đọc hoá đơn…").padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .onChange(of: isIncome) { _ in
                if !cats.contains(where: { $0.name == category }), let f = cats.first { category = f.name }
            }
            .onAppear {
                if let t = editing {
                    isIncome = t.isIncome; date = t.date; note = t.note; category = t.category
                    amount = t.amount.formatted(.number.locale(vi))
                    photo = loadPhoto(t.photo)
                }
            }
        }
    }

    func runAI() {
        let text = aiText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !aiBusy else { return }
        guard let key = Keychain.get("apikey"), !key.isEmpty else {
            scanMsg = "Chưa có khoá API. Vào Khác → Trợ lý AI để nhập."
            return
        }
        aiBusy = true
        focused = false
        Task {
            do {
                let e = try await askAI(text, key: key, income: store.list(true).map(\.name), expense: store.list(false).map(\.name))
                isIncome = e.isIncome
                if e.amount > 0 { amount = e.amount.formatted(.number.locale(vi)) }
                if store.list(e.isIncome).contains(where: { $0.name == e.category }) { category = e.category }
                note = e.note
                if let d = aiDateFormatter.date(from: e.date) { date = d }
                scanMsg = "AI đã điền sẵn. Kiểm tra lại rồi bấm Nhập."
                aiText = ""
            } catch {
                scanMsg = "AI lỗi: " + error.localizedDescription
            }
            aiBusy = false
        }
    }

    @MainActor func process(_ imgs: [UIImage]) async {
        guard !imgs.isEmpty else { return }
        let ups = imgs.map(upright)
        photo = stitch(ups); photoChanged = true
        guard ocr else { return }
        busy = true
        let lines = await recognize(ups)
        let g = parseReceipt(lines)
        busy = false
        isIncome = false
        if let a = g.amount { amount = a.formatted(.number.locale(vi)) }
        if let d = g.date { date = d }
        if let n = g.note, note.isEmpty { note = n }
        var parts: [String] = []
        if let a = g.amount { parts.append(vnd(a)) }
        if let d = g.date {
            let day = d.formatted(.dateTime.day().month(.twoDigits).year().locale(vi))
            let hm = d.formatted(.dateTime.hour().minute().locale(vi))
            parts.append("ngày " + day + " " + hm)
        }
        if parts.isEmpty {
            scanMsg = "Không đọc được số tiền hay ngày trên hoá đơn, bạn hãy nhập tay."
        } else {
            var msg = "Đã đọc: " + parts.joined(separator: " · ") + "."
            msg += g.amount == nil ? " Chưa thấy số tiền, hãy nhập tay." : " Kiểm tra lại và chọn danh mục."
            if g.date == nil { msg += " Chưa thấy ngày, giữ ngày đang chọn." }
            scanMsg = msg
        }
    }

    func save() {
        var t = editing ?? Tx(isIncome: isIncome, amount: 0, category: category, note: "", date: date)
        t.isIncome = isIncome; t.amount = value; t.category = category
        t.note = note.trimmingCharacters(in: .whitespaces); t.date = date
        if photoChanged {
            deletePhoto(t.photo)
            t.photo = photo.flatMap(savePhoto)
        }
        store.upsert(t)
        if repeatMonthly && editing == nil {
            let d = Calendar.current.component(.day, from: date)
            var tmpl = t; tmpl.photo = nil
            store.rules.append(Rule(tx: tmpl, day: d, next: nextMonth(date, day: d)))
            store.applyRules()
            repeatMonthly = false
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if editing != nil { dismiss(); return }
        amount = ""; note = ""; focused = false; scanMsg = nil; photo = nil; photoChanged = false
        withAnimation { saved = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { saved = false } }
    }
}

// MARK: - Sổ giao dịch

struct TxRow: View {
    let t: Tx
    var showDate = false

    var subtitle: String {
        var parts: [String] = []
        if showDate { parts.append(t.date.formatted(.dateTime.day().month().year().locale(vi))) }
        parts.append(t.date.formatted(.dateTime.hour().minute().locale(vi)))
        var s = parts.joined(separator: " ")
        if !t.note.isEmpty { s += " · " + t.note }
        return s
    }

    var body: some View {
        let c = cat(t.category, income: t.isIncome)
        HStack(spacing: 12) {
            CatIcon(c: c)
            VStack(alignment: .leading) {
                HStack(spacing: 4) {
                    Text(t.category).fontWeight(.semibold)
                    if t.photo != nil { Image(systemName: "paperclip").font(.caption).foregroundStyle(.secondary) }
                }
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text((t.isIncome ? "+" : "−") + vnd(t.amount))
                .fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(t.isIncome ? green : Color.red)
        }
    }
}

struct BookView: View {
    @EnvironmentObject var store: Store
    @State private var query = ""
    @State private var editing: Tx?

    var body: some View {
        let items = store.monthItems
        let inc = sum(items, income: true), exp = sum(items, income: false)
        let shown = (query.isEmpty ? items : items.filter {
            $0.note.localizedCaseInsensitiveContains(query) || $0.category.localizedCaseInsensitiveContains(query)
        }).sorted { $0.date > $1.date }
        let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }

        Group {
            List {
                Section {
                    MonthBar()
                    HStack {
                        Stat(title: "Thu", value: inc, color: green)
                        Stat(title: "Chi", value: exp, color: .red)
                        Stat(title: "Còn lại", value: inc - exp, color: .primary)
                    }
                }
                if days.isEmpty {
                    Text(query.isEmpty ? "Chưa có giao dịch tháng này. Vào tab Nhập vào để ghi khoản đầu tiên." : "Không tìm thấy giao dịch phù hợp.")
                        .foregroundStyle(.secondary)
                }
                ForEach(days, id: \.key) { day in
                    Section {
                        ForEach(day.value) { t in
                            TxRow(t: t).contentShape(Rectangle()).onTapGesture { editing = t }
                        }
                        .onDelete { idx in store.delete(idx.map { day.value[$0].id }) }
                    } header: {
                        HStack {
                            Text(day.key.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(vi)))
                            Spacer()
                            Text(vnd(sum(day.value, income: true) - sum(day.value, income: false))).monospacedDigit()
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Tìm ghi chú, danh mục")
            .navigationTitle("Sổ thu chi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button { printReport(month: store.month, items: items, inc: inc, exp: exp) } label: {
                        Label("In báo cáo tháng", systemImage: "printer")
                    }
                    Button { exportCSV(month: store.month, items: items) } label: {
                        Label("Xuất file Excel (CSV)", systemImage: "square.and.arrow.up")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .disabled(items.isEmpty)
            }
            .sheet(item: $editing) { t in EntryView(editing: t).environmentObject(store) }
        }
    }
}

// MARK: - Lịch

func short(_ v: Int) -> String { v.formatted(.number.notation(.compactName).locale(vi)) }

struct DayCell: View {
    let date: Date; let inc: Int; let exp: Int; let selected: Bool
    var body: some View {
        let today = Calendar.current.isDateInToday(date)
        let l = Lunar.convert(date)
        let special = l.day == 1 || l.day == 15
        VStack(spacing: 1) {
            Text(String(Calendar.current.component(.day, from: date)))
                .font(.subheadline.weight(today ? .bold : .regular))
                .foregroundStyle(today ? green : Color.primary)
            Text(l.day == 1 ? "\(l.day)/\(l.month)" + (l.leap ? "N" : "") : String(l.day))
                .font(.system(size: 9, weight: special ? .bold : .regular))
                .foregroundStyle(special ? Color.red : Color.secondary)
            Text(inc > 0 ? short(inc) : " ").font(.system(size: 9).monospacedDigit()).foregroundStyle(green)
            Text(exp > 0 ? short(exp) : " ").font(.system(size: 9).monospacedDigit()).foregroundStyle(.red)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, minHeight: 64)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.yellow.opacity(0.3) : Color.clear))
        .contentShape(Rectangle())
    }
}

struct CalendarView: View {
    @EnvironmentObject var store: Store
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var editing: Tx?

    var body: some View {
        let cal = Calendar.current
        let byDay = Dictionary(grouping: store.monthItems) { cal.startOfDay(for: $0.date) }
        let first = cal.date(from: cal.dateComponents([.year, .month], from: store.month)) ?? store.month
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) + 5) % 7
        let days: [Date?] = Array(repeating: nil, count: lead) + (0..<count).map { cal.date(byAdding: .day, value: $0, to: first) }
        let dayItems = (byDay[selected] ?? []).sorted { $0.date > $1.date }

        NavigationStack {
            List {
                Section {
                    MonthBar()
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                        ForEach(["T2", "T3", "T4", "T5", "T6", "T7", "CN"], id: \.self) { w in
                            Text(w).font(.caption2.bold()).foregroundStyle(w == "CN" ? Color.red : Color.secondary)
                        }
                        ForEach(days.indices, id: \.self) { i in
                            if let d = days[i] {
                                let list = byDay[d] ?? []
                                DayCell(date: d, inc: sum(list, income: true), exp: sum(list, income: false), selected: d == selected)
                                    .onTapGesture { selected = d }
                            } else {
                                Color.clear.frame(height: 64)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    let l = Lunar.convert(selected)
                    HStack {
                        Image(systemName: "moon.stars.fill").foregroundStyle(.orange)
                        Text("Âm lịch: \(l.day)/\(l.month)" + (l.leap ? " nhuận" : "") + " năm " + Lunar.canChi(l.year))
                        Spacer()
                        if let h = Lunar.holiday(l.day, l.month, leap: l.leap) { Text(h).bold().foregroundStyle(.red) }
                    }
                    .font(.subheadline)
                    if dayItems.isEmpty {
                        Text("Không có giao dịch ngày này.").foregroundStyle(.secondary)
                    }
                    ForEach(dayItems) { t in
                        TxRow(t: t).contentShape(Rectangle()).onTapGesture { editing = t }
                    }
                    .onDelete { idx in store.delete(idx.map { dayItems[$0].id }) }
                } header: {
                    HStack {
                        Text(selected.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(vi)))
                        Spacer()
                        Text(vnd(sum(dayItems, income: true) - sum(dayItems, income: false))).monospacedDigit()
                    }
                }
            }
            .navigationTitle("Lịch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Hôm nay") {
                    store.month = Date()
                    selected = Calendar.current.startOfDay(for: Date())
                }
            }
            .onChange(of: store.month) { m in
                if !Calendar.current.isDate(selected, equalTo: m, toGranularity: .month) {
                    selected = Calendar.current.startOfDay(for: m)
                }
            }
            .sheet(item: $editing) { t in EntryView(editing: t).environmentObject(store) }
        }
    }
}

// MARK: - Báo cáo

struct Slice: Identifiable { let c: Cat; let total: Int; var id: String { c.name } }

struct Donut: View {
    let slices: [Slice]; let total: Int; let label: String
    var body: some View {
        ZStack {
            ForEach(slices.indices, id: \.self) { i in
                let start = Double(slices[..<i].reduce(0) { $0 + $1.total }) / Double(total)
                let end = start + Double(slices[i].total) / Double(total)
                Circle().trim(from: start, to: end)
                    .stroke(slices[i].c.color, style: StrokeStyle(lineWidth: 46))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(vnd(total)).font(.headline.monospacedDigit())
            }
        }
        .padding(30).frame(height: 270).frame(maxWidth: .infinity)
    }
}

struct ReportView: View {
    @EnvironmentObject var store: Store
    @State private var income = false
    @State private var yearly = false
    @State private var editing: Tx?

    var body: some View {
        let items = yearly ? store.yearItems : store.monthItems
        let inc = sum(items, income: true), exp = sum(items, income: false)
        let slices = Dictionary(grouping: items.filter { $0.isIncome == income }, by: \.category)
            .map { Slice(c: cat($0.key, income: income), total: $0.value.reduce(0) { $0 + $1.amount }) }
            .sorted { $0.total > $1.total }
        let all = max(slices.reduce(0) { $0 + $1.total }, 1)
        let detail = items.filter { $0.isIncome == income }.sorted { $0.date > $1.date }

        NavigationStack {
            List {
                Section {
                    MonthBar(yearly: yearly)
                    HStack {
                        Stat(title: "Chi tiêu", value: -exp, color: .red)
                        Stat(title: "Thu nhập", value: inc, color: green)
                        Stat(title: "Thu chi", value: inc - exp, color: .primary)
                    }
                }
                if yearly {
                    Section("Thu chi 12 tháng") { YearChart(items: items) }
                }
                Section {
                    Picker("Loại", selection: $income) {
                        Text("Chi tiêu").tag(false)
                        Text("Thu nhập").tag(true)
                    }.pickerStyle(.segmented)
                    if slices.isEmpty {
                        Text("Chưa có dữ liệu tháng này").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 40)
                    } else {
                        Donut(slices: slices, total: all, label: income ? "Thu nhập" : "Chi tiêu")
                        ForEach(slices) { s in
                            NavigationLink { TxListView(category: s.c.name, income: income, yearly: yearly) } label: {
                            HStack(spacing: 12) {
                                CatIcon(c: s.c, size: 32)
                                Text(s.c.name)
                                Spacer()
                                Text(vnd(s.total)).monospacedDigit()
                                Text("\(Double(s.total) / Double(all) * 100, specifier: "%.1f")%")
                                    .font(.caption).foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                            }
                            }
                        }
                    }
                }
                if !detail.isEmpty {
                    Section(income ? "Danh sách thu" : "Danh sách chi") {
                        ForEach(detail) { t in
                            TxRow(t: t, showDate: true).contentShape(Rectangle()).onTapGesture { editing = t }
                        }
                        .onDelete { idx in store.delete(idx.map { detail[$0].id }) }
                    }
                }
            }
            .sheet(item: $editing) { t in EntryView(editing: t).environmentObject(store) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Kỳ", selection: $yearly) {
                        Text("Hằng tháng").tag(false)
                        Text("Hằng năm").tag(true)
                    }.pickerStyle(.segmented).frame(width: 220)
                }
            }
        }
    }
}

// MARK: - Ngân sách

struct BudgetRow: View {
    let c: Cat; let budget: Int; let spent: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                CatIcon(c: c, size: 32)
                Text(c.name).fontWeight(.semibold)
                Spacer()
                if budget > 0 {
                    Text(budget >= spent ? "Còn lại " + vnd(budget - spent) : "Vượt " + vnd(spent - budget))
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(budget >= spent ? Color.primary : Color.red)
                } else {
                    Text("Chạm để đặt").font(.caption).foregroundStyle(.secondary)
                }
            }
            if budget > 0 {
                ProgressView(value: Double(min(spent, budget)), total: Double(budget))
                    .tint(spent > budget ? Color.red : spent * 10 > budget * 8 ? Color.orange : c.color)
                HStack {
                    Text("Ngân sách " + vnd(budget))
                    Spacer()
                    Text("Đã chi " + vnd(spent))
                }.font(.caption).foregroundStyle(.secondary)
            } else if spent > 0 {
                Text("Đã chi " + vnd(spent)).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

struct BudgetView: View {
    @EnvironmentObject var store: Store
    @State private var key: String?
    @State private var text = ""

    var body: some View {
        let exp = store.monthItems.filter { !$0.isIncome }
        NavigationStack {
            List {
                Section { MonthBar() }
                Section {
                    BudgetRow(c: Cat(name: "Tổng ngân sách", icon: "wallet.pass.fill", colorIndex: 12, isIncome: false),
                              budget: store.budgets["_total"] ?? 0, spent: exp.reduce(0) { $0 + $1.amount })
                        .contentShape(Rectangle()).onTapGesture { ask("_total") }
                }
                Section("Theo danh mục") {
                    ForEach(store.list(false)) { c in
                        BudgetRow(c: c, budget: store.budgets[c.name] ?? 0,
                                  spent: exp.filter { $0.category == c.name }.reduce(0) { $0 + $1.amount })
                            .contentShape(Rectangle()).onTapGesture { ask(c.name) }
                    }
                }
            }
            .navigationTitle("Ngân sách")
            .navigationBarTitleDisplayMode(.inline)
            .alert("Ngân sách mỗi tháng", isPresented: Binding(get: { key != nil }, set: { if !$0 { key = nil } })) {
                TextField("Số tiền (₫), để trống để tắt", text: $text).keyboardType(.numberPad)
                Button("Lưu") { if let k = key { store.budgets[k] = Int(text.filter(\.isNumber)) ?? 0 } }
                Button("Huỷ", role: .cancel) {}
            }
        }
    }

    func ask(_ k: String) {
        let b = store.budgets[k] ?? 0
        text = b > 0 ? String(b) : ""
        key = k
    }
}

// MARK: - In và xuất file

func topVC() -> UIViewController? {
    var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
    while let p = top?.presentedViewController { top = p }
    return top
}

func exportCSV(month: Date, items: [Tx]) {
    func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    var csv = "\u{FEFF}Ngày,Loại,Danh mục,Ghi chú,Số tiền\n"
    for t in items.sorted(by: { $0.date < $1.date }) {
        csv += [t.date.formatted(.dateTime.day().month().year().locale(vi)), t.isIncome ? "Thu" : "Chi",
                q(t.category), q(t.note), String(t.isIncome ? t.amount : -t.amount)].joined(separator: ",") + "\n"
    }
    let name = "ThuChi-" + month.formatted(.dateTime.month(.twoDigits).year()).replacingOccurrences(of: "/", with: "-") + ".csv"
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    guard (try? csv.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
    shareFile(file)
}

func printReport(month: Date, items: [Tx], inc: Int, exp: Int) {
    let title = "Báo cáo thu chi " + month.formatted(.dateTime.month(.wide).year().locale(vi))
    func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    func section(_ name: String, _ list: [Tx], _ color: String) -> String {
        if list.isEmpty { return "" }
        let total = max(list.reduce(0) { $0 + $1.amount }, 1)
        let grouped = Dictionary(grouping: list, by: \.category)
        var sums: [(name: String, value: Int)] = []
        for (k, v) in grouped { sums.append((name: k, value: v.reduce(0) { $0 + $1.amount })) }
        sums.sort { $0.value > $1.value }
        var catRows = ""
        for c in sums {
            let pct = String(format: "%.1f", Double(c.value) / Double(total) * 100)
            catRows += "<tr><td colspan='3'>" + esc(c.name) + "</td><td class='n'>" + vnd(c.value) + " (" + pct + "%)</td></tr>"
        }
        var rows = ""
        for t in list.sorted(by: { $0.date < $1.date }) {
            let day = t.date.formatted(.dateTime.day().month().year().locale(vi))
            rows += "<tr><td>" + day + "</td><td>" + esc(t.category) + "</td><td>" + esc(t.note) + "</td><td class='n'>" + vnd(t.amount) + "</td></tr>"
        }
        let head = "<tr><th>Ngày</th><th>Danh mục</th><th>Ghi chú</th><th class='n'>Số tiền</th></tr>"
        return "<h2 style='color:" + color + "'>" + name + " · " + vnd(total) + "</h2>"
            + "<h3>Theo danh mục</h3><table>" + catRows + "</table>"
            + "<h3>Danh sách chi tiết (" + String(list.count) + " giao dịch)</h3><table>" + head + rows + "</table>"
    }
    let html = """
    <html><head><meta charset='utf-8'><style>
    body{font-family:-apple-system,Helvetica;font-size:11pt;color:#111}
    h1{font-size:18pt;margin:0 0 4pt}
    h2{font-size:14pt;margin:18pt 0 4pt}
    h3{font-size:11pt;margin:10pt 0 2pt;color:#555}
    .sum{margin:0 0 8pt}
    table{width:100%;border-collapse:collapse}
    th,td{border-bottom:0.5pt solid #999;padding:4pt;text-align:left}
    .n{text-align:right;white-space:nowrap}
    </style></head><body>
    <h1>\(title)</h1>
    <p class='sum'>Tổng thu: \(vnd(inc)) &nbsp;·&nbsp; Tổng chi: \(vnd(exp)) &nbsp;·&nbsp; <b>Số dư: \(vnd(inc - exp))</b></p>
    \(section("Danh sách chi", items.filter { !$0.isIncome }, "#b42318"))
    \(section("Danh sách thu", items.filter { $0.isIncome }, "#1a7f37"))
    </body></html>
    """
    let info = UIPrintInfo(dictionary: nil)
    info.outputType = .general
    info.jobName = title
    let pc = UIPrintInteractionController.shared
    pc.printInfo = info
    pc.printFormatter = UIMarkupTextPrintFormatter(markupText: html)
    pc.present(animated: true)
}

func shareFile(_ file: URL) {
    guard let vc = topVC() else { return }
    let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
    share.popoverPresentationController?.sourceView = vc.view
    vc.present(share, animated: true)
}

// MARK: - Báo cáo năm

struct MonthSum: Identifiable { let m: Int; let inc: Int; let exp: Int; var id: Int { m } }

struct YearChart: View {
    let items: [Tx]
    var body: some View {
        let data = (1...12).map { m -> MonthSum in
            let l = items.filter { Calendar.current.component(.month, from: $0.date) == m }
            return MonthSum(m: m, inc: sum(l, income: true), exp: sum(l, income: false))
        }
        Chart(data) { s in
            BarMark(x: .value("Tháng", "T\(s.m)"), y: .value("Số tiền", s.inc))
                .foregroundStyle(by: .value("Loại", "Thu")).position(by: .value("Loại", "Thu"))
            BarMark(x: .value("Tháng", "T\(s.m)"), y: .value("Số tiền", s.exp))
                .foregroundStyle(by: .value("Loại", "Chi")).position(by: .value("Loại", "Chi"))
        }
        .chartForegroundStyleScale(["Thu": green, "Chi": Color.red])
        .chartYAxis {
            AxisMarks { v in
                AxisGridLine()
                AxisValueLabel { if let n = v.as(Int.self) { Text(short(n)) } }
            }
        }
        .frame(height: 220)
    }
}

// MARK: - Khác

struct OtherView: View {
    @EnvironmentObject var store: Store
    @AppStorage("lock") var lockOn = false
    @AppStorage("remind") var remindOn = false
    @AppStorage("remindMin") var remindMin = 21 * 60
    @State private var askRestore = false
    @State private var importing = false
    @State private var msg: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Dữ liệu") {
                    NavigationLink { BookView() } label: { Label("Sổ giao dịch & tìm kiếm", systemImage: "list.bullet.rectangle") }
                    NavigationLink { RuleList() } label: { Label("Giao dịch định kỳ", systemImage: "repeat") }
                    NavigationLink { CategoryList(income: false) } label: { Label("Danh mục chi", systemImage: "square.grid.2x2") }
                    NavigationLink { CategoryList(income: true) } label: { Label("Danh mục thu", systemImage: "square.grid.2x2") }
                    NavigationLink { AISettings() } label: { Label("Trợ lý AI (nhập nhanh)", systemImage: "sparkles") }
                }
                Section {
                    Button { if let f = store.backupFile() { shareFile(f) } } label: {
                        Label("Sao lưu dữ liệu", systemImage: "square.and.arrow.up.on.square")
                    }
                    Button(role: .destructive) { askRestore = true } label: {
                        Label("Khôi phục từ file sao lưu", systemImage: "arrow.counterclockwise")
                    }
                } header: { Text("Sao lưu") } footer: {
                    Text("Lưu file sao lưu vào ứng dụng Tệp, Google Drive hoặc gửi qua Zalo. Nên sao lưu mỗi tuần.")
                }
                Section("Bảo mật & nhắc nhở") {
                    Toggle("Khoá bằng Face ID / mật mã", isOn: $lockOn).tint(green)
                    Toggle("Nhắc ghi chi tiêu mỗi ngày", isOn: $remindOn).tint(green)
                    if remindOn {
                        DatePicker("Giờ nhắc", selection: Binding(
                            get: { Calendar.current.date(bySettingHour: remindMin / 60, minute: remindMin % 60, second: 0, of: Date()) ?? Date() },
                            set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); remindMin = (c.hour ?? 21) * 60 + (c.minute ?? 0) }
                        ), displayedComponents: .hourAndMinute)
                    }
                }
            }
            .navigationTitle("Khác")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: remindOn) { _ in scheduleReminder(on: remindOn, minutes: remindMin) }
            .onChange(of: remindMin) { _ in scheduleReminder(on: remindOn, minutes: remindMin) }
            .alert("Khôi phục dữ liệu?", isPresented: $askRestore) {
                Button("Chọn file sao lưu", role: .destructive) { importing = true }
                Button("Huỷ", role: .cancel) {}
            } message: { Text("Toàn bộ dữ liệu hiện tại sẽ được thay bằng dữ liệu trong file sao lưu.") }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url), store.restore(d) { msg = "Đã khôi phục dữ liệu" } else { msg = "File sao lưu không hợp lệ" }
            }
            .alert(msg ?? "", isPresented: Binding(get: { msg != nil }, set: { if !$0 { msg = nil } })) { Button("OK") {} }
        }
    }
}

func scheduleReminder(on: Bool, minutes: Int) {
    let center = UNUserNotificationCenter.current()
    center.removeAllPendingNotificationRequests()
    guard on else { return }
    center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
        guard ok else { return }
        let content = UNMutableNotificationContent()
        content.title = "Thu Chi"
        content.body = "Hôm nay bạn đã ghi lại chi tiêu chưa?"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: minutes / 60, minute: minutes % 60), repeats: true)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "daily", content: content, trigger: trigger))
    }
}

struct RuleList: View {
    @EnvironmentObject var store: Store
    var body: some View {
        List {
            if store.rules.isEmpty {
                Text("Chưa có giao dịch định kỳ. Khi nhập giao dịch, bật “Lặp lại hằng tháng” để tạo.").foregroundStyle(.secondary)
            }
            ForEach(store.rules) { r in
                VStack(alignment: .leading, spacing: 4) {
                    TxRow(t: r.tx)
                    Text("Ngày \(r.day) hằng tháng · lần tới " + r.next.formatted(date: .numeric, time: .omitted))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onDelete { store.rules.remove(atOffsets: $0) }
        }
        .navigationTitle("Giao dịch định kỳ")
        .navigationBarTitleDisplayMode(.inline)
    }
}

let iconChoices = ["fork.knife", "cup.and.saucer.fill", "cart.fill", "bag.fill", "car.fill", "bus.fill", "fuelpump.fill",
                   "airplane", "house.fill", "bolt.fill", "drop.fill", "wifi", "phone.fill", "tshirt.fill", "cross.case.fill",
                   "pills.fill", "book.fill", "graduationcap.fill", "figure.and.child.holdinghands", "pawprint.fill",
                   "gamecontroller.fill", "film.fill", "gift.fill", "heart.fill", "banknote.fill", "creditcard.fill",
                   "star.fill", "storefront.fill", "wrench.and.screwdriver.fill", "ellipsis.circle.fill"]

struct CategoryList: View {
    @EnvironmentObject var store: Store
    let income: Bool
    @State private var editing: Cat?
    var body: some View {
        List {
            ForEach(store.list(income)) { c in
                HStack {
                    CatIcon(c: c)
                    Text(c.name)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
                .onTapGesture { editing = c }
            }
            .onDelete { idx in
                let ids = idx.map { store.list(income)[$0].id }
                store.cats.removeAll { ids.contains($0.id) }
            }
            .onMove { store.moveCat(income: income, from: $0, to: $1) }
        }
        .navigationTitle(income ? "Danh mục thu" : "Danh mục chi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
            Button { editing = Cat(name: "", icon: "tag.fill", colorIndex: 0, isIncome: income) } label: { Image(systemName: "plus") }
        }
        .sheet(item: $editing) { c in CatEditor(cat: c).environmentObject(store) }
    }
}

struct CatEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var cat: Cat
    let original: String
    init(cat: Cat) { _cat = State(initialValue: cat); original = cat.name }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        CatIcon(c: cat, size: 44)
                        TextField("Tên danh mục", text: $cat.name)
                    }
                }
                Section("Màu") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 10) {
                        ForEach(palette.indices, id: \.self) { i in
                            Circle().fill(palette[i]).frame(width: 30, height: 30)
                                .overlay(Circle().stroke(Color.primary, lineWidth: cat.colorIndex == i ? 3 : 0))
                                .onTapGesture { cat.colorIndex = i }
                        }
                    }
                }
                Section("Biểu tượng") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        ForEach(iconChoices, id: \.self) { ic in
                            Image(systemName: ic).font(.title3)
                                .foregroundStyle(cat.icon == ic ? cat.color : Color.secondary)
                                .frame(width: 40, height: 40)
                                .background(cat.icon == ic ? cat.color.opacity(0.15) : Color.clear, in: Circle())
                                .onTapGesture { cat.icon = ic }
                        }
                    }
                }
            }
            .navigationTitle(original.isEmpty ? "Thêm danh mục" : "Sửa danh mục")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { store.saveCat(cat, oldName: original); dismiss() }
                        .disabled(cat.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Khoá Face ID

struct LockView: View {
    var unlock: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 48)).foregroundStyle(green)
            Text("Sổ thu chi đang khoá").font(.headline)
            Button("Mở khoá", action: auth).buttonStyle(.borderedProminent).tint(green)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .onAppear(perform: auth)
    }
    func auth() {
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Mở khoá sổ thu chi") { ok, _ in
            if ok { DispatchQueue.main.async { unlock() } }
        }
    }
}

// MARK: - Quét hoá đơn

struct DocScanner: UIViewControllerRepresentable {
    var onDone: ([UIImage]) -> Void
    func makeCoordinator() -> Coord { Coord(onDone: onDone) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}

    final class Coord: NSObject, VNDocumentCameraViewControllerDelegate {
        let onDone: ([UIImage]) -> Void
        init(onDone: @escaping ([UIImage]) -> Void) { self.onDone = onDone }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            onDone((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }
        func documentCameraViewControllerDidCancel(_ c: VNDocumentCameraViewController) { onDone([]) }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFailWithError error: Error) { onDone([]) }
    }
}

func upright(_ img: UIImage) -> UIImage {
    if img.imageOrientation == .up { return img }
    return UIGraphicsImageRenderer(size: img.size).image { _ in img.draw(at: .zero) }
}

func recognize(_ images: [UIImage]) async -> [String] {
    await Task.detached(priority: .userInitiated) {
        var lines: [String] = []
        for img in images {
            guard let cg = img.cgImage else { continue }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            if let supported = try? req.supportedRecognitionLanguages() {
                let langs = ["vi-VT", "vi-VN", "en-US"].filter { supported.contains($0) }
                if !langs.isEmpty { req.recognitionLanguages = langs }
            }
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
            lines += (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }
        return lines
    }.value
}

struct ReceiptGuess { var amount: Int?; var date: Date?; var note: String? }

func parseReceipt(_ lines: [String]) -> ReceiptGuess {
    func numbers(_ s: String, _ pattern: String) -> [Int] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            Range(m.range, in: s).flatMap { Int(s[$0].filter(\.isNumber)) }
        }.filter { $0 >= 1_000 && $0 < 1_000_000_000 }
    }
    let grouped = #"(?<!\d)\d{1,3}(?:[.,]\d{3})+(?!\d)"#
    let any = #"(?<!\d)\d{1,3}(?:[.,]\d{3})+(?!\d)|(?<!\d)\d{4,9}(?!\d)"#
    let keys = ["tổng cộng", "tong cong", "tổng tiền", "tong tien", "thanh toán", "thanh toan", "phải trả", "tổng", "total", "cộng"]

    var g = ReceiptGuess()
    search: for k in keys {
        for (i, line) in lines.enumerated() where line.lowercased().contains(k) {
            let next = i + 1 < lines.count ? numbers(lines[i + 1], any) : []
            if let m = (numbers(line, any) + next).max() { g.amount = m; break search }
        }
    }
    if g.amount == nil { g.amount = lines.flatMap { numbers($0, grouped) }.max() }

    g.date = receiptDate(lines)

    g.note = bankNote(lines) ?? lines.first { l in
        let t = l.trimmingCharacters(in: .whitespaces)
        return t.count >= 3 && t.filter(\.isLetter).count * 2 >= t.count
    }?.trimmingCharacters(in: .whitespaces)
    return g
}

// MARK: - Ảnh hoá đơn

let photoDir: URL = {
    let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("receipts")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}()

func savePhoto(_ img: UIImage) -> String? {
    let name = UUID().uuidString + ".jpg"
    let k = min(1, 2400 / max(img.size.width, img.size.height))
    let size = CGSize(width: img.size.width * k, height: img.size.height * k)
    let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
    let small = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    guard let d = small.jpegData(compressionQuality: 0.6),
          (try? d.write(to: photoDir.appendingPathComponent(name))) != nil else { return nil }
    return name
}

func loadPhoto(_ name: String?) -> UIImage? {
    name.flatMap { UIImage(contentsOfFile: photoDir.appendingPathComponent($0).path) }
}

func deletePhoto(_ name: String?) {
    if let n = name { try? FileManager.default.removeItem(at: photoDir.appendingPathComponent(n)) }
}

func stitch(_ imgs: [UIImage]) -> UIImage {
    guard imgs.count > 1, let w = imgs.map({ $0.size.width }).max() else { return imgs[0] }
    let h = imgs.reduce(0) { $0 + $1.size.height * w / $1.size.width }
    let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { _ in
        var y: CGFloat = 0
        for i in imgs {
            let ih = i.size.height * w / i.size.width
            i.draw(in: CGRect(x: 0, y: y, width: w, height: ih))
            y += ih
        }
    }
}

struct PhotoViewer: View {
    let image: UIImage?
    @Environment(\.dismiss) var dismiss
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: geo.size.width * scale)
                    }
                }
                .gesture(MagnificationGesture()
                    .onChanged { scale = min(max(base * $0, 1), 5) }
                    .onEnded { _ in base = scale })
            }
            .navigationTitle("Ảnh hoá đơn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } }
                if let image {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview("Ảnh hoá đơn", image: Image(uiImage: image)))
                    }
                }
            }
        }
    }
}

// MARK: - Âm lịch Việt Nam (thuật toán Hồ Ngọc Đức, múi giờ +7)

enum Lunar {
    static let gregorian = Calendar(identifier: .gregorian)

    static func jd(_ dd: Int, _ mm: Int, _ yy: Int) -> Int {
        let a = (14 - mm) / 12
        let y = yy + 4800 - a
        let m = mm + 12 * a - 3
        var j = dd + (153 * m + 2) / 5 + 365 * y + y / 4 - y / 100 + y / 400 - 32045
        if j < 2299161 { j = dd + (153 * m + 2) / 5 + 365 * y + y / 4 - 32083 }
        return j
    }

    static func newMoon(_ k: Int) -> Int {
        let kd = Double(k)
        let T = kd / 1236.85
        let T2 = T * T
        let T3 = T2 * T
        let dr = Double.pi / 180
        var J = 2415020.75933 + 29.53058868 * kd
        J += 0.0001178 * T2 - 0.000000155 * T3
        J += 0.00033 * sin((166.56 + 132.87 * T - 0.009173 * T2) * dr)
        let M = 359.2242 + 29.10535608 * kd - 0.0000333 * T2 - 0.00000347 * T3
        let Mp = 306.0253 + 385.81691806 * kd + 0.0107306 * T2 + 0.00001236 * T3
        let F = 21.2964 + 390.67050646 * kd - 0.0016528 * T2 - 0.00000239 * T3
        var C = (0.1734 - 0.000393 * T) * sin(M * dr) + 0.0021 * sin(2 * dr * M)
        C = C - 0.4068 * sin(Mp * dr) + 0.0161 * sin(dr * 2 * Mp)
        C = C - 0.0004 * sin(dr * 3 * Mp)
        C = C + 0.0104 * sin(dr * 2 * F) - 0.0051 * sin(dr * (M + Mp))
        C = C - 0.0074 * sin(dr * (M - Mp)) + 0.0004 * sin(dr * (2 * F + M))
        C = C - 0.0004 * sin(dr * (2 * F - M)) - 0.0006 * sin(dr * (2 * F + Mp))
        C = C + 0.0010 * sin(dr * (2 * F - Mp)) + 0.0005 * sin(dr * (2 * Mp + M))
        var dt: Double
        if T < -11 {
            dt = 0.001 + 0.000839 * T + 0.0002261 * T2
            dt += -0.00000845 * T3 - 0.000000081 * T * T3
        } else {
            dt = -0.000278 + 0.000265 * T + 0.000262 * T2
        }
        return Int(floor(J + C - dt + 0.5 + 7.0 / 24))
    }

    static func sunLong(_ j: Int) -> Int {
        let T = (Double(j) - 2451545.5 - 7.0 / 24) / 36525
        let T2 = T * T
        let dr = Double.pi / 180
        let M = 357.52910 + 35999.05030 * T - 0.0001559 * T2 - 0.00000048 * T * T2
        let L0 = 280.46645 + 36000.76983 * T + 0.0003032 * T2
        var DL = (1.914600 - 0.004817 * T - 0.000014 * T2) * sin(dr * M)
        DL += (0.019993 - 0.000101 * T) * sin(dr * 2 * M) + 0.000290 * sin(dr * 3 * M)
        var L = (L0 + DL) * dr
        L -= Double.pi * 2 * floor(L / (Double.pi * 2))
        return Int(floor(L / Double.pi * 6))
    }

    static func month11(_ yy: Int) -> Int {
        let k = Int(floor(Double(jd(31, 12, yy) - 2415021) / 29.530588853))
        let n = newMoon(k)
        return sunLong(n) >= 9 ? newMoon(k - 1) : n
    }

    static func leapOffset(_ a11: Int) -> Int {
        let k = Int(floor((Double(a11) - 2415021.076998695) / 29.530588853 + 0.5))
        var i = 1
        var arc = sunLong(newMoon(k + i))
        var last = 0
        repeat {
            last = arc
            i += 1
            arc = sunLong(newMoon(k + i))
        } while arc != last && i < 14
        return i - 1
    }

    static func convert(_ date: Date) -> (day: Int, month: Int, year: Int, leap: Bool) {
        let c = gregorian.dateComponents([.day, .month, .year], from: date)
        let dd = c.day ?? 1, mm = c.month ?? 1, yy = c.year ?? 2000
        let d = jd(dd, mm, yy)
        let k = Int(floor((Double(d) - 2415021.076998695) / 29.530588853))
        var ms = newMoon(k + 1)
        if ms > d { ms = newMoon(k) }
        var a = month11(yy)
        var b = a
        var ly = yy
        if a >= ms { a = month11(yy - 1) } else { ly = yy + 1; b = month11(yy + 1) }
        let diff = Int(floor(Double(ms - a) / 29))
        var lm = diff + 11
        var leap = false
        if b - a > 365 {
            let lo = leapOffset(a)
            if diff >= lo { lm = diff + 10; leap = diff == lo }
        }
        if lm > 12 { lm -= 12 }
        if lm >= 11 && diff < 4 { ly -= 1 }
        return (d - ms + 1, lm, ly, leap)
    }

    static func canChi(_ y: Int) -> String {
        let can = ["Giáp", "Ất", "Bính", "Đinh", "Mậu", "Kỷ", "Canh", "Tân", "Nhâm", "Quý"]
        let chi = ["Tý", "Sửu", "Dần", "Mão", "Thìn", "Tỵ", "Ngọ", "Mùi", "Thân", "Dậu", "Tuất", "Hợi"]
        return can[(y + 6) % 10] + " " + chi[(y + 8) % 12]
    }

    static func holiday(_ d: Int, _ m: Int, leap: Bool) -> String? {
        if leap { return nil }
        let list = ["1/1": "Tết Nguyên Đán", "2/1": "Mùng 2 Tết", "3/1": "Mùng 3 Tết",
                    "15/1": "Rằm tháng Giêng", "10/3": "Giỗ Tổ Hùng Vương", "15/4": "Lễ Phật Đản",
                    "5/5": "Tết Đoan Ngọ", "15/7": "Vu Lan", "15/8": "Tết Trung Thu", "23/12": "Ông Công Ông Táo"]
        return list["\(d)/\(m)"]
    }
}

// MARK: - Trợ lý AI (Claude API, khoá lưu trong Keychain)

enum Keychain {
    static func set(_ v: String, _ k: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: k]
        SecItemDelete(q as CFDictionary)
        if v.isEmpty { return }
        var a = q
        a[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(a as CFDictionary, nil)
    }
    static func get(_ k: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: k,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var r: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

let aiDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()

struct AIEntry: Decodable { var isIncome: Bool; var amount: Int; var category: String; var note: String; var date: String }

func askAI(_ text: String, key: String, income: [String], expense: [String]) async throws -> AIEntry {
    func fail(_ m: String) -> NSError { NSError(domain: "AI", code: 1, userInfo: [NSLocalizedDescriptionKey: m]) }
    let model = UserDefaults.standard.string(forKey: "aiModel") ?? "claude-haiku-5-5"
    let today = aiDateFormatter.string(from: Date())
    let sys = """
    Bạn là bộ phân tích khoản thu chi cho app sổ thu chi tiếng Việt. Hôm nay là \(today). \
    Số tiền tính bằng VND (55k = 55000, 1tr2 = 1200000, 2 triệu rưỡi = 2500000). \
    Chỉ trả về MỘT đối tượng JSON, không giải thích: {"isIncome":true/false,"amount":số nguyên,"category":"...","note":"...","date":"yyyy-MM-dd"}. \
    category phải chọn đúng một tên trong danh sách. Khoản chi: \(expense.joined(separator: ", ")). Khoản thu: \(income.joined(separator: ", ")). \
    note là mô tả ngắn gọn. Nếu không nói ngày thì dùng hôm nay; "hôm qua", "thứ hai tuần trước" thì tính từ hôm nay. Không rõ số tiền thì amount = 0.
    """
    guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { throw fail("URL không hợp lệ") }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 30
    req.setValue(key, forHTTPHeaderField: "x-api-key")
    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    let body: [String: Any] = ["model": model, "max_tokens": 300, "system": sys,
                               "messages": [["role": "user", "content": text]]]
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
        let err = json?["error"] as? [String: Any]
        throw fail((err?["message"] as? String) ?? "Không kết nối được tới máy chủ AI")
    }
    let blocks = json?["content"] as? [[String: Any]]
    let txt = (blocks?.first?["text"] as? String) ?? ""
    guard let a = txt.firstIndex(of: "{"), let b = txt.lastIndex(of: "}"), a < b else { throw fail("AI trả về kết quả không đọc được") }
    return try JSONDecoder().decode(AIEntry.self, from: Data(txt[a...b].utf8))
}

struct AISettings: View {
    @EnvironmentObject var store: Store
    @AppStorage("aiModel") var model = "claude-haiku-5-5"
    @State private var key = Keychain.get("apikey") ?? ""
    @State private var result = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                SecureField("Khoá API (sk-ant-...)", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Mô hình", text: $model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Kết nối Claude") } footer: {
                Text("Khoá được lưu trong Keychain của iPhone, không nằm trong file cài đặt. Nên đặt hạn mức chi tiêu hằng tháng trong tài khoản Anthropic. Nội dung bạn gõ ở ô nhập nhanh sẽ được gửi tới Anthropic để xử lý.")
            }
            Section {
                Button("Thử kết nối") {
                    busy = true; result = ""
                    Task {
                        do {
                            let e = try await askAI("hôm qua ăn phở 55k", key: key, income: store.list(true).map(\.name), expense: store.list(false).map(\.name))
                            result = "Kết nối tốt: \(e.category) · \(vnd(e.amount)) · \(e.date)"
                        } catch { result = "Lỗi: " + error.localizedDescription }
                        busy = false
                    }
                }.disabled(key.isEmpty || busy)
                if busy { ProgressView() }
                if !result.isEmpty { Text(result).font(.footnote) }
            }
        }
        .navigationTitle("Trợ lý AI")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: key) { Keychain.set($0.trimmingCharacters(in: .whitespacesAndNewlines), "apikey") }
    }
}

// MARK: - Danh sách giao dịch theo danh mục

struct TxListView: View {
    @EnvironmentObject var store: Store
    let category: String
    let income: Bool
    let yearly: Bool
    @State private var editing: Tx?

    var body: some View {
        let items = (yearly ? store.yearItems : store.monthItems)
            .filter { $0.isIncome == income && $0.category == category }
            .sorted { $0.date > $1.date }
        List {
            Section {
                HStack {
                    Text("\(items.count) giao dịch").foregroundStyle(.secondary)
                    Spacer()
                    Text(vnd(items.reduce(0) { $0 + $1.amount })).bold().monospacedDigit()
                }
            }
            Section {
                ForEach(items) { t in
                    TxRow(t: t, showDate: true).contentShape(Rectangle()).onTapGesture { editing = t }
                }
                .onDelete { idx in store.delete(idx.map { items[$0].id }) }
            }
        }
        .navigationTitle(category)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { t in EntryView(editing: t).environmentObject(store) }
    }
}

// MARK: - Nhận diện ngày trên hoá đơn

func cleanDigits(_ s: String) -> String {
    var t = s
    let fixes: [(String, String)] = [(#"(?<=\d)\s*([/\-.])\s*(?=\d)"#, "$1"), (#"(?<=\d)[Oo](?=\d)"#, "0"), (#"(?<=\d)[Il|](?=[\d/\-.])"#, "1")]
    for (p, r) in fixes { t = t.replacingOccurrences(of: p, with: r, options: .regularExpression) }
    return t
}

func receiptDate(_ lines: [String]) -> Date? {
    let cal = Lunar.gregorian
    let now = Date()
    let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
    let patterns: [(String, String)] = [
        (#"(?<!\d)(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{4}|\d{2})(?!\d)"#, "dmy"),
        (#"(?<!\d)(\d{4})[/\-.](\d{1,2})[/\-.](\d{1,2})(?!\d)"#, "ymd"),
        (#"(\d{1,2})\s*(?:tháng|thang|thg|th)\.?\s*(\d{1,2})\s*,?\s*(?:năm|nam)?\s*(\d{4})"#, "dmy"),
        (#"(\d{1,2})\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?,?\s+(\d{4})"#, "dMy"),
        (#"(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2}),?\s+(\d{4})"#, "Mdy")]
    let timeRe = try? NSRegularExpression(pattern: #"(?<!\d)([01]?\d|2[0-3]):([0-5]\d)(?::[0-5]\d)?\s*([AaPp])?\.?[Mm]?"#)
    let skip = ["hsd", "hạn", "han dung", "exp", "nsx", "mfg"]
    let hints = ["ngày", "ngay", "date", "time", "giờ", "thực hiện", "thuc hien"]

    func time(in line: String) -> (Int, Int)? {
        guard let re = timeRe, let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        func part(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
        var h = Int(part(1)) ?? 0
        let mi = Int(part(2)) ?? 0
        let ap = part(3).lowercased()
        if ap == "p" && h < 12 { h += 12 }
        if ap == "a" && h == 12 { h = 0 }
        return (h, mi)
    }

    var best: (score: Int, date: Date)?
    for (i, raw) in lines.enumerated() {
        let low = raw.lowercased()
        if skip.contains(where: { low.contains($0) }) { continue }
        let line = cleanDigits(raw)
        var score = 1
        if hints.contains(where: { low.contains($0) }) { score += 2 }
        if low.contains(":") { score += 1 }
        for (pat, kind) in patterns {
            guard let re = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) else { continue }
            for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                func g(_ k: Int) -> String { Range(m.range(at: k), in: line).map { String(line[$0]) } ?? "" }
                func mon(_ t: String) -> Int { months[String(t.lowercased().prefix(3))] ?? 0 }
                var dd = 0, mm = 0, y = 0
                switch kind {
                case "ymd": y = Int(g(1)) ?? 0; mm = Int(g(2)) ?? 0; dd = Int(g(3)) ?? 0
                case "dMy": dd = Int(g(1)) ?? 0; mm = mon(g(2)); y = Int(g(3)) ?? 0
                case "Mdy": mm = mon(g(1)); dd = Int(g(2)) ?? 0; y = Int(g(3)) ?? 0
                default: dd = Int(g(1)) ?? 0; mm = Int(g(2)) ?? 0; y = Int(g(3)) ?? 0
                }
                if y < 100 { y += 2000 }
                guard y >= 2000, let day = cal.date(from: DateComponents(year: y, month: mm, day: dd)),
                      cal.component(.day, from: day) == dd, cal.component(.month, from: day) == mm else { continue }
                var hm: (Int, Int)?
                for j in [i, i + 1, i - 1] where j >= 0 && j < lines.count {
                    if let t = time(in: cleanDigits(lines[j])) { hm = t; break }
                }
                let nowHM = cal.dateComponents([.hour, .minute], from: now)
                var h = nowHM.hour ?? 12
                var mi = nowHM.minute ?? 0
                if let t = hm { h = t.0; mi = t.1 }
                guard let d = cal.date(from: DateComponents(year: y, month: mm, day: dd, hour: h, minute: mi)),
                      d <= now.addingTimeInterval(86_400) else { continue }
                let sc = score + (hm != nil ? 1 : 0)
                if best == nil || sc > best!.score { best = (sc, d) }
            }
        }
    }
    return best?.date
}

// MARK: - Ghi chú từ biên lai chuyển khoản

func bankNote(_ lines: [String]) -> String? {
    func after(_ keys: [String]) -> String? {
        for (i, l) in lines.enumerated() {
            let low = l.lowercased()
            guard let k = keys.first(where: { low.hasPrefix($0) }) else { continue }
            let rest = String(l.dropFirst(k.count)).trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespaces))
            if !rest.isEmpty { return rest }
            if i + 1 < lines.count { return lines[i + 1].trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
    let msg = after(["lời nhắn", "nội dung", "noi dung", "message", "memo"])
    let to = after(["tới ", "đến ", "to "])
    switch (to, msg) {
    case let (t?, m?): return "Chuyển cho " + t + " · " + m
    case let (t?, nil): return "Chuyển cho " + t
    case let (nil, m?): return m
    default: return nil
    }
}
