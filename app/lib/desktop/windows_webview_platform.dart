// A webview_flutter platform implementation backed by Edge WebView2 on Windows.
//
// Why this exists: webview_flutter 4.x builds entirely on the public
// webview_flutter_platform_interface. Android/iOS/macOS ship an implementation;
// Windows does not. The app's nine WebView business files all construct a plain
// `WebViewController()` with no explicit platform, so registering this one
// implementation globally makes them work on Windows with zero upstream edits.
//
// Only files under lib/desktop/ are new, so a git rebase of upstream mobile
// changes never conflicts with this file. See main_desktop.dart for registration.
//
// The underlying package `webview_flutter_windows` exposes its own independent
// API (WebviewController / Webview widget). This adapter translates the
// webview_flutter platform calls into that API.

// The app only depends on webview_flutter; the platform interface is transitive.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';

// FileSelectorParams/Mode are Android package types; the platform interface
// has no file-selector contract. Only the Windows adapter imports them.
import 'package:webview_flutter_android/webview_flutter_android.dart'
    show FileSelectorMode, FileSelectorParams;

import 'package:flutter/widgets.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart' as win;

/// Register in the desktop entry point before runApp:
/// `WebViewPlatform.instance = WindowsWebViewPlatform();`
class WindowsWebViewPlatform extends WebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) =>
      WindowsWebViewController(params);

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) =>
      WindowsNavigationDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) =>
      WindowsWebViewWidget(params);
}

/// Translates webview_flutter controller calls into a WebView2 controller.
///
/// Creation is lazy: the native controller is initialized once, on the first
/// call that needs it, and every call awaits that same future. This matches
/// webview_flutter's contract where a freshly built controller is usable
/// immediately and initializing happens underneath.
class WindowsWebViewController extends PlatformWebViewController {
  WindowsWebViewController(super.params) : super.implementation();

  final win.WebviewController _native = win.WebviewController();
  Future<void>? _initializing;

  /// The native controller, exposed only to [WindowsWebViewWidget].
  win.WebviewController get native => _native;

  WindowsNavigationDelegate? _delegate;
  String? _currentUrl;
  bool _canGoBack = false;
  bool _canGoForward = false;

  Future<void> get _ready => _initializing ??= _native.initialize().catchError((Object e) {
    // A failed first init must not poison the controller forever: clear the
    // cached future so a later call can try again.
    _initializing = null;
    throw e;
  });

  /// Called by the widget on first build so initialization always starts,
  /// even if the business code only called no-op setters before loading.
  void startInitialization() {
    // Nothing awaits this, so swallow the error here; real callers await _ready
    // and still see the failure.
    unawaited(_ready.catchError((_) {}));
  }

  /// Wires native streams into the webview_flutter navigation callbacks.
  /// Called once by [setPlatformNavigationDelegate] after the delegate exists.
  void _bindDelegate() {
    final delegate = _delegate;
    if (delegate == null || _bound) return;
    _bound = true;

    _native.url.listen((rawUrl) {
      // Defensive: never surface userinfo to business code or "open in browser"
      // even if a URL with credentials reaches here.
      final url = _withoutUserInfo(rawUrl);
      _currentUrl = url;
      delegate.onUrlChange?.call(UrlChange(url: url));
    });
    _native.loadingState.listen((state) {
      switch (state) {
        case win.LoadingState.loading:
          final url = _currentUrl ?? '';
          delegate.onPageStarted?.call(url);
          delegate.onProgress?.call(10);
        case win.LoadingState.navigationCompleted:
          final url = _currentUrl ?? '';
          delegate.onProgress?.call(100);
          delegate.onPageFinished?.call(url);
        case win.LoadingState.none:
          break;
      }
    });
    _native.onLoadError.listen((status) {
      // A navigation we prevented ourselves (e.g. a link opened externally)
      // is not a load failure.
      if (status == win.WebErrorStatus.operationCanceled) return;
      delegate.onWebResourceError?.call(
        WebResourceError(
          errorCode: status.index,
          description: _describe(status),
          errorType: _errorType(status),
          isForMainFrame: true,
          url: _currentUrl,
        ),
      );
    });
    _native.historyChanged.listen((history) {
      _canGoBack = history.canGoBack;
      _canGoForward = history.canGoForward;
    });
  }

  bool _bound = false;

  /// Asks the app's `onHttpAuthRequest` callback for its Basic answer and hands
  /// it to WebView2 ahead of the navigation. The native fork answers the real
  /// BasicAuthenticationRequested challenge with it, so the password never
  /// appears in the URL (where page JS could read it) and the challenge is only
  /// satisfied for [uri]'s host.
  Future<void> _askForBasicCredentials(Uri uri) async {
    final callback = _delegate?.onHttpAuthRequest;
    if (callback == null) return;
    WebViewCredential? answer;
    try {
      callback(
        HttpAuthRequest(
          onProceed: (credential) => answer = credential,
          onCancel: () {},
          host: uri.host,
        ),
      );
    } catch (_) {
      // A callback that needs native challenge fields cannot answer here.
    }
    if (answer case final credential?) {
      if (credential.user.isNotEmpty || credential.password.isNotEmpty) {
        await _native.setBasicAuth(uri.host, credential.user, credential.password);
      } else {
        await _native.setBasicAuth('', '', '');
      }
    }
  }

  static String _withoutUserInfo(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.userInfo.isEmpty) return raw;
    return uri.replace(userInfo: '').toString();
  }

  static WebResourceErrorType _errorType(win.WebErrorStatus status) => switch (status) {
    win.WebErrorStatus.validAuthenticationCredentialsRequired => WebResourceErrorType.authentication,
    win.WebErrorStatus.validProxyAuthenticationRequired => WebResourceErrorType.proxyAuthentication,
    win.WebErrorStatus.hostNameNotResolved => WebResourceErrorType.hostLookup,
    win.WebErrorStatus.timeout => WebResourceErrorType.timeout,
    win.WebErrorStatus.redirectFailed => WebResourceErrorType.redirectLoop,
    win.WebErrorStatus.certificateCommonNameIsIncorrect ||
    win.WebErrorStatus.certificateExpired ||
    win.WebErrorStatus.clientCertificateContainsErrors ||
    win.WebErrorStatus.certificateRevoked ||
    win.WebErrorStatus.certificateIsInvalid => WebResourceErrorType.failedSslHandshake,
    _ => WebResourceErrorType.unknown,
  };

  static String _describe(win.WebErrorStatus status) => switch (status) {
    win.WebErrorStatus.validAuthenticationCredentialsRequired =>
      'HTTP Basic authentication is required. Check the saved account/password for this host.',
    win.WebErrorStatus.validProxyAuthenticationRequired => 'Proxy authentication is required.',
    win.WebErrorStatus.hostNameNotResolved => 'The host name could not be resolved.',
    win.WebErrorStatus.serverUnreachable || win.WebErrorStatus.cannotConnect => 'The server could not be reached.',
    win.WebErrorStatus.timeout => 'The connection timed out.',
    win.WebErrorStatus.connectionAborted ||
    win.WebErrorStatus.connectionReset ||
    win.WebErrorStatus.disconnected => 'The connection was interrupted.',
    win.WebErrorStatus.errorHttpInvalidServerResponse => 'The server returned an invalid response.',
    win.WebErrorStatus.redirectFailed => 'Too many redirects.',
    win.WebErrorStatus.certificateCommonNameIsIncorrect ||
    win.WebErrorStatus.certificateExpired ||
    win.WebErrorStatus.clientCertificateContainsErrors ||
    win.WebErrorStatus.certificateRevoked ||
    win.WebErrorStatus.certificateIsInvalid => 'The site certificate is invalid.',
    _ => status.name,
  };

  @override
  Future<void> setPlatformNavigationDelegate(PlatformNavigationDelegate handler) async {
    _delegate = handler as WindowsNavigationDelegate;
    _bindDelegate();
  }

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    await _ready;
    await _askForBasicCredentials(params.uri);
    // WebView2's loadUrl issues a GET. The app's page loads are all GETs; a
    // POST with a body is not expressible through this API and is ignored.
    // Credentials are set natively (setBasicAuth), never placed in this URL.
    await _native.loadUrl(params.uri.toString());
  }

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    await _ready;
    await _native.loadStringContent(html);
  }

  @override
  Future<String?> currentUrl() async => _currentUrl;

  @override
  Future<bool> canGoBack() async => _canGoBack;

  @override
  Future<bool> canGoForward() async => _canGoForward;

  @override
  Future<void> goBack() async => _native.goBack();

  @override
  Future<void> goForward() async => _native.goForward();

  @override
  Future<void> reload() async => _native.reload();

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {
    // WebView2 enables JavaScript by default; the app always wants it on.
    // There is no per-controller disable in this API, so this is a no-op.
  }

  @override
  Future<void> setBackgroundColor(Color color) async {
    await _ready;
    await _native.setBackgroundColor(color);
  }

  @override
  Future<void> setUserAgent(String? userAgent) async {
    if (userAgent == null) return;
    await _ready;
    await _native.setUserAgent(userAgent);
  }

  /// webview_flutter calls this synchronously from the WebViewController
  /// constructor when the app passes `onPermissionRequest`. Without an
  /// override the base class throws UnimplementedError and construction crashes.
  /// WebView2 requests permissions natively; accept the callback but let the
  /// platform handle it (the app's callers deny by default anyway).
  @override
  Future<void> setOnPlatformPermissionRequest(
    void Function(PlatformWebViewPermissionRequest request) onPermissionRequest,
  ) async {}

  /// dsh-go: WebView2 file chooser. Not part of the platform interface, so
  /// WebFileChooser calls this on the Windows controller via `dynamic`.
  Future<void> setOnShowFileSelector(
    Future<List<String>> Function(FileSelectorParams params)? callback,
  ) async {
    await _ready;
    await _native.setOnShowFileSelector(
      callback == null
          ? null
          : (int mode, List<String> accept) => callback(FileSelectorParams(
                isCaptureEnabled: false,
                // The page's accept attribute, so the picker can filter the
                // way Chromium's own dialog would.
                acceptTypes: accept,
                mode: mode == 1
                    ? FileSelectorMode.openMultiple
                    : FileSelectorMode.open,
              )),
    );
  }

  @override
  Future<void> runJavaScript(String javaScript) async {
    await _ready;
    await _native.executeScript(javaScript);
  }

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async {
    await _ready;
    final value = await _native.executeScript(javaScript);
    // Match webview_flutter's platform contract: numbers and booleans pass
    // through, everything else is JSON-encoded text. The Windows plugin has
    // already jsonDecode'd the channel reply, so re-encode strings here (they
    // must come back quoted, as on Android) and use jsonEncode for collections
    // instead of Dart's toString (which is not JSON).
    if (value == null) return 'null';
    if (value is num || value is bool) return value;
    return jsonEncode(value);
  }

  final Map<String, JavaScriptChannelParams> _channels = {};

  @override
  Future<void> addJavaScriptChannel(JavaScriptChannelParams params) async {
    _channels[params.name] = params;
    await _ready;
    _ensureChannelBridge();
    final definition = _channelDefinition(params.name);
    // Register for every future document too: a channel added after the first
    // load (e.g. the companion stage) would otherwise vanish on the next
    // navigation. The definition is idempotent (`if (!window[n])`).
    await _native.addScriptToExecuteOnDocumentCreated(definition);
    // And define it in the already-loaded document.
    await _native.executeScript(definition);
  }

  @override
  Future<void> removeJavaScriptChannel(String javaScriptChannelName) async {
    _channels.remove(javaScriptChannelName);
  }

  bool _bridgeInstalled = false;

  /// Routes messages from WebView2's `window.chrome.webview.postMessage` back
  /// to the matching JavaScriptChannelParams. The per-channel `window.<name>` shim
  /// is registered separately by [addJavaScriptChannel] for each new document.
  Future<void> _ensureChannelBridge() async {
    if (_bridgeInstalled) return;
    _bridgeInstalled = true;

    _native.webMessage.listen((message) {
      if (message is! Map) return;
      final name = message['__dshChannel'];
      if (name is! String) return;
      final channel = _channels[name];
      if (channel == null) return;
      final body = message['message'];
      channel.onMessageReceived(JavaScriptMessage(message: body?.toString() ?? ''));
    });
  }

  static String _channelDefinition(String name) => '''
(function() {
  var n = ${_jsString(name)};
  if (!window[n]) {
    window[n] = { postMessage: function(m) {
      window.chrome.webview.postMessage(JSON.stringify({__dshChannel: n, message: m}));
    }};
  }
})();''';

  static String _jsString(String value) =>
      "'${value.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";
}

/// Holds the navigation callbacks the business code registers, so the
/// controller can fire them when the native WebView2 emits matching events.
class WindowsNavigationDelegate extends PlatformNavigationDelegate {
  WindowsNavigationDelegate(super.params) : super.implementation();

  PageEventCallback? onPageStarted;
  PageEventCallback? onPageFinished;
  ProgressCallback? onProgress;
  WebResourceErrorCallback? onWebResourceError;
  UrlChangeCallback? onUrlChange;
  NavigationRequestCallback? onNavigationRequest;
  HttpAuthRequestCallback? onHttpAuthRequest;

  // webview_flutter calls these synchronously from the NavigationDelegate
  // constructor for whichever callbacks the app supplied. Without overrides the
  // base class throws UnimplementedError and the delegate construction crashes.
  // WebView2 has no pre-navigation interception or HTTP-auth challenge hook in
  // this package, so they are stored but not fired: links open inside the
  // WebView instead of the system browser, and Basic auth must be satisfied by
  // the app's cookie/token flow rather than a native challenge dialog.
  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback callback) async =>
      onNavigationRequest = callback;

  @override
  Future<void> setOnHttpAuthRequest(HttpAuthRequestCallback callback) async =>
      onHttpAuthRequest = callback;

  @override
  Future<void> setOnHttpError(HttpResponseErrorCallback callback) async {}

  @override
  Future<void> setOnSSlAuthError(SslAuthErrorCallback callback) async {}

  @override
  Future<void> setOnPageStarted(PageEventCallback callback) async =>
      onPageStarted = callback;

  @override
  Future<void> setOnPageFinished(PageEventCallback callback) async =>
      onPageFinished = callback;

  @override
  Future<void> setOnProgress(ProgressCallback callback) async =>
      onProgress = callback;

  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback callback) async =>
      onWebResourceError = callback;

  @override
  Future<void> setOnUrlChange(UrlChangeCallback callback) async =>
      onUrlChange = callback;

  // These have no WebView2 equivalent in this package. Leaving the base
  // no-op/unimplemented behaviour is safe: the business code registers them
  // defensively and does not depend on the callbacks firing on desktop.
}

/// Renders the WebView2 texture in place of webview_flutter's WebViewWidget.
class WindowsWebViewWidget extends PlatformWebViewWidget {
  WindowsWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) {
    final controller = params.controller as WindowsWebViewController;
    // Kick off native creation on first build; all later builds are no-ops.
    controller.startInitialization();
    return _WebView2Lease(controller: controller, child: _texture(controller));
  }

  Widget _texture(WindowsWebViewController controller) {
    final native = controller.native;
    // The native WebView2 controller is a ValueNotifier whose isInitialized
    // flips asynchronously. Webview() renders an empty box until then and does
    // not listen for the flip itself, so rebuild when it becomes ready.
    return ValueListenableBuilder<win.WebviewValue>(
      valueListenable: native,
      builder: (context, value, _) =>
          value.isInitialized ? win.Webview(native, key: params.key) : const SizedBox.expand(),
    );
  }
}

/// Disposes the native WebView2 controller when the widget leaves the tree.
///
/// `win.Webview`'s own dispose does not dispose its controller, and the
/// cross-platform WebViewGuard finds no `webViewIdentifier` on this adapter,
/// so without this lease every replaced or closed WebView leaves a live
/// renderer running the remote page (and its stream) until the process exits.
class _WebView2Lease extends StatefulWidget {
  const _WebView2Lease({required this.controller, required this.child});

  final WindowsWebViewController controller;
  final Widget child;

  @override
  State<_WebView2Lease> createState() => _WebView2LeaseState();
}

class _WebView2LeaseState extends State<_WebView2Lease> {
  @override
  void dispose() {
    unawaited(widget.controller.native.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
