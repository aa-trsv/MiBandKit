#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers


private let mint = Color(red: 0.32, green: 0.92, blue: 0.83)
private let navy = Color(red: 0.035, green: 0.085, blue: 0.15)
private let muted = Color(red: 0.68, green: 0.77, blue: 0.84)

/// Present this screen using fullScreenCover. The host owns one client for its lifetime.
@MainActor public struct MiBandSettingsView: View {
    @ObservedObject private var probe: Probe
    private let hostName: String

    public init(client: MiBandClient) {
        self.probe = client.probe
        self.hostName = client.hostName
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) var phase
    @State private var showLog = false
    @State private var showHelp = false
    @State private var packageChoice: BandPackage?
    @State private var showImport = false
    @State private var importFile = false
    @State private var confirmForget = false

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 18) {
                        ZStack {
                            Capsule().fill(.black.opacity(0.55))
                            Capsule().stroke(mint.opacity(0.8), lineWidth: 3)
                            Image(systemName: "waveform.path.ecg").foregroundStyle(mint).font(.title)
                                .symbolEffect(.pulse, isActive: probe.busy)
                        }.frame(width: 58, height: 112)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Xiaomi Smart Band 10").font(.headline)
                            Text("Ceramic Edition · 3.2.7").font(.subheadline).foregroundStyle(muted)
                            Text(probe.title).font(.title3.bold()).foregroundStyle(probe.issue ? Color.orange : mint)
                        }
                    }.padding(.top, 8)
                    if !probe.automatic && !probe.online && probe.handoff == nil && !probe.hasIncomingKey &&
                        (!probe.busy || probe.importing || !probe.importChoices.isEmpty) {
                        importPanel
                    }
                    if !probe.online && !probe.automatic && (!probe.busy || probe.hasIncomingKey || probe.handoff != nil) {
                        if probe.handoff != nil || probe.hasIncomingKey {
                            BandTransferIn(probe: probe)
                        } else if !probe.importing && probe.importChoices.isEmpty {
                            DisclosureGroup("Другой способ привязки") {
                                BandTransferIn(probe: probe)
                            }.tint(mint)
                        }
                    }
                    if probe.automatic {
                        livePanel
                        faceGallery
                        importPanel
                    }
                    else if probe.online { workshop }
                    else if !probe.started && probe.handoff == nil {
                        Text("Настрой Trio Live на браслете. После входа установи мини-приложение и выбери циферблат.")
                            .foregroundStyle(muted)
                    }
                    if probe.handoff == nil && !probe.importing && probe.importChoices.isEmpty {
                        if probe.hasIncomingKey { availableDevices }
                        VStack(spacing: 14) {
                            result("Bluetooth на iPhone", probe.radio)
                            Divider()
                            result("Связь с браслетом", probe.link)
                            Divider()
                            result("Сервис Xiaomi", probe.service)
                            Divider()
                            result("Канал BLE V2", probe.channel)
                            Divider()
                            result("Ответ браслета", probe.reply)
                            Divider()
                            result("Авторизация", probe.auth)
                            if let identity = probe.readings[.identity] {
                                Divider()
                                result("Модель", identity.summary)
                            }
                            if let battery = probe.readings[.battery] {
                                Divider()
                                result("Заряд", battery.summary)
                            }
                        }.padding(18).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22))
                        ForEach([Reading.faces, .quick, .menu], id: \.self) { kind in
                            if let value = probe.readings[kind] {
                                appList(kind, value)
                            }
                        }
                        if !probe.hasIncomingKey { availableDevices }
                        if !probe.online {
                            Text(probe.hint).font(.subheadline).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                        }
                        if probe.denied {
                            Button("Открыть настройки") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }.tint(mint)
                        }
                        if probe.ready && !probe.automatic {
                            if probe.saved {
                                primary("Прочитать данные", "battery.75percent") { probe.readSaved() }
                            }
                            Button("Только проверка V2") { probe.ping() }.frame(maxWidth: .infinity).tint(mint)
                        }
                        if probe.automatic {
                            Button("Выключить передачу") { probe.disableLive() }.tint(.orange).disabled(probe.managingFaces)
                        } else if probe.busy || probe.ready {
                            Button(probe.online ? "Закрыть сеанс" : "Остановить проверку") { probe.stop() }.frame(maxWidth: .infinity).tint(muted).disabled(probe.operating)
                        } else {
                            primary(probe.started ? "Новый поиск" : "Найти браслет", "magnifyingglass") { probe.search() }
                        }
                    }
                    DisclosureGroup("Журнал проверки", isExpanded: $showLog) {
                        VStack(alignment: .leading, spacing: 10) {
                            if probe.log.isEmpty { Text("Событий пока нет") }
                            ForEach(probe.log.indices, id: \.self) { i in Text(probe.log[i]) }
                            if !probe.log.isEmpty {
                                ShareLink(item: probe.log.joined(separator: "\n")) {
                                    Label("Поделиться журналом", systemImage: "square.and.arrow.up")
                                }.font(.body)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .font(.footnote.monospaced()).padding(.top, 12).textSelection(.enabled)
                    }.tint(mint).padding(.bottom)
                }.padding(.horizontal, 22)
            }.background(LinearGradient(colors: [Color(red: 0.04, green: 0.17, blue: 0.22), navy, navy], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
            .navigationTitle("Mi Band")
            .alert(item: $packageChoice) { package in
                Alert(title: Text(package.isFace ? "Установить «\(package.title)»?" : "Установить Trio Live?"),
                      message: Text(package.isFace ?
                        "Циферблат загрузится на браслет и станет активным. Не сворачивай приложение до завершения." :
                        "На браслет будет передано мини-приложение Trio Live. Оно сохраняет на браслете последний принятый замер."),
                      primaryButton: .default(Text("Установить")) { probe.install(package) },
                      secondaryButton: .cancel(Text("Отмена")))
            }
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Готово") { dismiss() }.tint(mint).disabled((probe.operating && !probe.automatic) || probe.managingFaces) }
                ToolbarItemGroup(placement:.primaryAction) {
                if !probe.busy && !probe.automatic {
                    Button { confirmForget = true } label: { Image(systemName: "key.slash").tint(muted) }
                        .accessibilityLabel("Удалить ключи")
                }
                Button { showHelp = true } label: { Image(systemName: "questionmark.circle").tint(mint) }
                    .accessibilityLabel("Как проверить связь")
                }
            }
            .confirmationDialog("Удалить привязки Mi Band из этого приложения?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Удалить ключи", role: .destructive) { probe.forget() }
            } message: {
                Text("Привязка Mi Fitness сохранится. Для следующего входа понадобится новый импорт.")
            }
            .alert("Как проверить связь", isPresented: $showHelp) {
                Button("Понятно", role: .cancel) {}
            } message: {
                Text("Начни с импорта из Mi Fitness. Выбери его папку в разделе «На iPhone», затем запись и свой браслет. При включённой передаче можно проверить привязку без замены ключа. Для следующей проверки нажми «Прочитать данные». Во время этой проверки синхронизация Mi Fitness может прерваться. Не отвязывай браслет.\n\nПосле включения передачи в Trio на браслете появятся данные сенсора. Сверяй показания в приложении. Журнал хранится в памяти до завершения приложения.")
            }
        }
        .fileImporter(isPresented: $showImport, allowedContentTypes: importFile ? [.data] : [.folder],
                      allowsMultipleSelection: false, onCompletion: { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { probe.clearImport("Ничего не выбрано."); return }
                Task { @MainActor in await probe.readMiFitness(url) }
            case .failure:
                probe.clearImport("Не удалось открыть выбранные данные. Попробуй ещё раз.")
            }
        }, onCancellation: {
            probe.clearImport("Выбор отменён. Сохранённая привязка не изменилась.")
        })
        .preferredColorScheme(.dark)
            .interactiveDismissDisabled((probe.operating && !probe.automatic) || probe.managingFaces)
            .onChange(of: probe.managingFaces || (!probe.automatic && probe.operating)) { _, active in
                UIApplication.shared.isIdleTimerDisabled = active
            }
            .onAppear { probe.checkHandoff(); probe.checkImport() }
            .onChange(of: phase) { _, next in
                if next == .active { probe.checkHandoff(); probe.checkImport() }
                if next == .background && !probe.automatic && !showImport && (probe.busy || probe.ready) { probe.stop() }
            }
    }

    private var importPanel: some View {
        BandImportPanel(probe: probe) { file in
            importFile = file
            probe.clearImport()
            showImport = true
        }
    }

    @ViewBuilder private var availableDevices: some View {
        if !probe.items.isEmpty && probe.selecting {
            Text("Выбери браслет").font(.headline)
            ForEach(probe.items) { item in
                Button { probe.select(item) } label: {
                    HStack {
                        Image(systemName: "applewatch")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.subheadline.bold())
                            Text(item.source).font(.caption).foregroundStyle(muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.padding().background(mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                }.tint(mint)
            }
        }
    }

    private var workshop: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Trio Live · установка").font(.headline)
            Text(probe.hint).font(.subheadline).foregroundStyle(probe.issue ? Color.orange : muted)
                .fixedSize(horizontal:false,vertical:true)
            if let percent = probe.progress {
                ProgressView(value:Double(percent),total:100).tint(mint)
            }
            Button {
                packageChoice = .receiver
            } label: {
                HStack {
                    Image(systemName: probe.installed(.receiver) ? "checkmark.circle.fill" : "arrow.down.circle")
                    Text("Мини-приложение")
                    Spacer()
                    Text(probe.installed(.receiver) ? "Есть" : "Установить").font(.caption)
                }.padding(.vertical, 10)
            }.disabled(!probe.canInstall(.receiver))
            Divider()
            faceGallery
            Text("Только для просмотра. При включении последний замер сохраняется на браслете, а ключ подключения будет доступен в фоне после первой разблокировки iPhone. Через 6 минут от замера показание скрывается.")
                .font(.footnote).foregroundStyle(muted)
            primary("Включить передачу", "antenna.radiowaves.left.and.right") { probe.enableLive() }
                .disabled(!probe.canEnable).opacity(probe.canEnable ? 1 : 0.45)
        }.tint(mint).padding(16).background(.white.opacity(0.06), in:RoundedRectangle(cornerRadius:22))
    }

    private func faceButton(_ face: BandPackage) -> some View {
        let active = probe.isActive(face)
        let present = probe.online && probe.installed(face)
        let available = probe.canSelect(face) || probe.canInstall(face)
        let action = !probe.online ? "Нет связи" : active ? "Активен" : present ? "Выбрать" : "Установить"
        return Button {
            if probe.canSelect(face) { probe.selectFace(face) }
            else if probe.canInstall(face) { packageChoice = face }
        } label: {
            if face == .face {
                HStack {
                    Image(systemName: active ? "checkmark.circle.fill" : "applewatch")
                    Text("Исходный")
                    Spacer()
                    Text(action).font(.subheadline)
                }.padding(.vertical, 9).contentShape(Rectangle())
            } else {
                VStack(spacing: 8) {
                    Image("TrioBand" + face.resource, bundle: .module)
                        .resizable().scaledToFit().clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(active ? mint : .white.opacity(0.2), lineWidth: active ? 3 : 1))
                        .frame(maxWidth: 98).accessibilityHidden(true)
                    Text(face.title).font(.subheadline.bold()).foregroundStyle(.white)
                    Text(action).font(.caption.weight(.medium))
                        .minimumScaleFactor(0.75).lineLimit(1)
                        .foregroundStyle(active ? navy : mint)
                        .padding(.horizontal, 4).padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(active ? mint : mint.opacity(0.11), in: Capsule())
                }.frame(maxWidth: .infinity).contentShape(Rectangle())
            }
        }.buttonStyle(.plain).foregroundStyle(mint)
            .disabled(!available)
            .accessibilityLabel("\(face.title), \(action)")
    }

    private var faceGallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Циферблаты").font(.headline)
                Spacer()
                Button { probe.refreshFaces() } label: {
                    Image(systemName: "arrow.clockwise").padding(8)
                }.accessibilityLabel("Обновить список циферблатов")
                    .disabled(!probe.online || !probe.compatible || probe.operating)
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(BandPackage.gallery) { face in faceButton(face) }
            }
            Text("На превью показаны примеры замеров.").font(.caption).foregroundStyle(muted)
            faceButton(.face)
            if probe.automatic, let percent = probe.progress {
                ProgressView(value: Double(percent), total: 100).tint(mint)
                Text(probe.title).font(.footnote)
            }
            if !probe.faceNotice.isEmpty {
                Text(probe.faceNotice).font(.subheadline).foregroundStyle(probe.issue ? Color.orange : mint)
            }
        }.tint(mint)
    }

    private var livePanel: some View {
        VStack(alignment:.leading,spacing:12) {
            Label("Передача из \(hostName)", systemImage:"antenna.radiowaves.left.and.right").foregroundStyle(mint)
            TimelineView(.periodic(from:.now,by:5)) { time in
                if let sample = probe.current, sample.fresh(at:time.date) {
                    Text(sample.label).font(.title3.bold().monospacedDigit())
                    Text("ммоль/л · время замера").font(.footnote).foregroundStyle(muted)
                } else { Text("Нет свежего замера") }
            }
            Text(probe.hint).font(.subheadline)
            result("Последний ответ",probe.lastReceipt?.formatted(date:.omitted,time:.standard) ?? "—")
            Text("Сверяй показания в \(hostName). Данные старше 6 минут скрываются.").font(.footnote).foregroundStyle(muted)
        }.tint(mint).padding(16).background(.white.opacity(0.06), in:RoundedRectangle(cornerRadius:22))
    }

    @ViewBuilder
    func appList(_ kind: Reading, _ value: Reading.Value) -> some View {
        if case let .apps(rows) = value, !rows.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(rows.indices, id: \.self) { index in
                        let row = rows[index]
                        Divider()
                        HStack {
                            Text(row.name).font(.subheadline.bold())
                            Spacer()
                            Text(row.detail).font(.caption).foregroundStyle(muted)
                        }
                        if row.code != row.name {
                            Text(row.code).font(.caption.monospaced()).foregroundStyle(muted)
                        }
                    }
                }.padding(.top, 8)
            } label: {
                result(kind.label, value.summary)
            }.padding(16).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 17)).tint(mint)
        } else {
            result(kind.label, value.summary).padding(.horizontal, 16)
        }
    }

    func result(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(muted)
            Spacer()
            Text(value).fontWeight(.semibold).multilineTextAlignment(.trailing)
        }.font(.subheadline).accessibilityElement(children: .combine)
    }

    func primary(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: symbol).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(mint, in: RoundedRectangle(cornerRadius: 17)).foregroundStyle(navy)
        }
    }
}

@MainActor private func copyBandEnvelope(_ text: String, until expires: Date) {
    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:text]],
                                 options:[.localOnly:true, .expirationDate:expires])
}

private struct BandTransferIn: View {
    @ObservedObject var probe: Probe
    @State private var copiedRequest: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let transfer = probe.handoff {
                Text("Перенос привязки").font(.headline)
                Button {
                    probe.checkHandoff()
                    guard probe.handoff === transfer else { return }
                    copyBandEnvelope(transfer.clipboardText, until: transfer.expires)
                    copiedRequest = transfer.request
                } label: {
                    HStack {
                        Text(transfer.code).font(.title.bold().monospacedDigit()).privacySensitive()
                        Spacer()
                        Image(systemName: "doc.on.doc")
                    }.padding(14).background(mint.opacity(0.12), in: RoundedRectangle(cornerRadius:14))
                }.accessibilityHint("Скопировать код и запрос на этом iPhone")
                if copiedRequest == transfer.request {
                    Label("Код и запрос скопированы", systemImage: "checkmark.circle.fill").foregroundStyle(mint)
                }
                Text("1. Нажми на цифры. Открой отдельное приложение Trio Band, раскрой «Передать привязку в Trio» и нажми «Вставить». Сверь код и подтверди перенос.")
                Text("2. Вернись сюда и вставь ответ. Повторно нажимать на цифры не нужно.")
                PasteButton(payloadType: String.self) { strings in
                    guard probe.handoff === transfer, let text = strings.first else { return }
                    probe.receiveHandoff(text)
                }
                HStack {
                    Text("Осталось")
                    Text(timerInterval: transfer.expires.addingTimeInterval(-180)...transfer.expires, countsDown:true).monospacedDigit()
                    Spacer()
                    Button("Отменить") { probe.cancelHandoff() }
                }.foregroundStyle(muted).font(.footnote)
            } else if probe.hasIncomingKey {
                Label("Привязка получена",systemImage:"checkmark.circle.fill").foregroundStyle(mint)
                Text("Выбери свой браслет. Вход выполнится автоматически. Если поиск завершился, запусти его снова в течение трёх минут.")
                if !probe.busy || probe.selecting {
                    Button("Отменить привязку") { probe.cancelHandoff() }
                }
            } else {
                Text("Уже настраивал браслет в Trio Band?").font(.headline)
                Button { probe.beginHandoff() } label: {
                    Label("Получить из Trio Band",systemImage:"arrow.down.circle")
                        .font(.headline).frame(maxWidth:.infinity).padding(.vertical,14)
                        .background(mint,in:RoundedRectangle(cornerRadius:14)).foregroundStyle(navy)
                }
                Text("Перенеси привязку до подключения. Запрос действует 3 минуты.").font(.footnote).foregroundStyle(muted)
            }
            if !probe.handoffStatus.isEmpty { Text(probe.handoffStatus).foregroundStyle(.orange) }
        }.font(.subheadline).tint(mint).padding(16)
            .background(.white.opacity(0.06), in:RoundedRectangle(cornerRadius:22))
    }
}

private struct BandImportPanel: View {
    @ObservedObject var probe: Probe
    let open: (Bool) -> Void
    @State private var manual = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Mi Fitness", systemImage: "key.fill").font(.headline)
            if probe.importing {
                ProgressView("Читаю данные привязки…")
                Button("Отменить") { probe.clearImport() }
            } else {
                if !probe.importStatus.isEmpty {
                    Text(probe.importStatus).fixedSize(horizontal: false, vertical: true)
                }
                if !probe.importChoices.isEmpty {
                    ForEach(probe.importChoices.indices, id: \.self) { index in
                        let entry = probe.importChoices[index]
                        Button { probe.chooseMiFitness(index) } label: {
                            Label(entry.title + "  ·  №\(index + 1)", systemImage: "applewatch")
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        }.disabled(!probe.canImport)
                    }
                    Button("Отменить выбор") { probe.clearImport() }
                } else {
                    Text(probe.automatic
                         ? "Можно сверить привязку без остановки передачи и замены ключа."
                         : "Открой «Обзор» → «На iPhone» → «Mi Fitness» и нажми «Открыть». Затем выбери запись браслета.")
                        .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                    Button { open(false) } label: {
                        Label(probe.automatic ? "Проверить привязку" : "Импорт из Mi Fitness", systemImage: "folder")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(probe.automatic ? mint.opacity(0.12) : mint, in: RoundedRectangle(cornerRadius: 14))
                            .foregroundStyle(probe.automatic ? mint : navy)
                    }.disabled(!probe.canImport)
                    DisclosureGroup("Если папка не открывается") {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Вместо папки можно выбрать файл manifest.sqlite в каталоге VirtualDevice_registerList внутри Mi Fitness. Если данные хранятся отдельно, потребуется доступ ко всей папке.")
                                .font(.footnote).foregroundStyle(muted)
                            Button("Выбрать файл") { open(true) }.disabled(!probe.canImport)
                            if !probe.automatic {
                                SecureField("Ключ вручную · 32 знака", text: $manual)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .textFieldStyle(.roundedBorder)
                                Button("Использовать введённый ключ") {
                                    guard let key = BandKey.manual(manual) else { return }
                                    manual = ""
                                    probe.stageForLogin(key)
                                }.disabled(BandKey.manual(manual) == nil || !probe.canImport)
                            }
                        }.padding(.top, 8)
                    }.font(.footnote)
                    if !probe.automatic {
                        Text("Ключ сохранится на iPhone только после подтверждения браслетом.")
                            .font(.footnote).foregroundStyle(muted)
                    }
                }
            }
        }.font(.subheadline).tint(mint).padding(16)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22))
    }
}
#endif
