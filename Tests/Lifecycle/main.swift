import AppKit
import ApplicationServices

// Route local key equivalents through this test window only; no global input.
func pressNoticeKey(_ window:NSWindow,_ character:String,_ keyCode:UInt16) {
    guard let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
        windowNumber:window.windowNumber,context:nil,characters:character,charactersIgnoringModifiers:character,isARepeat:false,keyCode:keyCode),
        window.performKeyEquivalent(with:event) else { fputs("FAIL: notice key equivalent was not handled\n",stderr);exit(1) }
}

// No request is sent here. Verify the exact fields before opening a browser.
do {
    for model in [nil, "", "MacTest1,2"] as [String?] {
        let url = FeedbackForm.makeURL(appVersion: "1.0+beta (1)", macOSVersion: "macOS 15.1.0", modelID: model)!
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        precondition(parts.scheme == "https" && parts.host == "docs.google.com")
        precondition(parts.path.hasPrefix("/forms/d/e/") && parts.path.hasSuffix("/viewform"))
        var expected = ["usp": "pp_url", "entry.747699997": "1.0+beta (1)", "entry.1471588217": "macOS 15.1.0"]
        if let model, !model.isEmpty { expected["entry.485402029"] = model }
        let items = parts.queryItems ?? []
        precondition(items.count == expected.count && Set(items.map(\.name)) == Set(expected.keys))
        precondition(items.allSatisfy { expected[$0.name] == $0.value })
        precondition(parts.percentEncodedQuery?.contains("%2B") == true)
    }
    print("PASS: feedback prefill contains only the app version, OS version and optional model ID")
}

// Exercises the production teardown with a Mach port/run-loop source, without
// installing a global event tap or changing Accessibility permissions.
let owner = AppDelegate()
// Reflow presentation text without losing the underlying error or its recovery
// metadata. Unknown/localized text outside these stock sentences is unchanged.
do {
    let stock="작업을 완료할 수 없습니다.(OSStatus 오류 -50.)"
    let formatted=UserFacingText.errorBody(stock)
    precondition(formatted == "작업을 완료할 수 없습니다.\n(OSStatus 오류 -50.)")
    precondition(UserFacingText.errorBody(formatted)==formatted,"formatting is idempotent")
    precondition(UserFacingText.errorBody("권한이 없기 때문에 해당 파일을 저장할 수 없습니다.") == "권한이 없기 때문에\n해당 파일을 저장할 수 없습니다.")
    precondition(UserFacingText.errorBody("Different localized error (13)")=="Different localized error (13)")
    let cause=NSError(domain:NSPOSIXErrorDomain,code:13)
    let original=NSError(domain:NSOSStatusErrorDomain,code:-50,userInfo:[
        NSLocalizedDescriptionKey:stock,NSLocalizedRecoverySuggestionErrorKey:"다시 시도해 주세요.",
        NSUnderlyingErrorKey:cause,"context":"preserved"])
    let shown=UserFacingText.updaterError(original)
    precondition(shown.domain==original.domain && shown.code==original.code)
    precondition(shown.userInfo[NSUnderlyingErrorKey] as? NSError === cause && shown.userInfo["context"] as? String == "preserved")
    precondition(shown.localizedRecoverySuggestion==formatted+"\n\n다시 시도해 주세요.")
    precondition(original.localizedDescription==stock && original.localizedRecoverySuggestion=="다시 시도해 주세요.","original error remains untouched")
    let noUpdate=NSError(domain:"SUSparkleErrorDomain",code:1001,userInfo:[
        NSLocalizedDescriptionKey:"현재 최신 버전을 사용 중입니다!",NSLocalizedRecoverySuggestionErrorKey:"현재 버전을 계속 사용하세요.","appcast":"preserved"])
    let noUpdateShown=UserFacingText.updateNotFound(noUpdate)
    precondition(noUpdateShown.localizedDescription=="현재 최신 버전을 사용 중입니다")
    precondition(noUpdateShown.domain==noUpdate.domain && noUpdateShown.code==noUpdate.code && noUpdateShown.localizedRecoverySuggestion==noUpdate.localizedRecoverySuggestion && noUpdateShown.userInfo["appcast"] as? String == "preserved")
    print("PASS: UI error reflow preserves original domains, codes, causes and recovery metadata")
}
// Out-of-order readiness callbacks must not restore a warning from the previous
// collection state. Check the real menu item without reopening a menu or taps.
do {
    _ = NSApplication.shared
    let app=AppDelegate()
    let diagnostics=app.makeDiagnosticsMenu()
    let noticeIndex=diagnostics.index(of:app.diagnosticStorageItem)
    precondition(diagnostics.items[noticeIndex+1] === app.diagnosticStorageProblemItem)
    precondition(diagnostics.items[noticeIndex+2] === app.diagnosticStorageSeparator)
    precondition(diagnostics.items[noticeIndex+3] === app.inputIncidentItem,"notice and its divider precede manual recording")
    precondition(!diagnostics.autoenablesItems && app.diagnosticStorageItem.action==nil && !app.diagnosticStorageItem.isEnabled)
    precondition(app.diagnosticStorageItem.view === app.diagnosticStorageNoticeView)
    precondition(app.diagnosticStorageNoticeView.hitTest(.zero)==nil && !app.diagnosticStorageNoticeView.acceptsFirstResponder,"information view cannot receive a click or keyboard focus")
    var replies:[(DiagnosticStorageHealth)->Void]=[]
    app.diagnosticStorageHealthLoader={replies.append($0)}
    func settle(){RunLoop.current.run(until:Date().addingTimeInterval(0.03))}
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:0))
    settle();precondition(app.diagnosticStorageItem.title.contains("저장하지 못하고"))
    precondition(!app.diagnosticStorageProblemItem.isHidden,"unknown failure offers a real detail route")
    var presented:[DiagnosticStorageHealth]=[]
    app.diagnosticStorageProblemPresenter={presented.append($0)}
    app.showDiagnosticStorageProblem()
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:0))
    settle();precondition(presented.count==1 && presented[0].notice?.detail.contains("미확인")==true,"detail action fetches current health instead of acknowledging history")
    app.refreshDiagnosticLogAvailability()
    app.refreshDiagnosticLogAvailability()
    replies.removeLast()(.init(readiness:.unavailable,missingWrites:0,collectionEnabled:false))
    settle();precondition(app.diagnosticStorageItem.isHidden)
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:0))
    settle();precondition(app.diagnosticStorageItem.isHidden,"stale ON failure cannot overwrite OFF")
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:2,collectionEnabled:false))
    settle();precondition(app.diagnosticStorageItem.isHidden,"historical failures do not warn while OFF")
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.ready,missingWrites:11))
    settle();precondition(app.diagnosticStorageItem.isHidden,"successful ON clears warning without menu reopening")
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:12))
    settle();precondition(!app.diagnosticStorageItem.isHidden,"a new current failure warns again")
    app.refreshDiagnosticLogAvailability()
    let space=DiagnosticStorageIssue(component:.detail,failure:.posix(.storageWrite,ENOSPC),retry:.automatic)
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:13,currentFailure:space.failure,manualCaptureAvailable:true,issues:[space]))
    settle()
    precondition(app.diagnosticStorageNoticeView.titleLabel.stringValue=="진단 기록을 저장할 공간이 부족합니다")
    precondition(app.diagnosticStorageNoticeView.detailLabel.stringValue=="공간을 확보해 주세요 · 자동 재시도 중")
    precondition(!app.diagnosticStorageItem.isEnabled && app.diagnosticStorageProblemItem.isHidden && !app.diagnosticStorageSeparator.isHidden)
    precondition(app.inputIncidentItem.isEnabled==InputIncidentTrace.shared.enabled,"disk warning alone keeps admission enabled")
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:13,currentFailure:.posix(.storageWrite,ENOSPC),manualCaptureAvailable:false))
    settle();precondition(!app.inputIncidentItem.isEnabled,"capacity failure disables manual action")
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.ready,missingWrites:13,manualCaptureAvailable:true))
    settle()
    precondition(app.diagnosticStorageItem.isHidden && app.diagnosticStorageProblemItem.isHidden && app.diagnosticStorageSeparator.isHidden,"recovery hides information, detail action and divider")
    precondition(app.inputIncidentItem.isEnabled==InputIncidentTrace.shared.enabled,"recovery restores admission without clearing history")
    var statuses:[DiagnosticManualCapture.Status]=[]
    app.diagnosticManualNoticePresenter={statuses.append($0)}
    app.diagnosticManualMarker={reply in reply(.waiting);reply(.saved);reply(.incomplete);reply(.unavailable)}
    app.markInputIncident()
    precondition(statuses == [.waiting,.saved,.incomplete,.unavailable],"manual action routes only its real request results")
    // Four status changes left older health reads in flight.
    let earlier = replies
    replies.removeAll()
    let low = DiagnosticSpaceGuard.State(suspended:true,low:true,stopID:1)
    for _ in 0..<3 {
        app.refreshDiagnosticLogAvailability()
        replies.removeFirst()(.init(readiness:.unavailable,missingWrites:0,collectionEnabled:false,manualCaptureAvailable:false,space:low))
        settle()
        precondition(!app.inputDiagnosticsItem.isEnabled && !app.inputIncidentItem.isEnabled)
        precondition(app.diagnosticStorageNoticeView.detailLabel.stringValue.contains("2GB"))
        precondition(!app.diagnosticStorageProblemItem.isHidden)
    }
    for reply in earlier { reply(.init(readiness:.ready,missingWrites:0)) }
    settle()
    precondition(!earlier.isEmpty && !app.inputDiagnosticsItem.isEnabled, "stale ready response must not re-enable")
    precondition(presented.count == 2, "one alert per automatic stop")
    var recovered = low
    recovered.low = false
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:0,collectionEnabled:false,manualCaptureAvailable:false,space:recovered))
    settle()
    precondition(app.inputDiagnosticsItem.isEnabled && !app.inputIncidentItem.isEnabled && presented.count == 2)
    let deniedState = DiagnosticSpaceGuard.State(suspended: true, stopID: 2, stoppedForAccess: true, accessUnavailable: true)
    for _ in 0..<3 {
        app.refreshDiagnosticLogAvailability()
        replies.removeFirst()(.init(readiness: .unavailable, missingWrites: 0, collectionEnabled: false,
                                   manualCaptureAvailable: false, space: deniedState))
        settle()
        precondition(!app.inputDiagnosticsItem.isEnabled && !app.inputIncidentItem.isEnabled)
        precondition(app.diagnosticStorageNoticeView.detailLabel.stringValue.contains("권한"))
        precondition(app.inputDiagnosticsItem.toolTip?.contains("2GB") == false)
    }
    precondition(presented.count == 3, "one separate access-denied alert")
    app.refreshDiagnosticLogAvailability()
    replies.removeFirst()(.init(readiness:.ready,missingWrites:0))
    settle()
    app.diagnosticStorageProblemPresenter=nil
    replies.removeAll()
    app.showDiagnosticStorageProblem()
    let denied=DiagnosticStorageIssue(component:.detail,failure:.posix(.storageWrite,EACCES),retry:.stopped)
    replies.removeFirst()(.init(readiness:.unavailable,missingWrites:1,issues:[denied]))
    settle()
    let problem=app.diagnosticStorageProblem!
    precondition(problem.window.title==UserFacingText.storageProblemWindowTitle && !problem.detailsExpanded,"storage help uses a titled HanQ window with collapsed technical details")
    precondition(problem.feedbackButton.title=="피드백 남기기…","feedback is the primary action")
    precondition(!problem.message.contains("전후 상세 기록") && !(problem.summary?.action ?? "").contains("손쉬운 사용"),"single failure omits the internal heading and unrelated permission explanation")
    var feedbackOpened=0
    app.feedbackPageOpener={_ in feedbackOpened+=1;return true}
    pressNoticeKey(problem.window,"\u{1b}",53)
    precondition(feedbackOpened == 0 && !problem.isVisible)
    let failure = DiagnosticStorageHealth(readiness: .unavailable, missingWrites: 1, issues: [denied])
    problem.update(failure, show: true)
    var reviewCalls = 0
    problem.onReview = { reviewCalls += 1 }
    let export = problem.window.contentView!.subviews.compactMap { $0 as? NSButton }
        .first { $0.title == "진단 기록 내보내기…" }!
    export.performClick(nil)
    precondition(reviewCalls == 1 && feedbackOpened == 0 && !problem.isVisible)
    problem.update(failure, show: true)
    pressNoticeKey(problem.window,"\r",36)
    precondition(feedbackOpened==1 && !problem.isVisible,"primary action actually opens the existing feedback route once")
    precondition(reviewCalls == 1, "feedback must not prepare another export")
    print("PASS: production gray notice/order/divider, admission/recovery/stale replies and manual result presentation routing")
}

owner.enabled = true
owner.koreanEnabled = true
owner.hanjaEnabled = true
_ = owner.filter.process(type: .flagsChanged, key: 54,
    flags: CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10), acceptNewPress: true)
_ = owner.optionFilter.process(type: .flagsChanged, key: 61,
    flags: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40), acceptNewPress: true)
var context = CFMachPortContext()
let port = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, &context, nil)!
let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)!
owner.tap = port
owner.tapSource = source
CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
owner.stopMapping()
precondition(!owner.enabled && !owner.koreanEnabled && !owner.hanjaEnabled)
precondition(owner.tap == nil && owner.tapSource == nil)
precondition(!CFMachPortIsValid(port) && !CFRunLoopSourceIsValid(source))
precondition(!owner.filter.consuming && !owner.optionFilter.consuming)
owner.stopMapping()
let flags = CGEventFlags.maskCommand
let result = owner.filter.process(type: .keyDown, key: 0, flags: flags, acceptNewPress: false)
precondition(!result.consume && result.flags == flags)
print("PASS: production teardown releases port/source, clears held keys, passes input, and is idempotent")

// A restriction must remove the real input hook and prevent every activation route.
_ = NSApplication.shared
owner.statusIcon.start(menu: NSMenu())
owner.enabled = true; owner.koreanEnabled = true; owner.hanjaEnabled = true
let prefs = UserDefaults.standard
let before = [prefs.object(forKey: "koreanKeyEnabled"), prefs.object(forKey: "hanjaKeyEnabled")]
owner.setUpdateRestricted(true)
owner.startMapping()
owner.toggleKorean(); owner.toggleHanja()
precondition(owner.updateRestricted && !owner.enabled && owner.tap == nil)
precondition(!owner.pendingActivation && !owner.toggleItem.isEnabled && !owner.hanjaItem.isEnabled)
precondition(String(describing: before) == String(describing: [prefs.object(forKey: "koreanKeyEnabled"), prefs.object(forKey: "hanjaKeyEnabled")]))
owner.statusIcon.stop()
print("PASS: mandatory-update restriction disables input, blocks reactivation and preserves preferences")

// Exercise the real notice and status rendering without a global event tap.
let interrupted = AppDelegate()
interrupted.permissionGranted = true
interrupted.noteInputInterruption(.timeout)
precondition(interrupted.inputInterruption == .timeout)
precondition(interrupted.menuStatus.title.contains("응답 시간 초과"))
precondition(interrupted.menuStatus.toolTip?.contains("다시 켜세요") == true)
let notice = interrupted.inputMonitoringNotice.panel!
func noticeText(_ panel:NSPanel)->String { panel.contentView!.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator:"\n") }
precondition(noticeText(notice).contains("한영·한자키 기능이 중단됐어요"))
precondition(notice.title == "한Q - 한영·한자키 기능 중단")
precondition(!noticeText(notice).contains("입력 감시") && !interrupted.menuStatus.title.contains("입력 감시"))
precondition(notice.isVisible && noticeText(notice).contains("응답 시간 초과"))
if let path = ProcessInfo.processInfo.environment["HANQ_NOTICE_PREVIEW"],
   let view = notice.contentView,
   let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
interrupted.inputMonitoringNotice.closeButton!.performClick(nil)
precondition(!notice.isVisible && interrupted.inputInterruption == .timeout)
interrupted.noteInputInterruption(.timeout)
precondition(!notice.isVisible, "repeat notification must not reopen a dismissed notice")
interrupted.noteInputInterruption(.systemInput)
precondition(notice.isVisible && interrupted.menuStatus.title.contains("시스템에서 중단"))
interrupted.inputMonitoringNotice.closeNotice()
interrupted.setUpdateRestricted(true)
interrupted.startMapping()
precondition(interrupted.inputInterruption == .systemInput && interrupted.tap == nil)
precondition(interrupted.menuStatus.title.contains("업데이트") && interrupted.menuStatus.toolTip == nil)
interrupted.updateRestricted = false
interrupted.permissionGranted = false
interrupted.refreshStatus()
precondition(interrupted.menuStatus.title.contains("손쉬운 사용") && interrupted.menuStatus.toolTip == nil)
precondition(InputMonitoringInterruption(eventType: .tapDisabledByTimeout) == .timeout)
precondition(InputMonitoringInterruption(eventType: .tapDisabledByUserInput) == .systemInput)
precondition(InputMonitoringInterruption(eventType: .keyDown) == nil)
print("PASS: interruption reason, nonmodal notice, dismissed/repeated notice, failed restart and permission/policy precedence")

// Feedback never waits for diagnostics. Optional export uses a fresh immutable
// snapshot; all files are synthetic and browser opening is intercepted.
do {
 let fm=FileManager.default
 let root=fm.temporaryDirectory.appendingPathComponent("hanq-interruption-feedback-"+UUID().uuidString)
 try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
 defer {try? fm.removeItem(at:root)}
 let store = DiagnosticSharedStore(directory:root.appendingPathComponent("store"),preserve:true)
 let run = UUID().uuidString
 let value:[String:Any] = ["schema":1,"runID":run,"incident":1,"phase":0,"trigger":5]
 let metadata = try JSONDecoder().decode(DiagnosticJSON.self,from: JSONSerialization.data(withJSONObject:value))
 precondition(store.submit(.init(metadata:metadata,frames:[],run:run,incident:1,phase:0,trigger:5,milliseconds:1000)))
 let directory=root.appendingPathComponent("snapshot")
 try fm.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
 try store.copySnapshot(into:directory)
 let snapshot=try DiagnosticReviewSnapshot(directory:directory)
 let app=AppDelegate()
 app.permissionGranted=true
 var opened=0,loads=0
 var complete:((Result<DiagnosticReviewSnapshot,Error>)->Void)?
 app.feedbackPageOpener={_ in opened+=1;return true}
 app.interruptionSnapshotLoader={loads+=1;complete=$0}
 func show(){app.noteInputInterruption(.timeout);app.inputMonitoringNotice.show(.timeout)}
 func clickExport(){app.inputMonitoringNotice.exportButton!.performClick(nil)}
 func clickFeedback(){pressNoticeKey(app.inputMonitoringNotice.panel!,"\r",36)}
 show()
 let notice=app.inputMonitoringNotice
 precondition(noticeText(notice.panel!).contains("진단 기록을 첨부해"))
 precondition(notice.closeButton?.title=="닫기" && notice.closeButton?.keyEquivalent=="\u{1b}")
 precondition(notice.feedbackButton!.title==UserFacingText.feedbackAction)
 precondition(notice.exportButton!.frame.maxX < notice.feedbackButton!.frame.minX)
 pressNoticeKey(notice.panel!,"\u{1b}",53)
 precondition(!notice.isVisible && opened==0 && loads==0,"Escape closes without opening feedback or reading logs")
 show()
 clickFeedback()
 precondition(opened==1 && loads==0 && app.diagnosticReview==nil && !notice.isVisible,
              "feedback opens directly without reading records or creating an archive")
 precondition(app.inputInterruption == .timeout && !app.enabled && app.tap==nil)
 show()
 // A menu can still be disabled before its asynchronous refresh sees a log.
 precondition(!app.inputDiagnosticExportItem.isEnabled)
 clickExport();app.exportInputInterruption()
 precondition(loads==1 && !notice.exportButton!.isEnabled && notice.feedbackButton!.isEnabled)
 complete?(.success(snapshot))
 precondition(opened==1 && app.diagnosticReview?.hasRecords==true && app.diagnosticReview?.window?.isVisible==true)
 precondition(!notice.isVisible && !app.enabled && app.tap==nil)
 func waitForWindow(_ ready:()->Bool) {
  let deadline=Date().addingTimeInterval(5)
  while !ready() && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
  precondition(ready(), "window animation did not settle")
 }
 app.diagnosticReview?.window?.miniaturize(nil)
 waitForWindow {app.diagnosticReview?.window?.isMiniaturized==true}
 show();clickExport();complete?(.success(snapshot))
 waitForWindow {app.diagnosticReview?.window?.isMiniaturized==false}
 precondition(opened==1)
 app.diagnosticReview?.close()
 precondition(app.diagnosticReview==nil)
 show();clickExport();complete?(.failure(DiagnosticLogExport.Failure.noLogs))
 precondition(opened==1 && app.diagnosticReview?.window?.isVisible==true && !notice.isVisible,
              "empty export remains a review result and never redirects to a browser")
 show();clickExport();complete?(.failure(DiagnosticLogExport.Failure.unavailable))
 precondition(opened==1 && app.diagnosticReview?.window?.isVisible==true)
 precondition(app.diagnosticReview?.hasRecords==false)
 // A previously failed review can be reused when fresh records become available.
 show();clickExport();complete?(.success(snapshot))
 precondition(app.diagnosticReview?.hasRecords==true)
 app.diagnosticReview?.close()
 show();clickExport();let abandonedForFeedback=complete
 let beforeFeedbackLoads=loads
 clickFeedback()
 precondition(opened==2 && loads==beforeFeedbackLoads && app.diagnosticReview==nil && !notice.isVisible,
              "feedback stays available during a pending export and cancels its presentation")
 abandonedForFeedback?(.success(snapshot))
 precondition(opened==2 && app.diagnosticReview==nil && !notice.isVisible)
 show();clickExport();let stale=complete
 notice.panel!.performClose(nil)
 precondition(!notice.isVisible && notice.exportButton!.isEnabled,"titlebar close cancels pending lookup and resets the button")
 show();clickExport()
 stale?(.failure(DiagnosticLogExport.Failure.noLogs))
 precondition(opened==2 && notice.isVisible && !notice.exportButton!.isEnabled)
 app.setUpdateRestricted(true)
 complete?(.success(snapshot))
 precondition(opened==2 && app.diagnosticReview==nil && !notice.isVisible)
 precondition(app.inputInterruption == .timeout && app.tap==nil)
 print("PASS: Return opens direct feedback and Escape closes; optional export/review reuse, empty/error states and feedback/close/policy cancellation of stale results")
}

precondition(owner.updater.responds(to: NSSelectorFromString("updater:didFinishLoadingAppcast:")))
precondition(owner.updater.responds(to: NSSelectorFromString("allowedChannelsForUpdater:")))
print("PASS: Sparkle optional delegate callbacks use the expected Objective-C selectors")

// Product repair paths must never edit the same field concurrently.
let combined=AppDelegate()
// A fresh delegate starts without cached permission. Only the granted
// fixture below should exercise the preference and mutual exclusion.
combined.koreanEnabled=true
precondition(!combined.inputPermissionReady)
precondition(!combined.mismatchRecovery.engine.canToggleRightCommand())
precondition(!combined.mismatchRecovery.engine.canObserve())
precondition(!combined.mismatchRecovery.engine.canBeginRepair())
precondition(!combined.onsetRecovery.canBeginRepair())
combined.permissionGranted=true
let unavailable = combined.freshPermissionGate.block()
precondition(!combined.inputPermissionReady)
precondition(!combined.mismatchRecovery.engine.canToggleRightCommand())
precondition(!combined.mismatchRecovery.engine.canObserve())
precondition(!combined.mismatchRecovery.engine.canBeginRepair())
precondition(!combined.onsetRecovery.canBeginRepair())
precondition(combined.freshPermissionGate.restore(unavailable) && combined.inputPermissionReady)

combined.koreanEnabled=false
precondition(!combined.mismatchRecovery.engine.canToggleRightCommand())
combined.koreanEnabled=true
precondition(combined.mismatchRecovery.engine.canToggleRightCommand())
combined.mismatchRecovery.engine.recovering=true
precondition(!combined.onsetRecovery.canBeginRepair())
combined.mismatchRecovery.engine.recovering=false
let onset=OnsetRecoveryEngine();combined.onsetRecovery.engine=onset
onset.recovering=true
precondition(!combined.mismatchRecovery.engine.canObserve())
precondition(!combined.mismatchRecovery.engine.canBeginRepair())
onset.recovering=false
precondition(combined.mismatchRecovery.engine.canObserve())
precondition(combined.mismatchRecovery.engine.canBeginRepair())
print("PASS: product onset/mismatch exclusion and right Command preference")

// A tagged/session-level right Command may bypass the HID boundary gate.
// The primary mapping must still queue a user boundary instead of switching
// relative to recovery's temporary ABC input source.
let transition=AppDelegate()
transition.permissionGranted=true
transition.sourceSwitchBarrier.read={nil}
transition.sourceSwitchBarrier.readObservation=nil
transition.selectionSourceSwitch.focus={nil}
let recovery=transition.mismatchRecovery.engine
recovery.recovering=true;recovery.recoverySourceID=mismatchKoreanID
recovery.intendedSource=mismatchKoreanID
recovery.testSource={"com.apple.keylayout.ABC"}
var directSwitches=0
transition.selectionSourceSwitch.selectSource={_ in directSwitches+=1;return noErr}
let blockedSwitch=transition.freshPermissionGate.block()
precondition(transition.switchInputSource(to:mismatchKoreanID) != noErr)
precondition(recovery.intendedSource==mismatchKoreanID && directSwitches==0)
precondition(transition.freshPermissionGate.restore(blockedSwitch))
precondition(transition.switchInputSource(to:mismatchKoreanID)==noErr)
precondition(recovery.intendedSource==recovery.englishID && directSwitches==0)
precondition(transition.switchInputSource(to:mismatchKoreanID)==noErr)
precondition(recovery.intendedSource==mismatchKoreanID && directSwitches==0)
recovery.recovering=false
transition.selectionSourceSwitch.currentSource={"com.apple.keylayout.ABC"}
precondition(transition.switchInputSource(to:mismatchKoreanID)==noErr && directSwitches==1)
print("PASS: primary source switch honors recovery intent, queues each boundary once and preserves normal switching")

// A queued switch has not changed the editor's source. Its preceding Korean
// candidate must remain available while the barrier waits for that repair.
let waiting=AppDelegate(), waitingField=AXUIElementCreateApplication(12345)
waiting.permissionGranted=true
let detector=waiting.mismatchRecovery.engine
var waitingText="",waitingRange=NSRange(location:0,length:0),waitingSource=mismatchKoreanID
let boundary=waiting.sourceSwitchBarrier
// Reading a real foreground window here would invalidate the synthetic field.
boundary.readFocus={waitingField}
boundary.readObservation=nil
boundary.read={.init(field:waitingField,text:waitingText,selection:waitingRange)}
boundary.source={waitingSource};boundary.ready={true}
boundary.select={waitingSource=$0;return noErr}
func observedKey(_ code:CGKeyCode)->CGEvent {
    let event=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true)!
    event.flags=[];return event
}
boundary.observe(.keyDown,observedKey(2));boundary.observe(.keyDown,observedKey(40))
var preceding=MismatchRecoveryPlan(before:"",caret:0)
_ = preceding.append(code:2,shift:false);_ = preceding.append(code:40,shift:false)
detector.plan=preceding;detector.planElement=waitingField
waitingText="ㅇㅏ";waitingRange=NSRange(location:2,length:0)
precondition(waiting.switchInputSource(to:"com.apple.keylayout.ABC",at:1000)==noErr)
precondition(detector.plan?.replayRoman=="dk" && detector.lastUserSourceSwitchTimestamp==0,
             "queued switch must preserve preceding repair detection until editor acknowledgment")
boundary.step()
precondition(waitingSource==mismatchKoreanID && detector.plan != nil)
waitingText="아";waitingRange=NSRange(location:1,length:0)
boundary.step()
precondition(waitingSource=="com.apple.keylayout.ABC" && detector.plan==nil && detector.lastUserSourceSwitchTimestamp==1000)
boundary.fail("test_end")
print("PASS: queued user switch preserves preceding Korean candidate and advances timestamp only at verified source change")

// An actual change of field must still discard the previous prediction.
do {
    let a = AXUIElementCreateApplication(13579), b = AXUIElementCreateApplication(24680)
    let separate = SourceSwitchBarrier()
    var active = a
    var resets = 0
    separate.source = { mismatchKoreanID }
    separate.readFocus = { active }
    separate.read = { .init(field:active,text:"",selection:NSRange(location:0,length:0)) }
    separate.trace = { if $0 == "observation_field_changed" { resets += 1 } }
    separate.observe(.keyDown,observedKey(2))
    precondition(separate.expected?.0 == "ㅇ")
    active = b
    separate.observe(.keyDown,observedKey(40))
    precondition(resets == 1 && separate.expected?.0 == "ㅏ")
    separate.fail("test_end")
    print("PASS: synthetic focus change clears prior text while a stable focus keeps composition")
}

// The onset replay bypasses the main tap, but must still feed source-boundary
// prediction once. A subsequent physical vowel/final continues its composition.
do {
 let app=AppDelegate(), field=AXUIElementCreateApplication(23456)
 let b=app.sourceSwitchBarrier, c=app.onsetRecovery
 var text="abc ㄱ",range=NSRange(location:5,length:0),source=mismatchKoreanID,ready=false
 b.read={.init(field:field,text:text,selection:range)};b.readFocus={field};b.source={source};b.ready={ready}
 b.applySelection={_,r in range=r;return true};b.commitSelection={_ in noErr}
 b.select={source=$0;return noErr}
 c.launchEngine={$0.enabled=true};c.replaceStoppedEngine()
 let engine=c.engine!
 engine.testPost={_ in};engine.testSource={source}
 engine.willBeginRepair()
 engine.willReplay(field,"abc ",4)
 var plan=OnsetRecoveryPlan(before:"abc ",caret:4);plan.codes=[(15,false)];plan.roman="ㄱ";plan.allowSingle=true
 engine.currentPlan=plan;engine.replayStarted=true
 precondition(engine.post(observedKey(15)))
 let physicalVowel=observedKey(40)
 b.observeBeforeOnset(.keyDown,physicalVowel,waiting:true)
 precondition(b.expected?.0=="abc ㄱ","main tap defers key that the onset gate may hold")
 // The downstream mismatch handler can strip its token; timestamp remains.
 physicalVowel.setIntegerValueField(.eventSourceUserData,value:0)
 engine.didProcessPhysicalKey(physicalVowel,false)
 precondition(engine.post(observedKey(40)))
 precondition(b.expected?.0=="abc 가","posted onset and held vowel replace old prediction exactly once")
 ready=true
 let final=observedKey(2)
 b.observeBeforeOnset(.keyDown,final,waiting:true)
 engine.didProcessPhysicalKey(final,true)
 engine.didProcessPhysicalKey(final,true)
 precondition(b.expected?.0=="abc 강","physical final consonant continues replayed composition")
 let all=observedKey(0);all.flags = .maskCommand
 b.observe(.keyDown,all);b.step()
 precondition(range.length==0,"posting alone cannot authorize select-all before editor text")
 text="abc 강";range=NSRange(location:5,length:0)
 b.step();b.step();b.step()
 precondition(!b.busy && range==NSRange(location:0,length:5),"one select-all after onset replay completes at acknowledged body")
 precondition(b.request("com.apple.keylayout.ABC"));b.step();b.step()
 b.observe(.keyDown,observedKey(0))
 precondition(b.expected?.0=="a","source switch and replacement preserve post-onset selected range")
 b.fail("test_end");engine.enabled=false;engine.replayStarted=false
}
print("PASS: production onset replay handoff, continuing final, delayed editor, select-all, source switch and replacement")

precondition(MismatchRecoveryEngine.supportsSnapshotRole("AXComboBox",includeContent:true,allowComboBox:true))
precondition(!MismatchRecoveryEngine.supportsSnapshotRole("AXComboBox",includeContent:true,allowComboBox:false),"automatic mismatch recovery scope remains unchanged")
precondition(!MismatchRecoveryEngine.supportsSnapshotRole("AXComboBox",includeContent:false,allowComboBox:true),"combo cannot bypass text/range validation through role-only snapshot")
precondition(!MismatchRecoveryEngine.supportsSnapshotRole("AXPopUpButton",includeContent:true,allowComboBox:true),"menu-only controls are not text editors")
precondition(SelectionPreservingSourceSwitch.supportsEditableRole("AXComboBox"))
precondition(!SelectionPreservingSourceSwitch.supportsEditableRole("AXPopUpButton"))
print("PASS: combo source boundary requires content/range validation without widening automatic mismatch detection")


// Exercise the production onset -> source barrier -> retained-input wiring,
// with owned snapshots and a mocked sender (no taps, OS posts or source changes).
do {
 let b=owner.sourceSwitchBarrier,field=AXUIElementCreateApplication(12345)
 let previousRetained=owner.mismatchRecovery.engine.retained
 for missing in [false,true] {
  b.fail("test_cleanup")
  var text="",range=NSRange(location:0,length:0),source="com.apple.keylayout.ABC",time=0.0,posts=0
  b.now={time};b.ready={true};b.source={source};b.read={.init(field:field,text:text,selection:range)};b.readFocus={field}
  b.select={source=$0;return noErr}
  b.beginOnsetReplay(field:field,before:"",caret:0)
  let inputSource=CGEventSource(stateID:.privateState)!;inputSource.userData=0x4852000100000011
  let original=CGEvent(keyboardEventSource:inputSource,virtualKey:0,keyDown:true)!;original.flags=[];original.timestamp=100
  b.observeBeforeOnset(.keyDown,original,waiting:true)
  let receipt=original.copy()!;receipt.timestamp=200
  if !missing {owner.onsetRecovery.didProcessPhysicalKey(receipt,true);text="a";range=NSRange(location:1,length:0)}
  precondition(b.request("com.apple.inputmethod.Korean.2SetKorean"))
  let next=CGEvent(keyboardEventSource:nil,virtualKey:40,keyDown:true)!;next.flags=[]
  precondition(b.receive(.keyDown,next))
  b.send={event in posts+=1;precondition(!b.receive(event.type,event));b.observe(event.type,event);text=b.expected!.0;range=b.expected!.1}
  for _ in 0..<5 {b.step()}
  if missing {time=1.1;b.step()}
  precondition(posts==(missing ? 0:1),"production callback must release only proved input once")
  precondition(owner.mismatchRecovery.engine.retained.count==previousRetained.count+(missing ? 1:0),"source-boundary retention reaches production retained store only for unproved delivery")
  owner.mismatchRecovery.engine.retained=previousRetained
 }
 b.fail("test_cleanup")
}
print("PASS: production onset identity handoff resumes retimestamped delivery; missing proof retains original once; no OS posts")

if let index=CommandLine.arguments.firstIndex(of:"--diagnose-input-incidents"),index+1<CommandLine.arguments.count {
    owner.markInputIncident()
    InputIncidentTrace.shared.flush()
    let directory=URL(fileURLWithPath:CommandLine.arguments[index+1])
    let files=try! FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
    precondition(!files.isEmpty,"production marker action must persist a metadata incident")
    print("PASS: production incident marker action and diagnostic-enabled lifecycle, no global taps or posts")
}

// A failed boundary must settle observed modifier state without performing the
// deferred action. A retained key is still retained, never posted to the editor.
for initialSource in ["com.apple.keylayout.ABC",mismatchKoreanID] {
 for code: Int64 in [54,61] {
  let app=AppDelegate(),field=AXUIElementCreateApplication(34567),b=app.sourceSwitchBarrier
  var time=0.0,posts=0,switches=0
  b.now={time};b.ready={true};b.source={initialSource};b.readFocus={field}
  b.read={.init(field:field,text:"abc",selection:NSRange(location:3,length:0))}
  b.send={_ in posts+=1};b.select={_ in switches+=1;return noErr}
  let held=CGEventFlags(rawValue:code==54 ? CGEventFlags.maskCommand.rawValue|0x10:CGEventFlags.maskAlternate.rawValue|0x40)
  if code==54 {_=app.filter.process(type:.flagsChanged,key:code,flags:held,acceptNewPress:true)}
  else {_=app.optionFilter.process(type:.flagsChanged,key:code,flags:held,acceptNewPress:true)}
  b.observe(.keyDown,observedKey(0)) // Force a pre-existing unacknowledged insertion.
  precondition(b.request(initialSource==mismatchKoreanID ? "com.apple.keylayout.ABC":mismatchKoreanID))
  let up=observedKey(CGKeyCode(code));up.type = .flagsChanged;up.flags=[]
  precondition(b.receive(.flagsChanged,up))
  time=1.1;b.step()
  precondition(!b.busy && posts==0 && switches==0 && app.mismatchRecovery.engine.retained.count==1)
  let next=code==54 ? app.filter.process(type:.flagsChanged,key:code,flags:held,acceptNewPress:true):app.optionFilter.process(type:.flagsChanged,key:code,flags:held,acceptNewPress:true)
  precondition(next.edge=="right-down","failed boundary must not swallow the next right modifier press")
 }
}
print("PASS: failed boundaries settle observed Command/Option releases in both source directions without posting or switching")

// Do not invent a release when the physical key remains down, or turn a
// deferred re-press into a new action while cleaning up an aborted queue.
for repress in [false,true] {
 let app=AppDelegate(),b=app.sourceSwitchBarrier,field=AXUIElementCreateApplication(45678)
 let held=CGEventFlags(rawValue:CGEventFlags.maskCommand.rawValue|0x10)
 b.read={.init(field:field,text:"abc",selection:NSRange(location:3,length:0))};b.readFocus={field};b.source={mismatchKoreanID}
 _=app.filter.process(type:.flagsChanged,key:54,flags:held,acceptNewPress:true)
 precondition(b.request("com.apple.keylayout.ABC"))
 if repress {
  let up=observedKey(54);up.type = .flagsChanged;up.flags=[];precondition(b.receive(.flagsChanged,up))
  let down=observedKey(54);down.type = .flagsChanged;down.flags=held;precondition(b.receive(.flagsChanged,down))
 } else {
  let letter=observedKey(0);letter.flags=held;precondition(b.receive(.keyDown,letter))
 }
 b.fail("focus_changed")
 let repeated=app.filter.process(type:.flagsChanged,key:54,flags:held,acceptNewPress:true)
 precondition(repeated.edge==nil && app.filter.consuming == !repress)
 _=app.filter.process(type:.flagsChanged,key:54,flags:[],acceptNewPress:true)
 precondition(app.filter.process(type:.flagsChanged,key:54,flags:held,acceptNewPress:true).edge=="right-down")
}
print("PASS: aborted queues preserve a genuinely held key and do not activate a deferred re-press")

// Registered external language and Hanja keys must settle their per-device
// state too, without issuing either action or posting the retained input.
do {
 let suite="taek.in.hanq.boundary-release-tests.\(UUID().uuidString)"
 // Use an independent suite; never touch saved user profiles.
 let isolated=UserDefaults(suiteName:suite)!
 defer {isolated.removePersistentDomain(forName:suite)}
 let profiles=ExternalKeyboardProfiles(defaults:isolated)
 profiles.save(.init(korean:.init(keyCode:61),hanja:.init(keyCode:62)),for:"fixture")
 let device=ExternalKeyboardDevice(registryID:100,identity:"fixture",name:"Fixture",external:true)
 let controller=ExternalKeyboardController(profiles:profiles,devices:.init(snapshot:[100:device]))
 func physical(_ code:CGKeyCode,_ flags:CGEventFlags)->CGEvent {
  let event=observedKey(code);event.type = .flagsChanged;event.flags=flags
  event.setIntegerValueField(CGEventField(rawValue:87)!,value:100);event.setIntegerValueField(.eventSourceUnixProcessID,value:0)
  return event
 }
 for code:CGKeyCode in [61,62] {
  let app=AppDelegate();app.externalKeyboards=controller
  let b=app.sourceSwitchBarrier,field=AXUIElementCreateApplication(56789)
  let held=CGEventFlags(rawValue:code==61 ? CGEventFlags.maskAlternate.rawValue|0x40:CGEventFlags.maskControl.rawValue|0x2000)
  let down=physical(code,held)
  precondition(controller.process(type:.flagsChanged,event:down,active:true,koreanAllowed:true,hanjaAllowed:true).consume)
  b.read={.init(field:field,text:"abc",selection:NSRange(location:3,length:0))};b.readFocus={field};b.source={mismatchKoreanID}
  precondition(b.request("com.apple.keylayout.ABC"));precondition(b.receive(.flagsChanged,physical(code,[])))
  b.fail("deadline")
  precondition(!controller.consuming && app.mismatchRecovery.engine.retained.count==1)
  let next=controller.process(type:.flagsChanged,event:down,active:true,koreanAllowed:true,hanjaAllowed:true)
  precondition(next.consume && (code != 61 || next.korean))
  _=controller.process(type:.flagsChanged,event:physical(code,[]),active:false,koreanAllowed:false,hanjaAllowed:false)
 }
}
print("PASS: retained releases settle registered per-device modifiers without a language or Hanja action")

// A divergent editor cancels before the next physical key, balancing the
// already suppressed right release without retaining or replaying text.
do {
 let app=AppDelegate()
 let b=app.sourceSwitchBarrier,field=AXUIElementCreateApplication(45678)
 var text="",range=NSRange(location:0,length:0),selections=0
 b.read={.init(field:field,text:text,selection:range)};b.source={"com.apple.keylayout.ABC"};b.ready={true};b.select={_ in selections+=1;return noErr}
 b.observe(.keyDown,observedKey(0));text="external";range=NSRange(location:8,length:0)
 let down=CGEvent(keyboardEventSource:nil,virtualKey:54,keyDown:true)!;down.type = .flagsChanged;down.flags=CGEventFlags(rawValue:CGEventFlags.maskCommand.rawValue|0x10)
 precondition(app.filter.process(type:.flagsChanged,key:54,flags:down.flags,acceptNewPress:true).edge=="right-down")
 precondition(b.request(mismatchKoreanID));b.step()
 let up=down.copy()!;up.flags=[];precondition(b.receive(.flagsChanged,up))
 precondition(!b.receive(.keyDown,observedKey(11)) && !b.busy && selections==0)
 precondition(!app.filter.consuming && app.mismatchRecovery.engine.retained.isEmpty)
 precondition(app.filter.process(type:.flagsChanged,key:54,flags:down.flags,acceptNewPress:true).edge=="right-down")
 print("PASS: divergent switch cancellation passes original input and settles product right Command state without text retention")
}

// Private Mach ports model tap identity. No event taps or TCC calls.
do {
    let app = AppDelegate()
    app.permissionGranted = true
    var context = CFMachPortContext()
    let old = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, &context, nil)!
    let current = CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, &context, nil)!
    app.tap = old
    let failed = app.freshPermissionGate.block()
    app.pauseForPermissionProbe(.policy(.probeRead, 1), generation: failed)
    precondition(app.tap == nil && !CFMachPortIsValid(old) && app.permissionProbeFailure != nil)
    var activations = 0
    app.resumeFromPermissionProbe(generation: failed) {
        activations += 1
        app.tap = current
        app.enabled = true
    }
    precondition(app.inputPermissionReady && activations == 1 && app.permissionProbeFailure == nil)
    app.finishRestrictedStop(old)
    app.finishRestrictedStop(current)
    precondition(app.tap === current && CFMachPortIsValid(current) && app.enabled)
    let again = app.freshPermissionGate.block()
    app.finishRestrictedStop(old)
    app.resumeFromPermissionProbe(generation: failed) { preconditionFailure("stale generation") }
    precondition(app.tap === current && !app.inputPermissionReady)
    app.finishRestrictedStop(current)
    precondition(app.tap == nil && !CFMachPortIsValid(current) && !app.enabled)
    app.updateRestricted = true
    app.resumeFromPermissionProbe(generation: again) { preconditionFailure("restricted") }
    precondition(!app.inputPermissionReady)
    app.stopMapping()
    print("PASS: unknown permission blocks switching and repairs, stale stop cannot tear down a restored tap")
}

// A probe can become unavailable during an editor read or web activation.
// Work already in the queue stays held. The next job cannot inherit it.
for failurePoint in ["blocked","read","activation","control"] {
    let b = SourceSwitchBarrier()
    let field = AXUIElementCreateApplication(34567)
    var allowed = true, armed = false
    var calls = 0, posts = 0, held = [CGEventType]()
    var selected = "com.apple.keylayout.ABC"
    b.inputAllowed = { allowed }
    b.read = {
        if armed && failurePoint == "read" { allowed = false }
        return .init(field: field,text: "",selection: NSRange(location: 0,length: 0))
    }
    b.source = { selected }
    b.ready = { true }
    b.webActivation = { _,_ in
        if failurePoint == "activation" { allowed = false }
        return nil
    }
    b.select = { calls += 1; selected = $0; return noErr }
    b.send = { _ in posts += 1 }
    b.retained = { held += $0.map { $0.type } }
    precondition(b.request(mismatchKoreanID,rightCommand: true))
    let first = observedKey(15), up = observedKey(15)
    up.type = .keyUp
    precondition(b.receive(.keyDown,first))
    _ = b.receive(.keyUp,up)
    allowed = failurePoint != "blocked"
    armed = true
    b.step()
    if failurePoint == "control" {
        precondition(allowed && calls == 1 && held.isEmpty)
        b.fail("test_end")
    } else {
        precondition(!allowed && !b.busy && calls == 0 && posts == 0)
        precondition(held == [.keyDown,.keyUp])
        allowed = true
        b.step()
        precondition(calls == 0 && held == [.keyDown,.keyUp] && posts == 0)
    }
}
print("PASS: interrupted permission check fences editor read, activation fallback and replay")
