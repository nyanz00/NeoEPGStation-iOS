#if targetEnvironment(simulator)
import Foundation
import UIKit

private final class NeoEncodeUIProtocol: URLProtocol {
  private static let lock = NSLock()
  private static var records: [[String:Any]] = []
  private static var running: [[String:Any]] = [], waiting: [[String:Any]] = [], scheduled: [[String:Any]] = [], recovery: [[String:Any]] = []
  private static var calls: [String:Int] = [:], bodies: [String:[[String:Any]]] = [:], mutations: [String] = []
  private static var failRecordedIDs = Set<Int>(), failCancelIDs = Set<Int>(), failOrder = false
  private static var postDelay: TimeInterval = 0, encodeGetDelay: TimeInterval = 0
  // The shell and the encode page connect independently. Each namespace
  // handshake and every subsequent poll belongs to just one Engine.IO session.
  private static var socketEvents: [String:[String]] = [:]
  private static var subscriber: String?
  private static func broadcast(_ packet: String) {
    for sid in Array(socketEvents.keys) { socketEvents[sid]?.append(packet) }
  }
  private static var watches: [[String:Any]] = []
  private var cancelled = false
  private let cancellationLock = NSLock()

  override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "encode-ui.invalid" }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() { cancellationLock.lock(); cancelled=true; cancellationLock.unlock() }
  private static func bodyData(_ request: URLRequest) -> Data? {
    var data = request.httpBody
    if data == nil, let stream = request.httpBodyStream {
      stream.open(); defer { stream.close() }; var collected = Data(), buffer = [UInt8](repeating: 0, count: 4096)
      while true { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; collected.append(buffer, count: n) }; data = collected
    }
    return data
  }
  override func startLoading() {
    let raw = Self.bodyData(request), path = request.url!.path, method = request.httpMethod ?? "GET", key = method + " " + path
    let requestBody = raw.flatMap { try? JSONSerialization.jsonObject(with:$0) as? [String:Any] } ?? [:]
    Self.lock.lock()
    Self.calls[key, default:0] += 1
    if method != "GET" { Self.mutations.append(key) }
    if !requestBody.isEmpty { Self.bodies[key,default:[]].append(requestBody) }
    var status = 200, value: Any = [:]
    // URL.path can omit a trailing slash even though absoluteString retains it.
    if path == "/socket.io" || path == "/socket.io/" {
      let sid = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "sid" }?.value
      let text: String
      if method == "POST" {
        if let sid, let raw, Self.socketEvents[sid] != nil {
          if raw == Data("1".utf8) {
            Self.socketEvents.removeValue(forKey:sid)
            if Self.subscriber == sid { Self.subscriber = nil; Self.watches = [] }
          }
          for packet in String(decoding:raw,as:UTF8.self).components(separatedBy:"\u{1e}") where packet.hasPrefix("42") {
            guard let event = try? JSONSerialization.jsonObject(with:Data(packet.dropFirst(2).utf8)) as? [Any],
              event.count == 2, event[0] as? String == "watchEncode" else { continue }
            Self.subscriber = sid
            Self.watches = event[1] as? [[String:Any]] ?? []
          }
        }
        text = "ok"
      }
      else if let sid {
        if let first = Self.socketEvents[sid]?.first {
          text = first; Self.socketEvents[sid]?.removeFirst()
        } else { text = Self.socketEvents[sid] == nil ? "1" : "6" }
      } else {
        let session = UUID().uuidString
        text = "0{\"sid\":\"\(session)\",\"pingInterval\":25000,\"pingTimeout\":20000}"
        Self.socketEvents[session] = ["40{\"sid\":\"\(session)\"}"]
      }
      Self.lock.unlock()
      let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"text/plain"])!
      DispatchQueue.global().asyncAfter(deadline:.now()+0.1) { [self] in
        cancellationLock.lock(); let stopped=cancelled; cancellationLock.unlock(); guard !stopped else { return }
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed); client?.urlProtocol(self,didLoad:Data(text.utf8)); client?.urlProtocolDidFinishLoading(self)
      }
      return
    }
    if path == "/api/config" { value = ["encode":["h264","hevc"],"recorded":["D:\\Encode"]] }
    else if path == "/api/channels" { value = [["id":1,"name":"Fixture Station"]] }
    else if path == "/api/users" { value = ["users":[["id":7,"name":"Fixture user"],["id":8,"name":"Other user"]]] }
    else if path == "/api/recorded" { value = ["records":Self.records,"total":Self.records.count] }
    else if path == "/api/encode", method == "GET" { value = ["runningItems":Self.running,"waitItems":Self.waiting,"scheduledItems":Self.scheduled,"recoveryItems":Self.recovery] }
    else if path == "/api/encode/8101", method == "GET" {
      value = ["id":8101,"status":"running","createdAt":1791023400000,"mode":"AV1-TEST-24",
               "recordedId":7101,"channelId":1,"sourceName":"fixture-source.ts"]
    } else if path == "/api/encode/8101/profile", method == "GET" {
      value = ["mode":"AV1-TEST-24","encoder":"ffmpeg","options":"-crf 24"]
    } else if path == "/api/encode/8101/logs", method == "GET" {
      let lines: [[String:Any]] = [["id":1,"text":"expired","level":"info"],["id":2,"text":"retained","level":"info"],
                                   ["id":3,"text":"draft","level":"info"]]
      value = ["version":3,"reset":true,"truncated":false,"lines":lines]
    }
    else if path == "/api/encode", method == "POST" {
      if let id = requestBody["recordedId"] as? Int, Self.failRecordedIDs.contains(id) { Self.failRecordedIDs.remove(id); status = 503; value = ["message":"fixture queue failure"] }
      else { let id = 5000 + Self.calls[key,default:1]; Self.waiting.append(["id":id,"mode":requestBody["mode"] ?? "h264","recorded":Self.records.first { ($0["id"] as? Int) == (requestBody["recordedId"] as? Int) } ?? Self.records[0]]); value = ["encodeId":id] }
    } else if path == "/api/encode/order", method == "PUT" {
      if Self.failOrder { Self.failOrder = false; status = 409; value = ["message":"EncodeQueueChangedError"] }
      else if let ids = requestBody["encodeIds"] as? [Int] { Self.waiting = ids.compactMap { id in Self.waiting.first { ($0["id"] as? Int) == id } }; value = [:] }
    } else if path.hasPrefix("/api/encode/"), method == "DELETE" {
      let id = Int(path.split(separator:"/").last ?? "") ?? -1
      if Self.failCancelIDs.contains(id) { Self.failCancelIDs.remove(id); status = 503; value = ["message":"fixture cancel failure"] }
      else { Self.running.removeAll { ($0["id"] as? Int) == id }; Self.waiting.removeAll { ($0["id"] as? Int) == id }; Self.scheduled.removeAll { ($0["id"] as? Int) == id }; Self.recovery.removeAll { ($0["id"] as? Int) == id } }
    } else if path.hasSuffix("/retry"), method == "POST" { }
    else { status = 404; value = ["message":"unexpected request: \(key)"] }
    let delay: TimeInterval
    if method == "GET" && path == "/api/encode" {
      delay = Self.encodeGetDelay
      Self.encodeGetDelay = 0
    } else {
      delay = method == "POST" && path == "/api/encode" ? Self.postDelay : 0
    }
    Self.lock.unlock()
    let data = (try? JSONSerialization.data(withJSONObject:value,options:[.fragmentsAllowed])) ?? Data("{}".utf8)
    let response = HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
    DispatchQueue.global().asyncAfter(deadline:.now()+delay) { [self] in
      cancellationLock.lock(); let stopped=cancelled; cancellationLock.unlock(); guard !stopped else { return }
      client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed); client?.urlProtocol(self,didLoad:data); client?.urlProtocolDidFinishLoading(self)
    }
  }
  static func reset(records: [[String:Any]], running: [[String:Any]], waiting: [[String:Any]], scheduled: [[String:Any]], recovery: [[String:Any]], failRecordedIDs: Set<Int> = [], failCancelIDs: Set<Int> = []) {
    lock.lock(); defer { lock.unlock() }; self.records=records; self.running=running; self.waiting=waiting; self.scheduled=scheduled; self.recovery=recovery
    calls=[:]; bodies=[:]; mutations=[]; self.failRecordedIDs=failRecordedIDs; self.failCancelIDs=failCancelIDs; failOrder=false; postDelay=0; encodeGetDelay=0
  }
  static func count(_ key:String)->Int { lock.lock(); defer { lock.unlock() }; return calls[key,default:0] }
  static func body(_ key:String,index:Int = -1)->[String:Any]? { lock.lock(); defer { lock.unlock() }; guard let values=bodies[key] else { return nil }; let i=index < 0 ? values.count+index : index; return values.indices.contains(i) ? values[i] : nil }
  static func allBodies(_ key:String)->[[String:Any]] { lock.lock(); defer { lock.unlock() }; return bodies[key] ?? [] }
  static func orderedIDs()->[Int] { lock.lock(); defer { lock.unlock() }; return waiting.compactMap{$0["id"] as? Int} }
  static func resetQueue(running:[[String:Any]],waiting:[[String:Any]],scheduled:[[String:Any]],recovery:[[String:Any]]) { lock.lock(); self.running=running; self.waiting=waiting; self.scheduled=scheduled; self.recovery=recovery; lock.unlock() }
  static func mutationOrder()->[String] { lock.lock(); defer { lock.unlock() }; return mutations }
  static func makeNextOrderConflict() { lock.lock(); failOrder=true; lock.unlock() }
  static func delayNextPost(_ value:TimeInterval) { lock.lock(); postDelay=value; lock.unlock() }
  static func delayNextEncodeGet(_ value:TimeInterval) { lock.lock(); encodeGetDelay=value; lock.unlock() }
  static func enqueueStatusUpdate() { lock.lock(); broadcast("42[\"updateStatus\"]"); lock.unlock() }
  static func requestCounts() -> [String:Int] { lock.lock(); defer { lock.unlock() }; return calls }
  static func watching(since: Int?) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard watches.count == 1, let item = watches.first, item["id"] as? Int == 8101,
      item["key"] as? String == "fixture-run" else { return false }
    if let since { return item["since"] as? Int == since }
    return item["since"] == nil
  }
  static func pushLogDelta() {
    lock.lock(); defer { lock.unlock() }
    let lines: [[String:Any]] = [["id":3,"text":"revised","level":"info"],["id":5,"text":"appended","level":"error"]]
    let logs: [String:Any] = ["version":5,"reset":false,"truncated":true,"lines":lines]
    let update: [String:Any] = ["id":8101,"percent":0.85,"log":"appended","logVersion":5,"since":3,"firstLineId":2,"logs":logs]
    if let data = try? JSONSerialization.data(withJSONObject:["updateEncode",update] as [Any]) {
      if let subscriber { socketEvents[subscriber]?.append("42" + String(decoding:data,as:UTF8.self)) }
    }
  }
  static func progress(_ percent: Double, log: String? = nil) {
    lock.lock(); defer { lock.unlock() }
    if !running.isEmpty {
      running[0]["percent"] = percent
      running[0]["log"] = log
    }
    broadcast("42[\"updateEncode\"]")
  }
  static func replaceWaiting(_ items: [[String: Any]]) {
    lock.lock(); defer { lock.unlock() }
    waiting = items
    broadcast("42[\"updateStatus\"]")
  }
}

@MainActor enum NeoEncodeSmoke {
  private static func record(_ id:Int) -> [String:Any] {
    ["id":id,"name":"Encode fixture \(id) — Long program title for the single direction scrolling and foreground recovery test","startAt":1791021600000,"endAt":1791023400000,"isRecording":false,"description":"Fixture","channelId":1,"thumbnails":[],"videoFiles":[["id":id*10,"name":"shared.ts","type":"ts","size":100,"filename":"shared.ts"],["id":id*10+1,"name":"alternate.ts","type":"ts","size":100,"filename":"alternate.ts"]],"userId":7]
  }
  private static func queueItem(_ id:Int,_ recorded:Int,_ mode:String = "h264",percent:Double? = nil) -> [String:Any] {
    var value:[String:Any] = ["id":id,"mode":mode,"recorded":record(recorded)]
    if mode == "later" { value["scheduledAt"] = 1791025200000.0; value["scheduledAtLabel"] = "開始予約: 12:00" }
    if let percent { value["percent"] = percent; value["progressKey"] = "fixture-run"; value["logVersion"] = 3 }
    return value
  }
  private static func wait(_ condition:() -> Bool, attempts:Int = 100) async -> Bool {
    for _ in 0..<attempts { if condition() { return true }; try? await Task.sleep(nanoseconds:20_000_000) }; return condition()
  }
  private static func views(_ root:UIView) -> [UIView] { [root] + root.subviews.flatMap(views) }
  private static func encodeButton(_ root:UIView) -> UIButton? {
    views(root).compactMap{$0 as? UIButton}.first { $0.configuration?.title == "ENCODE" || $0.title(for:.normal) == "ENCODE" }
  }
  private static func screenshot(_ shell:NeoShell,_ name:String) {
    let surface: UIView = shell.view.window ?? shell.view
    guard let data = surface.asImage().pngData() else { return }
    try? data.write(to:NeoPiPSmoke.directory.appendingPathComponent("encode-\(name).png"))
  }
  private static func detailChecks(_ page: NeoEncodePage?, shell: NeoShell) async -> [String:Bool] {
    var checks: [String:Bool] = [:]
    guard let page else { return ["encodeDetailPageAvailable":false] }
    func controls() -> [UIView] {
      guard let detail = page.smokeDetailView, detail.window != nil else { return [] }
      detail.layoutIfNeeded()
      return views(detail).filter { !$0.isHidden }
    }
    func labels() -> [String] { controls().compactMap { ($0 as? UILabel)?.text } }
    func logLines() -> [String] {
      guard let console = controls().first(where: { $0.accessibilityIdentifier == "encode.detail.lines" }) else { return [] }
      return views(console).compactMap { $0 as? UILabel }.filter { !$0.isHidden }
        .sorted { $0.frame.minY < $1.frame.minY }.compactMap(\.text)
    }
    checks["encodeWatchesOnlyRunningJobWithProgressKey"] = await wait {
      page.smokeReadIdle && NeoEncodeUIProtocol.watching(since:nil)
    }
    page.smokeOpenDetail(8101)
    checks["encodeDetailBasicInfoAndThreeTabs"] = await wait {
      let identifiers = Set(controls().compactMap(\.accessibilityIdentifier))
      return (0...2).allSatisfy { identifiers.contains("encode.detail.tab.\($0)") }
        && labels().contains("fixture-source.ts") && NeoEncodeUIProtocol.count("GET /api/encode/8101") > 0
    }
    screenshot(shell,"basic")
    page.smokeDetailAction("tab:1")
    checks["encodeDetailShowsFetchedPreset"] = await wait {
      NeoEncodeUIProtocol.count("GET /api/encode/8101/profile") > 0 && labels().contains("-crf 24")
    }
    screenshot(shell,"profile")
    page.smokeDetailAction("tab:2")
    let logsRequest = "GET /api/encode/8101/logs"
    let subscribed = await wait {
      NeoEncodeUIProtocol.count(logsRequest) == 1 && NeoEncodeUIProtocol.watching(since:3)
        && logLines() == ["expired","retained","draft"]
    }
    checks["encodeDetailWatchesFromLogSnapshot"] = subscribed
    let reads = NeoEncodeUIProtocol.count("GET /api/encode")
    if subscribed { NeoEncodeUIProtocol.pushLogDelta() }
    checks["encodeSocketDeltaUpdatesProgressAndMergesConsole"] = await wait {
      let lines = logLines()
      return page.smokeInfo.runningItems.first?.percent == 0.85 && page.smokeCards.first?.smokeLog == "appended"
        && lines == ["retained","revised","appended"]
    }
    screenshot(shell,"logs")
    let stillWatchingLogs = NeoEncodeUIProtocol.watching(since:3) || NeoEncodeUIProtocol.watching(since:5)
    page.smokeDetailAction("close")
    let closed = await wait {
      page.smokeDetailView == nil && NeoEncodeUIProtocol.watching(since:nil)
    }
    checks["encodeDetailCloseDropsLogCursorAndKeepsProgress"] = stillWatchingLogs && closed
    checks["encodeDeltaAvoidsListAndLogRefetch"] = subscribed && NeoEncodeUIProtocol.count("GET /api/encode") == reads
      && NeoEncodeUIProtocol.count(logsRequest) == 1
    return checks
  }
  static func run(shell:NeoShell) async -> [String:Bool] {
    var checks:[String:Bool] = [:]
    let base = URL(string:"https://encode-ui.invalid")!
    let records = (7101...7104).map(record)
    NeoEncodeUIProtocol.reset(records:records,running:[queueItem(8101,7101,"AV1-TEST-24",percent:0.4)],waiting:[queueItem(8102,7102),queueItem(8103,7103)],scheduled:[queueItem(8104,7104,"later")],recovery:[["id":8105,"status":"failed","mode":"h264","recorded":record(7101),"reason":"fixture retry","canRetry":true],["id":8106,"status":"failed","mode":"h264","recorded":record(7102),"reason":"not retryable","canRetry":false]],failRecordedIDs:[7102],failCancelIDs:[8102])
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses=[NeoEncodeUIProtocol.self]
    let api = NeoAPI(base:base,session:URLSession(configuration:config)); api.activate(user:"7",headers:["X-Viewer-Profile-Id":"21","X-Viewer-Session":"encode-ui-fixture"])
    let fixtureConfig = try? JSONDecoder().decode(NeoServerConfig.self,from:JSONSerialization.data(withJSONObject:["encode":["h264","hevc"],"recorded":["D:\\Encode"]]))
    shell.smokeUseAPI(api); shell.smokeUseServerConfig(config:fixtureConfig)
    NotificationCenter.default.post(name:.neoAccountChanged,object:api); NotificationCenter.default.post(name:.neoRecordingPreferencesChanged,object:api)
    shell.showRoute("recorded"); shell.view.layoutIfNeeded()
    let nav = shell.children.compactMap{$0 as? UINavigationController}.first
    let list = nav?.viewControllers.first as? NeoRecordedPage
    checks["fourRecordFixtureLoaded"] = await wait { list?.records.map(\.id) == [7101,7102,7103,7104] && list?.smokeLoadSettled == true }
    guard checks["fourRecordFixtureLoaded"] == true, let list, let firstRecord = list.records.first else { return checks }
    shell.openDetail(firstRecord)
    var detail: NeoDetailPage?
    _ = await wait { detail = nav?.topViewController as? NeoDetailPage; return detail?.viewIfLoaded?.window != nil && nav?.transitionCoordinator == nil && encodeButton(detail?.view ?? UIView()) != nil }
    detail?.view.layoutIfNeeded()
    let direct = encodeButton(detail?.view ?? UIView())
    direct?.sendActions(for:.touchUpInside)
    var dialog = nav?.topViewController?.presentedViewController as? NeoEncodeDialog
    var bulk: NeoEncodeDialog?
    if dialog == nil { dialog = (nav?.topViewController as? NeoDetailPage)?.presentedViewController as? NeoEncodeDialog }
    let directReady = await wait { dialog = detail?.presentedViewController as? NeoEncodeDialog; return dialog?.smokeConfigModeCount == 2 && dialog?.smokeSubmitEnabled == true && dialog?.isBeingPresented == false }
    checks["recordDetailEncodeOpensReadyForm"] = directReady && dialog?.records.map(\.id) == [7101] && dialog?.bulk == false
    dialog?.smokeSetSource(71010); dialog?.smokeSetMode("hevc"); dialog?.smokeSetOptions(sameDirectory:false,removeOriginal:true,updateThumbnail:false); dialog?.smokeSetRoot("D:\\Encode"); dialog?.smokeSetDirectory("  Drama  ")
    api.suspendAuthentication(preservingIdentity:true)
    dialog?.smokeTapSubmit()
    checks["authenticationRefreshPreservesDialogAndBlocksSubmit"] = detail?.presentedViewController === dialog && dialog?.smokeSubmitEnabled == false && NeoEncodeUIProtocol.count("POST /api/encode") == 0
    api.activate(user:"7",headers:["X-Viewer-Profile-Id":"21","X-Viewer-Session":"encode-ui-fixture"])
    checks["sameIdentityRestoresFormWithoutLosingInputs"] = detail?.presentedViewController === dialog && dialog?.smokeSubmitEnabled == true && dialog?.settings.mode == "hevc" && dialog?.directory == "  Drama  "
    shell.view.layoutIfNeeded(); screenshot(shell,"add")
    let enabled = dialog?.smokeSubmitEnabled == true; dialog?.smokeTapSubmit(); dialog?.smokeTapSubmit()
    let posted = await wait { NeoEncodeUIProtocol.count("POST /api/encode") == 1 && detail?.presentedViewController == nil }
    let body = NeoEncodeUIProtocol.body("POST /api/encode")
    checks["singleEncodeSubmitsExactOptionsOnce"] = enabled && posted && body?["recordedId"] as? Int == 7101 && body?["sourceVideoFileId"] as? Int == 71010 && body?["mode"] as? String == "hevc" && body?["parentDir"] as? String == "D:\\Encode" && body?["directory"] as? String == "Drama" && body?["removeOriginal"] as? Bool == true && body?["updateThumbnail"] as? Bool == false
    let dismissed = await wait { nav?.topViewController === detail && detail?.presentedViewController == nil }
    checks["singleEncodeCompletionDismisses"] = dismissed
    checks["singleEncodeNoticeMatchesWeb"] = (shell.view.viewWithTag(80921) as? UILabel)?.text?.trimmingCharacters(in:.whitespaces) == "エンコードキューに追加しました。"

    // Exercise the same dialog entry through the recorded-list context menu API.
    // The list's real menu is a UIKit menu; selecting its encode action presents the same action owner.
    shell.goBack(); _ = await wait { nav?.topViewController === list && nav?.transitionCoordinator == nil }
    list.view.layoutIfNeeded(); list.smokeOpenFirstMenu()
    let contextMenu = views(shell.view).compactMap{$0 as? NeoAnchoredMenu}.first
    if let contextMenu, let index = contextMenu.titles.firstIndex(of:NeoRecordingCommand.encode.rawValue) { contextMenu.select(index) }
    bulk = list.presentedViewController as? NeoEncodeDialog
    let listMenuReady = await wait { bulk?.smokeConfigModeCount == 2 && bulk?.records.map(\.id) == [7101] }
    checks["recordedListEncodeMenuOpensSameForm"] = listMenuReady && bulk?.bulk == false
    bulk?.smokeTapCancel(); _ = await wait { list.presentedViewController == nil }
    list.smokeEnterEditing(); list.smokeToggleRecording(7101); list.smokeToggleRecording(7102)
    list.smokeOpenBulk(.encode)
    bulk = list.presentedViewController as? NeoEncodeDialog
    let bulkReady = await wait { bulk?.smokeConfigModeCount == 2 && bulk?.smokeSubmitEnabled == true }
    checks["bulkEntryOpensCommonSourceForm"] = bulkReady && bulk?.records.map(\.id) == [7101,7102] && bulk?.bulk == true
    bulk?.smokeSetSource(71010); bulk?.smokeSetOptions(sameDirectory:true,removeOriginal:false,updateThumbnail:true); bulk?.smokeSetRoot("stale-parent"); bulk?.smokeSetDirectory(" stale-child ")
    bulk?.smokeTapSubmit(); bulk?.smokeTapSubmit()
    let partial = await wait { bulk?.smokeLocked == true && NeoEncodeUIProtocol.count("POST /api/encode") == 3 }
    let bulkBody = NeoEncodeUIProtocol.body("POST /api/encode",index:1)
    checks["bulkPartialLocksAndSameDirectoryOmitsStalePaths"] = partial && bulkBody?["recordedId"] as? Int == 7101 && bulkBody?["sourceVideoFileId"] as? Int == 71010 && bulkBody?["parentDir"] == nil && bulkBody?["directory"] == nil
    bulk?.smokeTapSubmit()
    let retried = await wait { NeoEncodeUIProtocol.count("POST /api/encode") == 4 && bulk?.presentingViewController == nil }
    let postBodies = NeoEncodeUIProtocol.body("POST /api/encode")
    checks["bulkRetryPostsOnlyFailedJob"] = retried && postBodies?["recordedId"] as? Int == 7102
      && NeoEncodeUIProtocol.allBodies("POST /api/encode").compactMap{$0["recordedId"] as? Int} == [7101,7101,7102,7102]
    checks["bulkEncodeNoticeKeepsCount"] = (shell.view.viewWithTag(80921) as? UILabel)?.text?.trimmingCharacters(in:.whitespaces) == "2 件をエンコードキューに追加しました。"

    // A newly opened empty queue shows its central spinner only for the first
    // load.  Later notification refreshes are deliberately quiet while their
    // delayed GET is in flight, and the same empty message remains visible.
    let emptyQueueMessage = "実行中、待機中、または開始予約中のエンコードはありません"
    NeoEncodeUIProtocol.resetQueue(running:[],waiting:[],scheduled:[],recovery:[])
    let encodeCountBeforeEmpty = NeoEncodeUIProtocol.count("GET /api/encode")
    NeoEncodeUIProtocol.delayNextEncodeGet(0.35)
    shell.showRoute("encode")
    var emptyPage: NeoEncodePage?
    let initialEncodeStarted = await wait {
      emptyPage = shell.children.compactMap{$0 as? UINavigationController}.first(where:{$0.topViewController is NeoEncodePage})?.topViewController as? NeoEncodePage
      return NeoEncodeUIProtocol.count("GET /api/encode") > encodeCountBeforeEmpty
        && emptyPage?.viewIfLoaded?.window != nil
        && emptyPage?.smokeCentralSpinnerAnimating == true
    }
    checks["emptyEncodeInitialLoadShowsCentralSpinner"] = initialEncodeStarted
    let initialEmpty = await wait {
      emptyPage?.smokeReadIdle == true
        && emptyPage?.smokeInfo.allItems.isEmpty == true
        && emptyPage?.smokeQueueMessage == emptyQueueMessage
    }
    checks["emptyEncodeInitialLoadShowsEmptyMessage"] = initialEmpty
      && emptyPage?.smokeCentralSpinnerAnimating == false

    let emptySocketReady = await wait {
      emptyPage?.smokeSocketConnected == true && emptyPage?.smokeReadIdle == true
    }
    checks["emptyEncodeSocketReadyBeforeNotifications"] = emptySocketReady

    if let emptyPage, emptySocketReady {
      for index in 1...2 {
        let before = NeoEncodeUIProtocol.count("GET /api/encode")
        NeoEncodeUIProtocol.delayNextEncodeGet(0.35)
        NeoEncodeUIProtocol.enqueueStatusUpdate()
        let requestStarted = await wait { NeoEncodeUIProtocol.count("GET /api/encode") > before }
        let responseDelayed = requestStarted && emptyPage.smokeReadIdle == false
        let spinnerHidden = emptyPage.smokeCentralSpinnerAnimating == false
        let messageUnchanged = emptyPage.smokeQueueMessage == emptyQueueMessage
        let settled = await wait { emptyPage.smokeReadIdle && emptyPage.smokeQueueMessage == emptyQueueMessage }
        checks["emptyEncodeNotification" + String(index) + "StartsDelayedGET"] = responseDelayed
        checks["emptyEncodeNotification" + String(index) + "KeepsMessageWithoutSpinner"] = settled && spinnerHidden && messageUnchanged
      }

      NeoEncodeUIProtocol.resetQueue(running:[],waiting:[queueItem(8201,7103)],scheduled:[],recovery:[])
      let beforeItem = NeoEncodeUIProtocol.count("GET /api/encode")
      NeoEncodeUIProtocol.enqueueStatusUpdate()
      let itemAppeared = await wait {
        NeoEncodeUIProtocol.count("GET /api/encode") > beforeItem
          && emptyPage.smokeInfo.waitItems.map(\.id) == [8201]
          && emptyPage.smokeCards.contains { $0.smokeRepresentedEncodeID == 8201 }
      }
      checks["emptyEncodeNotificationAddsVisibleItem"] = itemAppeared
    } else {
      checks["emptyEncodeNotification1StartsDelayedGET"] = false
      checks["emptyEncodeNotification1KeepsMessageWithoutSpinner"] = false
      checks["emptyEncodeNotification2StartsDelayedGET"] = false
      checks["emptyEncodeNotification2KeepsMessageWithoutSpinner"] = false
      checks["emptyEncodeNotificationAddsVisibleItem"] = false
    }

    NeoEncodeUIProtocol.resetQueue(running:[queueItem(8101,7101,"AV1-TEST-24",percent:0.4)],waiting:[queueItem(8102,7102),queueItem(8103,7103)],scheduled:[queueItem(8104,7104,"later")],recovery:[["id":8105,"status":"failed","mode":"h264","recorded":record(7101),"reason":"fixture retry","canRetry":true],["id":8106,"status":"failed","mode":"h264","recorded":record(7102),"reason":"not retryable","canRetry":false]])
    NotificationCenter.default.post(name:.neoEncodeChanged,object:api)
    shell.showRoute("encode"); let page = shell.children.compactMap{$0 as? UINavigationController}.first(where:{$0.topViewController is NeoEncodePage})?.topViewController as? NeoEncodePage
    let queueLoaded = await wait { page?.smokeInfo.runningItems.map(\.id) == [8101] && page?.smokeInfo.waitItems.map(\.id) == [8102,8103] && page?.smokeInfo.scheduledItems.map(\.id) == [8104] && page?.smokeInfo.recoveryItems.map(\.id) == [8105,8106] }
    checks["queueDisplaysFourEncodeGroups"] = queueLoaded
    _ = await wait { page?.smokeCards.isEmpty == false && page?.smokeCards.first?.smokeChannel == "Fixture Station" }
    let connected = await wait { page?.smokeSocketConnected == true && page?.smokeReadIdle == true }
    checks["queueConnectsSocketDefaultNamespace"] = connected
    let settledLayout = await wait {
      page?.smokeLayoutCards()
      return page?.smokeCards.isEmpty == false && page?.smokeCards.allSatisfy { $0.smokeLayoutFits } == true
    }
    checks["channelIDResolvesThroughStationList"] = page?.smokeCards.first?.smokeChannel == "Fixture Station"
    checks["compactCardsAlignBadgeThumbnailTextAndProgress"] = settledLayout
    checks["badgeUsesRawTextWithSinglePaddingAndLeftAlignment"] = page?.smokeCards.isEmpty == false && page?.smokeCards.allSatisfy { $0.smokeBadgeTextFits } == true
    let moving = page?.smokeCards.first, generation = moving?.smokeTitle.animationGeneration
    let configurationCount = moving?.smokeConfigurationCount, button = page?.actions.first
    let animations = moving?.smokeProgressAnimationCount ?? -1
    checks["initialProgressIsImmediate"] = moving?.smokeProgressAnimationRequested == false && animations == 0
    checks["encodeTitleUsesOneWayMarquee"] = UIAccessibility.isReduceMotionEnabled || moving?.smokeTitle.smokeOneWay == true
    page?.smokeSetScrolling(true)
    NeoEncodeUIProtocol.progress(0.73, log: "Updated while scrolling")
    let refreshed = await wait { page?.smokeInfo.runningItems.first?.percent == 0.73 }
    checks["socketNotificationRefreshesProgressWithoutReplacingCard"] = refreshed && page?.smokeCards.first === moving && moving?.smokeTitle.animationGeneration == generation
    checks["sameJobProgressUsesSmoothUpdate"] = refreshed && (UIAccessibility.isReduceMotionEnabled || (moving?.smokeProgressAnimationCount ?? -1) > animations)
    checks["encodeProgressAndLogDoNotReconfigureCardOrButtons"] = refreshed && moving?.smokeLog == "Updated while scrolling"
      && moving?.smokeConfigurationCount == configurationCount && button != nil && page?.actions.first === button
    let waiting = [queueItem(8102,7102),queueItem(8103,7103)]
    let firstRead = NeoEncodeUIProtocol.count("GET /api/encode")
    NeoEncodeUIProtocol.replaceWaiting(waiting + [queueItem(8190,7103)])
    let firstHeld = await wait { NeoEncodeUIProtocol.count("GET /api/encode") > firstRead && page?.smokeReadIdle == true }
    let firstRows = page?.smokeInfo.waitItems.map(\.id)
    let secondRead = NeoEncodeUIProtocol.count("GET /api/encode")
    NeoEncodeUIProtocol.replaceWaiting(waiting + [queueItem(8191,7103)])
    NeoEncodeUIProtocol.progress(0.78, log: "More progress during a queue update")
    let secondHeld = await wait {
      NeoEncodeUIProtocol.count("GET /api/encode") > secondRead && page?.smokeReadIdle == true && moving?.smokeLog == "More progress during a queue update"
    }
    let secondRows = page?.smokeInfo.waitItems.map(\.id)
    page?.smokeSetScrolling(false)
    let latestApplied = await wait { page?.smokeInfo.waitItems.map(\.id) == [8102,8103,8191] }
    checks["encodeQueueChangesWaitWhileProgressContinues"] =
      firstHeld && secondHeld && firstRows == [8102,8103] && secondRows == [8102,8103] && latestApplied
    NeoEncodeUIProtocol.replaceWaiting(waiting)
    _ = await wait { page?.smokeInfo.waitItems.map(\.id) == [8102,8103] }
    page?.smokeSelect(8101)
    let selectAll = page?.actions.first as? UIButton
    NeoEncodeUIProtocol.replaceWaiting([queueItem(8192,7102), queueItem(8103,7103)])
    let rowsReplaced = await wait { page?.smokeInfo.waitItems.map(\.id) == [8192,8103] }
    let reusedSelectionButton = selectAll != nil && page?.actions.first === selectAll
    selectAll?.sendActions(for: .touchUpInside)
    checks["encodeReusedSelectAllUsesCurrentQueue"] = rowsReplaced && reusedSelectionButton
      && page?.smokeSelected == [8101,8192,8103,8104]
    (page?.actions.first { $0.accessibilityLabel == "選択を終了" } as? UIButton)?.sendActions(for: .touchUpInside)
    NeoEncodeUIProtocol.replaceWaiting(waiting)
    _ = await wait { page?.smokeInfo.waitItems.map(\.id) == [8102,8103] }
    let probe = NeoEncodeCard(style:.default,reuseIdentifier:nil); probe.isHidden = true
    shell.view.addSubview(probe)
    func configureProgress(_ id: Int, _ value: Double?) {
      let item = NeoEncodeItem(id:id,mode:"fixture",recorded:firstRecord,percent:value,log:nil,scheduledAt:nil,scheduledAtLabel:nil)
      probe.configure(item,shell:shell,mobile:true,waiting:false,editing:false,reordering:false,selected:false,canMoveUp:false,canMoveDown:false,disabled:false)
    }
    configureProgress(9901,0.4); configureProgress(9901,0.7)
    let sameJobAnimations = probe.smokeProgressAnimationCount
    configureProgress(9901,0.7)
    checks["unchangedProgressDoesNotRestartAnimation"] = probe.smokeProgressAnimationCount == sameJobAnimations && !probe.smokeProgressAnimationRequested
    configureProgress(9902,0.7)
    let newJobImmediate = !probe.smokeProgressAnimationRequested && probe.smokeRepresentedEncodeID == 9902
    configureProgress(9902,nil); configureProgress(9902,0.2)
    checks["newJobAndFirstKnownProgressAreImmediate"] = newJobImmediate && !probe.smokeProgressAnimationRequested && probe.smokeLastKnownProgress == Float(0.2)
    probe.prepareForReuse(); configureProgress(9903,0.5)
    checks["reusedProgressStartsAtCorrectPosition"] = !probe.smokeProgressAnimationRequested && probe.smokeRepresentedEncodeID == 9903 && probe.smokeLastKnownProgress == Float(0.5)
    probe.removeFromSuperview()
    let feedbackState:[String:Any] = ["connected":connected,"socketConnected":page?.smokeSocketConnected ?? false,
      "applicationState":UIApplication.shared.applicationState.rawValue,"refreshed":refreshed,"percent":page?.smokeInfo.runningItems.first?.percent ?? -1,
      "sameCell":page?.smokeCards.first === moving,"generationBefore":generation ?? -1,"generationAfter":moving?.smokeTitle.animationGeneration ?? -1,
      "calls":NeoEncodeUIProtocol.requestCounts(),"cards":page?.smokeCards.map(\.smokeGeometry) ?? []]
    if let data = try? JSONSerialization.data(withJSONObject:feedbackState,options:.sortedKeys) {
      try? data.write(to:NeoPiPSmoke.directory.appendingPathComponent("ui-encode-feedback-state.txt"))
    }
    moving?.smokeTitle.smokeInterrupt()
    checks["foregroundTestActuallyInterruptsMarquee"] = moving?.smokeTitle.scrolling == false
    NotificationCenter.default.post(name:UIApplication.didBecomeActiveNotification,object:nil)
    _ = await wait { moving?.smokeTitle.layoutIfNeeded(); return moving?.smokeTitle.scrolling == true }
    checks["foregroundRestartsSharedMarquee"] = UIAccessibility.isReduceMotionEnabled || moving?.smokeTitle.scrolling == true
    page?.view.layoutIfNeeded(); checks["queueHeaderLabelsFit"] = page?.smokeHeaderLabelsFit == true
    shell.view.layoutIfNeeded(); screenshot(shell,"queue")
    checks.merge(await detailChecks(page,shell:shell),uniquingKeysWith:{ _,new in new })
    if let page { page.smokeBeginOrder(); page.smokeMove(8103,to:0); page.smokeSaveOrder() }
    checks["queueReorderUsesExpectedPermutation"] = await wait { NeoEncodeUIProtocol.count("PUT /api/encode/order") == 1 && NeoEncodeUIProtocol.orderedIDs() == [8103,8102] }
    _ = await wait { page?.smokeBusy == false && page?.smokeInfo.waitItems.map(\.id) == [8103,8102] }
    page?.smokeBeginOrder(); page?.smokeMove(8102,to:0); NeoEncodeUIProtocol.makeNextOrderConflict(); page?.smokeSaveOrder()
    checks["orderConflictReloadsAndExitsReorderWithoutRetry"] = await wait { NeoEncodeUIProtocol.count("PUT /api/encode/order") == 2 && NeoEncodeUIProtocol.count("GET /api/encode") >= 3 && page?.smokeBusy == false && page?.smokeOrder == [8103,8102] && page?.smokeConflict == false }
    if let page { page.smokeSelect(8101); page.smokeSelect(8102); page.smokeSelect(8104); page.smokeAskCancel([8104,8102,8101]) }
    let confirm = page?.smokeConfirm
    _ = await wait { confirm?.viewIfLoaded?.window != nil && confirm?.isBeingPresented == false }; confirm?.smokeSubmit()
    let canceled = await wait { NeoEncodeUIProtocol.count("DELETE /api/encode/8104") == 1 && NeoEncodeUIProtocol.count("DELETE /api/encode/8102") == 1 && NeoEncodeUIProtocol.count("DELETE /api/encode/8101") == 1 }
    let order = NeoEncodeUIProtocol.mutationOrder().filter{$0.hasPrefix("DELETE ")}
    checks["bulkCancelRequestsWaitingAndScheduledBeforeRunning"] = canceled && order == ["DELETE /api/encode/8104","DELETE /api/encode/8102","DELETE /api/encode/8101"]
    checks["cancelPartialFailureKeepsFailedSelection"] = await wait { page?.smokeSelected == [8102] && page?.smokeConfirm == nil && page?.smokeBusy == false && page?.presentedViewController == nil && page?.viewIfLoaded?.window != nil }
    let recoveryVisible = page?.smokeRecoveryControlsEnabled(8105, reveal: true) == true
    page?.smokeRetry(8105)
    page?.smokeRetry(8106)
    checks["recoveryRetryUsesEligibleTaskOnly"] = await wait { NeoEncodeUIProtocol.count("POST /api/encode/8105/retry") == 1 && NeoEncodeUIProtocol.count("POST /api/encode/8106/retry") == 0 }
    let recoveryReady = await wait { page?.smokeBusy == false && page?.presentedViewController == nil && page?.viewIfLoaded?.window != nil }
    let recoveryControlsReenabled = await wait { page?.smokeRecoveryControlsEnabled(8105) == true }
    checks["encodeRecoveryControlsReenableAfterUnchangedResponse"] = recoveryVisible && recoveryControlsReenabled
    page?.smokeAskRecoveryDelete(8106); let deleteConfirm = page?.smokeConfirm
    let confirmationReady = await wait { deleteConfirm?.viewIfLoaded?.window != nil && deleteConfirm?.isBeingPresented == false }
    let notDeletedBeforeConfirm = NeoEncodeUIProtocol.count("DELETE /api/encode/8106") == 0
    if confirmationReady { deleteConfirm?.smokeSubmit() }
    let removed = await wait { NeoEncodeUIProtocol.count("DELETE /api/encode/8106") == 1 && page?.smokeBusy == false && page?.smokeConfirm == nil && page?.presentedViewController == nil }
    checks["recoveryDeleteRequiresConfirmation"] = recoveryReady && confirmationReady && notDeletedBeforeConfirm && removed
    let recoveryState: [String: Bool] = ["readyForDelete":recoveryReady,"confirmationShown":confirmationReady,"notDeletedBeforeConfirm":notDeletedBeforeConfirm,"removedAfterConfirm":removed]
    if let data = try? JSONSerialization.data(withJSONObject:recoveryState,options:.sortedKeys) {
      try? data.write(to:NeoPiPSmoke.directory.appendingPathComponent("ui-encode-recovery-state.txt"))
    }

    // An account change while the first bulk POST is pending must suppress the next record.
    shell.showRoute("recorded"); let rootNav = shell.children.compactMap{$0 as? UINavigationController}.first(where:{$0.topViewController is NeoRecordedPage})
    let root = rootNav?.topViewController as? NeoRecordedPage
    _ = await wait { root?.smokeLoadSettled == true && root?.presentedViewController == nil }; root?.smokeEnterEditing(); root?.smokeToggleRecording(7101); root?.smokeToggleRecording(7102); root?.smokeOpenBulk(.encode)
    let pendingDialog = root?.presentedViewController as? NeoEncodeDialog
    _ = await wait { pendingDialog?.smokeSubmitEnabled == true }
    NeoEncodeUIProtocol.delayNextPost(0.35); pendingDialog?.smokeTapSubmit()
    _ = await wait { NeoEncodeUIProtocol.count("POST /api/encode") == 5 }
    api.activate(user:"8",headers:["X-Viewer-Profile-Id":"22","X-Viewer-Session":"encode-ui-other"])
    try? await Task.sleep(nanoseconds:500_000_000)
    checks["accountChangeCancelsPendingBulkIntake"] = await wait { root?.presentedViewController == nil && NeoEncodeUIProtocol.count("POST /api/encode") == 5 }
    api.activate(user:"7",headers:["X-Viewer-Profile-Id":"21","X-Viewer-Session":"encode-ui-fixture"])
    shell.smokeUseAPI(api); shell.smokeUseServerConfig(config:fixtureConfig); shell.showRoute("recorded"); root?.smokeEndEditing(); root?.smokeFixtureRefresh()
    checks["recordedRootRetainedFourFixtures"] = await wait { root?.viewIfLoaded?.window != nil && root?.records.map(\.id) == [7101,7102,7103,7104] && root?.smokeLoadSettled == true }
    return checks
  }
}

private extension UIView {
  func asImage() -> UIImage { let renderer = UIGraphicsImageRenderer(bounds:bounds); return renderer.image { _ in _ = drawHierarchy(in:bounds,afterScreenUpdates:true) } }
}
#endif
