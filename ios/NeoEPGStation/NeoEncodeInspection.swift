import UIKit

@MainActor final class NeoEncodeInspection {
  let view = NeoEncodeDetailView(frame: .zero)
  let id: Int
  private weak var shell: NeoShell?
  private let api: NeoAPI, revision: Int, user: String, headers: [String:String]
  private let recording: NeoRecording?
  private var running: NeoEncodeItem?, state: String?
  private var detail: NeoEncodeDetail?, logs: NeoEncodeLogs?
  private var tab = 0, active = false, detailFailed = false, logsFailed = false
  private var detailTask: Task<Void,Never>?, profileTask: Task<Void,Never>?, logTask: Task<Void,Never>?
  private var clock: Timer?
  var onWatchChanged: (() -> Void)?
  var onClose: (() -> Void)?
  var since: Int? { active && tab == 2 && detail?.finished != true ? logs?.version : nil }

  init(id: Int, recording: NeoRecording?, shell: NeoShell, api: NeoAPI) {
    self.id = id; self.recording = recording; self.shell = shell; self.api = api
    revision = api.identityRevision; user = api.viewer; headers = api.profileHeaders
    view.onAction = { [weak self] in self?.action($0) }
  }
  private var valid: Bool {
    active && !Task.isCancelled && shell?.api === api && api.accountReady &&
      api.identityRevision == revision && api.viewer == user && api.profileHeaders == headers
  }
  func suspend() {
    active = false
    detailTask?.cancel(); detailTask = nil
    profileTask?.cancel(); profileTask = nil
    logTask?.cancel(); logTask = nil
    clock?.invalidate(); clock = nil
  }
  func resume() {
    guard !active else { return }
    active = true; refresh()
    if tab == 1 { fetchProfile() }
    if tab == 2 { fetchLogs() }
  }
  func action(_ action: String) {
    switch action {
    case "close": onClose?()
    case "recorded":
      guard valid, let shell else { onClose?(); return }
      let target = detail?.recordedId ?? recording?.id
      onClose?()
      if let recording { shell.openDetail(recording) }
      else if let target {
        Task { [weak shell, api, revision, user, headers] in
          let value = try? await api.recording(target)
          guard let shell, shell.api === api, api.identityRevision == revision,
                api.viewer == user, api.profileHeaders == headers, api.accountReady else { return }
          if let value { shell.openDetail(value) }
          else { shell.recordingNotice("録画情報を取得できませんでした",error:true) }
        }
      }
    case "retryDetail": refresh()
    case "retryProfile": fetchProfile()
    case "retryLogs": logs = nil; onWatchChanged?(); fetchLogs()
    default:
      guard action.hasPrefix("tab:"), let next = Int(action.dropFirst(4)), (0...2).contains(next), next != tab else { return }
      profileTask?.cancel(); profileTask = nil
      logTask?.cancel(); logTask = nil
      let leavingLogs = tab == 2
      tab = next; logs = nil
      if leavingLogs { onWatchChanged?() }
      if tab == 0 { render() }
      if tab == 1 { fetchProfile() }
      if tab == 2 { fetchLogs() }
    }
  }
  func queueChanged(_ queue: NeoEncodeInfo) {
    let previousKey = running?.progressKey
    running = queue.runningItems.first { $0.id == id }
    let next: String
    if running != nil { next = "running" }
    else if queue.waitItems.contains(where: { $0.id == id }) { next = "waiting" }
    else if queue.scheduledItems.contains(where: { $0.id == id }) { next = "scheduled" }
    else { next = queue.recoveryItems.first { $0.id == id }?.status ?? "removed" }
    let restarted = previousKey != nil && running != nil && previousKey != running?.progressKey
    if restarted {
      logs = nil
      if tab == 2 { fetchLogs() }
    }
    if state != next || restarted { state = next; refresh() }
    updateProgress()
    if tab == 2, !logsFailed, logTask == nil, let logs, (running?.logVersion ?? 0) > logs.version { fetchLogs() }
  }
  func receive(_ update: NeoEncodeProgressUpdate, item: NeoEncodeItem) {
    guard id == update.id, valid else { return }
    running = item; updateProgress()
    guard let logs, since != nil, !logsFailed, logTask == nil, update.logVersion > logs.version else { return }
    if update.since == logs.version, let delta = update.logs, delta.version == update.logVersion {
      self.logs = logs.merging(delta,firstLineId:update.firstLineId)
      view.showLogs(self.logs,failed:false)
    } else { fetchLogs() }
  }
  private func updateProgress() {
    guard var current = detail, !current.finished else { return }
    if let running { current.percent = running.percent }
    detail = current
    view.updateProgress(current)
  }
  func render() {
    let channel = (detail?.channelId ?? recording?.channelId).flatMap { shell?.channels[$0] } ?? recording?.channelName
    view.showDetail(detail,title:recording?.name ?? detail?.title ?? "エンコード #\(id)",
                    channel:channel,hasRecording:recording != nil || detail?.recordedId != nil,failed:detailFailed)
  }
  func refresh() {
    guard valid else { return }
    detailTask?.cancel(); detailFailed = false
    if detail == nil { render() }
    detailTask = Task { [weak self] in
      guard let self else { return }
      do {
        let result: NeoEncodeDetail = try await api.request(api.url("/encode/\(id)"),user:user,headers:headers)
        guard valid else { return }
        let started = detail?.startedAt != result.startedAt
        let finished = result.finished && detail?.finished != true
        detail = result; updateProgress(); render()
        clock?.invalidate(); clock = nil
        if ["running","finishing"].contains(result.status) {
          clock = Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.updateProgress() }
          }
        }
        if started && tab == 1 { fetchProfile() }
        if finished && tab == 2 { onWatchChanged?(); fetchLogs() }
      } catch {
        guard valid else { return }
        detailFailed = true; render()
      }
    }
  }
  private func fetchProfile() {
    guard valid else { return }
    profileTask?.cancel(); view.showProfile(nil,failed:false)
    profileTask = Task { [weak self] in
      guard let self else { return }
      let value: NeoEncodeProfile? = try? await api.request(api.url("/encode/\(id)/profile"),user:user,headers:headers)
      guard valid, tab == 1 else { return }
      view.showProfile(value,failed:value == nil)
    }
  }
  private func fetchLogs() {
    guard valid else { return }
    logTask?.cancel(); logsFailed = false
    let baseline = logs, requested = running?.logVersion ?? 0
    if baseline == nil { view.showLogs(nil,failed:false) }
    var url = api.url("/encode/\(id)/logs")
    if let baseline { url.append(queryItems:[URLQueryItem(name:"since",value:String(baseline.version))]) }
    logTask = Task { [weak self] in
      guard let self else { return }
      let value: NeoEncodeLogs? = try? await api.request(url,user:user,headers:headers)
      guard valid, tab == 2 else { return }
      logTask = nil
      guard let value else { logsFailed = true; view.showLogs(logs,failed:true); return }
      logs = baseline?.merging(value) ?? value
      view.showLogs(logs,failed:false)
      onWatchChanged?()
      if since != nil, (running?.logVersion ?? 0) > max(requested,value.version) { fetchLogs() }
    }
  }
}
