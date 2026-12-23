// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import AppKit
import IOKit.ps
import Combine
import PizzaCore

@MainActor enum Guard {
    static var conflict: String? {
        ChargeConflict.detect { PizzaLaunch.isOtherCopy($0) }
    }
    static func check(restoring: Bool) throws {
        #if arch(arm64)
        guard #available(macOS 26.4, *) else { throw LimitError.unsupported }
        #else
        throw LimitError.unsupported
        #endif
        #if PIZZA_NATIVE
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && !SessionInput.supported {
            throw LimitError.unsupported
        }
        #endif
        guard conflict == nil else { throw LimitError.conflict }
        if !restoring {
            guard !FullRequest.read().blocksNewLimit else { throw LimitError.systemFull }
            guard ProcessInfo.processInfo.thermalState != .critical,
                  ProcessInfo.processInfo.thermalState != .serious else { throw LimitError.unavailable }
            guard let s = Reader.read(), s.onAC, s.externalConnected == true,
                  s.registryIsFresh(at: Date()) else { throw LimitError.unavailable }
        }
    }
}

@MainActor final class Model: ObservableObject {
    static let shared = Model()
    @Published var sample: Sample?
    var limit:Int { plan.upper }
    @Published var band = 5
    @Published var forecast: Forecast = .invalid
    @Published var catalog: LimitCatalog?
    @Published var reading: LimitReading?
    @Published var busy = false
    @Published var message = tr("조회 전입니다. 충전 설정은 자동으로 바뀌지 않습니다.")
    @Published var problem = false
    @Published var runningConflict: String?
    @Published var tab = 5
    @Published var diagnosticOpen=false
    @Published var showChargeInfo=false
    @Published var timeline = PowerTimeline()
    @Published private(set) var plan = LimitPlan.recommended
    var selectedUpper:Int { plan.upper }
    var selectedLower:Int { plan.lower }

    @Published var longObservationLowBattery = false
    let passiveID=UUID()
    let longObservationLog = LongObservationLog()
    var observationWatch = ObservationWatch()
    let observationPanel = ObservationPanel()
    @Published var observationWarnings = Set<ObservationWarning>()
    var observationAttention: Bool { longObservationLowBattery || !observationWarnings.isEmpty }
    var wakeGate = WakeSampleGate()
    var observationWokeAt: Date?
    var sleepingNow = false
    @Published var autoInstalled=false
    @Published var guardedSession: UUID?
    @Published var resumeOffer: UUID?
    @Published var protectionWarning:String?
    var guardCheckAt=Date.distantPast
    var checkingGuard=false
    var probeMisses=0
    @Published var menuVisible=false
    @Published var monitorWindow = PlotWindow.hour
    @Published var notifyLevel=(UserDefaults.standard.object(forKey:"pizzaThreshold") as? Int) ?? 50 {
        didSet { UserDefaults.standard.set(notifyLevel,forKey:"pizzaThreshold") }
    }
    var thresholdWatch=UnpluggedAlert()
    var unplugNotice:NSPanel?
    var fastWindow:AnyCancellable?

    var windowVisible:Bool {
        menuVisible || NSApp?.windows.contains(where:{ $0.isVisible && !$0.isMiniaturized && $0.title == "Pizza" && $0.occlusionState.contains(.visible) }) == true
    }
    var stableIdle:Bool {
        guard let row=live.sample, row.externalConnected == true, row.onAC, !row.charging,
              row.milliamps == 0, let temp=row.temperatureC, temp < 40,
              !heat.blocked, !observationAttention, !trial.started, !watching, !needsAttention,
              !waiting, !problem, !wakeGate.waiting, fullRequest == .notObserved,
              sessionCommand == nil, let actual=reading?.systemLimit,
              registration == .limit(actual), abs(row.percent-actual)<=2 else { return false }
        if armedLimit || controlBusy || awaitingCurrent { return false }
        if case .record(let r)=sessionJournal { return r.phase == .observing && r.target == actual && !observationWatch.checkPending }
        return sessionJournal == .absent
    }
    func scheduleRefresh() {
        guard let seconds=MenuPolicy.interval(visible:windowVisible,stable:stableIdle,sleeping:sleepingNow) else { return }
        if let timer, timer.isValid, timer.fireDate > Date(), timer.fireDate <= Date().addingTimeInterval(seconds), abs(timer.tolerance - seconds*0.08)<0.001 { return }
        timer?.invalidate()
        let next=Timer(timeInterval:seconds,repeats:false){ [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        next.tolerance=seconds*0.08
        RunLoop.main.add(next,forMode:.common)
        timer=next
    }
    func checkThreshold() {
        guard let row=sample,row.registryIsFresh(at:Date()),!trendConflict else { return }
        if row.externalConnected == true && row.onAC || notifyLevel == 0 {
            unplugNotice?.orderOut(nil); unplugNotice=nil
            thresholdWatch=UnpluggedAlert()
            return
        }
        guard !row.onAC,row.externalConnected == false,!row.charging,
              thresholdWatch.check(percent:row.percent,target:notifyLevel,connected:false,enabled:notifyLevel>0) else { return }
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:330,height:125),styleMask:[.titled,.closable,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false
        panel.title=tr("Pizza · 잔량 알림")
        panel.level = .floating
        panel.hidesOnDeactivate=false
        let host=NSHostingView(rootView:VStack(alignment:.leading,spacing:10) {
            Label(tr("배터리 \(row.percent)% · 어댑터 연결 필요"),systemImage:"battery.25percent").font(.headline)
            Text(tr("잔량을 유지하려면 전원 어댑터를 연결하세요."))
            HStack { Spacer(); Button(tr("확인")){ [weak panel] in panel?.orderOut(nil) } }
        }.padding(16).frame(width:340))
        panel.contentView=host; panel.setContentSize(host.fittingSize); panel.center()
        unplugNotice=panel; panel.orderFrontRegardless(); NSSound.beep()
    }
    @Published var sessionJournal = SessionJournal.inspect()
    @Published var previewCheck:SessionPreview?
    @Published var checkingSession = false
    @Published var sessionCommand:SessionCommand?
    @Published var flowPendingSince: Date?
    @Published var limitNotice: LimitChangeNotice?
    @Published var controlBusy=false
    @Published var armedLimit=false
    var safetyAttempt:UUID?
    var managedTarget:Int? {
        guard case .record(let r)=sessionJournal, r.phase == .observing,
              LimitCatalog.trialLevels.contains(r.target) else { return nil }
        return r.target
    }
    @Published var controlMessage = PanelNotice("")
    var controlNote: String {
        get { controlMessage.detail }
        set { controlMessage = PanelNotice(newValue) }
    }
    func setRestoredPlan() {
        plan=LimitPlan(upper:80)
        UserDefaults.standard.set([plan.lower,plan.upper],forKey:"careRange")
    }
    @Published var sessionMessage = ""
    var sessionTimer:Timer?
    var commandExpiry:Date?
    var observedReceipt:UUID?
    var sessionBusy:Bool { controlBusy || sessionCommand != nil || sessionJournal != .absent }
    @Published var lastOverrideEnded: Date?
    var rangeName:String { plan.label }
    var rangeLocked:Bool {
        if controlBusy || checkingSession || busy || waiting || warning != nil || trial.started || sessionCommand != nil { return true }
        #if PIZZA_NATIVE
        if let target=managedTarget {
            return confirmedLimit != target || fullRequest != .notObserved || needsAttention || runningConflict != nil
        }
        #endif
        return sessionBusy || (reading?.systemLimit ?? 80) < 80
    }
    var agreement: LimitAgreement {
        LimitAgreement(manual:connected && !waiting ? reading?.systemLimit : nil,
                       registration:registration,request:fullRequest)
    }
    var registerLabel:String {
        switch registration {
        case .limit(let n): "\(n)%"
        case .none: tr("없음")
        case .ambiguous: tr("복수 정책")
        case .unknown: tr("미확인")
        }
    }
    var selectionState:String {
        if applyingLimit != nil { return tr("한도 적용 중") }
        if fullRequest == .requested { return tr("일시 완충 우선") }
        if case let .record(r) = sessionJournal {
            if r.phase == .external { return tr("외부 변경") }
            if r.phase == .restoring { return tr("복원 확인 필요") }
            if r.phase == .observing {
                guard let registeredAt, (0...65).contains(Date().timeIntervalSince(registeredAt)),
                      connected, !problem, !waiting, let reading,
                      (0...90).contains(Date().timeIntervalSince(reading.checkedAt)) else { return tr("확인 중") }
                if registration == .unknown { return tr("등록 미확인") }
                if registration != .limit(r.target) || reading.systemLimit != r.target { return tr("목표 미적용") }
                if let sample, sample.percent > r.target+2, sample.charging { return tr("한도 초과 충전") }
                return tr("등록 확인")
            }
            if r.phase == .active && registration == .limit(r.target) && reading?.systemLimit == r.target { return tr("등록 확인") }
            return tr("실험 기록 확인")
        }
        if sessionCommand != nil { return tr("승인 대기") }
        if waiting { return tr("확인 대기") }
        if !connected || reading == nil { return tr("조회 필요") }
        if agreement.conflict { return tr("불일치") }
        if reading?.systemLimit == selectedUpper { return tr("설정값 일치") }
        return tr("미적용")
    }
    private var selectionSync=LimitSelectionSync()
    var draggingLimit=false
    func syncLimitSelection(discard:Bool=false) {
        if discard { selectionSync.discard() }
        guard let n=selectionSync.resolve(confirmed:confirmedLimit,selected:selectedUpper,
            paused:draggingLimit || armedLimit || controlBusy || checkingSession || warning != nil ||
                sessionCommand != nil || trial.started || watching) else { return }
        plan=LimitPlan(upper:n)
        previewCheck=nil
        reachedLower=false
        trial=HoldSession(target:plan.experimental ? plan.upper : LimitPlan.recommended.upper)
    }
    func changePlan(_ next:LimitPlan) {
        guard !rangeLocked, plan != next else { return }
        selectionSync.edited()
        plan = next
        previewCheck = nil
        sessionMessage = ""
        reachedLower = false
        armedLimit=false; controlNote=""
        if !plan.experimental { watching = false }
        if !trial.started { trial = HoldSession(target:plan.experimental ? plan.upper : LimitPlan.recommended.upper) }
        UserDefaults.standard.set([next.lower,next.upper],forKey:"careRange")
    }
    @Published var desk = DeskSession()
    @Published var fullRequest: FullRequest = .unknown
    @Published var registration: PowerRegistration = .unknown
    @Published var registeredAt: Date?
    private var checkingRegistration = false
    private var generation = 0
    private var nextRegistration: TimeInterval = 0
    @Published var heat = HeatGuard()
    @Published var history = HistorySnapshot.empty
    @Published var recording = UserDefaults.standard.bool(forKey:"recording")
    @Published var historyMessage = ""
    @Published var historyBusy = false
    @Published var trial = HoldSession()
    @Published var watching = false
    @Published var reachedLower = false
    @Published var topHours:Int = {
        let value=UserDefaults.standard.integer(forKey:"topUpHours")
        return (1...3).contains(value) ? value : 2
    }() {
        didSet { UserDefaults.standard.set(topHours,forKey:"topUpHours") }
    }
    @Published var showGuide = false
    @Published var showForecast = false
    @Published var warning: Prompt?
    @Published var connected = false
    @Published var trendConflict = false
    private let log = BatteryHistory(url:PizzaPaths.history)
    private var logTask: Task<Void,Never>?
    private var sleeping: AnyCancellable?
    private var pressure: AnyCancellable?
    private var ending: Care.End?
    private var expiryTimer: Task<Void,Never>?
    private var expiryKey: Date?
    private var localDeadline: ContinuousClock.Instant?
    private var checkOnWake = false
    private var previous: Sample?
    private var policy = Policy()
    private var timer: Timer?
    private var powerEvents: CFRunLoopSource?
    private var wake: AnyCancellable?
    private var reconnect = ReadBackoff()
    @Published var externalCheck: SwitchEvidence = .unknown
    var shouldRestore: Bool { reading?.mayRestoreAutomatically == true }
    var needsAttention: Bool {
        FileManager.default.fileExists(atPath: journal.path)
    }
    enum Prompt: String, Identifiable {
        #if !PIZZA_NATIVE
        case connect
        #endif
        case apply, release, restore, beginFull, endFull, low, descent, verify75, observe50, sessionCheck, recoverSession, erase, stopTrial
        var id: String { rawValue }
    }
    private let journal = TopUpRecovery.journal
    #if PIZZA_NATIVE
    private let topWatch=TopUpWatch()
    private var startingTopUp=false
    private func watchEnded() {
        Task { [weak self] in
            guard let self else { return }
            while busy { try? await Task.sleep(for:.milliseconds(200)) }
            guard !topWatch.active, reading?.topUpExpiresAt != nil else { return }
            if let notice=TopUpRecovery.Notice.last(), notice.date >= (reading?.checkedAt ?? .distantFuture) {
                controlNote=notice.message
                refreshDesk()
                return
            }
            protectionWarning=tr("1회 완충 감시 중단 · 직전 한도를 확인하세요.")
            if reading?.mayEndTopUpAutomatically==true && connected && runningConflict==nil {
                perform(.endFull)
            } else { refreshDesk() }
        }
    }
    #endif
    private lazy var controller = LimitController(storeURL: journal) { restoring in
        #if PIZZA_NATIVE
        if restoring, await MainActor.run(body:{ Model.shared.reading?.mayEndTopUpAutomatically == true }) {
            let modern=ProcessInfo.processInfo.operatingSystemVersion.majorVersion>=27
            guard TopUpRecovery.allowed(level:100,registration:.read(),full:.read(),modern:modern)
            else { throw LimitError.conflict }
        }
        #endif
        try await MainActor.run {
            try Guard.check(restoring: restoring)
            let m = Model.shared
            #if PIZZA_NATIVE
            if m.startingTopUp && !m.topWatch.active { throw LimitError.unavailable }
            #endif
            guard !m.sessionBusy, SessionJournal.inspect() == .absent else { throw LimitError.conflict }
            if !restoring && (m.trendConflict || m.heat.blocked || m.agreement.conflict) { throw LimitError.unavailable }
        }
    }
    private var timedCheck: Task<Void,Never>?

    init() {
        let prefs = UserDefaults.standard
        // Only migrate UI choices. Never send a limit, start a trial or arm
        // discharge at launch. Future explicit 55–60 choices must survive.
        let migrationKey = "didMigrateLimitGuide08"
        let migrated = prefs.bool(forKey:migrationKey)
        plan = LimitPlan.initial(saved:prefs.array(forKey:"careRange") as? [Int],
                                 preferred:prefs.object(forKey:"preferredLimit") as? Int,
                                 migrated:migrated)
        if !migrated {
            prefs.set([plan.lower,plan.upper],forKey:"careRange")
            prefs.set(true,forKey:migrationKey)
        }
        trial = HoldSession(target:plan.experimental ? plan.upper : LimitPlan.recommended.upper)
        if let savedBand = UserDefaults.standard.object(forKey: "preferredBand") as? Int,
           [0,5,10,15].contains(savedBand) { band = savedBand }
        if needsAttention {
            #if PIZZA_NATIVE
            message = tr("이전 변경 기록이 있습니다. 한도를 조회한 후 복원 여부를 확인하세요.")
            #else
            message = tr("이전 변경 기록이 있습니다. 연결 후 확인하거나 기존 한도를 복원하세요.")
            #endif
        }
        #if PIZZA_NATIVE
        if let last=SessionJournal.lastResult(), last.date > (prefs.object(forKey:"lastRecoverySeen") as? Date ?? .distantPast) {
            controlNote=last.message
            if last.state != .restored && SessionJournal.inspect() != .absent { protectionWarning=last.message }
            prefs.set(last.date,forKey:"lastRecoverySeen")
        }
        if let last=TopUpRecovery.Notice.last(), last.date > (prefs.object(forKey:"lastReturnSeen") as? Date ?? .distantPast) {
            controlNote=last.message
            if last.state == .pending || last.state == .check { protectionWarning=last.message }
            prefs.set(last.date,forKey:"lastReturnSeen")
        }
        #endif
        updateHistory(nil,readOnly:true)
        refresh()
        fastWindow=NotificationCenter.default.publisher(for:NSWindow.didChangeOcclusionStateNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let w = note.object as? NSWindow, w.title == "Pizza", let self else { return }
                if self.windowVisible { self.refresh() } else { self.scheduleRefresh() }
            }
        // The menu bar outlives the window. Keep power/wake observers here.
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            Task { @MainActor in Model.shared.refresh() }
        }, nil)?.takeRetainedValue() {
            powerEvents = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        wake = PowerNotifications.observe(NSWorkspace.didWakeNotification, in: workspace) { [weak self] in
            self?.afterWake()
        }
        sleeping = PowerNotifications.observe(NSWorkspace.willSleepNotification, in: workspace,
                                              beforeReturningOnMain: true) { [weak self] in
            self?.beforeSleep()
        }
        pressure = PowerNotifications.observe(ProcessInfo.thermalStateDidChangeNotification,
                                              in: .default) { [weak self] in
            self?.refresh()
        }
        #if PIZZA_NATIVE
        // Only a read on launch. No old write is replayed.
        Task { @MainActor [weak self] in self?.discover() }
        #endif
    }
    private func beforeSleep() {
        guard !sleepingNow else { return }
        limitNotice = nil
        sleepingNow = true
        timer?.invalidate()
        resumeOffer=nil
        observationWatch.interrupt()
        previewCheck = nil
        // Re-read once to cover the handoff between registration and observation.
        let current = SessionJournal.inspect()
        let action = SessionInterruption.decide(command: sessionCommand, journal: current)
        sessionJournal = current
        switch action {
        case .observe:
            clearSessionCommand()
            logLongObservation("sleep")
        case .interrupt:
            interruptManagedSession()
        case .idle:
            break
        }
        wakeGate.reset()
        desk.interrupt()
        timeline.interrupt()
        if warning == .low || warning == .descent || warning == .verify75 || warning == .observe50 { warning = nil }
        generation += 1
        registration = .unknown
        registeredAt = nil
        if recording { updateHistory(nil) }
        trial.interrupt()
        if trial.interrupted { watching = false }
        previous = nil
    }
    private func afterWake() {
        // A wake notification alone is enough evidence of a break.
        if !sleepingNow {
            timeline.interrupt()
            if recording { updateHistory(nil) }
        }
        limitNotice = nil
        sleepingNow = false
        observationWatch.interrupt()
        sessionJournal = SessionJournal.inspect()
        if case let .record(r) = sessionJournal, r.phase == .observing {
            let now = Date()
            observationWokeAt = now
            wakeGate.begin(at: now)
            logLongObservation("wake")
        }
        nextRegistration = 0
        checkOnWake = true
        previous = nil
        trendConflict = false
        policy = Policy()
        refresh()
    }
    func refresh() {
        guard !sleepingNow else { return }
        heat.update(ProcessInfo.processInfo.thermalState, uptime: ProcessInfo.processInfo.systemUptime)
        defer { scheduleRefresh() }
        let wasStable=stableIdle
        let priorConnected=sample?.externalConnected
        let wasAC = sample?.onAC
        sample = Reader.read()
        if let stamp=flowPendingSince, let update=sample?.registryUpdatedAt, update >= stamp {
            flowPendingSince=nil
        }
        if wasStable && !stableIdle { nextRegistration=0; checkOnWake=true }
        let wasFull = fullRequest
        fullRequest = FullRequest.read()
        if wasFull == .requested && fullRequest == .notObserved { lastOverrideEnded = Date() }
        if wasFull != fullRequest || wasAC != sample?.onAC || priorConnected != sample?.externalConnected {
            limitNotice = nil
            checkOnWake = true
            previewCheck = nil
            if sessionCommand != nil { interruptManagedSession() }
            if warning == .low || warning == .descent || warning == .verify75 || warning == .observe50 { warning = nil }
            if wasFull == .requested || fullRequest == .requested { checkOnWake = true }
            generation += 1
            registeredAt = nil
            registration = .unknown
            nextRegistration = 0
        }
        updateRegistration()
        runningConflict = Guard.conflict
        pollManagedSession()
        if let s = sample, s.registryIsFresh(at:Date()) {
            if let prev = previous {
                let mismatch = s.conflicts(with:prev)
                if s.registryUpdatedAt != prev.registryUpdatedAt || mismatch { trendConflict = mismatch }
            }
            previous = s
            forecast = policy.predict(percent:s.percent, onAC:s.onAC, temperatureC:nil,
                time:ProcessInfo.processInfo.systemUptime,
                plan:Plan(limit:limit,band:band,simulateLowLimit:plan.experimental), systemOverride:fullRequest.blocksNewLimit)
        } else {
            forecast = .invalid; previous = nil; policy = Policy(); trendConflict = false
        }
        syncLimitSelection()
        checkThreshold()
        #if PIZZA_NATIVE
        updateAuto50()
        verifySupervisor()
        checkControl()
        #endif
        logLongObservation()
        #if PIZZA_NATIVE
        checkSafetyRestore()
        #endif
        desk.accept(sample,now:Date(),override:fullRequest,conflict:trendConflict)
        timeline.append(sample,now:Date(),conflict:trendConflict)
        if fullRequest == .requested && trial.started {
            trial.interrupt()
            watching = false
        }
        // A stale pack timestamp must not hide a live IOPS transition.
        if watching && plan.experimental && fullRequest == .notObserved {
            if let s = sample {
                if (0...selectedLower).contains(s.percent) && !trendConflict && !reachedLower && s.registryIsFresh(at:Date()) {
                    reachedLower = true
                    NSSound.beep()
                    NSApp.requestUserAttention(.informationalRequest)
                }
                if !sessionBusy || (registration == .limit(selectedUpper) && reading?.systemLimit == selectedUpper) { trial.accept(s) }
            } else { trial.interrupt() }
            if trial.finished { watching = false }
        }
        if recording && !historyBusy { updateHistory(trendConflict ? nil : sample) }
        considerCompletion()
        #if PIZZA_NATIVE
        if !busy && !connected && (needsAttention || sessionBusy) && reconnect.ready(uptime:ProcessInfo.processInfo.systemUptime) {
            discover()
        }
        if !busy && connected && warning == nil && !waiting, let reading,
           checkOnWake || Date().timeIntervalSince(reading.checkedAt) >= (limitNotice != nil && reading.systemLimit != limitNotice?.target ? 4 : stableIdle ? 285 : sessionBusy || armedLimit ? 30 : needsAttention ? 120 : 300) {
            checkOnWake = false
            perform(nil)
        }
        #endif
    }
    // Independent diagnostic only. Never use this command to write a limit.
    func invalidateSessionReadings() {
        generation += 1
        nextRegistration=0
        registeredAt=nil
        registration = .unknown
        updateRegistration()
    }
    private func updateRegistration() {
        guard #available(macOS 27, *), !checkingRegistration else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        guard uptime >= nextRegistration else { return }
        let key = generation
        checkingRegistration = true
        nextRegistration = uptime + (limitNotice != nil ? 4 : stableIdle ? 285 : 30)
        Task {
            let value = await Task.detached(priority:.utility) { PowerRegistration.read() }.value
            checkingRegistration = false
            guard key == generation else { updateRegistration(); return }
            let changed = registration != value
            registration = value
            registeredAt = Date()
            reconcileLimitNotice()
            syncLimitSelection()
            #if PIZZA_NATIVE
            checkControl()
            #endif
            if changed && !sleepingNow {
                if connected && !busy && !waiting && warning == nil && (reading?.systemLimit).map({value != .limit($0)}) == true { perform(nil) }
                scheduleRefresh()
            }
        }
    }
    func refreshDesk() {
        nextRegistration = 0
        refresh()
        if !busy && warning == nil {
            if connected { perform(nil) }
            #if PIZZA_NATIVE
            if !connected { discover() }
            #endif
        }
    }
    var lastFull: Date? {
        let now = Date()
        return ([desk.lastFull] + history.days.map { $0.lastFullAt }).compactMap { $0 }
            .filter { $0 <= now }.max()
    }
    func beginWatch() {
        guard plan.experimental, !trial.started else { return }
        trial = HoldSession(target:selectedUpper)
        externalCheck = .unknown
        watching = true
        reachedLower = false
        refresh()
    }
    private func considerCompletion() {
        guard !busy, connected, !waiting, runningConflict == nil,
              let r = reading, r.mayEndTopUpAutomatically, let deadline = r.topUpExpiresAt else { return }
        let reason = Care.endReason(sample:sample,now:Date(),deadline:deadline,heat:heat.state,conflict:trendConflict)
        let elapsed = localDeadline.map { ContinuousClock.now >= $0 } == true
        guard let reason = reason ?? (elapsed ? .expired : nil) else { return }
        if warning == .endFull || warning == .restore || warning == .release { warning = nil }
        ending = reason
        perform(.endFull)
    }
    private func syncExpiry(_ r:LimitReading) {
        let deadline = r.mayEndTopUpAutomatically ? r.topUpExpiresAt : nil
        guard deadline != expiryKey else { return }
        expiryTimer?.cancel()
        expiryKey = deadline
        localDeadline = nil
        guard let deadline else { return }
        let interval = min(3*3600,max(0, deadline.timeIntervalSinceNow))
        localDeadline = ContinuousClock.now.advanced(by:.seconds(interval))
        expiryTimer = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(interval)) } catch { return }
            self?.refresh()
        }
    }
    private func syncExpiryAfterRelease() {
        expiryTimer?.cancel()
        expiryKey = nil
        localDeadline = nil
        reconnect = ReadBackoff()
    }
    static let lowLimitRequirement = tr("50~75% 제어는 Apple Silicon, macOS 27(빌드 \(ChargePlatform.requiredBuild)), 펌웨어 \(ChargePlatform.requiredFirmware) 조합에서만 지원합니다.")
    var lowReason: String? { trialReason(descent:false) }
    var descentReason: String? { trialReason(descent:true) }
    private func trialReason(descent:Bool) -> String? {
        if trial.started { return tr("진행한 관측을 저장하고 초기화한 뒤 새 한도를 요청하세요.") }
        guard plan.experimental else { return tr("일반 한도는 실험 없이 적용할 수 있습니다.") }
        guard SessionInput.supported else { return Self.lowLimitRequirement }
        if sessionBusy { return tr("현재 관리자 시험 또는 복원 상태를 먼저 확인하세요.") }
        guard heat.state == .normal else { return tr("실험은 시스템 열 상태가 정상일 때만 가능합니다.") }
        guard let temp=live.temperatureValue, (0..<40).contains(temp) else {
            return tr("최근 측정한 배터리 온도가 0°C 이상 40°C 미만일 때만 실험합니다.")
        }
        if let hold = fullRequest.trialPause { return hold }
        guard connected, !problem, !waiting, let reading else { return tr("한도를 다시 조회하세요.") }
        if reading.systemLimit == 80 {
            guard let time=registeredAt,(0...330).contains(Date().timeIntervalSince(time)),
                  LimitAgreement.trialAllowed(manual:reading.systemLimit,registration:registration,request:fullRequest,
                                              heat:heat.state,temperature:live.temperatureValue)
            else { return tr("수동 한도와 전원 서비스가 모두 80%인지 다시 확인해야 합니다. 새로고침해 주세요.") }
        }
        return Care.trialBlock(sample:sample,now:Date(),capable:connected && SessionInput.supported,
                        manual:reading.systemLimit,heat:heat.blocked,
                        conflict:trendConflict || runningConflict != nil,hasReceipt:needsAttention,
                        target:selectedUpper,allowDescent:descent)
    }
    var canTopUp: Bool {
        guard !sessionBusy, !busy, !waiting, !problem, connected, runningConflict == nil, !heat.blocked, !trendConflict, !agreement.conflict,
              !fullRequest.blocksNewLimit,
              let r = reading, r.topUpExpiresAt == nil, (80..<100).contains(r.systemLimit),
              let catalog, catalog.available.contains(100), catalog.available.contains(r.systemLimit),
              catalog.available.contains(r.restoreLimit ?? r.systemLimit),
              let s = sample, s.onAC, s.externalConnected == true, s.registryIsFresh(at:Date())
        else { return false }
        return true
    }
    private func updateHistory(_ s:Sample?, readOnly:Bool=false) {
        let prior = logTask
        logTask = Task { [weak self] in
            await prior?.value
            guard let self else { return }
            do {
                if readOnly { history = try await log.snapshot() }
                else { history = try await log.record(s) }
            } catch {
                historyMessage = tr("로컬 기록에 접근할 수 없습니다. 기존 파일은 보존됩니다.")
                recording = false
                UserDefaults.standard.set(false,forKey:"recording")
            }
        }
    }
    func setRecording(_ enabled:Bool) {
        guard !historyBusy else { return }
        recording = enabled
        historyMessage = ""
        UserDefaults.standard.set(enabled,forKey:"recording")
        updateHistory(enabled && !trendConflict ? sample : nil)
    }
    func confirmClearHistory() { warning = .erase }
    private func eraseHistory() {
        guard !historyBusy else { return }
        historyBusy = true
        recording = false
        UserDefaults.standard.set(false,forKey:"recording")
        Task {
            defer { historyBusy = false }
            await logTask?.value
            do {
                try await log.clear()
                history = .empty
                timeline = PowerTimeline()
                historyMessage = tr("배터리 기록 삭제 및 중지 · 진단 로그는 계속 저장됩니다.")
            } catch { historyMessage = tr("기록 삭제를 완료하지 못했습니다.") }
        }
    }
    func exportHistory() {
        guard !historyBusy else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Pizza-History.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        historyBusy = true
        Task {
            defer { historyBusy = false }
            await logTask?.value
            do {
                try await log.exportCSV(to:url)
                historyMessage = tr("내보내기 완료 · ") + url.lastPathComponent
            } catch { historyMessage = tr("CSV 저장 실패 · 다른 위치를 선택하세요.") }
        }
    }
    var explanation: String {
        switch forecast {
        case .battery: tr("배터리 전원 사용")
        case .atLimit: tr("상한 도달 · 대기 예상")
        case .aboveLimit: tr("목표 초과 · 자연 감소 대기 예상")
        case .refill: tr("\(limit)%까지 재충전 예상")
        case .systemManaged: tr("macOS 일시 완충 우선")
        case .hold: tr("\(limit - band)%에서 재충전 예상")
        default: tr("최신 데이터 필요")
        }
    }
    var waiting: Bool { reading?.outcome == .pending || reading?.outcome == .uncertain }
    var blockedReason: String? {
        if sessionBusy { return tr("관리자 시험과 복구 기록을 먼저 확인하세요.") }
        guard !busy, !waiting, !problem, runningConflict == nil else { return nil }
        guard connected, let r = reading, let catalog else { return nil }
        if agreement.conflict { return tr("수동 한도와 전원 등록을 다시 확인할 때까지 변경을 보류합니다.") }
        if r.topUpExpiresAt != nil { return tr("1회 완충을 종료하면 다시 변경할 수 있습니다.") }
        if r.systemLimit < 80 { return tr("\(r.systemLimit)% 실험 중에는 복원만 가능합니다.") }
        if fullRequest.blocksNewLimit { return tr("macOS의 일시 완충 요청이 해제되면 변경할 수 있습니다.") }
        if heat.blocked { return tr("시스템이 식을 때까지 새 설정을 보류합니다.") }
        if limit == r.systemLimit { return tr("저장 목표와 최근 조회한 한도가 같습니다.") }
        let recover = r.restoreLimit ?? r.systemLimit
        #if PIZZA_NATIVE
        if !catalog.available.contains(limit) { return tr("이 Mac에서는 \(limit)% 한도를 설정할 수 없습니다.") }
        if !catalog.available.contains(recover) { return tr("기존 한도 \(recover)%로 복원할 수 없어 적용을 보류합니다.") }
        #else
        if !catalog.available.contains(limit) { return tr("목표 적용에 ‘\(catalog.shortcutPrefix)\(limit)’이 필요합니다.") }
        if !catalog.available.contains(recover) { return tr("이전 값 복원에 ‘\(catalog.shortcutPrefix)\(recover)’이 필요합니다.") }
        #endif
        if trendConflict { return tr("측정값이 일치할 때까지 변경을 보류합니다.") }
        if sample?.onAC != true || sample?.externalConnected != true { return tr("외부 전원을 사용하는 동안 적용할 수 있습니다.") }
        if sample?.registryIsFresh(at: Date()) != true { return tr("배터리 정보가 갱신된 후 다시 확인하세요.") }
        return nil
    }
    var canApply: Bool {
        !busy && !waiting && !problem && connected && reading != nil && catalog != nil &&
            runningConflict == nil && LimitCatalog.levels.contains(limit) && blockedReason == nil
    }
    func openBatterySettings() {
        guard let url = URL(string:"x-apple.systempreferences:com.apple.Battery-Settings.extension"),
              NSWorkspace.shared.open(url) else {
            message = tr("시스템 설정에서 배터리 → 충전을 열어 한도를 확인하세요.")
            return
        }
    }
    func discover() {
        guard !busy else { return }
        connected = false
        catalog = nil
        busy = true
        problem = false
        #if PIZZA_NATIVE
        message = tr("수동 충전 한도를 조회하고 있습니다.")
        #else
        message = tr("전용 단축어를 찾고 있습니다.")
        #endif
        timedCheck?.cancel()
        Task {
            defer { busy = false }
            do {
                let result = try await controller.discover()
                catalog = result
                #if PIZZA_NATIVE
                display(try await controller.connect(result))
                busy = false
                considerCompletion()
                #else
                message = tr("조회용과 설정용 단축어를 확인하세요.")
                warning = .connect
                #endif
            } catch { failed(error); showGuide = true }
        }
    }
    private func failed(_ error: Error) {
        limitNotice = nil
        problem = true
        message = error.localizedDescription
        connected = false
        if needsAttention {
            #if PIZZA_NATIVE
            reconnect.schedule(uptime:ProcessInfo.processInfo.systemUptime)
            message += tr(" 복구 기록이 있습니다. 한도를 다시 조회할 예정입니다.")
            #else
            message += tr(" 변경 기록이 남아 있습니다. 다시 연결해 확인하세요.")
            #endif
        }
    }
    private func display(_ r: LimitReading) {
        if let old = reading, old.systemLimit != r.systemLimit {
            generation += 1
            nextRegistration = 0
            registration = .unknown
            registeredAt = nil
            updateRegistration()
        }
        reading = r; connected = true; problem = false
        reconcileLimitNotice()
        syncLimitSelection()
        #if PIZZA_NATIVE
        if r.topUpExpiresAt==nil && r.outcome != .uncertain && r.outcome != .pending { topWatch.stop() }
        #endif
        syncExpiry(r)
        reconnect = ReadBackoff()
        switch r.outcome {
        #if PIZZA_NATIVE
        case .read: message = tr("시스템 설정의 수동 충전 한도를 확인했습니다.")
        #else
        case .read: message = tr("시스템에서 확인한 한도입니다.")
        #endif
        case .applied: message = tr("\(r.systemLimit)% 설정을 확인했습니다. 실제 유지 여부는 관찰이 필요합니다.")
        case .restored: message = tr("기존 한도 \(r.systemLimit)%로 복원하고 재확인했습니다.")
        case .outsideChange:
            // A change outside the ordinary driver may come from our separate
            // administrator session. This reading alone cannot identify the writer.
            message = tr("수동 충전 한도가 \(r.systemLimit)%로 바뀌었습니다.")
        case .unchanged: message = tr("이미 같은 한도입니다.")
        case .pending: message = tr("반영 대기 중입니다. 같은 명령을 반복하지 않습니다.")
        case .uncertain: message = tr("요청 결과를 확정할 수 없습니다. 시스템 한도와 복구 기록을 확인하세요."); problem = true
        }
        if r.topUpExpiresAt != nil && r.outcome == .applied {
            message = r.mayEndTopUpAutomatically ? tr("1회 완충 중입니다. 종료 후 이전 한도로 돌아갑니다.") :
                tr("이전 실행에서 시작한 1회 완충입니다. 직접 종료해 주세요.")
        }
        if r.outcome == .pending {
            timedCheck?.cancel()
            timedCheck = Task { [weak self] in
                try? await Task.sleep(for:.seconds(15))
                guard !Task.isCancelled, let self, !self.busy, self.connected else { return }
                self.perform(nil)
            }
        }
    }

    func perform(_ action: Prompt?) {
        guard !busy else { return }
        if action == .erase { eraseHistory(); return }
        if action == .stopTrial { trial = HoldSession(target:plan.experimental ? plan.upper : LimitPlan.recommended.upper); watching = false; reachedLower = false; return }
        guard action != .apply || canApply else { return }
        switch action {
        case .observe50: launchManaged(.observe50); return
        case .verify75: launchManaged(.verify75); return
        case .sessionCheck: launchManaged(.check); return
        case .recoverSession: launchManaged(.recover); return
        case .low, .descent: launchManaged(.trial(selectedUpper,descent:action == .descent)); return
        default: if action != nil && sessionBusy { return }
        }
        guard action != .beginFull || canTopUp else { return }
        let target = limit
        if action == .apply { beginLimitNotice(target:target) }
        else if action == .restore, let prior=reading?.restoreLimit { beginLimitNotice(target:prior) }
        else if action != nil { limitNotice = nil }
        busy = true; problem = false; message = tr("시스템 응답을 확인하고 있습니다.")
        timedCheck?.cancel()
        Task {
            defer { busy = false; refresh() }
            do {
                switch action {
                #if !PIZZA_NATIVE
                case .connect:
                    guard let catalog else { throw LimitError.changed }
                    display(try await controller.connect(catalog))
                #endif
                case .erase, .stopTrial: return
                case .low, .descent, .verify75, .observe50, .sessionCheck, .recoverSession: return
                case .beginFull:
                    let expiry=Date().addingTimeInterval(Double(topHours)*3600)
                    #if PIZZA_NATIVE
                    guard let prior=reading?.systemLimit else { throw LimitError.stale }
                    let token:UUID
                    do {
                        token=try await topWatch.arm(prior:prior,until:expiry) { [weak model=self] in model?.watchEnded() }
                    } catch {
                        protectionWarning=tr("종료 감시를 준비할 수 없어 1회 완충을 시작하지 않았습니다.")
                        throw error
                    }
                    let result:LimitReading
                    startingTopUp=true
                    defer { startingTopUp=false }
                    do {
                        result=try await controller.startTopUp(expiresAt:expiry,requestID:token)
                    } catch { topWatch.stop(); throw error }
                    #else
                    let result = try await controller.startTopUp(expiresAt:expiry)
                    #endif
                    display(result)
                case .endFull:
                    let reason = ending
                    ending = nil
                    let result = try await controller.endTopUp(automatically:reason != nil)
                    display(result)
                    if result.outcome == .restored || result.outcome == .applied {
                        message = (reason.map { PizzaLanguage.current.label($0.rawValue) } ?? tr("1회 완충 종료")) + tr(" · \(result.systemLimit)%로 복원했습니다.")
                    }
                case .apply:
                    let result = try await controller.apply(target)
                    display(result)
                case .restore:
                    display(try await controller.restore())
                case .release:
                    try await controller.release()
                    connected = false; reading = nil
                    #if PIZZA_NATIVE
                    topWatch.stop()
                    #endif
                    syncExpiryAfterRelease()
                    message = tr("복구 기록을 해제했습니다. 시스템 설정은 유지됩니다.")
                case nil: display(try await controller.refresh())
                }
            } catch { failed(error) }
        }
    }
    func finish() async -> Bool {
        guard shouldRestore && connected else { return !needsAttention }
        busy = true
        defer { busy = false }
        do {
            if let r=reading, r.mayEndTopUpAutomatically, let prior=r.topUpReturnLimit {
                let returned=try await controller.endTopUp(automatically:true)
                display(returned)
                return returned.systemLimit==prior && returned.topUpExpiresAt==nil &&
                       (returned.outcome == .applied || returned.outcome == .restored)
            }
            display(try await controller.restore(automatically:true))
            return !needsAttention
        } catch { failed(error); return false }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menu: BatteryMenu?
    static func applyTheme(_ value:Int) {
        NSApp.appearance = value == 0 ? nil : NSAppearance(named:value == 1 ? .aqua : .darkAqua)
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        #if PIZZA_NATIVE
        if let id=PizzaLaunch.acceptUpdate() {
            let model=Model.shared
            model.guardedSession=id
            model.guardCheckAt = .distantPast
            model.controlNote=tr("업데이트 완료 · 기존 한도 유지")
            model.verifySupervisor()
            model.logLongObservation("updateHandoff")
        }
        #endif
        Self.applyTheme(UserDefaults.standard.integer(forKey:"pizzaAppearance"))
        menu = BatteryMenu(model: .shared)
        #if !PIZZA_NATIVE
        menu?.showDashboard(Model.shared.tab)
        #endif
    }
    // Reopening the running menu-bar app from Finder provides access to the
    // graph and limit slider without starting or restoring any charge session.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, let menu else { return true }
        menu.showDashboard(5)
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = Model.shared
        guard !model.busy, !model.controlBusy else { return .terminateCancel }
        if model.sessionCommand != nil {
            model.interruptManagedSession()
            if model.sessionJournal != .absent {
                model.tab = 5
                return .terminateCancel
            }
        }
        guard model.needsAttention else { return .terminateNow }
        Task { @MainActor in
            if await model.finish() { sender.reply(toApplicationShouldTerminate:true); return }
            let alert = NSAlert()
            alert.messageText = tr("기존 충전 한도의 복원을 확인하지 못했습니다.")
            alert.informativeText = tr("지금 종료하면 시스템의 현재 설정과 복구 기록이 남습니다.")
            alert.addButton(withTitle:tr("계속 확인"))
            alert.addButton(withTitle:tr("그대로 종료"))
            sender.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
        }
        return .terminateLater
    }
}

@main struct PizzaMenu: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    init() { PizzaLaunch.claimOrExit() }
    var body: some Scene {
        Settings { EmptyView() }
    }
}
