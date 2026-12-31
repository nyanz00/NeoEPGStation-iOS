#import <UIKit/UIKit.h>
#import <TargetConditionals.h>

NS_ASSUME_NONNULL_BEGIN
@class NeoAnnictPlayback, NeoRecordingAudio;
// Objective-C adapter keeps VLCKit's drawable/PiP protocols at the native boundary.
@interface NeoPlayerController : UIViewController
@property (nonatomic, copy, nullable) void (^onMinimize)(NSString * _Nullable route, NSInteger recordingID);
@property (nonatomic, copy, nullable) void (^onMiniState)(BOOL playing, BOOL pipActive, BOOL pipPossible);
@property (nonatomic, readonly) CGRect inlineVideoFrame;
- (void)enterMiniPlayer;
- (void)leaveMiniPlayer;
- (void)closeMiniPlayer;
- (void)toggleMiniPlayback;
- (void)startMiniPiP;
@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, copy, nullable) void (^onNavigate)(NSString *route);
@property (nonatomic, copy, nullable) void (^onRecording)(NSInteger recordingID);
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *recordingContext;
@property (nonatomic, strong, nullable) NeoRecordingAudio *recordingAudio;
@property (nonatomic, strong, nullable) NeoAnnictPlayback *annictTracker;
@property (nonatomic) double initialPosition;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *aetherOptions;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *gopBenchmarkConfiguration;
@property (nonatomic, copy, nullable) void (^onGOPBenchmarkResult)(NSDictionary<NSString *, id> *result);
- (NSDictionary<NSString *, id> *)gopBenchmarkState;
- (nullable NSData *)gopBenchmarkLuma;
- (void)gopBenchmarkPrepare;
- (void)gopBenchmarkSeek:(int64_t)milliseconds;
- (void)gopBenchmarkEndAttempt;
- (void)gopBenchmarkFinish;
- (void)gopBenchmarkClose;
- (void)gopBenchmarkLoadURL:(NSURL *)url configuration:(NSDictionary<NSString *,id> *)configuration NS_SWIFT_NAME(gopBenchmarkLoad(_:configuration:));
- (instancetype)initWithURL:(NSURL *)url title:(NSString *)title
                  username:(NSString *)username password:(NSString *)password
            networkCaching:(NSInteger)networkCaching;
#if TARGET_OS_SIMULATOR
- (NSDictionary<NSString *, id> *)audioSmokeState NS_SWIFT_NAME(audioSmokeState());
- (void)audioSmokeSelect:(NSInteger)index NS_SWIFT_NAME(audioSmokeSelect(_:));
- (void)audioSmokePause NS_SWIFT_NAME(audioSmokePause());
- (void)runCommentChoiceProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runCommentChoiceProbe(completion:));
- (void)runLiveProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runLiveProbe(completion:));
- (void)runAetherConnectedProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runAetherConnectedProbe(completion:));
- (void)runEncodedSeekProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runEncodedSeekProbe(completion:));
- (void)runStreamingProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runStreamingProbe(completion:));
- (void)runTSResumeProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runTSResumeProbe(completion:));
- (void)runARIBProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runARIBProbe(completion:));
- (void)runNetworkProbeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runNetworkProbe(completion:));
- (void)runIPadOrientationSmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runIPadOrientationSmoke(completion:));
- (void)runInitialResumeSmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runInitialResumeSmoke(completion:));
- (void)runMKVSeekSmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runMKVSeekSmoke(completion:));
- (void)runVideoTapSmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runVideoTapSmoke(completion:));
- (void)closeTapSmoke;
- (void)runRecoverySmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runRecoverySmoke(completion:));
- (void)runEndedSmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runEndedSmoke(completion:));
- (NSDictionary<NSString *, id> *)runSeekStateSmokeChecks;
- (void)runControlsSmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runControlsSmoke(completion:));
- (NSDictionary<NSString *, id> *)runLayoutSmokeChecks;
- (NSDictionary<NSString *, id> *)finishLayoutSmokeSnapshot;
- (BOOL)startPiPSmoke;
- (NSDictionary<NSString *, id> *)piPSmokeState;
- (void)runReloadSmokeWithCompletion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runReloadSmoke(completion:));
- (void)runExitSmokeFromHost:(UIViewController *)host completion:(void (^)(NSDictionary<NSString *, id> *))completion NS_SWIFT_NAME(runExitSmoke(host:completion:));
#endif
@end
NS_ASSUME_NONNULL_END
