#import "./include/flutter_uxcam/FlutterUxcamPlugin.h"

@import UXCam;
#import <UXCam/_UXCamHostGateway.h>

@interface UXCam (UXCamInternalEvents)
+ (void)handleInternalEvent:(NSString *)name payload:(nullable NSDictionary *)payload;
@end

static const NSString *FlutterAppKey = @"userAppKey";
static const NSString *FlutterConfiguration = @"config";
static const NSString *FlutterEnableIntegrationLogging = @"enableIntegrationLogging";
static const NSString *FlutterEnableMultiSessionRecord = @"enableMultiSessionRecord";
static const NSString *FlutterEnableScreenNameTagging = @"enableAutomaticScreenNameTagging";
static const NSString *FlutterEnableCrashHandling = @"enableCrashHandling";
static const NSString *FlutterEnableNetworkLogs = @"enableNetworkLogging";
static const NSString *FlutterEnableAdvancedGesture = @"enableAdvancedGestureRecognition";
static const NSString *FlutterEnableSecureWindowCapture = @"enableSecureWindowCapture";
static const NSString *FlutterOcclusion = @"occlusion";
static const NSString *FlutterOccludeScreens = @"screens";
static const NSString *FlutterExcludeScreens = @"excludeMentionedScreens";

static const NSString *FlutterChanelCallBackMethodPause = @"pauseRendering";
static const NSString *FlutterChanelCallBackMethodResumeWithData = @"requestAllOcclusionRects";

typedef struct {
    const char *name;
    void (*function)(void);
} UXFlutterDartApiEntry;

typedef struct {
    const int major;
    const int minor;
    const UXFlutterDartApiEntry *const functions;
} UXFlutterDartApi;

typedef int64_t (*UXFlutterCopyFrame)(int64_t requestId, int64_t revision, double targetWidth);

typedef struct {
    UXFlutterCopyFrame copy;
    void *isolate;
    int64_t port;
    void *(*currentIsolate)(void);
    void (*enterIsolate)(void *);
    void (*exitIsolate)(void);
    void (*enterScope)(void);
    void (*exitScope)(void);
    bool (*threadOwnsIsolate)(int64_t);
} UXFlutterFrameCopier;

static const int UXFlutterDartApiMajorVersion = 2;

static void *UXFlutterDartFunction(const UXFlutterDartApi *api, const char *name)
{
    for (const UXFlutterDartApiEntry *entry = api->functions; entry->name != NULL; entry++) {
        if (strcmp(entry->name, name) == 0) return (void *)entry->function;
    }
    return NULL;
}

static bool UXFlutterRegisterFrameCopier(UXFlutterFrameCopier *copier, UXFlutterCopyFrame copy, const UXFlutterDartApi *api)
{
    if (!NSThread.isMainThread) return false;
    *copier = (UXFlutterFrameCopier){0};
    if (copy == NULL || api == NULL || api->major != UXFlutterDartApiMajorVersion) return false;
    void *(*currentIsolate)(void) = UXFlutterDartFunction(api, "Dart_CurrentIsolate");
    void (*enterIsolate)(void *) = UXFlutterDartFunction(api, "Dart_EnterIsolate");
    void (*exitIsolate)(void) = UXFlutterDartFunction(api, "Dart_ExitIsolate");
    void (*enterScope)(void) = UXFlutterDartFunction(api, "Dart_EnterScope");
    void (*exitScope)(void) = UXFlutterDartFunction(api, "Dart_ExitScope");
    int64_t (*mainPort)(void) = UXFlutterDartFunction(api, "Dart_GetMainPortId");
    bool (*threadOwnsIsolate)(int64_t) = UXFlutterDartFunction(api, "Dart_GetCurrentThreadOwnsIsolate");
    if (!currentIsolate || !enterIsolate || !exitIsolate || !enterScope || !exitScope || !mainPort || !threadOwnsIsolate) return false;
    int64_t port = mainPort();
    void *isolate = currentIsolate();
    if (isolate == NULL || !threadOwnsIsolate(port)) return false;
    *copier = (UXFlutterFrameCopier){copy, isolate, port, currentIsolate, enterIsolate, exitIsolate, enterScope, exitScope, threadOwnsIsolate};
    return true;
}

static int64_t UXFlutterCopyFrameInTurn(const UXFlutterFrameCopier *copier, int64_t requestId, int64_t revision, double targetWidth)
{
    if (copier->copy == NULL || !NSThread.isMainThread || !copier->threadOwnsIsolate(copier->port)) return 0;
    void *current = copier->currentIsolate();
    if (current != NULL && current != copier->isolate) return 0;
    if (current == NULL) copier->enterIsolate(copier->isolate);
    copier->enterScope();
    int64_t frameId = copier->copy(requestId, revision, targetWidth);
    copier->exitScope();
    if (current == NULL) copier->exitIsolate();
    return frameId;
}

static bool UXFlutterSubmitPrivacy(int64_t revision, int64_t frameId, NSData *values)
{
    [_UXCamHostGateway send:@"privacy.regions" token:revision frameId:frameId values:values];
    return values != nil;
}

static bool UXFlutterPushPrivacy(int64_t revision, int64_t frameId, const uint8_t *bytes, intptr_t length)
{
    @autoreleasepool {
        NSData *values = bytes && length > 0 ? [NSData dataWithBytes:bytes length:(NSUInteger)length] : nil;
        return UXFlutterSubmitPrivacy(revision, frameId, values);
    }
}

@interface FlutterUxcamPlugin () {
    UXFlutterFrameCopier _frameCopier;
}
@property(nonatomic, strong) NSObject<FlutterBinaryMessenger> *messenger;
@property(nonatomic, strong) FlutterMethodChannel *hostStreamChannel;
@property(nonatomic, strong) FlutterMethodChannel *flutterChannel;
@property(nonatomic, strong) FlutterBasicMessageChannel *flutterBasicMessageChannel;
@property (nonatomic, copy) void (^occludeRectsRequestHandler)(void (^)(NSArray *));
@property (nonatomic, copy) void (^pauseForOcclusionNextFrameRequestHandler)(void (^)(BOOL));
// Whether plugin bridge is attached to native or not
@property(nonatomic, assign) BOOL didAttachBridge;
@property(nonatomic, copy) NSString *hostProviderID;
@property(nonatomic, weak) NSObject<FlutterPluginRegistrar> *registrar;
@end

@implementation FlutterUxcamPlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar
{
    FlutterMethodChannel* channel = [FlutterMethodChannel
                                     methodChannelWithName:@"flutter_uxcam"
                                     binaryMessenger:[registrar messenger]];
    
    FlutterBasicMessageChannel* messageChannel = [FlutterBasicMessageChannel
                                                messageChannelWithName:@"uxcam_message_channel"
                                                binaryMessenger:[registrar messenger]];
    
    FlutterUxcamPlugin* instance = [[FlutterUxcamPlugin alloc] init];

    instance.messenger = [registrar messenger];
    instance.registrar = registrar;
    instance.flutterChannel = channel;
    instance.flutterBasicMessageChannel = messageChannel;

    // Set the message handler for the basic channel
        [messageChannel setMessageHandler:^(id  _Nullable message, FlutterReply  _Nonnull callback) {

            // Optionally, send a reply back to Dart
            callback(@"Message received on iOS");
        }];
    
    [registrar addMethodCallDelegate:instance channel:channel];
    [registrar publish:instance];
    [UXCam pluginType:@"flutter" version:@"3.0.0"];

}

- (void)detachFromEngineForRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar
{
    _frameCopier = (UXFlutterFrameCopier){0};
    [self.hostStreamChannel setMethodCallHandler:nil];
    self.hostStreamChannel = nil;
    if (self.hostProviderID) {
        [_UXCamHostGateway attachHost:[self hostJSON] surface:nil listener:nil];
    }
}

- (UIView *)hostSurface
{
    return self.registrar.viewController.view;
}

- (void)hostViewNativeViews:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSMutableArray<NSNumber *> *frames = [NSMutableArray array];
    for (UIView *view in [self hostSurface].subviews) {
        CGRect frame = view.frame;
        if (view.hidden || view.alpha <= 0 || CGRectIsEmpty(frame)) continue;
        [frames addObjectsFromArray:@[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)]];
    }
    result(frames);
}

- (NSString *)hostJSON
{
    NSDictionary *host = @{@"protocolVersion": @1, @"providerId": self.hostProviderID,
                           @"captureFrame": _frameCopier.copy != NULL ? @YES : @NO};
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:host options:0 error:nil]
                                 encoding:NSUTF8StringEncoding];
}

- (void)hostDirectCalls:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result(@{@"register": @((intptr_t)&UXFlutterRegisterFrameCopier),
             @"copier": @((intptr_t)&_frameCopier),
             @"pushPrivacy": @((intptr_t)&UXFlutterPushPrivacy)});
}

- (int64_t)copyFrameInTurn:(NSDictionary *)request
{
    NSNumber *requestId = request[@"requestId"], *revision = request[@"revision"], *targetWidth = request[@"targetWidth"];
    if (![revision isKindOfClass:NSNumber.class]) return 0;
    return UXFlutterCopyFrameInTurn(&_frameCopier, requestId.longLongValue, revision.longLongValue,
                                    [targetWidth isKindOfClass:NSNumber.class] ? targetWidth.doubleValue : 0);
}

+ (void)answerCaptureFrame:(NSString *)jsonArgs plugin:(nullable FlutterUxcamPlugin *)plugin
{
    NSData *data = [jsonArgs dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *request = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSNumber *requestId = [request isKindOfClass:NSDictionary.class] ? request[@"requestId"] : nil;
    if (![requestId isKindOfClass:NSNumber.class]) return;
    int64_t frameId = [plugin copyFrameInTurn:request];
    if (frameId > 0) {
        [_UXCamHostGateway send:@"capture.acquired" token:requestId.longLongValue frameId:frameId values:nil];
    } else {
        [_UXCamHostGateway send:@"capture.reply" token:requestId.longLongValue frameId:0 values:nil];
    }
}

- (void)attachHost:(FlutterMethodCall*)call result:(FlutterResult)result
{
    if (!self.hostStreamChannel) {
        NSObject<FlutterTaskQueue> *taskQueue = [self.messenger respondsToSelector:@selector(makeBackgroundTaskQueue)]
            ? [self.messenger makeBackgroundTaskQueue] : nil;
        self.hostStreamChannel = [[FlutterMethodChannel alloc] initWithName:@"flutter_uxcam/host_stream"
                                                            binaryMessenger:self.messenger
                                                                      codec:[FlutterStandardMethodCodec sharedInstance]
                                                                  taskQueue:taskQueue];
        [self.hostStreamChannel setMethodCallHandler:^(FlutterMethodCall *sendCall, FlutterResult sendResult) {
            NSDictionary *args = sendCall.arguments;
            id values = args[@"values"];
            NSData *data = [values isKindOfClass:FlutterStandardTypedData.class] ? [values data] : nil;
            int64_t token = [args[@"token"] longLongValue], frameId = [args[@"frameId"] longLongValue];
            if ([args[@"stream"] isEqual:@"privacy.regions"]) {
                if (!UXFlutterSubmitPrivacy(token, frameId, data)) {
                    sendResult([FlutterError errorWithCode:@"privacyRejected" message:nil details:nil]);
                    return;
                }
            } else {
                [_UXCamHostGateway send:args[@"stream"] token:token frameId:frameId values:data];
            }
            sendResult(nil);
        }];
    }

    if (!self.hostProviderID) self.hostProviderID = [@"flutter-" stringByAppendingString:NSUUID.UUID.UUIDString];
    __weak typeof(self) weakSelf = self;
    result([_UXCamHostGateway attachHost:[self hostJSON] surface:[self hostSurface] listener:^(NSString *command, NSString *jsonArgs) {
        if ([command isEqualToString:@"capture.frame"]) {
            [FlutterUxcamPlugin answerCaptureFrame:jsonArgs plugin:weakSelf];
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf.flutterChannel invokeMethod:command arguments:jsonArgs];
        });
    }]);
}

// The handler method - this is the entry point from the Dart code
- (void)handleMethodCall:(FlutterMethodCall*)call result:(FlutterResult)result
{
    // Find which method is being called and invoke the appropriate method on this class if we can find, else report ans error
    
    NSString* selectorName = [call.method stringByAppendingString:@":result:"];
    SEL selector = NSSelectorFromString(selectorName);
    if ([self respondsToSelector:selector])
    {
        // NSLog(@"Hitting the invoke path for %@", call.method);
        // From https://stackoverflow.com/a/15761474/701926
        NSInvocation *inv = [NSInvocation invocationWithMethodSignature:[self methodSignatureForSelector:selector]];
        [inv setSelector:selector];
        [inv setTarget:self];
        
        //arguments 0 and 1 are self and _cmd respectively, automatically set by NSInvocation
        [inv setArgument:&(call) atIndex:2];
        [inv setArgument:&(result) atIndex:3]; //arguments 0 and 1 are self and _cmd respectively, automatically set by NSInvocation
        
        [inv invoke];
    }
    else
    {
        NSLog(@"UXCam: %@ is not a valid method", call.method);
        result(FlutterMethodNotImplemented);
    }
}

// The methods that map onto the Native UXCam calls
- (void)getPlatformVersion:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result([@"iOS " stringByAppendingString:UIDevice.currentDevice.systemVersion]);
}

- (void)startWithConfiguration:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSDictionary *configDict = call.arguments[FlutterConfiguration];
    NSString *appKey = configDict[FlutterAppKey];
    UXCamConfiguration *config = [[UXCamConfiguration alloc] initWithAppKey:appKey];
    [self updateConfiguration:config withDict:configDict];
    
    // Attach bridge if not already attached
    if (!self.didAttachBridge) {
        BOOL isAttached = [UXCam attachFlutterPluginWithChannel:self.flutterChannel basicChannel:self.flutterBasicMessageChannel];
        self.didAttachBridge = isAttached;
    }
    
    [UXCam startWithConfiguration:config completionBlock:^(BOOL started) {
        result(@(started));
    }];
}

- (void)attachBridge:(FlutterMethodCall*)call result:(FlutterResult)result
{
     if (!self.didAttachBridge) {
        BOOL isAttached = [UXCam attachFlutterPluginWithChannel:self.flutterChannel basicChannel:self.flutterBasicMessageChannel];
        self.didAttachBridge = isAttached;
    }
    result(nil);
}

- (void)addFrameData:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSNumber *timestamp = call.arguments[@"timestamp"];
    NSString *frameData = call.arguments[@"frameData"];
    if (timestamp && frameData) {
        if ([UXCam respondsToSelector:@selector(addFrameData:frameData:)]) {
            NSMethodSignature *signature = [UXCam methodSignatureForSelector:@selector(addFrameData:frameData:)];
            NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
            [invocation setTarget:UXCam.class];
            [invocation setSelector:@selector(addFrameData:frameData:)];
            [invocation setArgument:&timestamp atIndex:2]; // First argument
            [invocation setArgument:&frameData atIndex:3]; // Second argument
            [invocation invoke];
        } else {
            NSLog(@"UXCam: addFrameData:frameData: method not available in current SDK version");
        }
    } 
    result(nil);
}

- (void)uxcamInternalEvent:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSDictionary *arguments = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : nil;
    NSString *name = [arguments[@"name"] isKindOfClass:NSString.class] ? arguments[@"name"] : nil;
    id data = arguments[@"data"];
    NSDictionary *payload = [data isKindOfClass:NSDictionary.class] ? data : nil;
    if ([name isKindOfClass:NSString.class]) {
        if ([UXCam respondsToSelector:@selector(handleInternalEvent:payload:)]) {
            [UXCam handleInternalEvent:name payload:payload];
        } else {
            NSLog(@"UXCam: handleInternalEvent:payload: not available in current SDK version");
        }
    }
    result(nil);
}

- (void)appendGestureContent:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSNumber *positionX = call.arguments[@"x"];
    NSNumber *positionY = call.arguments[@"y"];
    NSDictionary *elementResult = call.arguments[@"data"];
    
    NSString *pointString = [NSString stringWithFormat:@"{%@,%@}", positionX, positionY];

    if (positionX && positionY && elementResult) {
        CGPoint position = CGPointFromString(pointString);
        if ([UXCam respondsToSelector:@selector(handleGestureContent:event:)]) {
            NSMethodSignature *signature = [UXCam methodSignatureForSelector:@selector(handleGestureContent:event:)];
            NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
            [invocation setTarget:UXCam.class];
            [invocation setSelector:@selector(handleGestureContent:event:)];
            [invocation setArgument:&position atIndex:2]; // First argument (CGPoint)
            [invocation setArgument:&elementResult atIndex:3]; // Second argument (NSDictionary*)
            [invocation invoke];
        } else {
            NSLog(@"UXCam: handleGestureContent:event: method not available in current SDK version");
        }
    } 

    result(nil);
}

-(NSArray*) getRectsFromJson:(NSArray*)jsonArray {
    NSMutableArray<NSArray<NSNumber*> *> *parsedRect = [NSMutableArray array];
    for (NSDictionary *rectdict in jsonArray) {
        
        NSNumber* x0 = rectdict[@"x0"];
        NSNumber* y0 = rectdict[@"y0"];
        NSNumber* x1 = rectdict[@"x1"];
        NSNumber* y1 = rectdict[@"y1"];
        
        NSNumber *width = @(x1.integerValue - x0.integerValue);
        NSNumber *height = @(y1.integerValue - y0.integerValue);
        
        NSArray<NSNumber*> *coordinates = @[x0, y0, width, height];
        
        [parsedRect addObject:coordinates];
    }
    return [parsedRect copy];
}

- (void)applyOcclusion:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSDictionary *occlusionJson = call.arguments[FlutterOcclusion];
    if (occlusionJson && ![occlusionJson isKindOfClass:NSNull.class]) {
        id <UXCamOcclusionSetting> setting = [UXCamOcclusion getSettingFromJson:occlusionJson];
        NSArray<NSString *> *screens = occlusionJson[FlutterOccludeScreens] ?: @[];
        if (setting)
        {
            [UXCam applyOcclusion:setting toScreens:screens];
            result(@YES);
            return;
        }
    }
    result(@NO);
}

- (void)removeOcclusion:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSDictionary *occlusionJson = call.arguments[FlutterOcclusion];
    if (occlusionJson && ![occlusionJson isKindOfClass:NSNull.class]) {
        id <UXCamOcclusionSetting> setting = [UXCamOcclusion getSettingFromJson:occlusionJson];
        if (setting)
        {
            [UXCam removeOcclusionOfType:setting.type];
        }
        else
        {
            [UXCam removeOcclusion];
        }
        result(@YES);
        return;
    }
    result(@NO);
}

- (void)occludeRectWithCoordinates:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSNumber* x0 = call.arguments[@"x0"];
    NSNumber* y0 = call.arguments[@"y0"];
    NSNumber* x1 = call.arguments[@"x1"];
    NSNumber* y1 = call.arguments[@"y1"];
    
    NSNumber *width = @(x1.integerValue - x0.integerValue);
    NSNumber *height = @(y1.integerValue - y0.integerValue);
    
    NSArray<NSArray<NSNumber*>*> *coordinates = @[@[x0, y0, width, height]];

    result(coordinates);
}

- (void)updateConfiguration:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSDictionary *configDict = call.arguments[FlutterConfiguration];
    UXCamConfiguration *config = UXCam.configuration;
    if (!config)
    {
        NSLog(@"Please call startWithConfiguration: before updating configuration");
        result(@NO);
        return;
    }
    
    [self updateConfiguration:config withDict:configDict];
    result(@YES);
}

- (void)updateConfiguration:(UXCamConfiguration *)config withDict:(NSDictionary *)configDict
{
    NSNumber *enableIntegrationLogging = configDict[FlutterEnableIntegrationLogging];
    if (enableIntegrationLogging && ![enableIntegrationLogging isKindOfClass:NSNull.class]) {
        config.enableIntegrationLogging = [enableIntegrationLogging boolValue];
    }
    
    NSNumber *enableMultiSessionRecord = configDict[FlutterEnableMultiSessionRecord];
    if (enableMultiSessionRecord && ![enableMultiSessionRecord isKindOfClass:NSNull.class]) {
        config.enableMultiSessionRecord = [enableMultiSessionRecord boolValue];
    }
    
    NSNumber *enableCrashHandling = configDict[FlutterEnableCrashHandling];
    if (enableCrashHandling && ![enableCrashHandling isKindOfClass:NSNull.class]) {
        config.enableCrashHandling = [enableCrashHandling boolValue];
    }
    NSNumber *enableAutomaticScreenNameTagging = configDict[FlutterEnableScreenNameTagging];
    if (enableAutomaticScreenNameTagging && ![enableAutomaticScreenNameTagging isKindOfClass:NSNull.class]) {
        config.enableAutomaticScreenNameTagging = [enableAutomaticScreenNameTagging boolValue];
    }
    NSNumber *enableNetworkLogging = configDict[FlutterEnableNetworkLogs];
    if (enableNetworkLogging && ![enableNetworkLogging isKindOfClass:NSNull.class]) {
        config.enableNetworkLogging = [enableNetworkLogging boolValue];
    }
    NSNumber *enableAdvancedGestureRecognition = configDict[FlutterEnableAdvancedGesture];
    if (enableAdvancedGestureRecognition && ![enableAdvancedGestureRecognition isKindOfClass:NSNull.class]) {
        config.enableAdvancedGestureRecognition = [enableAdvancedGestureRecognition boolValue];
    }
    NSNumber *enableSecureWindowCapture = configDict[FlutterEnableSecureWindowCapture];
    if (enableSecureWindowCapture && ![enableSecureWindowCapture isKindOfClass:NSNull.class]) {
        config.allowSecureWindowCapture = [enableSecureWindowCapture boolValue];
    }
    
    NSArray *occlusionList = configDict[FlutterOcclusion];
    if (occlusionList && ![occlusionList isKindOfClass:NSNull.class]) {
        UXCamOcclusion *occlusion = [[UXCamOcclusion alloc] init];
        for (NSDictionary *occlusionJson in occlusionList) {
            id <UXCamOcclusionSetting> setting = [UXCamOcclusion getSettingFromJson:occlusionJson];
            if (setting)
            {
                NSArray *screens = occlusionJson[FlutterOccludeScreens];
                BOOL excludeMentionedScreens = [occlusionJson[FlutterExcludeScreens] boolValue];
                [occlusion applySettings:@[setting] screens:screens excludeMentionedScreens: excludeMentionedScreens];
            }
        }
        config.occlusion = occlusion;
    }
}

- (void)configurationForUXCam:(FlutterMethodCall*)call result:(FlutterResult)result
{
    UXCamConfiguration *configuration = UXCam.configuration;
    if (!configuration)
    {
        NSLog(@"Please call startWithConfiguration: before fetching configuration");
        return result(nil);
    }
    
    NSDictionary *configDict = @{
        FlutterAppKey: configuration.userAppKey,
        FlutterEnableIntegrationLogging: @(configuration.enableIntegrationLogging),
        FlutterEnableMultiSessionRecord: @(configuration.enableMultiSessionRecord),
        FlutterEnableScreenNameTagging: @(configuration.enableAutomaticScreenNameTagging),
        FlutterEnableCrashHandling: @(configuration.enableCrashHandling),
        FlutterEnableAdvancedGesture: @(configuration.enableAdvancedGestureRecognition),
        FlutterEnableNetworkLogs: @(configuration.enableNetworkLogging),
        FlutterEnableSecureWindowCapture: @(configuration.allowSecureWindowCapture)
    };
    result(configDict);
}

- (void)startWithKey:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* appKey = call.arguments[@"key"];
    UXCamConfiguration *config = [[UXCamConfiguration alloc] initWithAppKey:appKey];
    [UXCam startWithConfiguration:config completionBlock:^(BOOL started) {
        result(@(started));
    }];
}

- (void)startNewSession:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam startNewSession];
    result(nil);
}

- (void)stopSessionAndUploadData:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam stopSessionAndUploadData:^{
        result(nil);
    }];
}

- (void)allowShortBreakForAnotherApp:(FlutterMethodCall*)call result:(FlutterResult)result
{
    BOOL continueSession = [call.arguments[@"key"] boolValue];
    [UXCam allowShortBreakForAnotherApp:continueSession];
    result(nil);
}

- (void)allowShortBreakForAnotherAppWithDuration:(FlutterMethodCall*)call result:(FlutterResult)result
{
    int duration = [call.arguments[@"duration"] intValue];
    [UXCam allowShortBreakForAnotherApp:YES];
    [UXCam setAllowShortBreakMaxDuration:duration];
    result(nil);
}

- (void)occludeSensitiveScreen:(FlutterMethodCall*)call result:(FlutterResult)result
{
    BOOL value = [call.arguments[@"key"] boolValue];
    [UXCam occludeSensitiveScreen:value];
    result(nil);
}

- (void)occludeSensitiveScreenWithoutGesture:(FlutterMethodCall*)call result:(FlutterResult)result
{
    BOOL value = [call.arguments[@"key"] boolValue];
    NSNumber *withoutGesture = call.arguments[@"withoutGesture"];
    [UXCam occludeSensitiveScreen:value hideGestures:[withoutGesture boolValue]];
    result(nil);
}

- (void)occludeAllTextFields:(FlutterMethodCall*)call result:(FlutterResult)result
{
    BOOL value = [call.arguments[@"key"] boolValue];
    [UXCam occludeAllTextFields:value];
    result(nil);
}

- (void)occludeAllTextView:(FlutterMethodCall*)call result:(FlutterResult)result
{
    // Deprecated duplicate where we changed the name
    [self occludeAllTextFields:call result:result];
}

- (void)tagScreenName:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* eventName = call.arguments[@"key"];
    [FlutterUXCam.getInstance tagScreenName:eventName];
    result(nil);
}

- (void)setAutomaticScreenNameTagging:(FlutterMethodCall*)call result:(FlutterResult)result
{
    BOOL value = [call.arguments[@"key"] boolValue];
    [UXCam setAutomaticScreenNameTagging:value];
    result(nil);
}

- (void)setMultiSessionRecord:(FlutterMethodCall*)call result:(FlutterResult)result
{
    BOOL value = [call.arguments[@"key"] boolValue];
    [UXCam setMultiSessionRecord:value];
    result(nil);
}

- (void)getMultiSessionRecord:(FlutterMethodCall*)call result:(FlutterResult)result
{
    BOOL status =  [UXCam getMultiSessionRecord];
    result(@(status));
}

- (void)setSessionProperty:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* key = call.arguments[@"key"];
    NSString* value = call.arguments[@"value"];
    [UXCam setSessionProperty:key value:value];
    result(nil);
}

- (void)setUserIdentity:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* userIdentity = call.arguments[@"key"];
    [UXCam setUserIdentity:userIdentity];
    result(nil);
}

- (void)setUserProperty:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* userProperty = call.arguments[@"key"];
    NSString* value = call.arguments[@"value"];
    [UXCam setUserProperty:userProperty value:value];
    result(nil);
}

- (void)logEvent:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* eventName = call.arguments[@"key"];
    if (eventName.length>0)
    {
        [UXCam logEvent:eventName];
    }
    result(nil);
}

- (void)logEventWithProperties:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* tag = call.arguments[@"eventName"];
    NSDictionary* properties = call.arguments[@"properties"];
    if (tag.length>0 && [properties isKindOfClass:NSDictionary.class])
    {
        [UXCam logEvent:tag withProperties:properties];
    }
    result(nil);
}

- (void)isRecording:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result( @(UXCam.isRecording) );
}

- (void)pauseScreenRecording:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam pauseScreenRecording];
    result(nil);
}

- (void)resumeScreenRecording:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam resumeScreenRecording];
    result(nil);
}

- (void)optInOverall:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam optInOverall];
    result(nil);
}

- (void)optOutOverall:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam optOutOverall];
    result(nil);
}

- (void)optInOverallStatus:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result( @(UXCam.optInOverallStatus) );
}

- (void)optIntoVideoRecording:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam optIntoSchematicRecordings];
    result(nil);
}

- (void)optOutOfVideoRecording:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam optOutOfSchematicRecordings];
    result(nil);
}

- (void)optInVideoRecordingStatus:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result( @(UXCam.optInSchematicRecordingStatus) );
}

- (void)optIntoSchematicRecordings:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam optIntoSchematicRecordings];
    result(nil);
}

- (void)optOutOfSchematicRecordings:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam optOutOfSchematicRecordings];
    result(nil);
}

- (void)optInSchematicRecordingStatus:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result( @(UXCam.optInSchematicRecordingStatus) );
}

- (void)cancelCurrentSession:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam cancelCurrentSession];
    result(nil);
}

- (void)deletePendingUploads:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam deletePendingUploads];
    result(nil);
}

- (void)pendingUploads:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result( @(UXCam.pendingUploads) );
}

- (void)uploadPendingSession:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam uploadingPendingSessions:nil];
    result(nil);
}

- (void)stopApplicationAndUploadData:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam stopSessionAndUploadData];
    result(nil);
}

- (void)urlForCurrentUser:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result(UXCam.urlForCurrentUser);
}

- (void)urlForCurrentSession:(FlutterMethodCall*)call result:(FlutterResult)result
{
    result(UXCam.urlForCurrentSession);
}

- (void)addVerificationListener:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSLog(@"UXCam: addVerificationListener is not supported by UXCam on iOS.");
    result(nil);
}

- (void)addScreenNameToIgnore:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* eventName = call.arguments[@"key"];
    [UXCam addScreenNameToIgnore:eventName];
    result(nil);
}

- (void)removeScreenNameToIgnore:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* eventName = call.arguments[@"key"];
    [UXCam removeScreenNameToIgnore:eventName];
    result(nil);
}

- (void)removeAllScreenNamesToIgnore:(FlutterMethodCall*)call result:(FlutterResult)result
{
    [UXCam removeAllScreenNamesToIgnore];
    result(nil);
}

- (void)setPushNotificationToken:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* token = call.arguments[@"key"];
    [UXCam setPushNotificationToken:token];
    result(nil);
}

- (void)reportBugEvent:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* eventName = call.arguments[@"eventName"];
    NSDictionary* properties = call.arguments[@"properties"];
    if (eventName.length>0 && [properties isKindOfClass:NSDictionary.class])
    {
        NSException *exception = [[NSException alloc] initWithName:eventName reason:eventName userInfo:nil];
        [UXCam reportExceptionEvent:exception properties:properties];
    }
    else
    {
        NSException *exception = [[NSException alloc] initWithName:eventName reason:eventName userInfo:nil];
        [UXCam reportExceptionEvent:exception properties:nil];
    }
    result(nil);
}

- (void)reportExceptionEvent:(FlutterMethodCall*)call result:(FlutterResult)result
{
    NSString* exception = call.arguments[@"exception"];
    NSArray<NSDictionary*>* stackTraceElements = call.arguments[@"stackTraceElements"];
    
    // HERE we need to convert NSArray<NSDictionary*>* to NSArray<NSString*>*
    NSMutableArray<NSString*>* stackTrace = [NSMutableArray array];
    
    for (NSDictionary* stackTraceMap in stackTraceElements) {
        NSString *className = stackTraceMap[@"class"];
        NSString *fileName = stackTraceMap[@"file"];
        NSString *lineNumber = stackTraceMap[@"line"];
        NSString *methodName = stackTraceMap[@"method"];
        
        NSString *concatenatedString = [NSString stringWithFormat:@"%@.%@ (%@:%@) ", className, methodName, fileName, lineNumber];
        
        [stackTrace addObject:concatenatedString];
    }
    
    [UXCam reportExceptionEvent:exception reason:exception callStacks:stackTrace properties:nil];
    
    result(nil);
}

@end
