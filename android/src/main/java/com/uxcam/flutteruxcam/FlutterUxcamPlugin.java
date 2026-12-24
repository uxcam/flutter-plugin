package com.uxcam.flutteruxcam;

import android.app.Activity;
import android.graphics.Color;
import android.os.Build;
import android.util.Log;
import android.os.Handler;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;

import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.StandardMethodCodec;
import io.flutter.embedding.android.FlutterSurfaceView;
import io.flutter.embedding.android.FlutterTextureView;
import io.flutter.embedding.android.FlutterView;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;

import com.uxcam.OnVerificationListener;
import com.uxcam.UXCam;
import com.uxcam.UXCamHostGateway;
import com.uxcam.screenshot.screenshotTaker.CrossPlatformDelegate;
import com.uxcam.screenshot.screenshotTaker.OcclusionRectRequestListener;
import com.uxcam.screenshot.screenshotTaker.OcclusionReadyCallback;
import com.uxcam.screenshot.screenshotTaker.SceneFrameCallback;
import com.uxcam.screenshot.screenshotTaker.SceneFrameRequestListener;
import com.uxcam.screenshot.screenshotTaker.TimedOcclusionRectRequestListener;
import com.uxcam.internal.FlutterFacade;
import com.uxcam.screenshot.model.UXCamBlur;
import com.uxcam.screenshot.model.UXCamOverlay;
import com.uxcam.screenshot.model.UXCamOcclusion;
import com.uxcam.screenshot.model.UXCamOccludeAllTextFields;
import com.uxcam.datamodel.UXConfig;

import java.lang.ref.WeakReference;
import java.util.Collections;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.HashMap;
import java.util.Objects;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicBoolean;
import android.graphics.Rect;

import org.json.JSONArray;
import androidx.annotation.NonNull;

/**
 * FlutterUxcamPlugin
 */
public class FlutterUxcamPlugin implements MethodCallHandler, FlutterPlugin, ActivityAware {
    private static final String TYPE_VERSION = "3.0.1";
    public static final String TAG = "FlutterUXCam";
    public static final String USER_APP_KEY = "userAppKey";
    public static final String ENABLE_INTEGRATION_LOGGING = "enableIntegrationLogging";
    public static final String ENABLE_MUTLI_SESSION_RECORD = "enableMultiSessionRecord";
    public static final String ENABLE_CRASH_HANDLING = "enableCrashHandling";
    public static final String ENABLE_AUTOMATIC_SCREEN_NAME_TAGGING = "enableAutomaticScreenNameTagging";
    public static final String ENABLE_IMPROVED_SCREEN_CAPTURE = "enableImprovedScreenCapture";
    public static final String ENABLE_SECURE_WINDOW_CAPTURE = "enableSecureWindowCapture";
    public static final String ENABLE_NETWORK_LOGGING = "enableNetworkLogging";
    public static final String OCCLUSION = "occlusion";
    public static final String SCREENS = "screens";
    public static final String NAME = "name";
    public static final String TYPE = "type";
    public static final String EXCLUDE_MENTIONED_SCREENS = "excludeMentionedScreens";
    public static final String CONFIG = "config";
    public static final String BLUR_RADIUS = "radius";
    public static final String HIDE_GESTURES = "hideGestures";
    public static final String COLOR = "color";
    public static final String GAUSSIAN_BLUR = "gaussianBlur";
    public static final String STACK_BLUR = "stackBlur";
    public static final String BOX_BLUR = "boxBlur";
    public static final String BOKEH_BLUR = "bokehBlur";

    /**
     * Plugin registration.
     */
    private Activity activity;

    private CrossPlatformDelegate delegate;

    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private MethodChannel pluginChannel;
    private BinaryMessenger binaryMessenger;
    private boolean occlusionListenerAttached = false;
    private UXConfig startedConfig;
    // What this engine registered on the SDK's shared delegate, so detaching removes only its own.
    private OcclusionRectRequestListener registeredRectListener;
    private TimedOcclusionRectRequestListener registeredTimedListener;
    private SceneFrameRequestListener registeredSceneListener;

    private final String hostJson = "{\"protocolVersion\":1,\"providerId\":\"flutter-" + UUID.randomUUID() + "\"}";
    private MethodChannel hostStreamChannel;
    private WeakReference<FlutterView> hostSurface = new WeakReference<>(null);
    private final View.OnAttachStateChangeListener hostViewListener = new View.OnAttachStateChangeListener() {
        @Override
        public void onViewAttachedToWindow(View view) {}

        @Override
        public void onViewDetachedFromWindow(View view) {
            detachHost();
        }
    };

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        //general method channel for native and flutter communication
        binaryMessenger = binding.getBinaryMessenger();
        pluginChannel = new MethodChannel(binaryMessenger, "flutter_uxcam");
        pluginChannel.setMethodCallHandler(this);

        delegate = UXCam.getDelegate();
    }

    /** The old listener's contract: a missing or malformed reply is "no rects", never an error. */
    private List<Rect> parseRectsFromFlutter(Object result) {
        if (result == null) {
            return Collections.emptyList();
        }
        try {
            return parseRectsStrict(result);
        } catch (Exception e) {
            Log.e(TAG, "[Occlusion] Failed to parse rects: " + e.getMessage());
            return Collections.emptyList();
        }
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        // A destroyed engine never answers a platform message, so leaving these registered would
        // have the SDK wait on it. Another engine may have registered since; keep its listeners.
        if (delegate != null) {
            if (registeredRectListener != null && delegate.getListener() == registeredRectListener) {
                delegate.setListener(null);
            }
            if (registeredTimedListener != null && delegate.getTimedListener() == registeredTimedListener) {
                delegate.setTimedListener(null);
            }
            if (registeredSceneListener != null && delegate.getSceneFrameListener() == registeredSceneListener) {
                delegate.setSceneFrameListener(null);
            }
        }
        registeredRectListener = null;
        registeredTimedListener = null;
        registeredSceneListener = null;
        occlusionListenerAttached = false;
        pluginChannel.setMethodCallHandler(null);
        pluginChannel = null;
        detachHost();
        if (hostStreamChannel != null) {
            hostStreamChannel.setMethodCallHandler(null);
            hostStreamChannel = null;
        }
        binaryMessenger = null;
        activity = null;
    }

    @Override
    public void onAttachedToActivity(ActivityPluginBinding activityPluginBinding) {
        activity = activityPluginBinding.getActivity();
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        onDetachedFromActivity();
    }

    @Override
    public void onReattachedToActivityForConfigChanges(ActivityPluginBinding activityPluginBinding) {
        onAttachedToActivity(activityPluginBinding);
    }

    @Override
    public void onDetachedFromActivity() {
        activity = null;
        detachHost();
    }

    @Override
    public void onMethodCall(MethodCall call, Result result) {
        if (call.method.equals("getPlatformVersion")) {
            result.success("Android " + Build.VERSION.RELEASE);
        } else if (call.method.equals("registerEngine")) {
            attachOcclusionListenerIfNeeded();
            result.success(true);
        } else if (call.method.equals("attachHost")) {
            result.success(attachHost());
        } else if (call.method.equals("hostViewNativeViews")) {
            result.success(hostViewNativeViews());
        } else if (call.method.equals("startWithKey")) {
            String key = call.argument("key");
            addListener(result, new UXConfig.Builder(key).build());
            UXCam.startApplicationWithKeyForCordova(activity, key);
            UXCam.pluginType("flutter", TYPE_VERSION);
        } else if ("uxcamInternalEvent".equals(call.method)) {
            Map<String, Object> data = call.argument("data");
            if ("renderActivity".equals(call.argument("name")) && data != null
                    && data.get("active") instanceof Boolean && delegate != null) {
                delegate.setRenderActive((Boolean) data.get("active"));
            } else if ("resizeLaidOut".equals(call.argument("name")) && data != null
                    && data.get("seq") instanceof Number && delegate != null) {
                // Dart laid out a frame at a new view size; until its raster finishes, native
                // copies of the surface can show the old layout.
                delegate.setResizeLaidOut(((Number) data.get("seq")).longValue());
            } else if ("resizePresented".equals(call.argument("name")) && data != null
                    && data.get("seq") instanceof Number && data.get("width") instanceof Number
                    && data.get("height") instanceof Number && delegate != null) {
                delegate.setResizePresented(((Number) data.get("seq")).longValue(),
                        ((Number) data.get("width")).intValue(), ((Number) data.get("height")).intValue());
            }
            result.success(null);
        } else if ("startNewSession".equals(call.method)) {
            UXCam.startNewSession();
            result.success(null);
        } else if ("stopSessionAndUploadData".equals(call.method)) {
            UXCam.stopSessionAndUploadData();
            result.success(null);
        } else if ("occludeSensitiveScreen".equals(call.method)) {
            boolean occludeSensitiveScreen = call.argument("key");
            UXCam.occludeSensitiveScreen(occludeSensitiveScreen);
            result.success(null);
        } else if ("occludeSensitiveScreenWithoutGesture".equals(call.method)) {
            boolean occludeSensitiveScreen = call.argument("key");
            boolean withoutGesture = call.argument("withoutGesture");
            UXCam.occludeSensitiveScreen(occludeSensitiveScreen, withoutGesture);
            result.success(null);
        } else if (call.method.equals("occludeRectWithCoordinates")) {
            JSONArray data = new JSONArray();
            data.put(call.argument("x0"));
            data.put(call.argument("y0"));
            data.put(call.argument("x1"));
            data.put(call.argument("y1"));
            JSONArray coordinates = new JSONArray();
            coordinates.put(data);
            UXCam.flutterOccludeRectsOnNextFrame(coordinates);
            result.success(null);
        } else if ("setMultiSessionRecord".equals(call.method)) {
            boolean multiSessionRecord = call.argument("key");
            UXCam.setMultiSessionRecord(multiSessionRecord);
            result.success(null);
        } else if ("getMultiSessionRecord".equals(call.method)) {
            result.success(UXCam.getMultiSessionRecord());
        } else if ("occludeAllTextView".equals(call.method)) {
            boolean occludeAllTextField = call.argument("key");
            UXCam.occludeAllTextFields(occludeAllTextField);
            result.success(null);
        } else if ("occludeAllTextFields".equals(call.method)) {
            boolean occludeAllTextField = call.argument("key");
            UXCam.occludeAllTextFields(occludeAllTextField);
            result.success(null);
        } else if ("tagScreenName".equals(call.method)) {
            String eventName = call.argument("key");
            FlutterFacade.getInstance().tagScreenName(eventName);
            result.success(null);
        } else if ("setAutomaticScreenNameTagging".equals(call.method)) {
            boolean enable = call.argument("key");
            UXCam.setAutomaticScreenNameTagging(enable);
            result.success(null);
        } else if ("setUserIdentity".equals(call.method)) {
            String userIdentity = call.argument("key");
            UXCam.setUserIdentity(userIdentity);
            result.success(null);
        } else if ("setUserProperty".equals(call.method)) {
            String key = call.argument("key");
            String value = call.argument("value");
            UXCam.setUserProperty(key, value);
            result.success(null);
        } else if ("setSessionProperty".equals(call.method)) {
            String key = call.argument("key");
            String value = call.argument("value");
            UXCam.setSessionProperty(key, value);
            result.success(null);
        } else if ("logEvent".equals(call.method)) {
            String eventName = call.argument("key");
            if (isMissingEventName(eventName, call.method)) {
                result.success(null);
                return;
            }
            UXCam.logEvent(eventName);
            result.success(null);
        } else if ("logEventWithProperties".equals(call.method)) {
            String eventName = call.argument("eventName");
            final Map<String, Object> map = call.argument("properties");
            if (isMissingEventName(eventName, call.method)) {
                result.success(null);
                return;
            }
            if (map == null || map.size() == 0) {
                UXCam.logEvent(eventName);
            } else {
                UXCam.logEvent(eventName, map);
            }
            result.success(null);
        } else if ("isRecording".equals(call.method)) {
            result.success(UXCam.isRecording());
        } else if ("pauseScreenRecording".equals(call.method)) {
            UXCam.pauseScreenRecording();
            result.success(null);
        } else if ("resumeScreenRecording".equals(call.method)) {
            UXCam.resumeScreenRecording();
            result.success(null);
        } else if ("optInOverall".equals(call.method)) {
            UXCam.optInOverall();
            result.success(null);
        } else if ("optOutOverall".equals(call.method)) {
            UXCam.optOutOverall();
            result.success(null);
        } else if ("optInOverallStatus".equals(call.method)) {
            result.success(UXCam.optInOverallStatus());
        } else if ("optIntoVideoRecording".equals(call.method)) {
            UXCam.optIntoVideoRecording();
            result.success(null);
        } else if ("optOutOfVideoRecording".equals(call.method)) {
            UXCam.optOutOfVideoRecording();
            result.success(null);
        } else if ("optInVideoRecordingStatus".equals(call.method)) {
            result.success(UXCam.optInVideoRecordingStatus());
        } else if ("cancelCurrentSession".equals(call.method)) {
            UXCam.cancelCurrentSession();
            result.success(null);
        } else if ("allowShortBreakForAnotherApp".equals(call.method)) {
            boolean enable = call.argument("key");
            UXCam.allowShortBreakForAnotherApp(enable);
            result.success(null);
        } else if ("allowShortBreakForAnotherAppWithDuration".equals(call.method)) {
            int duration = call.argument("duration");
            UXCam.allowShortBreakForAnotherApp(duration);
            result.success(null);
        } else if ("resumeShortBreakForAnotherApp".equals(call.method)) {
            UXCam.resumeShortBreakForAnotherApp();
            result.success(null);
        } else if ("deletePendingUploads".equals(call.method)) {
            UXCam.deletePendingUploads();
            result.success(null);
        } else if ("pendingUploads".equals(call.method)) {
            result.success(UXCam.pendingUploads());
        } else if ("uploadPendingSession".equals(call.method)) {
            result.success(null);
        } else if ("stopApplicationAndUploadData".equals(call.method)) {
            UXCam.stopSessionAndUploadData();
            result.success(null);
        } else if ("urlForCurrentUser".equals(call.method)) {
            String url = UXCam.urlForCurrentUser();
            result.success(url);
        } else if ("urlForCurrentSession".equals(call.method)) {
            String url = UXCam.urlForCurrentSession();
            result.success(url);
        } else if ("addScreenNameToIgnore".equals(call.method)) {
            String screenName = call.argument("key");
            UXCam.addScreenNameToIgnore(screenName);
            result.success(null);
        } else if ("removeScreenNameToIgnore".equals(call.method)) {
            String screenName = call.argument("key");
            UXCam.removeScreenNameToIgnore(screenName);
            result.success(null);
        } else if ("removeAllScreenNamesToIgnore".equals(call.method)) {
            UXCam.removeAllScreenNamesToIgnore();
            result.success(null);
        } else if ("setPushNotificationToken".equals(call.method)) {
            String token = call.argument("key");
            UXCam.setPushNotificationToken(token);
            result.success(null);
        } else if ("reportBugEvent".equals(call.method)) {
            String eventName = call.argument("eventName");
            final Map<String, Object> map = call.argument("properties");
            if (isMissingEventName(eventName, call.method)) {
                result.success(null);
                return;
            }
            if (map == null || map.size() == 0) {
                UXCam.reportBugEvent(eventName);
            } else {
                UXCam.reportBugEvent(eventName, map);
            }
            result.success(null);
        } else if ("reportExceptionEvent".equals(call.method)) {
            final String dartExceptionMessage = Objects.requireNonNull(call.argument("exception"));
            final List<Map<String, String>> errorElements = Objects.requireNonNull(call.argument("stackTraceElements"));

            final Map<String, Object> map = call.argument("properties");

            if (map == null || map.size() == 0) {
                UXCam.reportExceptionEvent(parseToException(dartExceptionMessage, errorElements));
            } else {
                UXCam.reportExceptionEvent(parseToException(dartExceptionMessage, errorElements), map);
            }
            result.success(null);
        } else if ("startWithConfiguration".equals(call.method)) {
            Map<String, Object> configMap = call.argument("config");
            startWithConfig(configMap, result);
            UXCam.pluginType("flutter", TYPE_VERSION);
        } else if ("applyOcclusion".equals(call.method)) {
            Map<String, Object> occlusionMap = call.argument("occlusion");
            UXCamOcclusion occlusion = getOcclusion(occlusionMap);
            UXCam.applyOcclusion(occlusion);
            result.success(true);
        } else if ("removeOcclusion".equals(call.method)) {
            Map<String, Object> occlusionMap = call.argument("occlusion");
            UXCamOcclusion occlusion = getOcclusion(occlusionMap);
            UXCam.removeOcclusion(occlusion);
            result.success(true);
        } else if ("appendGestureContent".equals(call.method)) {
            double x = call.argument("x");
            double y = call.argument("y");
            String gestureContent = call.argument("data").toString();
            UXCam.appendGestureContent((float)x, (float)y, gestureContent);
            result.success(true);
        } else if ("configurationForUXCam".equals(call.method)) {
            result.success(configurationMap(startedConfig));
        } else if ("updateConfiguration".equals(call.method)) {
            Log.w(TAG, "updateConfiguration is not supported on Android; the configuration is unchanged");
            result.success(false);
        }
        else {
            result.notImplemented();
        }
    }

    private String attachHost() {
        FlutterView surface = activity == null || activity.getWindow() == null
                ? null : findFlutterView(activity.getWindow().getDecorView());
        if (surface == null && hostSurface.get() != null) detachHost();
        if (hostStreamChannel == null) {
            hostStreamChannel = new MethodChannel(binaryMessenger, "flutter_uxcam/host_stream",
                    StandardMethodCodec.INSTANCE, binaryMessenger.makeBackgroundTaskQueue());
            hostStreamChannel.setMethodCallHandler((call, result) -> {
                if (!"send".equals(call.method)) {
                    result.notImplemented();
                    return;
                }
                Number token = call.argument("token");
                Number frameId = call.argument("frameId");
                UXCamHostGateway.send(call.argument("stream"), token.longValue(),
                        frameId.longValue(), call.argument("values"));
                result.success(null);
            });
        }
        FlutterView previous = hostSurface.get();
        if (previous != surface) {
            if (previous != null) previous.removeOnAttachStateChangeListener(hostViewListener);
            hostSurface = new WeakReference<>(surface);
            if (surface != null) surface.addOnAttachStateChangeListener(hostViewListener);
        }
        return UXCamHostGateway.attachHost(hostJson, surface, this::onHostCommand);
    }

    private void detachHost() {
        if (hostStreamChannel == null) return;
        FlutterView view = hostSurface.get();
        if (view != null) view.removeOnAttachStateChangeListener(hostViewListener);
        hostSurface.clear();
        UXCamHostGateway.attachHost(hostJson, null, null);
        if (pluginChannel != null) {
            pluginChannel.invokeMethod("host.viewDetached", null);
        }
    }

    private void onHostCommand(String command, String jsonArgs) {
        mainHandler.post(() -> {
            if (pluginChannel != null) {
                pluginChannel.invokeMethod(command, jsonArgs);
            }
        });
    }

    private FlutterView findFlutterView(View view) {
        if (view instanceof FlutterView) {
            FlutterView surface = (FlutterView) view;
            return surface.getAttachedFlutterEngine() != null
                    && surface.getAttachedFlutterEngine().getDartExecutor() == binaryMessenger ? surface : null;
        }
        if (view instanceof ViewGroup) {
            ViewGroup group = (ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) {
                FlutterView found = findFlutterView(group.getChildAt(i));
                if (found != null) return found;
            }
        }
        return null;
    }

    private List<Float> hostViewNativeViews() {
        FlutterView surface = hostSurface.get();
        if (surface == null) return null;
        float density = surface.getResources().getDisplayMetrics().density;
        List<Float> frames = new ArrayList<>();
        for (int i = 0; i < surface.getChildCount(); i++) {
            View child = surface.getChildAt(i);
            if (child instanceof FlutterSurfaceView || child instanceof FlutterTextureView
                    || child == surface.getCurrentImageSurface() || !child.isShown() || child.getAlpha() <= 0) {
                continue;
            }
            frames.add(child.getX() / density);
            frames.add(child.getY() / density);
            frames.add(child.getWidth() / density);
            frames.add(child.getHeight() / density);
        }
        return frames;
    }

    private void attachOcclusionListenerIfNeeded() {
        if (occlusionListenerAttached) return;
        if (binaryMessenger == null) return;

        final MethodChannel occlusionRequestChannel = new MethodChannel(binaryMessenger, "uxcam_occlusion_request");
        delegate.setListener(new OcclusionRectRequestListener() {
            @Override
            public void requestOcclusionRects(OcclusionReadyCallback callback) {
                mainHandler.post(() -> {
                    occlusionRequestChannel.invokeMethod("requestOcclusionRects", null, new Result() {
                        @Override
                        public void success(Object result) {
                            List<Rect> rects = parseRectsFromFlutter(result);
                            callback.onRectsReady(rects);
                        }

                        @Override
                        public void error(String errorCode, String errorMessage, Object errorDetails) {
                            callback.onRectsReady(Collections.emptyList());
                        }

                        @Override
                        public void notImplemented() {
                            callback.onRectsReady(Collections.emptyList());
                        }
                    });
                });
            }
        });
        // Rects since the capture started; a failed call is reported, not sent as "no rects".
        delegate.setTimedListener((sinceEpochMs, callback) -> mainHandler.post(() -> {
            Map<String, Object> args = new HashMap<>();
            args.put("sinceMs", sinceEpochMs);
            occlusionRequestChannel.invokeMethod("requestOcclusionRects", args, new Result() {
                @Override
                public void success(Object result) {
                    List<Rect> rects;
                    try {
                        rects = parseRectsStrict(result);
                    } catch (Exception e) {
                        callback.onRectsUnavailable("malformed_" + e.getClass().getSimpleName());
                        return;
                    }
                    callback.onRectsReady(rects);
                }

                @Override
                public void error(String errorCode, String errorMessage, Object errorDetails) {
                    callback.onRectsUnavailable("error_" + errorCode);
                }

                @Override
                public void notImplemented() {
                    // No Dart handler: nothing of Flutter's to occlude, same as before.
                    callback.onRectsReady(Collections.emptyList());
                }
            });
        }));
        delegate.setSceneFrameListener((requestId, portraitWidthPx, landscapeWidthPx, callback) -> mainHandler.post(() -> {
            Map<String, Object> args = new HashMap<>();
            args.put("requestId", requestId);
            args.put("portraitTargetWidth", portraitWidthPx);
            args.put("landscapeTargetWidth", landscapeWidthPx);
            args.put("includePixels", true);
            occlusionRequestChannel.invokeMethod("requestSceneFrame", args, new Result() {
                @Override
                public void success(Object result) {
                    deliverSceneFrame(result, callback);
                }

                @Override
                public void error(String errorCode, String errorMessage, Object errorDetails) {
                    if ("UNSUPPORTED".equals(errorCode)) {
                        callback.onUnsupported();
                    } else {
                        callback.onFailed("error_" + errorCode);
                    }
                }

                @Override
                public void notImplemented() {
                    callback.onUnsupported();
                }
            });
        }));
        registeredRectListener = delegate.getListener();
        registeredTimedListener = delegate.getTimedListener();
        registeredSceneListener = delegate.getSceneFrameListener();
        occlusionListenerAttached = true;
    }

    /** Throws on anything that is not a list of rect maps; never turns garbage into "no rects". */
    private static List<Rect> parseRectsStrict(Object rectList) {
        List<Rect> rects = new ArrayList<>();
        for (Object item : (List<?>) rectList) {
            Map<?, ?> rectMap = (Map<?, ?>) item;
            Rect rect = new Rect(
                    (int) Math.floor(((Number) rectMap.get("left")).doubleValue()),
                    (int) Math.floor(((Number) rectMap.get("top")).doubleValue()),
                    (int) Math.ceil(((Number) rectMap.get("right")).doubleValue()),
                    (int) Math.ceil(((Number) rectMap.get("bottom")).doubleValue())
            );
            if (rect.width() > 0 && rect.height() > 0) {
                rects.add(rect);
            }
        }
        return rects;
    }

    /**
     * Unlike {@link #parseRectsFromFlutter}, a malformed reply is a failure, never "no rects": the
     * SDK drops that frame rather than recording it unmasked.
     */
    private void deliverSceneFrame(Object result, SceneFrameCallback callback) {
        try {
            if (!(result instanceof Map)) {
                callback.onFailed("not_a_map");
                return;
            }
            if (Boolean.TRUE.equals(((Map<?, ?>) result).get("stale"))) {
                callback.onFailed("stale");
                return;
            }
            Map<?, ?> reply = (Map<?, ?>) result;
            Object rectList = reply.get("rects");
            if (!(rectList instanceof List)) {
                callback.onFailed("no_rects");
                return;
            }
            List<Rect> rects = parseRectsStrict(rectList);
            Object bytes = reply.get("bytes");
            if (!(bytes instanceof byte[])) {
                // Dart could not render pixels (a platform view is on screen).
                callback.onSceneFrame(null, 0, 0, 0, 0, rects);
                return;
            }
            int pixelWidth = ((Number) reply.get("pixelWidth")).intValue();
            int pixelHeight = ((Number) reply.get("pixelHeight")).intValue();
            int viewWidth = reply.get("viewPixelWidth") instanceof Number
                    ? ((Number) reply.get("viewPixelWidth")).intValue() : 0;
            int viewHeight = reply.get("viewPixelHeight") instanceof Number
                    ? ((Number) reply.get("viewPixelHeight")).intValue() : 0;
            callback.onSceneFrame((byte[]) bytes, pixelWidth, pixelHeight, viewWidth, viewHeight, rects);
        } catch (Exception e) {
            callback.onFailed("malformed_" + e.getClass().getSimpleName());
        }
    }

    private void startWithConfig(Map<String, Object> configMap, Result callback) {
        StartReply reply = null;
        try {
            String appKey = (String) configMap.get(USER_APP_KEY);
            Boolean enableIntegrationLogging = (Boolean) configMap.get(ENABLE_INTEGRATION_LOGGING);
            Boolean enableMultiSessionRecord = (Boolean) configMap.get(ENABLE_MUTLI_SESSION_RECORD);
            Boolean enableCrashHandling = (Boolean) configMap.get(ENABLE_CRASH_HANDLING);
            Boolean enableAutomaticScreenNameTagging = (Boolean) configMap.get(ENABLE_AUTOMATIC_SCREEN_NAME_TAGGING);
            Boolean enableImprovedScreenCapture = (Boolean) configMap.get(ENABLE_IMPROVED_SCREEN_CAPTURE);
            Boolean enableSecureWindowCapture = (Boolean) configMap.get(ENABLE_SECURE_WINDOW_CAPTURE);
            List<UXCamOcclusion> occlusionList = null;
            if (configMap.get(OCCLUSION) != null) {
                List<Map<String, Object>> occlusionObjects = (List<Map<String, Object>>) configMap.get(OCCLUSION);
                occlusionList = convertToOcclusionList(occlusionObjects);
            }


            UXConfig.Builder uxConfigBuilder = new UXConfig.Builder(appKey);
            if (enableIntegrationLogging != null)
                uxConfigBuilder.enableIntegrationLogging(enableIntegrationLogging);
            if (enableMultiSessionRecord != null)
                uxConfigBuilder.enableMultiSessionRecord(enableMultiSessionRecord);
            if (enableCrashHandling != null)
                uxConfigBuilder.enableCrashHandling(enableCrashHandling);
            if (enableAutomaticScreenNameTagging != null)
                uxConfigBuilder.enableAutomaticScreenNameTagging(enableAutomaticScreenNameTagging);
            if (enableImprovedScreenCapture != null)
                uxConfigBuilder.enableImprovedScreenCapture(enableImprovedScreenCapture);
            if (enableSecureWindowCapture != null)
                uxConfigBuilder.allowSecureWindowCapture(enableSecureWindowCapture);
            if (occlusionList != null) uxConfigBuilder.occlusions(occlusionList);

            UXConfig config = uxConfigBuilder.build();
            reply = addListener(callback, config);
            UXCam.startWithConfigurationCrossPlatform(activity, config);
        } catch (Exception e) {
            e.printStackTrace();
            if (reply != null) {
                reply.answer(false);
            } else {
                callback.success(false);
            }
        }
    }

    private List<UXCamOcclusion> convertToOcclusionList(List<Map<String, Object>> occlusionObjects) {
        List<UXCamOcclusion> occlusionList = new ArrayList<UXCamOcclusion>();
        for (Map<String, Object> occlusionMap : occlusionObjects) {
            UXCamOcclusion occlusion = getOcclusion(occlusionMap);
            if (occlusion != null) occlusionList.add(getOcclusion(occlusionMap));
        }
        return occlusionList;
    }

    private UXCamOcclusion getOcclusion(Map<String, Object> occlusionMap) {
        int typeIndex = (int) occlusionMap.get(TYPE);
        switch (typeIndex) {
            case 2:
                return (UXCamOcclusion) getOverlay(occlusionMap);
            case 3:
                return (UXCamOcclusion) getBlur(occlusionMap);
            default:
                return null;
        }
    }

    private UXCamOverlay getOverlay(Map<String, Object> overlayMap) {
        // get data
        List<String> screens = (List<String>) overlayMap.get(SCREENS);
        Boolean excludeMentionedScreens = (Boolean) overlayMap.get(EXCLUDE_MENTIONED_SCREENS);
        Map<String, Object> configMap = (Map<String, Object>) overlayMap.get(CONFIG);
        Boolean hideGestures = null;
        Integer color = null;
        if (configMap != null) {
            hideGestures = (Boolean) configMap.get(HIDE_GESTURES);
            color = parseRgbColor(configMap.get(COLOR));
        }

        // set data
        UXCamOverlay.Builder overlayBuilder = new UXCamOverlay.Builder();
        if (screens != null && !screens.isEmpty()) overlayBuilder.screens(screens);
        if (excludeMentionedScreens != null)
            overlayBuilder.excludeMentionedScreens(excludeMentionedScreens);
        if (hideGestures != null) overlayBuilder.withoutGesture(hideGestures);
        if (color != null) overlayBuilder.color(color);
        return overlayBuilder.build();
    }

    private static Integer parseRgbColor(Object value) {
        if (!(value instanceof List)) return null;
        List<?> channels = (List<?>) value;
        if (channels.size() < 3) return null;
        for (int i = 0; i < 3; i++) {
            if (!(channels.get(i) instanceof Number)) return null;
        }
        return Color.rgb(((Number) channels.get(0)).intValue(),
                ((Number) channels.get(1)).intValue(),
                ((Number) channels.get(2)).intValue());
    }

    private UXCamBlur getBlur(Map<String, Object> blurMap) {
        // get data
        List<String> screens = (List<String>) blurMap.get(SCREENS);
        Boolean excludeMentionedScreens = (Boolean) blurMap.get(EXCLUDE_MENTIONED_SCREENS);
        Map<String, Object> configMap = (Map<String, Object>) blurMap.get(CONFIG);
        Integer blurRadius = null;
        Boolean hideGestures = null;
        if (configMap != null) {
            blurRadius = (Integer) configMap.get(BLUR_RADIUS);
            hideGestures = (Boolean) configMap.get(HIDE_GESTURES);
        }

        // set data
        UXCamBlur.Builder blurBuilder = new UXCamBlur.Builder();
        if (screens != null && !screens.isEmpty()) blurBuilder.screens(screens);
        if (excludeMentionedScreens != null)
            blurBuilder.excludeMentionedScreens(excludeMentionedScreens);
        if (blurRadius != null) blurBuilder.blurRadius(blurRadius);
        if (hideGestures != null) blurBuilder.withoutGesture(hideGestures);
        return blurBuilder.build();
    }

    private static Map<String, Object> configurationMap(UXConfig config) {
        if (config == null) return null;
        Map<String, Object> map = new HashMap<>();
        map.put(USER_APP_KEY, config.getAppKey());
        map.put(ENABLE_INTEGRATION_LOGGING, config.isVerboseLogEnabled());
        map.put(ENABLE_MUTLI_SESSION_RECORD, config.isMultiSessionRecordEnabled());
        map.put(ENABLE_CRASH_HANDLING, config.isCrashHandlingEnabled());
        map.put(ENABLE_AUTOMATIC_SCREEN_NAME_TAGGING, config.isAutomaticScreenNameTaggingEnabled());
        map.put(ENABLE_NETWORK_LOGGING, config.isNetworkLoggingEnabled());
        map.put(ENABLE_SECURE_WINDOW_CAPTURE, config.isSecureWindowCaptureAllowed());
        return map;
    }

    private StartReply addListener(final Result callback, final UXConfig config) {
        StartReply reply = new StartReply(callback, config);
        UXCam.addVerificationListener(reply);
        return reply;
    }

    private final class StartReply implements OnVerificationListener {
        private final Result callback;
        private final UXConfig config;
        private final AtomicBoolean answered = new AtomicBoolean(false);

        StartReply(Result callback, UXConfig config) {
            this.callback = callback;
            this.config = config;
        }

        @Override
        public void onVerificationSuccess() {
            answer(true);
        }

        @Override
        public void onVerificationFailed(String errorMessage) {
            answer(false);
        }

        void answer(boolean verified) {
            if (!answered.compareAndSet(false, true)) return;
            UXCam.removeVerificationListener(this);
            mainHandler.post(() -> {
                if (verified) startedConfig = config;
                callback.success(verified);
            });
        }
    }

    private static boolean isMissingEventName(String eventName, String method) {
        if (eventName != null && !eventName.isEmpty()) return false;
        Log.w(TAG, method + " ignored: missing event name");
        return true;
    }

    private Exception parseToException(String dartExceptionMessage, List<Map<String, String>> errorElements) {
        final List<StackTraceElement> elements = new ArrayList<>();
        Exception exception = new FlutterError(dartExceptionMessage);

        for (Map<String, String> errorElement : errorElements) {
            final StackTraceElement stackTraceElement = generateStackTraceElement(errorElement);
            if (stackTraceElement != null) {
                elements.add(stackTraceElement);
            }
        }
        exception.setStackTrace(elements.toArray(new StackTraceElement[0]));
        return exception;
    }

    private StackTraceElement generateStackTraceElement(Map<String, String> errorElement) {
        try {
            String fileName = errorElement.get("file");
            String lineNumber = errorElement.get("line");
            String className = errorElement.get("class");
            String methodName = errorElement.get("method");

            return new StackTraceElement(className == null ? "" : className, methodName, fileName, Integer.parseInt(Objects.requireNonNull(lineNumber)));
        } catch (Exception e) {
            Log.e(TAG, "Unable to generate stack trace element from Dart error.");
            return null;
        }
    }
}
