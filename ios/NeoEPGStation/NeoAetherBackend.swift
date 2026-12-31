import UIKit
import AVFoundation
import Combine
import AetherEngine
import CoreImage
import IOSurface

// PiP consumes due decoded pictures on the audio master clock. It never reads
// the inline layer and never depends on the main run loop being displayed.
private final class NeoAetherPiPFrames: @unchecked Sendable {
  struct Picture {
    let pixel: CVPixelBuffer, pts: Double, generation: UInt64, host: Double
  }
  private let lock = NSLock()
  private let work = DispatchQueue(label:"neo.aether.pip.frames")
  private var timer: DispatchSourceTimer?
  private var clock: CMTimebase?, frames: [Picture] = [], shown: Picture?
  private var nativeItem: AVPlayerItem?, nativeOutput: AVPlayerItemVideoOutput?
  private var sourceTime: (@Sendable (Double) -> Double)?
  private var generation: UInt64?, minimumGeneration: UInt64 = 0, revision = 0
  private weak var sink: (any NeoVideoFrameSink)?
  private var onTime: (@Sendable (Double) -> Void)?, pixelRatio = 1.0
  init() {
    let timer = DispatchSource.makeTimerSource(queue:work); self.timer = timer
    timer.schedule(deadline:.now(), repeating:1.0/60, leeway:.milliseconds(1))
    timer.setEventHandler { [weak self] in autoreleasepool { self?.pump() } }; timer.resume()
  }
  func configure(timebase: CMTimebase?, sink: (any NeoVideoFrameSink)?, pixelRatio: Double = 1,
                 onTime: (@Sendable (Double) -> Void)? = nil) {
    lock.lock(); defer { lock.unlock() }
    revision += 1; clock = timebase; self.sink = sink; self.onTime = onTime; self.pixelRatio = pixelRatio
    nativeItem = nil; nativeOutput = nil; sourceTime = nil
    frames.removeAll(); shown = nil; generation = nil; minimumGeneration = 0
  }
  func configureNative(item: AVPlayerItem, output: AVPlayerItemVideoOutput, sink: (any NeoVideoFrameSink)?,
                       pixelRatio: Double, map: @escaping @Sendable (Double) -> Double, onTime: @escaping @Sendable (Double) -> Void) {
    configure(timebase:nil,sink:sink,pixelRatio:pixelRatio,onTime:onTime)
    lock.lock(); nativeItem = item; nativeOutput = output; sourceTime = map; lock.unlock()
  }
  var hasCapacity: Bool { lock.lock(); defer { lock.unlock() }; return clock == nil || frames.count < 8 }
  var latest: Picture? { lock.lock(); defer { lock.unlock() }; return shown }
  func discontinuity() {
    lock.lock(); defer { lock.unlock() }
    minimumGeneration = (generation ?? 0)+1
    revision += 1; frames.removeAll(); shown = nil
  }
  func accept(_ pixel: CVPixelBuffer, pts: CMTime, generation: UInt64) {
    guard pts.seconds.isFinite else { return }
    lock.lock(); defer { lock.unlock() }
    guard clock != nil, generation >= minimumGeneration, self.generation == nil || generation >= self.generation! else { return }
    if self.generation != generation { frames.removeAll(); shown = nil; self.generation = generation; revision += 1 }
    frames.append(Picture(pixel:pixel, pts:pts.seconds, generation:generation, host:0))
    // Backpressure normally keeps this below eight, including paused preroll.
    if frames.count > 8 { frames.removeLast(frames.count-8) }
  }
  private func pump() {
    lock.lock()
    guard let sink else { lock.unlock(); return }
    let version = revision, ratio = pixelRatio
    let item = nativeItem, output = nativeOutput, map = sourceTime
    var picture: Picture?
    if let clock, let due = frames.lastIndex(where: { $0.pts <= CMTimebaseGetTime(clock).seconds+0.001 }) {
      picture = frames[due]; frames.removeFirst(due+1)
    }
    lock.unlock()
    if let item, let output {
      let current = item.currentTime(); var displayed = CMTime.invalid
      if output.hasNewPixelBuffer(forItemTime:current),
        let pixel = output.copyPixelBuffer(forItemTime:current,itemTimeForDisplay:&displayed), displayed.isNumeric {
        picture = Picture(pixel:pixel,pts:map?(displayed.seconds) ?? displayed.seconds,generation:0,host:0)
      }
    }
    guard let frame = picture else { return }
    CVBufferSetAttachment(frame.pixel,kCVImageBufferPixelAspectRatioKey,
      [kCVImageBufferPixelAspectRatioHorizontalSpacingKey:ratio*10000,
       kCVImageBufferPixelAspectRatioVerticalSpacingKey:10000] as CFDictionary,.shouldPropagate)
    var format: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:frame.pixel,
      formatDescriptionOut:&format) == noErr, let format else { return }
    let now = CACurrentMediaTime()
    var timing = CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:CMTime(seconds:now,preferredTimescale:1000000),decodeTimeStamp:.invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:frame.pixel,
      formatDescription:format,sampleTiming:&timing,sampleBufferOut:&sample) == noErr, let sample else { return }
    lock.lock(); defer { lock.unlock() }
    guard version == revision else { return }
    // Serialise delivery with teardown/seek so a retired picture cannot arrive
    // after the consumer has discarded that generation.
    shown = Picture(pixel:frame.pixel,pts:frame.pts,generation:frame.generation,host:now)
    onTime?(frame.pts); sink.receiveVideoSampleBuffer(sample)
  }
  func stop() { configure(timebase:nil,sink:nil); timer?.cancel(); timer = nil }
  deinit { timer?.cancel() }
}

private final class NeoAetherTransportClock: @unchecked Sendable {
  struct Value {
    var timeMs: Int64 = 0, durationMs: Int64 = 0
    var playing = false, seekable = false, buffering = false, ready = false, ended = false, failed = false
  }
  private let lock = NSLock()
  private var value = Value()
  func access<T>(_ body: (inout Value) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

// Production transport only. NeoPlayerController remains the common owner of
// controls, comments, composited PiP, history, session APIs and navigation.
@MainActor @objc(NeoAetherBackend)
final class NeoAetherBackend: NSObject {
  @objc let view = UIView()
  private let surface = AetherPlayerView(frame: .zero)
  private let caption = UIImageView()
  private let ass = NeoASSSubtitleRenderer()
  private var engine: AetherEngine?
  @objc var audioTrackCount: Int { engine?.audioTracks.count ?? 0 }
  @objc var selectedAudioOrdinal: Int {
    guard let engine else { return -1 }
    return engine.audioTracks.sorted { $0.id < $1.id }.firstIndex { $0.id == engine.activeAudioTrackIndex } ?? -1
  }
  @objc(selectAudioOrdinal:) func selectAudioOrdinal(_ ordinal: Int) {
    guard let engine else { return }
    let tracks = engine.audioTracks.sorted { $0.id < $1.id }
    guard tracks.indices.contains(ordinal) else { return }
    engine.selectAudioTrack(index:tracks[ordinal].id)
  }
  private var sourceURL: URL?
  private var subscriptions = Set<AnyCancellable>()
  private var task: Task<Void, Never>?, seekTask: Task<Void, Never>?, aheadTask: Task<Void, Never>?
  private var timer: Timer?, output: AVPlayerItemVideoOutput?
  private weak var outputItem: AVPlayerItem?
  private var epoch = 0, closed = false, loaded = false, wantsPlayback = true
  private var primingPausedFrame = false
  private var lastPTS = -Double.infinity, lastFrameHost = 0.0, openedAt = 0.0
  private var lastTick = 0.0, lastCheckpointTick = -Double.infinity, checkpointOffset = 0.0
  private var samples = 0, outputID = 0, pendingTarget: Double?, pendingBegan = 0.0
  private var sampleFailure: OSStatus = noErr
  private var seekCompletion: ((Bool) -> Void)?
  private var recovering = false, stalledSince = 0.0, lastReportedState = ""
  private var inBackground = false
  private var pipClock: CMTimebase?
  private var snapshotPixel: CVPixelBuffer?
  private var lastGeneration: UInt64?, pendingGeneration: UInt64?
  private var checkpoints: NeoCheckpointPlayback?
  private var choices: [Int: URL] = [:], chosenSubtitle = -1
  private var nativeSubtitle = false
  private var logCapture = NeoAetherLogCapture()
  private var decodedFrames = NeoAetherDecodedFrames()
  private let pipFrames = NeoAetherPiPFrames()
  private var rate: Float = 1
  // Comment/PiP workers sample these synchronously off-main. Never cross a
  // MainActor ObjC thunk from their time/running providers or dispatch_sync(main).
  private nonisolated let transport = NeoAetherTransportClock()
  @objc var options: [String: Any] = [:]
  @objc weak var frameSink: (any NeoVideoFrameSink)?
  @objc var onChange: (() -> Void)?
  @objc var onRecovery: ((Int64) -> Void)?
  @objc nonisolated private(set) var timeMs: Int64 { get { transport.access { $0.timeMs } } set { transport.access { $0.timeMs = newValue } } }
  @objc nonisolated private(set) var durationMs: Int64 { get { transport.access { $0.durationMs } } set { transport.access { $0.durationMs = newValue } } }
  @objc nonisolated private(set) var playing: Bool { get { transport.access { $0.playing } } set { transport.access { $0.playing = newValue } } }
  @objc nonisolated private(set) var seekable: Bool { get { transport.access { $0.seekable } } set { transport.access { $0.seekable = newValue } } }
  @objc nonisolated private(set) var buffering: Bool { get { transport.access { $0.buffering } } set { transport.access { $0.buffering = newValue } } }
  @objc nonisolated private(set) var ready: Bool { get { transport.access { $0.ready } } set { transport.access { $0.ready = newValue } } }
  @objc nonisolated private(set) var ended: Bool { get { transport.access { $0.ended } } set { transport.access { $0.ended = newValue } } }
  @objc nonisolated private(set) var failed: Bool { get { transport.access { $0.failed } } set { transport.access { $0.failed = newValue } } }
  @objc private(set) var videoSize = CGSize.zero
  @objc var muted = false { didSet { engine?.volume = muted || primingPausedFrame ? 0 : 1 } }
  @objc var pipActive = false {
    didSet {
      engine?.pictureInPictureActive = pipActive
      configurePiPFrames(); resetStallEvidence()
      lastReportedState = ""; updateCaption()
    }
  }
  @objc var subtitleTracks: [[String: Any]] = []
  @objc var onGOPBenchmarkEvent: (([String:Any]) -> Void)?
  private var benchmarkSeekSerial = 0
  private var completedSeekSerial = -1
  private var benchmarkPictureEvidence: [String:Any] = [:]
  private var benchmarkTrace: NeoGOPBenchmark.SeekTrace?
  private var lastPictureTimeVerified = false
  private var benchmarkToleranceOverride: Double?
  @objc var gopBenchmarkTolerance: Double {
    get { benchmarkToleranceOverride ?? (options["gopTolerance"] as? Double ?? 0.085) }
    set { benchmarkToleranceOverride = newValue }
  }
  private lazy var benchmarkImageContext = CIContext(options:[.cacheIntermediates:false])
  // Opt-in only. Display readback may lose the source timestamp attachments.
  // Match its pixels against PC-decoded references instead of inventing a PTS.
  @objc func gopBenchmarkLuma() -> Data? {
    guard options["gopBenchmark"] as? Bool == true,
      let layer = layers(surface.layer).compactMap({ $0 as? AVSampleBufferDisplayLayer }).first,
      let pixel = layer.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
    let image = CIImage(cvPixelBuffer:pixel)
    // Lanczos aspectRatio is an additional HORIZONTAL scale (Apple API).
    let scale = 18/image.extent.height
    let scaled = image.applyingFilter("CILanczosScaleTransform",parameters:[kCIInputScaleKey:scale,kCIInputAspectRatioKey:(32/image.extent.width)/scale])
    guard abs(scaled.extent.width-32)<0.01, abs(scaled.extent.height-18)<0.01 else { return nil }
    var rgba = [UInt8](repeating:0,count:32*18*4)
    rgba.withUnsafeMutableBytes { bytes in
      benchmarkImageContext.render(scaled,toBitmap:bytes.baseAddress!,rowBytes:32*4,bounds:CGRect(x:0,y:0,width:32,height:18),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
    }
    var luma = [UInt8](repeating:0,count:576)
    for i in 0..<576 {
      let j = i*4
      let red = Double(rgba[j])*0.2126
      let green = Double(rgba[j+1])*0.7152
      let blue = Double(rgba[j+2])*0.0722
      let value = Int((red+green+blue).rounded())
      luma[i] = UInt8(clamping:value)
    }
    return Data(luma)
  }
  @objc var gopBenchmarkSnapshot: [String:Any] {
    ["route":engine?.videoRoute.rawValue ?? "unloaded","codec":engine?.sourceVideoCodecName ?? "unknown",
     "checkpointEnabled":checkpoints != nil,"subtitleVisible":caption.image != nil,
     "ready":ready,"seekable":seekable,"failed":failed || recovering,"duration":Double(durationMs)/1000,
     "time":Double(timeMs)/1000,"rate":rate,"pictureEvidence":benchmarkPictureEvidence,
     "recovering":recovering,"displayTimestampAvailable":lastPictureTimeVerified,"displayedSamples":samples,"buffering":buffering,
     "seekObservation":benchmarkTrace?.dictionary ?? [:]]
  }
  @objc var downloadedRanges: [[NSNumber]] {
    guard let engine, durationMs > 0 else { return [] }
    return engine.residentRanges.map { [NSNumber(value: $0.lowerBound/Double(durationMs)*1000), NSNumber(value: $0.upperBound/Double(durationMs)*1000)] }
  }
  @objc var snapshot: [String: NSNumber] {
    ["samples":NSNumber(value:samples),"changes":NSNumber(value:samples),"outputID":NSNumber(value:outputID),
     "age":NSNumber(value:lastFrameHost > 0 ? CACurrentMediaTime()-lastFrameHost : -1),
     "contentAge":NSNumber(value:lastFrameHost > 0 ? CACurrentMediaTime()-lastFrameHost : -1),
     "scheduledInMs":0,"layerStatus":NSNumber(value:failed ? 2 : ready ? 1 : 0),
     "nativeDecoded":NSNumber(value:samples),"nativeLost":0,"requiresFlush":false]
  }
  @objc override init() {
    super.init()
    view.backgroundColor = .black; view.isUserInteractionEnabled = false
    surface.autoresizingMask = [.flexibleWidth,.flexibleHeight]
    caption.autoresizingMask = []; caption.contentMode = .scaleAspectFit
    view.addSubview(surface); view.addSubview(caption)
  }
  @objc func layout() {
    surface.frame = view.bounds
    caption.frame = videoSize.width > 0 && videoSize.height > 0 ? AVMakeRect(aspectRatio:videoSize,insideRect:view.bounds) : view.bounds
  }
  @objc(loadURL:startMilliseconds:playing:)
  func load(url: URL, startMilliseconds: Int64, playing: Bool) {
    guard !closed else { return }
    sourceURL = url
    epoch += 1; let generation = epoch
    task?.cancel(); seekTask?.cancel(); aheadTask?.cancel(); subscriptions.removeAll()
    checkpoints?.stop(); checkpoints = nil; NeoAV1PlaybackBridge.install(nil)
    AetherEngine.setForceSoftwarePathForTesting(false)
    let reuseBenchmarkEngine = options["gopBenchmark"] as? Bool == true && engine != nil
    pipFrames.configure(timebase:nil, sink:nil); pipClock = nil
    if reuseBenchmarkEngine { engine?.prepareForItemReplacement() } else { engine?.stop() }
    detachOutput(); snapshotPixel = nil; lastPictureTimeVerified = false; benchmarkPictureEvidence = [:]; benchmarkTrace = nil
    durationMs = 0; seekable = false; videoSize = .zero
    loaded = false; ready = false; ended = false; failed = false; buffering = true; recovering = false; primingPausedFrame = false
    wantsPlayback = playing; self.playing = false; timeMs = max(0,startMilliseconds)
    // Frame generations are scoped to one engine input, not the whole batch.
    // Old decode callbacks retain the previous collector instead of publishing
    // their last frame into the new input's readiness/seek evidence.
    decodedFrames = NeoAetherDecodedFrames(); lastGeneration = nil; pendingGeneration = nil
    lastPTS = -.infinity; lastFrameHost = 0; openedAt = CACurrentMediaTime(); lastCheckpointTick = -.infinity
    outputID += 1; samples = 0; pendingTarget = nil; settleSeek(false)
    do {
      let hls = options["streaming"] as? Bool == true
      if !hls, options["checkpointEnabled"] as? Bool == true {
        let cache = NeoCheckpointPlayback(enabled:true); checkpoints = cache
        cache.onRecovery { [weak self] sourceTarget in
          Task { @MainActor [weak self] in
            guard let self, self.epoch == generation, !self.closed else { return }
            self.seek(milliseconds:Int64((sourceTarget-self.checkpointOffset)*1000)) { _ in }
          }
        }
        cache.onFailure { [weak self] _ in Task { @MainActor [weak self] in self?.requestRecovery() } }
        NeoAV1PlaybackBridge.install { [cache] in cache.makeDecoder() }
        NeoPlaybackDiagnostics.record("checkpoint.configuration", fields:["enabled":true,"historySeconds":60,"futureSeconds":20,"budgetBytes":NeoCheckpointPlayback.budget])
      }
      if let decision = options["checkpointSelection"] as? [String:Any] { NeoPlaybackDiagnostics.record("checkpoint.selection",fields:decision) }
      let next: AetherEngine
      if reuseBenchmarkEngine, let existing = engine { next = existing } else { next = try AetherEngine() }
      engine = next
      next.backgroundPlaybackEnabled = true; next.pictureInPictureActive = pipActive
      next.volume = muted ? 0 : 1; next.bind(view:surface)
      next.setSoftwareVideoFrameTimeObserver { [frames = decodedFrames] in frames.accept($0) }
      EngineLog.handler = { [capture = logCapture] in capture.receive($0) }
      next.$state.sink { [weak self] state in
        guard let self, self.epoch == generation else { return }
        if case .ended = state { self.ended = true; self.playing = false; self.onChange?() }
        if case .error = state { self.requestRecovery() }
      }.store(in:&subscriptions)
      next.$currentAVPlayerItem.sink { [weak self] in self?.attachOutput($0) }.store(in:&subscriptions)
      next.$videoRoute.sink { [weak self] route in
        NeoPlaybackDiagnostics.record("aether.route",fields:["route":route.rawValue])
        Task { @MainActor [weak self] in self?.configurePiPFrames() }
      }.store(in:&subscriptions)
      next.diagnostics.$liveTelemetry.sink { value in
        guard let value else { return }
        NeoPlaybackDiagnostics.record("aether.telemetry",fields:["sourceBytes":value.demuxerBytesFetched,"producerRestarts":value.producerRestartCount,
          "cachedBytes":value.cachedBytes ?? -1,"softwareCacheHits":value.softwareCacheSeekHits ?? 0,"softwareCacheMisses":value.softwareCacheSeekMisses ?? 0])
      }.store(in:&subscriptions)
      task = Task { [weak self, next] in
        guard let self else { return }
        do {
          var load = LoadOptions(preferredSubtitleLanguages:[], autoplay:false)
          load.nativeRemoteHLS = hls
          load.forwardBufferSegments = hls ? nil : (self.checkpoints != nil ? 5 : max(1,Int(ceil(Double(self.options["networkCachingMs"] as? Int ?? 5000)/4000))))
          load.sessionCacheByteBudget = 256*1024*1024
          _ = try await next.load(url:url,startPosition:Double(startMilliseconds)/1000,options:load)
          guard !Task.isCancelled, !self.closed, self.epoch == generation else { return }
          next.clearSubtitle() // Ordinary captions start only after explicit/priority selection.
          if next.sourceVideoCodecName?.lowercased() != "av1", self.checkpoints != nil {
            self.checkpoints?.stop(); self.checkpoints = nil; NeoAV1PlaybackBridge.install(nil)
          }
          next.setRate(self.rate)
          if !self.wantsPlayback {
            if next.videoRoute == .software {
              // PausedFirstFrame in SWHost keeps already-started loops reading
              // at a stopped clock. It cannot start loops that never ran.
              // Start then pause while muted, so that policy can prepare the
              // first picture without starting audible playback or our UI clock.
              self.primingPausedFrame = true; next.volume = 0
              next.play(); next.pause()
              NeoPlaybackDiagnostics.record("aether.pausedPicturePrime",fields:["targetMs":startMilliseconds])
            } else { await next.seek(to:Double(startMilliseconds)/1000) }
          }
          guard !Task.isCancelled, !self.closed, self.epoch == generation else { return }
          self.loaded = true
          self.configurePiPFrames()
          self.applyIntent(); next.clearSubtitle()
          for font in next.fontAttachments { self.ass.addFont(font.data,name:font.filename) }
          self.refreshTracks(); self.onChange?()
          NeoPlaybackDiagnostics.record("aether.connected",fields:["hlsDirect":hls,"checkpoint":self.checkpoints != nil])
        } catch {
          guard !Task.isCancelled, !self.closed, self.epoch == generation else { return }
          self.requestRecovery()
        }
      }
      if timer == nil {
        timer = Timer(timeInterval:1.0/60,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer!,forMode:.common)
      }
    } catch { failed = true; buffering = false; onChange?() }
  }
  private func applyIntent() {
    guard let engine, loaded, !recovering else { return }
    if wantsPlayback {
      primingPausedFrame = false; engine.volume = muted ? 0 : 1; engine.play()
    } else { engine.pause() }
  }
  private func resetStallEvidence() { stalledSince = 0; openedAt = CACurrentMediaTime() }
  private func configurePiPFrames() {
    guard let engine, loaded else { return }
    if pipActive, engine.videoRoute == .software, let clock = engine.softwarePresentationTimebase {
      if let pipClock, pipClock === clock { return }; pipClock = clock
      pipFrames.configure(timebase:clock, sink:frameSink, pixelRatio:engine.sourceVideoPixelAspectRatio,
        onTime: { [transport] time in transport.access { $0.timeMs = Int64(max(0,time)*1000) } })
      engine.setSoftwarePiPFrames(consumer: { [pipFrames] in pipFrames.accept($0, pts:$1, generation:$2) },
        ready: { [pipFrames] in pipFrames.hasCapacity })
    } else {
      engine.setSoftwarePiPFrames(consumer:nil, ready:nil)
      pipFrames.configure(timebase:nil, sink:nil); pipClock = nil
      if pipActive, let item = outputItem, let output {
        let map = engine.presentationAxisMap
        pipFrames.configureNative(item:item,output:output,sink:frameSink,pixelRatio:engine.sourceVideoPixelAspectRatio,
          map: { map.sourceSeconds(forItemSeconds:$0) ?? $0 },
          onTime: { [transport] time in transport.access { $0.timeMs = Int64(max(0,time)*1000) } })
      }
    }
  }
  @objc func play() { if !wantsPlayback { resetStallEvidence() }; wantsPlayback = true; applyIntent() }
  @objc func pause() { wantsPlayback = false; stalledSince = 0; engine?.pause(); playing = false }
  @objc func setPlaybackRate(_ value: Float) { if value.isFinite && value > 0 { rate = value; engine?.setRate(value) } }
  @objc func suspend() { engine?.pause(); playing = false }
  @objc(seekMilliseconds:completion:)
  func seek(milliseconds: Int64, completion: @escaping (Bool) -> Void) {
    guard let engine, !closed, loaded, seekable else { completion(false); return }
    settleSeek(false); seekTask?.cancel()
    let target = min(max(0,Double(milliseconds)/1000),max(0,engine.duration-0.01))
    pendingTarget = target; pendingGeneration = lastGeneration; pendingBegan = CACurrentMediaTime()
    if options["gopBenchmark"] as? Bool == true {
      decodedFrames.armBenchmarkTarget(target,tolerance:gopBenchmarkTolerance,previous:pendingGeneration)
    }
    benchmarkSeekSerial += 1; let benchmarkSerial = benchmarkSeekSerial
    if options["gopBenchmark"] as? Bool == true { benchmarkTrace = .init(serial:benchmarkSerial,target:target,began:pendingBegan) }
    onGOPBenchmarkEvent?(["event":"started","serial":benchmarkSerial,"host":pendingBegan,"target":target,"from":Double(timeMs)/1000])
    pipFrames.discontinuity()
    seekCompletion = completion; stalledSince = 0; ended = false
    let token = epoch
    seekTask = Task { [weak self, engine] in
      guard !Task.isCancelled else { return }
      await engine.seek(to:target)
      guard let self, !Task.isCancelled, !self.closed, self.epoch == token, self.benchmarkSeekSerial == benchmarkSerial else { return }
      self.onGOPBenchmarkEvent?(["event":"engineCompletion","serial":benchmarkSerial,"host":CACurrentMediaTime(),"target":target])
      self.completedSeekSerial = benchmarkSerial
      // Sample at completion too, before a short landing window can pass.
      self.tick()
      if self.pipActive, engine.videoRoute != .software { self.configurePiPFrames() }
      self.applyIntent()
    }
  }
  private func settleSeek(_ ok: Bool) {
    let done = seekCompletion; seekCompletion = nil; pendingTarget = nil
    done?(ok)
  }
  @objc func finishGOPBenchmarkAttempt() {
    guard options["gopBenchmark"] as? Bool == true else { return }
    seekTask?.cancel(); seekTask = nil; benchmarkSeekSerial += 1
    settleSeek(false) // Clear the trial before the normal recovery watchdog fires.
  }
  private func requestRecovery(target: Int64? = nil, reason: String = "engineFailure") {
    guard !closed, !recovering, !ended else { return }
    recovering = true; buffering = true; playing = false; ready = false
    engine?.volume = 0; engine?.pause(); settleSeek(false)
    NeoPlaybackDiagnostics.record("aether.recoveryRequested",fields:["targetMs":timeMs,"reason":reason,"pip":pipActive,"background":inBackground])
    onChange?(); onRecovery?(target ?? timeMs)
  }
  private func attachOutput(_ item: AVPlayerItem?) {
    guard item !== outputItem else { return }; detachOutput()
    guard let item else { return }
    let next = AVPlayerItemVideoOutput(pixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
    item.add(next); outputItem = item; output = next
    engine?.currentAVPlayer?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
  }
  private func detachOutput() { if let output { outputItem?.remove(output) }; output = nil; outputItem = nil }
  private func layers(_ layer: CALayer) -> [CALayer] { [layer]+(layer.sublayers ?? []).flatMap { layers($0) } }
  private func picture() -> (CVPixelBuffer,Double,UInt64?,Bool)? {
    guard let engine else { return nil }
    if pipActive {
      return pipFrames.latest.map {
        ($0.pixel,$0.pts,engine.videoRoute == .software ? $0.generation : nil,false)
      }
    }
    if engine.videoRoute == .software {
      for layer in layers(surface.layer).compactMap({ $0 as? AVSampleBufferDisplayLayer }) {
        guard layer.isReadyForDisplay, let pixel = layer.sampleBufferRenderer.displayedPixelBuffer() else { continue }
        let io = CVPixelBufferGetIOSurface(pixel)?.takeUnretainedValue()
        // Some display implementations preserve the CVBuffer attachments while
        // others return an alias exposing only the backing IOSurface values.
        // Read evidence from that displayed buffer, never substitute queue PTS
        // for a verified presentation timestamp.
        let cvPTS = CVBufferGetAttachment(pixel,"NeoAetherSourcePTS" as CFString,nil)?.takeUnretainedValue() as? NSNumber
        let ioPTS = io.flatMap { IOSurfaceCopyValue($0,"NeoAetherSourcePTS" as CFString) as? NSNumber }
        let pts = (cvPTS ?? ioPTS)?.doubleValue
        let cvGeneration = CVBufferGetAttachment(pixel,"NeoAetherPictureGeneration" as CFString,nil)?.takeUnretainedValue() as? NSNumber
        let generation = (cvGeneration ?? io.flatMap { IOSurfaceCopyValue($0,"NeoAetherPictureGeneration" as CFString) as? NSNumber })?.uint64Value
        let decoded = decodedFrames.latest()
        if options["gopBenchmark"] as? Bool == true {
          benchmarkPictureEvidence = ["hasIOSurface":io != nil,"hasCVPTS":cvPTS != nil,"hasSurfacePTS":ioPTS != nil,
            "displayPTS":pts ?? -1,"enqueuedPTS":decoded?.time ?? -1]
        }
        // The enqueue observer can advance several frames between main-loop
        // ticks. Retain the target's decode evidence for the opt-in benchmark;
        // the independently read DISPLAYED pixels still have to match its
        // reference before the trial records a presentation success.
        let candidate = options["gopBenchmark"] as? Bool == true && pendingTarget != nil ? decodedFrames.benchmarkTarget() : nil
        let position = pts ?? candidate?.time ?? decoded?.time
        guard let position, position.isFinite else { continue }
        if pendingTarget != nil { benchmarkTrace?.record(host:CACurrentMediaTime(),pts:position,verified:pts != nil) }
        return (pixel,position,generation ?? candidate?.generation ?? decoded?.generation,pts != nil)
      }
    } else if let item = outputItem, let output {
      let current = item.currentTime(); var shown = CMTime.invalid
      // hasNew means "not previously acquired", not "nothing to display".
      // Re-read the current display time during seeks as well as startup.
#if targetEnvironment(simulator)
      if pendingTarget != nil, options["gopConsumeNativePicture"] as? Bool == true {
        // Real API consumption by a second observer; never fabricate a PTS.
        _ = output.copyPixelBuffer(forItemTime:current,itemTimeForDisplay:nil)
      }
#endif
      let fresh = output.hasNewPixelBuffer(forItemTime:current)
      let pixel = NeoGOPBenchmark.shouldReadNativePicture(fresh:fresh,ready:ready,seeking:pendingTarget != nil)
        ? output.copyPixelBuffer(forItemTime:current,itemTimeForDisplay:&shown) : nil
      let pts: Double? = shown.isNumeric ? engine.presentationAxisMap.sourceSeconds(forItemSeconds:shown.seconds) ?? shown.seconds : nil
      if pendingTarget != nil { benchmarkTrace?.record(host:CACurrentMediaTime(),pts:pixel != nil ? pts : nil,itemTime:current.isNumeric ? current.seconds : nil,fresh:fresh) }
      if let pixel, let pts {
        if !fresh && !ready {
          NeoPlaybackDiagnostics.record("aether.initialPicturePolled",fields:["mediaMs":pts*1000,"paused":!wantsPlayback])
        }
        return (pixel,pts,nil,true)
      }
      return nil
    }
    if pendingTarget != nil { benchmarkTrace?.record(host:CACurrentMediaTime(),pts:nil,verified:false) }
    return nil
  }
  private func tick() {
    guard !closed, let engine else { return }
    // An outgoing layer may still hold a picture during the engine handover.
    // It cannot establish readiness for the new input before load completes.
    guard loaded, !recovering else { return }
    let now = CACurrentMediaTime(); seekable = engine.canSeek
    let duration = engine.duration
    if duration.isFinite, duration > 0 { durationMs = Int64(duration*1000) }
    if let size = engine.softwareDisplaySize, size.width > 0 { videoSize = size }
    if videoSize == .zero, engine.sourceVideoHeight > 0 {
      videoSize = CGSize(width:Double(engine.sourceVideoWidth)*engine.sourceVideoPixelAspectRatio,height:Double(engine.sourceVideoHeight))
    }
    let frame = picture()
    if let (pixel,pts,generation,displayTimeVerified) = frame {
      let changed = pts != lastPTS || generation != lastGeneration
      if changed {
        lastPTS = pts; lastGeneration = generation; snapshotPixel = pixel; lastPictureTimeVerified = displayTimeVerified
        lastFrameHost = pipActive ? (pipFrames.latest?.host ?? now) : now
        samples += 1
        if primingPausedFrame {
          engine.pause()
          NeoPlaybackDiagnostics.record("aether.pausedPictureReady",fields:["mediaMs":pts*1000,"volume":engine.volume,"intent":wantsPlayback])
          primingPausedFrame = false; engine.volume = muted ? 0 : 1
        }
        if videoSize == .zero { videoSize = CGSize(width:CVPixelBufferGetWidth(pixel),height:CVPixelBufferGetHeight(pixel)) }
        if pendingTarget == nil || abs(pts-(pendingTarget ?? pts)) <= 0.5 {
          timeMs = Int64(max(0,pts)*1000)
        }
        if !ready { ready = true; buffering = false; onChange?() }
      }
      let tolerance = options["gopBenchmark"] as? Bool == true ? gopBenchmarkTolerance : 0.5
      if let target = pendingTarget, abs(pts-target) <= tolerance,
        changed || completedSeekSerial == benchmarkSeekSerial,
        generation == nil || generation != pendingGeneration {
        onGOPBenchmarkEvent?(["event":"picture","serial":benchmarkSeekSerial,"host":now,"target":target,"pts":pts,"verified":displayTimeVerified,
          "verification":engine.videoRoute == .software ? "displayed-surface-source-PTS" : "avplayer-item-display-time-buffer"])
        if displayTimeVerified {
          NeoPlaybackDiagnostics.record("seek.videoResume",fields:["engine":"aether","durationMs":(now-pendingBegan)*1000,"mediaMs":pts*1000,"targetMs":target*1000,"verification":"displayedPixelBuffer"])
        } else {
          NeoPlaybackDiagnostics.record("aether.seekDecodedTarget",fields:["engine":"aether","decodeReadyMs":(now-pendingBegan)*1000,"mediaMs":pts*1000,"targetMs":target*1000,"displayTimeVerified":false,"verification":"decodedTargetAndPicture"])
        }
        settleSeek(true)
      }
      if changed, !pipActive, let sample = makeSample(pixel,pts:pts) { frameSink?.receiveVideoSampleBuffer(sample) }
    }
    playing = wantsPlayback && loaded && !ended && !recovering && engine.state == .playing
    // Confirm an actual presentation hold here, once, for every consumer.
    // Transient engine buffering while pictures still arrive is not a stop.
    buffering = !ended && !failed && (!ready || recovering ||
      (engine.isBuffering && lastFrameHost > 0 && now-lastFrameHost > 0.35))
    if options["gopBenchmark"] as? Bool != true, let target = pendingTarget, now-pendingBegan > 12 { requestRecovery(target:Int64(target*1000),reason:"seekVideoTimeout") }
    // Confirmed frame timestamps, not image differences: static scenes remain valid.
    // Keep the last displayed position while output is stale, including audio-only progress.
    if loaded, wantsPlayback, (!inBackground || pipActive), !ended, !recovering, pendingTarget == nil, now-openedAt > 5 {
      let stale = lastFrameHost > 0 ? now-lastFrameHost : now-openedAt
      if stale > 3 { if stalledSince == 0 { stalledSince = now }; if now-stalledSince > 2 { requestRecovery(reason:"videoPresentationStall") } }
      else { stalledSince = 0 }
    }
    updateCaption()
    if now-lastCheckpointTick >= 1 {
      lastCheckpointTick = now
      if let checkpoints {
        checkpoints.updatePosition(Double(timeMs)/1000+checkpointOffset)
        NeoPlaybackDiagnostics.record("checkpoint.cache",fields:checkpoints.report())
        if aheadTask == nil, checkpoints.needsAheadRun, pendingTarget == nil {
          let position = Double(timeMs)/1000, token = epoch
          aheadTask = Task { [weak self, engine, checkpoints] in
            guard let self else { return }; defer { self.aheadTask = nil }
            guard let run = await engine.neoCheckpointPackets(fromSession:position), self.epoch == token else { return }
            self.checkpointOffset = run.sourcePosition-position; checkpoints.offer(run)
          }
        }
      }
      refreshTracks(); onChange?()
    }
    lastTick = now
  }
  private func makeSample(_ pixel: CVPixelBuffer, pts: Double) -> CMSampleBuffer? {
    var format: CMVideoFormatDescription?
    let pixelRatio = videoSize.width/max(1,videoSize.height)*Double(CVPixelBufferGetHeight(pixel))/Double(CVPixelBufferGetWidth(pixel))
    // The format must include the actual buffer's color/aperture attachments.
    // A generic codec/size description can fail the image-buffer compatibility
    // check even when its pixel format and dimensions match.
    CVBufferSetAttachment(pixel,kCVImageBufferPixelAspectRatioKey,
      [kCVImageBufferPixelAspectRatioHorizontalSpacingKey:Int((max(0.01,pixelRatio)*10000).rounded()),
       kCVImageBufferPixelAspectRatioVerticalSpacingKey:10000] as CFDictionary,.shouldPropagate)
    let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:pixel,formatDescriptionOut:&format)
    guard formatStatus == noErr, let format else { sampleFailure = formatStatus; return nil }
    // NeoCommentPiP consumes HOST-scheduled frames, just like the VLC frame tap.
    // This pixel is already displayed; source PTS remains on the separate media clock.
    var timing = CMSampleTimingInfo(duration:.invalid,presentationTimeStamp:CMTime(seconds:CACurrentMediaTime(),preferredTimescale:1000000),decodeTimeStamp:.invalid)
    var sample: CMSampleBuffer?
    let status = CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:pixel,formatDescription:format,sampleTiming:&timing,sampleBufferOut:&sample)
    if status != noErr && status != sampleFailure {
      NeoPlaybackDiagnostics.record("aether.sampleFailure",fields:["status":status])
    }
    sampleFailure = status
    return sample
  }
  @objc(addSubtitleURL:selected:)
  func addSubtitle(url: URL, selected: Bool) {
    let id = Int(url.lastPathComponent.components(separatedBy:"-").first ?? "") ?? choices.count
    choices[id] = url
    if selected { selectSubtitle(id) }
    refreshTracks()
  }
  @objc func selectSubtitle(_ index: Int) {
    chosenSubtitle = index; nativeSubtitle = false; ass.clear(); caption.image = nil; frameSink?.receiveSubtitleImage(nil)
    guard index >= 0 else { engine?.clearSubtitle(); NeoSubtitlePreference.save(""); refreshTracks(); return }
    if let url = choices[index], let text = try? String(contentsOf:url,encoding:.utf8) {
      // Shared ordinary-caption renderer applies the Web style to ASS/SRT.
      _ = ass.loadText(text); engine?.clearSubtitle()
      NeoSubtitlePreference.save(subtitleName(url))
    } else {
      nativeSubtitle = true; engine?.selectSubtitleTrack(index:index)
      if let track = engine?.subtitleTracks.first(where: { $0.id == index }) { NeoSubtitlePreference.save(track.name) }
    }
    refreshTracks(); updateCaption()
  }
  private func subtitleName(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent.components(separatedBy:"-").dropFirst().joined(separator:"-") }
  private func refreshTracks() {
    if !choices.isEmpty {
      subtitleTracks = choices.sorted { $0.key < $1.key }.map { ["index":$0.key,"name":subtitleName($0.value),"detail":"","selected":$0.key == chosenSubtitle] }
    } else {
      subtitleTracks = (engine?.subtitleTracks ?? []).filter { !NeoCommentOverlay.isCommentName($0.name) }.map {
        ["index":$0.id,"name":$0.name,"detail":$0.codec,"selected":$0.id == chosenSubtitle]
      }
    }
  }
  private func updateCaption() {
    layout()
    guard chosenSubtitle >= 0 else { return }
    let size = videoSize == .zero ? view.bounds.size : videoSize
    if !nativeSubtitle {
      let image = ass.image(atMilliseconds:timeMs,size:size)
      if caption.image !== image { caption.image = image; frameSink?.receiveSubtitleImage(image) }
    } else {
      let cues = (engine?.subtitleCues ?? []).filter { $0.startTime <= Double(timeMs)/1000 && $0.endTime > Double(timeMs)/1000 }
      let key = cues.map(\.id).description
      guard key != lastReportedState else { return }; lastReportedState = key
      let renderer = UIGraphicsImageRenderer(size:CGSize(width:max(2,size.width),height:max(2,size.height)))
      let image: UIImage? = cues.isEmpty ? nil : renderer.image { _ in
        for cue in cues {
          if case .image(let bitmap) = cue.body {
            let sx = size.width/max(1,bitmap.canvasSize.width), sy = size.height/max(1,bitmap.canvasSize.height)
            UIImage(cgImage:bitmap.cgImage).draw(in:CGRect(x:bitmap.position.minX*sx,y:bitmap.position.minY*sy,width:bitmap.position.width*sx,height:bitmap.position.height*sy))
          } else if let text = cue.text {
            let attrs: [NSAttributedString.Key:Any] = [.font:UIFont.systemFont(ofSize:max(12,size.height/20)),.foregroundColor:UIColor.white,.strokeColor:UIColor.black,.strokeWidth: -3]
            let line = NSAttributedString(string:text,attributes:attrs), rect = line.boundingRect(with:CGSize(width:size.width*0.9,height:size.height),options:[.usesLineFragmentOrigin],context:nil)
            line.draw(in:CGRect(x:(size.width-rect.width)/2,y:size.height-rect.height-size.height*0.04,width:rect.width,height:rect.height))
          }
        }
      }
      caption.image = image
      // The software engine already burns bitmap cues into its PiP frames.
      // Our separate libass captions are never engine-owned and still compose.
      frameSink?.receiveSubtitleImage(pipActive && engine?.videoRoute == .software ? nil : image)
    }
  }
  @objc func background() { inBackground = true; stalledSince = 0 }
  @objc func foreground() {
    let returning = inBackground; inBackground = false; resetStallEvidence(); applyIntent()
    guard returning, !pipActive, let engine else { return }
    // The engine's background-audio policy flushes video and otherwise waits
    // for the NEXT keyframe. Re-prime at the current audio position instead,
    // also restoring the paused picture without reopening the network input.
    Task { @MainActor [weak self, engine] in
      await Task.yield()
      guard let self, self.engine === engine, !self.closed, !self.inBackground, !self.pipActive,
        self.loaded, !self.recovering, self.pendingTarget == nil else { return }
      if engine.state == .idle, let url = self.sourceURL {
        NeoPlaybackDiagnostics.record("aether.presentationReload",fields:["targetMs":self.timeMs])
        self.load(url:url,startMilliseconds:self.timeMs,playing:self.wantsPlayback); return
      }
      guard engine.canSeek else { return }
      let target = engine.currentTime
      NeoPlaybackDiagnostics.record("aether.presentationRestore",fields:["targetMs":target*1000,"playing":self.wantsPlayback])
      self.seek(milliseconds:Int64(max(0,target)*1000)) { _ in }
    }
  }
#if targetEnvironment(simulator)
  @objc func runDetachedPiPFeedProbe(_ completion: @escaping ([String:Bool]) -> Void) {
    Task { @MainActor in
      let start = timeMs, oldOutput = outputID
      pipActive = true; surface.isHidden = true
      // Longer than the former five-second stall/reopen threshold. The inline
      // renderer is deliberately unavailable; only the independent feed works.
      try? await Task.sleep(nanoseconds:6_200_000_000)
      let progressed = timeMs-start > 4500 && !recovering && outputID == oldOutput
      let fed = pipFrames.latest != nil || engine?.videoRoute != .software
      let target = timeMs+3000
      let sought: Bool = await withCheckedContinuation { done in seek(milliseconds:target) { done.resume(returning:$0) } }
      let soughtInPiP = sought && abs(timeMs-target) < 500 && outputID == oldOutput
      surface.isHidden = false; pipActive = false
      pause(); background(); foreground()
      try? await Task.sleep(nanoseconds:2_000_000_000)
      completion(["detachedPiPVideoAdvances":progressed,"independentPiPFeed":fed,
        "detachedPiPSeekReachesTarget":soughtInPiP,
        "presentationRestoreDoesNotReopenInput":outputID == oldOutput && !recovering,
        "presentationRestoreKeepsPause":!wantsPlayback && !playing && engine?.volume == (muted ? 0 : 1)])
    }
  }
  @objc var surfaceProbe: [String:Any] {
    ["inWindow":surface.window != nil,"width":surface.bounds.width,"height":surface.bounds.height,
     "sampleFailure":sampleFailure,"frames":samples,"hasSink":frameSink != nil,
     "loaded":loaded,"intent":wantsPlayback,"recovering":recovering,"primingPausedFrame":primingPausedFrame,"state":String(describing:engine?.state),
     "layers":layers(surface.layer).map { String(describing:type(of:$0)) }]
  }
  @objc var renderSurfaceReadyForProbe: Bool {
    surface.window != nil && surface.bounds.width > 0 && layers(surface.layer).contains {
      ($0 as? AVPlayerLayer)?.isReadyForDisplay == true || ($0 as? AVSampleBufferDisplayLayer)?.isReadyForDisplay == true
    }
  }
  @objc var checkpointReadyForProbe: Bool {
    guard let checkpoints else { return true }
    return (checkpoints.report()["newestMs"] as? Double ?? 0) >= 30000
  }
  @objc var effectiveVolume: Float { engine?.volume ?? 0 }
  @objc var subtitleVisible: Bool { caption.image != nil }
#if targetEnvironment(simulator)
  func smokeCaptionLayout(video: CGSize, container: CGSize) -> CGRect {
    videoSize = video; view.frame = CGRect(origin:.zero,size:container); layout(); return caption.frame
  }
#endif
  @objc func simulateFailureForProbe() { requestRecovery() }
  @objc func saveProbePicture(_ name: String) -> Bool {
    guard let pixel = snapshotPixel,
      let image = CIContext().createCGImage(CIImage(cvPixelBuffer:pixel),from:CGRect(x:0,y:0,width:CVPixelBufferGetWidth(pixel),height:CVPixelBufferGetHeight(pixel))),
      let bytes = UIImage(cgImage:image).pngData() else { return false }
    do { try bytes.write(to:NeoPiPSmoke.directory.appendingPathComponent(name)); return true } catch { return false }
  }
#endif
  @objc func shutdown() {
    guard !closed else { return }; closed = true; epoch += 1
    task?.cancel(); seekTask?.cancel(); aheadTask?.cancel(); settleSeek(false)
    timer?.invalidate(); timer = nil; detachOutput(); subscriptions.removeAll()
    pipFrames.stop(); checkpoints?.stop(); checkpoints = nil; engine?.stop(); engine = nil
    NeoAV1PlaybackBridge.install(nil); AetherEngine.setForceSoftwarePathForTesting(false); EngineLog.handler = nil
    ass.clear(); frameSink = nil; snapshotPixel = nil; onChange = nil; onRecovery = nil
  }
}
