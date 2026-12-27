import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart' as mobile_webview;
import 'package:webview_windows/webview_windows.dart' as windows_webview;

import '../app/design_tokens.dart';
import '../widgets/design_parts.dart';

class UrlImportBrowserPage extends StatefulWidget {
  final String? initialUrl;

  const UrlImportBrowserPage({super.key, this.initialUrl});

  static _BrowserSessionSnapshot? _lastSessionSnapshot;

  static bool get isSupported =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isWindows;

  static Future<String?> show(BuildContext context, {String? initialUrl}) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        fullscreenDialog: true,
        builder: (_) => UrlImportBrowserPage(initialUrl: initialUrl),
      ),
    );
  }

  static void clearSession() {
    _lastSessionSnapshot = null;
  }

  @override
  State<UrlImportBrowserPage> createState() => _UrlImportBrowserPageState();
}

class _UrlImportBrowserPageState extends State<UrlImportBrowserPage> {
  static const List<String> _quickLinks = <String>[
    'https://kemono.su',
    'https://coomer.su',
    'https://hitomi.la',
  ];
  static const String _defaultTitle = 'URL ブラウザ';
  static const List<String> _blockedHostSuffixes = <String>[
    '2mdn.net',
    'a-ads.com',
    'ad.plus',
    'ad-delivery.net',
    'adcash.com',
    'ad.gt',
    'adform.net',
    'adition.com',
    'adkernel.com',
    'admaven.com',
    'adnium.com',
    'adnxs.com',
    'adroll.com',
    'adsafeprotected.com',
    'adservice.google.com',
    'adsco.re',
    'adsterra.com',
    'ads-twitter.com',
    'adskeeper.com',
    'adultadworld.com',
    'advertising.com',
    'analytics.google.com',
    'appier.net',
    'bidr.io',
    'casalemedia.com',
    'clickadu.com',
    'clickadilla.com',
    'contextweb.com',
    'creativecdn.com',
    'criteo.com',
    'doubleclick.net',
    'ero-advertising.com',
    'exoclick.com',
    'exdynsrv.com',
    'exosrv.com',
    'galaksion.com',
    'google-analytics.com',
    'googlesyndication.com',
    'googleadservices.com',
    'googletagmanager.com',
    'googletagservices.com',
    'highperformancecpmgate.com',
    'highperformanceformat.com',
    'hilltopads.net',
    'imrworldwide.com',
    'juicyads.com',
    'lijit.com',
    'mgid.com',
    'moatads.com',
    'openx.net',
    'openx.com',
    'onclickalgo.com',
    'onclickmega.com',
    'popads.net',
    'popcash.net',
    'popcashjs.b-cdn.net',
    'popmarker.com',
    'popmyads.com',
    'propellerads.com',
    'pubmatic.com',
    'pushads.biz',
    'quantserve.com',
    'realsrv.com',
    'revcontent.com',
    'revenuehits.com',
    'richaudience.com',
    'rubiconproject.com',
    'runative-syndicate.com',
    'runative.com',
    'sharethrough.com',
    'smartadserver.com',
    'serving-sys.com',
    'amazon-adsystem.com',
    'taboola.com',
    'trafficfactory.biz',
    'trafficjunky.net',
    'trafficstars.com',
    'tsyndicate.com',
    'yieldmo.com',
    'outbrain.com',
    'adsrvr.org',
    'scorecardresearch.com',
    'yllix.com',
    'yieldmanager.com',
    'yadro.ru',
    'zedo.com',
  ];
  static const List<String> _blockedUrlFragments = <String>[
    '/ad-banner',
    '/ad-delivery/',
    '/adserver/',
    '/adservice/',
    '/adsystem/',
    '/advert/',
    '/advertising/',
    '/analytics.js',
    '/banner-ad',
    '/banners/',
    '/bidder/',
    '/clickad',
    '/pagead/',
    '/pop.js',
    '/popads/',
    '/popunder',
    '/popup',
    '/prebid',
    '/sponsor/',
    '/vast.',
    '/vast?',
    '?ad_id=',
    '?adid=',
    '&ad_id=',
    '&adid=',
    'adunit=',
    'adzone=',
    'bannerid=',
    'popunder=',
    'zoneid=',
  ];
  static const String _browserBridgeScript = r'''
(() => {
  if (window.__pdfViewerBrowserBridgeInstalled) {
    return;
  }
  window.__pdfViewerBrowserBridgeInstalled = true;

  const postBrowserMessage = (message) => {
    const payload = JSON.stringify(message);
    try {
      if (window.chrome && window.chrome.webview) {
        window.chrome.webview.postMessage(message);
        return;
      }
    } catch (_) {}
    try {
      if (window.PdfViewerBrowser && window.PdfViewerBrowser.postMessage) {
        window.PdfViewerBrowser.postMessage(payload);
      }
    } catch (_) {}
  };

  document.addEventListener('contextmenu', (event) => {
    const target = event.target;
    const anchor = target && target.closest ? target.closest('a[href]') : null;
    if (!anchor || !anchor.href || !/^https?:\/\//i.test(anchor.href)) {
      return;
    }
    const shouldBlock = typeof window.__pdfViewerShouldBlockUrl === 'function' &&
      window.__pdfViewerShouldBlockUrl(anchor.href);
    event.preventDefault();
    event.stopPropagation();
    if (!shouldBlock) {
      postBrowserMessage({ type: 'openInNewTab', url: anchor.href });
    }
  }, true);
})();
''';
  static const String _adBlockScript = r'''
(() => {
  if (window.__pdfViewerAdBlockInstalled) {
    return;
  }
  window.__pdfViewerAdBlockInstalled = true;

  const blockedHosts = [
    '2mdn.net',
    'a-ads.com',
    'ad.plus',
    'ad-delivery.net',
    'adcash.com',
    'ad.gt',
    'adform.net',
    'adition.com',
    'adkernel.com',
    'admaven.com',
    'adnium.com',
    'adnxs.com',
    'adroll.com',
    'adsafeprotected.com',
    'adservice.google.com',
    'adsco.re',
    'adsterra.com',
    'ads-twitter.com',
    'adskeeper.com',
    'adultadworld.com',
    'advertising.com',
    'analytics.google.com',
    'appier.net',
    'bidr.io',
    'casalemedia.com',
    'clickadu.com',
    'clickadilla.com',
    'contextweb.com',
    'creativecdn.com',
    'criteo.com',
    'doubleclick.net',
    'ero-advertising.com',
    'exoclick.com',
    'exdynsrv.com',
    'exosrv.com',
    'galaksion.com',
    'google-analytics.com',
    'googlesyndication.com',
    'googleadservices.com',
    'googletagmanager.com',
    'googletagservices.com',
    'highperformancecpmgate.com',
    'highperformanceformat.com',
    'hilltopads.net',
    'imrworldwide.com',
    'juicyads.com',
    'lijit.com',
    'mgid.com',
    'moatads.com',
    'openx.net',
    'openx.com',
    'onclickalgo.com',
    'onclickmega.com',
    'popads.net',
    'popcash.net',
    'popcashjs.b-cdn.net',
    'popmarker.com',
    'popmyads.com',
    'propellerads.com',
    'pubmatic.com',
    'pushads.biz',
    'quantserve.com',
    'realsrv.com',
    'revcontent.com',
    'revenuehits.com',
    'richaudience.com',
    'rubiconproject.com',
    'runative-syndicate.com',
    'runative.com',
    'sharethrough.com',
    'smartadserver.com',
    'serving-sys.com',
    'amazon-adsystem.com',
    'taboola.com',
    'trafficfactory.biz',
    'trafficjunky.net',
    'trafficstars.com',
    'tsyndicate.com',
    'yieldmo.com',
    'outbrain.com',
    'adsrvr.org',
    'scorecardresearch.com',
    'yllix.com',
    'yieldmanager.com',
    'yadro.ru',
    'zedo.com',
  ];
  const blockedUrlFragments = [
    '/ad-banner',
    '/ad-delivery/',
    '/adserver/',
    '/adservice/',
    '/adsystem/',
    '/advert/',
    '/advertising/',
    '/analytics.js',
    '/banner-ad',
    '/banners/',
    '/bidder/',
    '/clickad',
    '/pagead/',
    '/pop.js',
    '/popads/',
    '/popunder',
    '/popup',
    '/prebid',
    '/sponsor/',
    '/vast.',
    '/vast?',
    '?ad_id=',
    '?adid=',
    '&ad_id=',
    '&adid=',
    'adunit=',
    'adzone=',
    'bannerid=',
    'popunder=',
    'zoneid=',
  ];
  const cosmeticSelectors = [
    'ins.adsbygoogle',
    '[data-ad]',
    '[data-ad-client]',
    '[data-ad-slot]',
    '[data-ads]',
    '[data-advertiser]',
    '[aria-label*="advertisement" i]',
    '[id^="ad_"]',
    '[id^="ad-"]',
    '[id*="-ad-" i]',
    '[id*="google_ads" i]',
    '[id*="banner" i]',
    '[class^="ad_"]',
    '[class^="ad-"]',
    '[class*=" ad-" i]',
    '[class*="-ad-" i]',
    '[class*="adsbygoogle" i]',
    '[class*="advert" i]',
    '[class*="banner" i]',
    '[id*="advert" i]',
    '[class*="sponsor" i]',
    '[id*="sponsor" i]',
    '[class*="popunder" i]',
    '[id*="popunder" i]',
    '[class*="popup-ad" i]',
    '[id*="popup-ad" i]',
    '.advertisement',
    '.ad-banner',
    '.ad-container',
    '.adsbox',
    '.sponsored-content',
    'iframe[src*="doubleclick" i]',
    'iframe[src*="googlesyndication" i]',
    'iframe[src*="adservice" i]',
    'iframe[src*="taboola" i]',
    'iframe[src*="outbrain" i]',
    'script[src*="doubleclick" i]',
    'script[src*="googlesyndication" i]',
    'script[src*="googletagmanager" i]',
    'a[href*="exoclick" i]',
    'a[href*="exdynsrv" i]',
    'a[href*="popcash" i]',
    'a[href*="trafficstars" i]',
    'a[href*="tsyndicate" i]',
  ];
  const firstPartyRoots = [
    'hitomi.la',
    'kemono.su',
    'coomer.su',
  ];

  const hostMatchesRoot = (host, root) => host === root || host.endsWith(`.${root}`);
  const currentFirstPartyRoot = () => {
    const host = location.hostname.toLowerCase();
    return firstPartyRoots.find((root) => hostMatchesRoot(host, root)) || '';
  };
  const isThirdPartyOnKnownSite = (value) => {
    const root = currentFirstPartyRoot();
    if (!root || !value) {
      return false;
    }
    try {
      const parsed = new URL(String(value), location.href);
      const protocol = parsed.protocol.toLowerCase();
      if (protocol !== 'http:' && protocol !== 'https:') {
        return false;
      }
      const host = parsed.hostname.toLowerCase();
      return Boolean(host) && !hostMatchesRoot(host, root);
    } catch (_) {
      return false;
    }
  };

  const shouldBlock = (value) => {
    if (!value) {
      return false;
    }
    try {
      const parsed = new URL(String(value), location.href);
      const host = parsed.hostname.toLowerCase();
      const text = parsed.href.toLowerCase();
      return blockedHosts.some((suffix) => host === suffix || host.endsWith(`.${suffix}`)) ||
        blockedUrlFragments.some((fragment) => text.includes(fragment));
    } catch (_) {
      const text = String(value).toLowerCase();
      return blockedHosts.some((suffix) => text.includes(suffix)) ||
        blockedUrlFragments.some((fragment) => text.includes(fragment));
    }
  };
  window.__pdfViewerShouldBlockUrl = shouldBlock;

  const hideNode = (node) => {
    if (!node || !node.style) {
      return;
    }
    node.style.setProperty('display', 'none', 'important');
    node.style.setProperty('visibility', 'hidden', 'important');
    node.style.setProperty('pointer-events', 'none', 'important');
    node.style.setProperty('height', '0', 'important');
    node.style.setProperty('min-height', '0', 'important');
    node.style.setProperty('max-height', '0', 'important');
    node.style.setProperty('overflow', 'hidden', 'important');
    node.setAttribute('aria-hidden', 'true');
  };

  const blockNode = (node) => {
    const tagName = (node.tagName || '').toUpperCase();
    if (tagName === 'SCRIPT' || tagName === 'IFRAME' || tagName === 'LINK') {
      node.remove();
      return;
    }
    hideNode(node);
  };

  const nodeSource = (node) => {
    if (!node || !node.getAttribute) {
      return '';
    }
    return node.getAttribute('src') ||
      node.getAttribute('href') ||
      node.getAttribute('data-src') ||
      node.getAttribute('data-href') ||
      '';
  };

  const matchesCosmetic = (node) => {
    if (!node || !node.matches) {
      return false;
    }
    for (const selector of cosmeticSelectors) {
      try {
        if (node.matches(selector)) {
          return true;
        }
      } catch (_) {}
    }
    return false;
  };

  const hasThirdPartyAdChild = (node) => {
    if (!node || !node.querySelectorAll) {
      return false;
    }
    for (const child of node.querySelectorAll('iframe, img, script, a')) {
      if (isThirdPartyOnKnownSite(nodeSource(child)) || shouldBlock(nodeSource(child))) {
        return true;
      }
    }
    return false;
  };

  const hasAdLikeText = (node) => {
    const text = String(node && node.innerText || '').toLowerCase();
    return text.includes('advertisement') ||
      text.includes('sponsored') ||
      text.includes('blonde beauty') ||
      text.includes('the girl knows what she wants');
  };

  const isLikelyAdOverlay = (node) => {
    if (!node || !node.style || !node.getBoundingClientRect) {
      return false;
    }
    const style = window.getComputedStyle(node);
    const position = style.position;
    if (position !== 'fixed' && position !== 'sticky' && position !== 'absolute') {
      return false;
    }
    const rect = node.getBoundingClientRect();
    if (rect.width < 80 || rect.height < 40) {
      return false;
    }
    const zIndex = Number.parseInt(style.zIndex || '0', 10);
    const largeOverlay = rect.width >= window.innerWidth * 0.35 ||
      rect.height >= window.innerHeight * 0.25 ||
      (rect.width * rect.height) >= (window.innerWidth * window.innerHeight * 0.12);
    if (zIndex < 10 && !largeOverlay) {
      return false;
    }
    if (node.querySelector('input, textarea, select')) {
      return false;
    }
    return hasThirdPartyAdChild(node) || hasAdLikeText(node) || largeOverlay && style.backgroundColor !== 'rgba(0, 0, 0, 0)';
  };

  const shouldBlockNode = (node) => {
    if (!node || node.nodeType !== 1) {
      return false;
    }
    const tagName = (node.tagName || '').toUpperCase();
    if (tagName === 'IFRAME' && node.hasAttribute('srcdoc')) {
      return true;
    }
    const source = nodeSource(node);
    if (matchesCosmetic(node) || shouldBlock(source)) {
      return true;
    }
    if ((tagName === 'IFRAME' || tagName === 'SCRIPT' || tagName === 'IMG' || tagName === 'A') &&
        isThirdPartyOnKnownSite(source)) {
      return true;
    }
    return isLikelyAdOverlay(node);
  };

  const sanitizeNodeTree = (node) => {
    if (!node || node.nodeType !== 1) {
      return false;
    }
    if (shouldBlockNode(node)) {
      blockNode(node);
      return true;
    }
    if (!node.querySelectorAll) {
      return false;
    }
    for (const child of node.querySelectorAll('iframe, img, script, link, a, div, section, aside, dialog')) {
      if (shouldBlockNode(child)) {
        blockNode(child);
      }
    }
    return false;
  };

  const removeAds = () => {
    for (const selector of cosmeticSelectors) {
      for (const node of document.querySelectorAll(selector)) {
        hideNode(node);
      }
    }
    for (const node of document.querySelectorAll('iframe, img, script, link, a, div, section, aside, dialog')) {
      if (shouldBlockNode(node)) {
        blockNode(node);
      }
    }
  };

  const style = document.createElement('style');
  style.id = 'pdf-viewer-adblock-style';
  style.textContent = `${cosmeticSelectors.join(',')} { display: none !important; visibility: hidden !important; }`;
  (document.head || document.documentElement).appendChild(style);

  const originalSetAttribute = Element.prototype.setAttribute;
  Element.prototype.setAttribute = function(name, value) {
    const attrName = String(name || '').toLowerCase();
    if ((attrName === 'src' || attrName === 'href' || attrName === 'data-src' || attrName === 'data-href') &&
        shouldBlock(value)) {
      blockNode(this);
      return;
    }
    if (attrName === 'srcdoc' && (this.tagName || '').toUpperCase() === 'IFRAME') {
      blockNode(this);
      return;
    }
    return originalSetAttribute.call(this, name, value);
  };

  const originalAppendChild = Node.prototype.appendChild;
  Node.prototype.appendChild = function(node) {
    if (sanitizeNodeTree(node)) {
      return node;
    }
    return originalAppendChild.call(this, node);
  };

  const originalInsertBefore = Node.prototype.insertBefore;
  Node.prototype.insertBefore = function(node, child) {
    if (sanitizeNodeTree(node)) {
      return node;
    }
    return originalInsertBefore.call(this, node, child);
  };

  const originalReplaceChild = Node.prototype.replaceChild;
  Node.prototype.replaceChild = function(node, child) {
    if (sanitizeNodeTree(node)) {
      return child;
    }
    return originalReplaceChild.call(this, node, child);
  };

  const originalDocumentWrite = document.write;
  document.write = function(...chunks) {
    if (chunks.some((chunk) => shouldBlock(chunk))) {
      return;
    }
    return originalDocumentWrite.apply(document, chunks);
  };
  document.writeln = function(...chunks) {
    if (chunks.some((chunk) => shouldBlock(chunk))) {
      return;
    }
    return originalDocumentWrite.apply(document, [`${chunks.join('')}\n`]);
  };

  const originalFetch = window.fetch;
  if (typeof originalFetch === 'function') {
    window.fetch = function(input, init) {
      const candidate = typeof input === 'string'
        ? input
        : input && typeof input === 'object' && 'url' in input
          ? input.url
          : String(input ?? '');
      if (shouldBlock(candidate)) {
        return Promise.resolve(new Response('', { status: 204, statusText: 'Blocked' }));
      }
      return originalFetch.apply(this, [input, init]);
    };
  }

  const originalOpen = XMLHttpRequest.prototype.open;
  const originalSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function(method, url, ...rest) {
    this.__pdfViewerBlocked = shouldBlock(url);
    if (this.__pdfViewerBlocked) {
      return;
    }
    return originalOpen.call(this, method, url, ...rest);
  };
  XMLHttpRequest.prototype.send = function(...args) {
    if (this.__pdfViewerBlocked) {
      try {
        this.abort();
      } catch (_) {}
      return;
    }
    return originalSend.apply(this, args);
  };

  const originalWindowOpen = window.open;
  window.open = function(url, ...rest) {
    if (!url || shouldBlock(url)) {
      return null;
    }
    return typeof originalWindowOpen === 'function'
      ? originalWindowOpen.call(window, url, ...rest)
      : null;
  };

  document.addEventListener('click', (event) => {
    const target = event.target;
    const anchor = target && target.closest ? target.closest('a[href]') : null;
    if (anchor && shouldBlock(anchor.href)) {
      event.preventDefault();
      event.stopPropagation();
      return;
    }
    if (anchor && anchor.target && anchor.target !== '_self') {
      anchor.target = '_self';
    }
  }, true);

  const observer = new MutationObserver(() => {
    removeAds();
  });
  observer.observe(document.documentElement || document, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ['src', 'href', 'class', 'id', 'style'],
  });

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', removeAds, { once: true });
  }
  window.addEventListener('load', removeAds, { once: true });
  let cleanupCount = 0;
  const cleanupTimer = window.setInterval(() => {
    removeAds();
    cleanupCount += 1;
    if (cleanupCount >= 60) {
      window.clearInterval(cleanupTimer);
    }
  }, 1000);
  removeAds();
})();
''';

  final List<_BrowserTabState> _tabs = <_BrowserTabState>[];
  int _activeTabIndex = 0;
  int _nextTabId = 1;
  bool _adBlockEnabled = true;

  bool get _usesWindowsWebView => Platform.isWindows;
  _BrowserTabState get _activeTab => _tabs[_activeTabIndex];
  TextEditingController get _addressController => _activeTab.addressController;
  String get _currentUrl => _activeTab.currentUrl;
  String get _pageTitle => _activeTab.pageTitle;
  bool get _loading => _activeTab.loading;
  int get _progress => _activeTab.progress;
  bool get _canGoBack => _activeTab.canGoBack;
  bool get _canGoForward => _activeTab.canGoForward;
  bool get _canUseCurrentUrl => _isHttpUrl(_currentUrl);

  @override
  void initState() {
    super.initState();
    final requestedInitialUrl = _normalizeInputToUrl(widget.initialUrl);
    final initialUrl = requestedInitialUrl ?? _quickLinks[0];
    if (!_restoreBrowserSession(
      initialUrl,
      addInitialUrl: requestedInitialUrl != null,
    )) {
      _createTab(initialUrl);
    }
  }

  bool _restoreBrowserSession(
    String initialUrl, {
    required bool addInitialUrl,
  }) {
    final snapshot = UrlImportBrowserPage._lastSessionSnapshot;
    if (snapshot == null || snapshot.tabs.isEmpty) {
      return false;
    }

    _adBlockEnabled = snapshot.adBlockEnabled;
    for (final tabSnapshot in snapshot.tabs) {
      _createTab(
        tabSnapshot.currentUrl,
        initialTitle: tabSnapshot.pageTitle,
        initialHistory: tabSnapshot.history,
        initialHistoryIndex: tabSnapshot.historyIndex,
      );
    }
    _activeTabIndex = snapshot.activeTabIndex
        .clamp(0, _tabs.length - 1)
        .toInt();

    if (addInitialUrl && !_tabs.any((tab) => tab.currentUrl == initialUrl)) {
      final tab = _createTab(initialUrl);
      _activeTabIndex = _tabs.indexOf(tab);
    }
    return true;
  }

  _BrowserTabState _createTab(
    String initialUrl, {
    String? initialTitle,
    List<String>? initialHistory,
    int? initialHistoryIndex,
  }) {
    final tab = _BrowserTabState(
      id: _nextTabId++,
      initialUrl: initialUrl,
      defaultTitle: _defaultTitle,
      initialTitle: initialTitle,
      initialHistory: initialHistory,
      initialHistoryIndex: initialHistoryIndex,
    );
    tab.addressFocusNode.addListener(() {
      if (!tab.addressFocusNode.hasFocus) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && tab.addressFocusNode.hasFocus) {
          _selectAddressText(tab);
        }
      });
    });
    _syncTabNavigationState(tab);
    _tabs.add(tab);

    if (_usesWindowsWebView) {
      unawaited(_initializeWindowsWebview(tab, initialUrl));
    } else {
      _initializeMobileWebview(tab, initialUrl);
    }
    return tab;
  }

  void _initializeMobileWebview(_BrowserTabState tab, String initialUrl) {
    final controller = mobile_webview.WebViewController()
      ..setJavaScriptMode(mobile_webview.JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'PdfViewerBrowser',
        onMessageReceived: (message) =>
            _handleBrowserMessage(message.message, tab: tab),
      )
      ..setNavigationDelegate(
        mobile_webview.NavigationDelegate(
          onNavigationRequest: (request) {
            if (_adBlockEnabled && _shouldBlockUrl(request.url)) {
              _showSnackBar('広告またはトラッカーへの移動をブロックしました');
              return mobile_webview.NavigationDecision.prevent;
            }
            _setCurrentUrl(request.url, tab: tab);
            return mobile_webview.NavigationDecision.navigate;
          },
          onPageStarted: (url) {
            _setCurrentUrl(url, tab: tab);
            _scheduleMobileBrowserBridge(tab);
            _scheduleMobileAdBlock(tab);
            if (!mounted) {
              return;
            }
            setState(() {
              tab.loading = true;
              tab.progress = 0;
            });
          },
          onPageFinished: (url) async {
            _setCurrentUrl(url, tab: tab);
            await _applyMobileBrowserBridgeIfNeeded(tab);
            await _applyMobileAdBlockIfNeeded(tab);
            await _refreshMobileNavigationState(tab);
            if (!mounted) {
              return;
            }
            setState(() {
              tab.loading = false;
              tab.progress = 100;
            });
          },
          onProgress: (progress) {
            if (!mounted) {
              return;
            }
            setState(() {
              tab.progress = progress;
            });
          },
          onUrlChange: (change) {
            final url = change.url;
            if (url == null) {
              return;
            }
            if (!mounted) {
              _setCurrentUrl(url, tab: tab);
              return;
            }
            setState(() {
              _setCurrentUrl(url, tab: tab);
            });
          },
          onWebResourceError: (error) {
            if (!mounted) {
              return;
            }
            setState(() {
              tab.loading = false;
            });
            _showSnackBar('ページを開けませんでした: ${error.description}', error: true);
          },
        ),
      )
      ..loadRequest(Uri.parse(initialUrl));
    tab.mobileController = controller;
    _scheduleMobileBrowserBridge(tab);
    _scheduleMobileAdBlock(tab);
  }

  Future<void> _initializeWindowsWebview(
    _BrowserTabState tab,
    String initialUrl,
  ) async {
    final String? version;
    try {
      version = await windows_webview.WebviewController.getWebViewVersion();
    } on MissingPluginException {
      if (!mounted) {
        return;
      }
      setState(() {
        tab.loading = false;
        tab.windowsUnavailableReason =
            'Windows 用の内蔵ブラウザプラグインがまだ読み込まれていません。'
            '\nプラグイン追加後はホットリロードではなく、アプリを完全終了して再起動してください。';
      });
      return;
    } on PlatformException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        tab.loading = false;
        final message = error.message?.trim();
        tab.windowsUnavailableReason = message == null || message.isEmpty
            ? 'Windows 内蔵ブラウザの確認に失敗しました: ${error.code}'
            : 'Windows 内蔵ブラウザの確認に失敗しました: $message';
      });
      return;
    }

    if (!mounted) {
      return;
    }
    if (version == null) {
      setState(() {
        tab.loading = false;
        tab.windowsUnavailableReason =
            'Windows では Microsoft Edge WebView2 Runtime が必要です。'
            '\nWebView2 をインストールしてからもう一度お試しください。';
      });
      return;
    }

    final controller = windows_webview.WebviewController();
    tab.windowsController = controller;

    try {
      await controller.initialize();
      await controller.setBackgroundColor(Colors.transparent);
      await controller.setPopupWindowPolicy(
        windows_webview.WebviewPopupWindowPolicy.sameWindow,
      );
      await _syncWindowsBrowserBridgeScript(tab, force: true);
      await _syncWindowsAdBlockScript(tab, force: true);

      tab.windowsSubscriptions.add(
        controller.webMessage.listen((message) {
          _handleBrowserMessage(message, tab: tab);
        }),
      );
      tab.windowsSubscriptions.add(
        controller.url.listen((url) {
          if (!mounted) {
            _setCurrentUrl(url, tab: tab);
            return;
          }
          setState(() {
            _setCurrentUrl(url, tab: tab);
          });
        }),
      );
      tab.windowsSubscriptions.add(
        controller.title.listen((title) {
          if (!mounted) {
            return;
          }
          setState(() {
            tab.pageTitle = title.trim().isEmpty ? _defaultTitle : title.trim();
          });
        }),
      );
      tab.windowsSubscriptions.add(
        controller.loadingState.listen((state) {
          if (!mounted) {
            return;
          }
          setState(() {
            tab.loading = state == windows_webview.LoadingState.loading;
            if (tab.loading) {
              tab.progress = 0;
            } else {
              tab.progress = 100;
              unawaited(_syncWindowsBrowserBridgeScript(tab));
              unawaited(_syncWindowsAdBlockScript(tab));
            }
          });
        }),
      );
      tab.windowsSubscriptions.add(
        controller.historyChanged.listen((history) {
          if (!mounted) {
            return;
          }
          setState(() {
            _syncTabNavigationState(
              tab,
              nativeCanGoBack: history.canGoBack,
              nativeCanGoForward: history.canGoForward,
            );
          });
        }),
      );
      tab.windowsSubscriptions.add(
        controller.onLoadError.listen((status) {
          if (!mounted) {
            return;
          }
          setState(() {
            tab.loading = false;
          });
          _showSnackBar('ページを開けませんでした: $status', error: true);
        }),
      );

      await controller.loadUrl(initialUrl);
      if (!mounted) {
        return;
      }
      setState(() {});
    } on MissingPluginException {
      if (!mounted) {
        return;
      }
      setState(() {
        tab.loading = false;
        tab.windowsUnavailableReason =
            'Windows 用の内蔵ブラウザプラグインがまだ読み込まれていません。'
            '\nアプリを完全終了して再起動すると解消することがあります。';
      });
    } on PlatformException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        tab.loading = false;
        final message = error.message?.trim();
        tab.windowsUnavailableReason = message == null || message.isEmpty
            ? '内蔵ブラウザの初期化に失敗しました: ${error.code}'
            : '内蔵ブラウザの初期化に失敗しました: $message';
      });
    }
  }

  @override
  void dispose() {
    _saveBrowserSession();
    for (final tab in _tabs) {
      tab.dispose();
    }
    super.dispose();
  }

  void _saveBrowserSession() {
    final tabs = _tabs
        .where((tab) => _isHttpUrl(tab.currentUrl))
        .map(
          (tab) => _BrowserTabSnapshot(
            currentUrl: tab.currentUrl,
            pageTitle: tab.pageTitle,
            history: tab.browserHistory,
            historyIndex: tab.browserHistoryIndex,
          ),
        )
        .toList(growable: false);
    if (tabs.isEmpty) {
      return;
    }
    UrlImportBrowserPage._lastSessionSnapshot = _BrowserSessionSnapshot(
      tabs: tabs,
      activeTabIndex: _activeTabIndex.clamp(0, tabs.length - 1).toInt(),
      adBlockEnabled: _adBlockEnabled,
    );
  }

  bool _shouldBlockUrl(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    final uri = Uri.tryParse(trimmed);
    final host = uri?.host.trim().toLowerCase();
    if (host != null && host.isNotEmpty) {
      for (final suffix in _blockedHostSuffixes) {
        if (host == suffix || host.endsWith('.$suffix')) {
          return true;
        }
      }
    }
    final lowered = trimmed.toLowerCase();
    return _blockedHostSuffixes.any(lowered.contains) ||
        _blockedUrlFragments.any(lowered.contains);
  }

  void _scheduleMobileAdBlock(_BrowserTabState tab) {
    if (_adBlockEnabled) {
      unawaited(_runScheduledMobileAdBlock(tab));
    }
  }

  Future<void> _runScheduledMobileAdBlock(_BrowserTabState tab) async {
    const delays = <Duration>[
      Duration(milliseconds: 150),
      Duration(milliseconds: 500),
      Duration(milliseconds: 1100),
    ];
    for (final delay in delays) {
      await Future<void>.delayed(delay);
      if (!mounted || !_adBlockEnabled || tab.mobileController == null) {
        return;
      }
      await _applyMobileAdBlockIfNeeded(tab);
    }
  }

  Future<void> _applyMobileAdBlockIfNeeded(_BrowserTabState tab) async {
    if (!_adBlockEnabled) {
      return;
    }
    final controller = tab.mobileController;
    if (controller == null) {
      return;
    }
    try {
      await controller.runJavaScript(_adBlockScript);
    } on PlatformException {
      // Ignore adblock injection failures and keep browsing usable.
    }
  }

  Future<void> _syncWindowsBrowserBridgeScript(
    _BrowserTabState tab, {
    bool force = false,
  }) async {
    final controller = tab.windowsController;
    if (controller == null || !controller.value.isInitialized) {
      return;
    }
    if (tab.windowsBrowserBridgeScriptId == null || force) {
      if (tab.windowsBrowserBridgeScriptId != null) {
        try {
          await controller.removeScriptToExecuteOnDocumentCreated(
            tab.windowsBrowserBridgeScriptId!,
          );
        } on PlatformException {
          // Ignore cleanup failure and overwrite with a fresh registration.
        }
      }
      tab.windowsBrowserBridgeScriptId = await controller
          .addScriptToExecuteOnDocumentCreated(_browserBridgeScript);
    }
    try {
      await controller.executeScript(_browserBridgeScript);
    } on PlatformException {
      // Ignore injection failure for the current page.
    }
  }

  Future<void> _syncWindowsAdBlockScript(
    _BrowserTabState tab, {
    bool force = false,
  }) async {
    final controller = tab.windowsController;
    if (controller == null || !controller.value.isInitialized) {
      return;
    }
    if (_adBlockEnabled) {
      if (tab.windowsAdBlockScriptId == null || force) {
        if (tab.windowsAdBlockScriptId != null) {
          try {
            await controller.removeScriptToExecuteOnDocumentCreated(
              tab.windowsAdBlockScriptId!,
            );
          } on PlatformException {
            // Ignore cleanup failure and overwrite with a fresh registration.
          }
        }
        tab.windowsAdBlockScriptId = await controller
            .addScriptToExecuteOnDocumentCreated(_adBlockScript);
      }
      try {
        await controller.executeScript(_adBlockScript);
      } on PlatformException {
        // Ignore injection failure for the current page.
      }
      return;
    }

    final scriptId = tab.windowsAdBlockScriptId;
    tab.windowsAdBlockScriptId = null;
    if (scriptId == null) {
      return;
    }
    try {
      await controller.removeScriptToExecuteOnDocumentCreated(scriptId);
    } on PlatformException {
      // Ignore removal failure. Reloading still gives the user a way out.
    }
  }

  Future<void> _toggleAdBlock() async {
    setState(() {
      _adBlockEnabled = !_adBlockEnabled;
    });

    if (_usesWindowsWebView) {
      for (final tab in _tabs) {
        await _syncWindowsAdBlockScript(tab, force: true);
      }
    }
    await _reload();
    _showSnackBar(_adBlockEnabled ? '簡易広告ブロックを有効にしました' : '簡易広告ブロックを無効にしました');
  }

  void _showSnackBar(String message, {bool error = false}) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(
      error ? errorSnackBar(message) : SnackBar(content: Text(message)),
    );
  }

  void _handleBrowserMessage(dynamic rawMessage, {_BrowserTabState? tab}) {
    Object? decoded = rawMessage;
    if (rawMessage is String) {
      try {
        decoded = jsonDecode(rawMessage);
      } on FormatException {
        return;
      }
    }
    if (decoded is! Map) {
      return;
    }
    final type = decoded['type']?.toString();
    final url = decoded['url']?.toString().trim();
    if (type != 'openInNewTab' || url == null || !_isHttpUrl(url)) {
      return;
    }
    if (_adBlockEnabled && _shouldBlockUrl(url)) {
      return;
    }
    _openNewTab(url);
  }

  void _scheduleMobileBrowserBridge(_BrowserTabState tab) {
    unawaited(_runScheduledMobileBrowserBridge(tab));
  }

  Future<void> _runScheduledMobileBrowserBridge(_BrowserTabState tab) async {
    const delays = <Duration>[
      Duration(milliseconds: 150),
      Duration(milliseconds: 500),
      Duration(milliseconds: 1100),
    ];
    for (final delay in delays) {
      await Future<void>.delayed(delay);
      if (!mounted || tab.mobileController == null) {
        return;
      }
      await _applyMobileBrowserBridgeIfNeeded(tab);
    }
  }

  Future<void> _applyMobileBrowserBridgeIfNeeded(_BrowserTabState tab) async {
    final controller = tab.mobileController;
    if (controller == null) {
      return;
    }
    try {
      await controller.runJavaScript(_browserBridgeScript);
    } on PlatformException {
      // Ignore bridge injection failures; normal browsing still works.
    }
  }

  void _setCurrentUrl(String url, {_BrowserTabState? tab}) {
    if (!_isHttpUrl(url)) {
      return;
    }
    final target = tab ?? _activeTab;
    final trimmedUrl = url.trim();
    target.currentUrl = trimmedUrl;
    _recordBrowserHistory(target, trimmedUrl);
    if (target.addressController.text.trim() != trimmedUrl) {
      target.addressController.value = TextEditingValue(
        text: trimmedUrl,
        selection: target.addressFocusNode.hasFocus
            ? TextSelection(baseOffset: 0, extentOffset: trimmedUrl.length)
            : TextSelection.collapsed(offset: trimmedUrl.length),
      );
    }
  }

  void _recordBrowserHistory(_BrowserTabState tab, String url) {
    final pendingUrl = tab.pendingHistoryNavigationUrl;
    if (pendingUrl != null) {
      tab.pendingHistoryNavigationUrl = null;
      if (pendingUrl == url) {
        _syncTabNavigationState(tab);
        return;
      }
    }

    if (tab.browserHistory.isNotEmpty &&
        tab.browserHistoryIndex >= 0 &&
        tab.browserHistoryIndex < tab.browserHistory.length &&
        tab.browserHistory[tab.browserHistoryIndex] == url) {
      _syncTabNavigationState(tab);
      return;
    }

    if (tab.browserHistoryIndex < tab.browserHistory.length - 1) {
      tab.browserHistory.removeRange(
        tab.browserHistoryIndex + 1,
        tab.browserHistory.length,
      );
    }
    tab.browserHistory.add(url);
    const maxHistoryLength = 80;
    while (tab.browserHistory.length > maxHistoryLength) {
      tab.browserHistory.removeAt(0);
    }
    tab.browserHistoryIndex = tab.browserHistory.length - 1;
    _syncTabNavigationState(tab);
  }

  void _syncTabNavigationState(
    _BrowserTabState tab, {
    bool? nativeCanGoBack,
    bool? nativeCanGoForward,
  }) {
    if (nativeCanGoBack != null) {
      tab.nativeCanGoBack = nativeCanGoBack;
    }
    if (nativeCanGoForward != null) {
      tab.nativeCanGoForward = nativeCanGoForward;
    }
    tab.canGoBack = tab.nativeCanGoBack || tab.browserHistoryIndex > 0;
    tab.canGoForward =
        tab.nativeCanGoForward ||
        tab.browserHistoryIndex < tab.browserHistory.length - 1;
  }

  void _selectAddressText(_BrowserTabState tab) {
    final text = tab.addressController.text;
    tab.addressController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: text.length,
    );
  }

  void _selectActiveAddressText() {
    _selectAddressText(_activeTab);
  }

  bool _isHttpUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) {
      return false;
    }
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') &&
        uri.host.trim().isNotEmpty;
  }

  String? _normalizeInputToUrl(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return null;
    }
    final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    return _isHttpUrl(withScheme) ? withScheme : null;
  }

  Future<void> _loadAddress(String raw) async {
    final normalized = _normalizeInputToUrl(raw);
    if (normalized == null) {
      _showSnackBar('http または https の URL を入力してください');
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    final tab = _activeTab;
    setState(() {
      _setCurrentUrl(normalized, tab: tab);
      tab.loading = true;
      tab.progress = 0;
    });

    if (_usesWindowsWebView) {
      final controller = tab.windowsController;
      if (controller == null || !controller.value.isInitialized) {
        _showSnackBar('内蔵ブラウザを初期化中です');
        return;
      }
      await controller.loadUrl(normalized);
      return;
    }

    final controller = tab.mobileController;
    if (controller == null) {
      _showSnackBar('内蔵ブラウザを初期化中です');
      return;
    }
    await controller.loadRequest(Uri.parse(normalized));
  }

  Future<void> _refreshMobileNavigationState(_BrowserTabState tab) async {
    final controller = tab.mobileController;
    if (controller == null) {
      return;
    }
    final title = await controller.getTitle();
    final currentUrl = await controller.currentUrl();
    final canGoBack = await controller.canGoBack();
    final canGoForward = await controller.canGoForward();
    if (!mounted) {
      return;
    }
    setState(() {
      tab.pageTitle = title?.trim().isNotEmpty == true
          ? title!.trim()
          : _defaultTitle;
      if (currentUrl != null && currentUrl.trim().isNotEmpty) {
        _setCurrentUrl(currentUrl, tab: tab);
      }
      _syncTabNavigationState(
        tab,
        nativeCanGoBack: canGoBack,
        nativeCanGoForward: canGoForward,
      );
    });
  }

  String? _prepareSavedHistoryNavigation(_BrowserTabState tab, int nextIndex) {
    if (nextIndex < 0 || nextIndex >= tab.browserHistory.length) {
      return null;
    }
    final url = tab.browserHistory[nextIndex];
    tab.browserHistoryIndex = nextIndex;
    tab.pendingHistoryNavigationUrl = url;
    _syncTabNavigationState(tab);
    return url;
  }

  Future<void> _loadSavedHistoryEntry(
    _BrowserTabState tab,
    int nextIndex,
  ) async {
    final url = _prepareSavedHistoryNavigation(tab, nextIndex);
    if (url == null) {
      return;
    }
    setState(() {
      _setCurrentUrl(url, tab: tab);
      tab.loading = true;
      tab.progress = 0;
    });

    if (_usesWindowsWebView) {
      final controller = tab.windowsController;
      if (controller == null || !controller.value.isInitialized) {
        return;
      }
      await controller.loadUrl(url);
      return;
    }

    final controller = tab.mobileController;
    if (controller == null) {
      return;
    }
    await controller.loadRequest(Uri.parse(url));
    await _refreshMobileNavigationState(tab);
  }

  Future<void> _goBack() async {
    if (!_canGoBack) {
      return;
    }
    final tab = _activeTab;
    if (_usesWindowsWebView) {
      final controller = tab.windowsController;
      if (controller == null || !controller.value.isInitialized) {
        return;
      }
      if (!tab.nativeCanGoBack && tab.browserHistoryIndex > 0) {
        await _loadSavedHistoryEntry(tab, tab.browserHistoryIndex - 1);
        return;
      }
      if (tab.browserHistoryIndex > 0) {
        _prepareSavedHistoryNavigation(tab, tab.browserHistoryIndex - 1);
      }
      await controller.goBack();
      return;
    }
    final controller = tab.mobileController;
    if (controller == null) {
      return;
    }
    if (!tab.nativeCanGoBack && tab.browserHistoryIndex > 0) {
      await _loadSavedHistoryEntry(tab, tab.browserHistoryIndex - 1);
      return;
    }
    if (tab.browserHistoryIndex > 0) {
      _prepareSavedHistoryNavigation(tab, tab.browserHistoryIndex - 1);
    }
    await controller.goBack();
    await _refreshMobileNavigationState(tab);
  }

  Future<void> _goForward() async {
    if (!_canGoForward) {
      return;
    }
    final tab = _activeTab;
    if (_usesWindowsWebView) {
      final controller = tab.windowsController;
      if (controller == null || !controller.value.isInitialized) {
        return;
      }
      if (!tab.nativeCanGoForward &&
          tab.browserHistoryIndex < tab.browserHistory.length - 1) {
        await _loadSavedHistoryEntry(tab, tab.browserHistoryIndex + 1);
        return;
      }
      if (tab.browserHistoryIndex < tab.browserHistory.length - 1) {
        _prepareSavedHistoryNavigation(tab, tab.browserHistoryIndex + 1);
      }
      await controller.goForward();
      return;
    }
    final controller = tab.mobileController;
    if (controller == null) {
      return;
    }
    if (!tab.nativeCanGoForward &&
        tab.browserHistoryIndex < tab.browserHistory.length - 1) {
      await _loadSavedHistoryEntry(tab, tab.browserHistoryIndex + 1);
      return;
    }
    if (tab.browserHistoryIndex < tab.browserHistory.length - 1) {
      _prepareSavedHistoryNavigation(tab, tab.browserHistoryIndex + 1);
    }
    await controller.goForward();
    await _refreshMobileNavigationState(tab);
  }

  Future<void> _reload() async {
    final tab = _activeTab;
    if (_usesWindowsWebView) {
      final controller = tab.windowsController;
      if (controller == null || !controller.value.isInitialized) {
        return;
      }
      setState(() {
        tab.loading = true;
        tab.progress = 0;
      });
      await controller.reload();
      return;
    }
    final controller = tab.mobileController;
    if (controller == null) {
      return;
    }
    setState(() {
      tab.loading = true;
      tab.progress = 0;
    });
    await controller.reload();
    await _refreshMobileNavigationState(tab);
  }

  void _openNewTab([String? initialUrl]) {
    final tab = _createTab(_normalizeInputToUrl(initialUrl) ?? _quickLinks[0]);
    setState(() {
      _activeTabIndex = _tabs.indexOf(tab);
    });
  }

  void _selectTab(int index) {
    if (index == _activeTabIndex || index < 0 || index >= _tabs.length) {
      return;
    }
    setState(() {
      _activeTabIndex = index;
    });
  }

  void _closeTab(int index) {
    if (_tabs.length <= 1 || index < 0 || index >= _tabs.length) {
      return;
    }
    final removed = _tabs[index];
    setState(() {
      _tabs.removeAt(index);
      if (_activeTabIndex >= _tabs.length) {
        _activeTabIndex = _tabs.length - 1;
      } else if (index < _activeTabIndex) {
        _activeTabIndex -= 1;
      }
    });
    removed.dispose();
  }

  void _useCurrentUrl() {
    _saveBrowserSession();
    Navigator.of(context).pop(_currentUrl);
  }

  String _tabLabel(_BrowserTabState tab) {
    final title = tab.pageTitle.trim();
    if (title.isNotEmpty && title != _defaultTitle) {
      return title;
    }
    final host = Uri.tryParse(tab.currentUrl)?.host.trim();
    if (host != null && host.isNotEmpty) {
      return host;
    }
    return '新しいタブ';
  }

  Widget _buildTabStrip() {
    return SizedBox(
      height: context.chipRowHeight,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: Space.x16),
              scrollDirection: Axis.horizontal,
              itemBuilder: (context, index) {
                final tab = _tabs[index];
                final selected = index == _activeTabIndex;
                return InputChip(
                  selected: selected,
                  showCheckmark: false,
                  avatar: Icon(
                    selected ? Icons.radio_button_checked : Icons.public,
                    size: IconSize.x20,
                  ),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: Text(
                      _tabLabel(tab),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  onPressed: () => _selectTab(index),
                  onDeleted: _tabs.length > 1 ? () => _closeTab(index) : null,
                  deleteIcon: const Icon(Icons.close, size: IconSize.x20),
                );
              },
              separatorBuilder: (_, _) => const SizedBox(width: Space.x8),
              itemCount: _tabs.length,
            ),
          ),
          IconButton(
            onPressed: _openNewTab,
            icon: const Icon(Icons.add),
            tooltip: '新しいタブ',
          ),
          const SizedBox(width: Space.x8),
        ],
      ),
    );
  }

  Widget _buildBrowserSurface() {
    final tab = _activeTab;
    if (_usesWindowsWebView) {
      if (tab.windowsUnavailableReason != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(Space.x24),
            child: Text(
              tab.windowsUnavailableReason!,
              textAlign: TextAlign.center,
            ),
          ),
        );
      }

      final controller = tab.windowsController;
      if (controller == null || !controller.value.isInitialized) {
        return const Center(child: CircularProgressIndicator());
      }

      return KeyedSubtree(
        key: ValueKey<int>(tab.id),
        child: Stack(
          children: [
            windows_webview.Webview(controller),
            if (_loading)
              Align(
                alignment: Alignment.topCenter,
                child: LinearProgressIndicator(
                  value: _progress <= 0 || _progress >= 100
                      ? null
                      : _progress / 100,
                  minHeight: 3,
                ),
              ),
          ],
        ),
      );
    }

    final controller = tab.mobileController;
    if (controller == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return KeyedSubtree(
      key: ValueKey<int>(tab.id),
      child: Stack(
        children: [
          mobile_webview.WebViewWidget(controller: controller),
          if (_loading)
            Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(
                value: _progress <= 0 || _progress >= 100
                    ? null
                    : _progress / 100,
                minHeight: 3,
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!UrlImportBrowserPage.isSupported) {
      return Scaffold(
        appBar: AppBar(title: const Text(_defaultTitle)),
        body: const SafeArea(
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(Space.x24),
              child: Text('この端末では内蔵ブラウザを利用できません。'),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_pageTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            onPressed: _toggleAdBlock,
            icon: Icon(
              _adBlockEnabled
                  ? Icons.shield_outlined
                  : Icons.shield_moon_outlined,
            ),
            tooltip: _adBlockEnabled ? '広告ブロック: ON' : '広告ブロック: OFF',
          ),
          IconButton(
            onPressed: _canUseCurrentUrl ? _useCurrentUrl : null,
            icon: const Icon(Icons.check_circle_outline),
            tooltip: 'このページを使う',
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _buildTabStrip(),
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.x16, Space.x12, Space.x16, Space.x8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: LabeledField(label: 'URL', child: TextField(
                      controller: _addressController,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.go,
                      focusNode: _activeTab.addressFocusNode,
                      onTap: _selectActiveAddressText,
                      onSubmitted: _loadAddress,
                      decoration: const InputDecoration(
                        label: FieldLabel('URL'),
                        hintText: 'https://kemono.su',
                        prefixIcon: Icon(Icons.language),
                      ),
                    )),
                  ),
                  const SizedBox(width: Space.x12),
                  OutlinedButton.icon(
                    onPressed: () => _loadAddress(_addressController.text),
                    icon: const Icon(Icons.arrow_forward),
                    label: const Text('開く'),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: context.chipRowHeight,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: Space.x16),
                scrollDirection: Axis.horizontal,
                itemBuilder: (context, index) {
                  final url = _quickLinks[index];
                  final host = Uri.parse(url).host;
                  return ActionChip(
                    avatar: const Icon(
                      Icons.open_in_browser_outlined,
                      size: IconSize.x20,
                    ),
                    label: Text(host),
                    onPressed: () => _loadAddress(url),
                  );
                },
                separatorBuilder: (_, _) => const SizedBox(width: Space.x8),
                itemCount: _quickLinks.length,
              ),
            ),
            const SizedBox(height: Space.x8),
            Expanded(child: _buildBrowserSurface()),
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: Theme.of(
                      context,
                    ).colorScheme.outlineVariant,
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(Space.x16, Space.x12, Space.x16, Space.x12),
                child: Column(
                  children: [
                    Row(
                      children: [
                        IconButton(
                          onPressed: _canGoBack ? _goBack : null,
                          icon: const Icon(Icons.arrow_back),
                          tooltip: '戻る',
                        ),
                        IconButton(
                          onPressed: _canGoForward ? _goForward : null,
                          icon: const Icon(Icons.arrow_forward),
                          tooltip: '進む',
                        ),
                        IconButton(
                          onPressed: _reload,
                          icon: const Icon(Icons.refresh),
                          tooltip: '再読み込み',
                        ),
                        const SizedBox(width: Space.x8),
                        Expanded(
                          child: Text(
                            _currentUrl.isEmpty ? 'URL を開いてください' : _currentUrl,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.x12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _canUseCurrentUrl ? _useCurrentUrl : null,
                        icon: const Icon(Icons.download_outlined),
                        label: const Text('このページを取り込みに使う'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BrowserSessionSnapshot {
  final List<_BrowserTabSnapshot> tabs;
  final int activeTabIndex;
  final bool adBlockEnabled;

  const _BrowserSessionSnapshot({
    required this.tabs,
    required this.activeTabIndex,
    required this.adBlockEnabled,
  });
}

class _BrowserTabSnapshot {
  final String currentUrl;
  final String pageTitle;
  final List<String> history;
  final int historyIndex;

  const _BrowserTabSnapshot({
    required this.currentUrl,
    required this.pageTitle,
    required this.history,
    required this.historyIndex,
  });
}

class _BrowserTabState {
  final int id;
  final TextEditingController addressController;
  final FocusNode addressFocusNode = FocusNode();
  final List<StreamSubscription<dynamic>> windowsSubscriptions =
      <StreamSubscription<dynamic>>[];
  final List<String> browserHistory;

  mobile_webview.WebViewController? mobileController;
  windows_webview.WebviewController? windowsController;
  String? windowsBrowserBridgeScriptId;
  String? windowsAdBlockScriptId;

  String currentUrl;
  String pageTitle;
  String? pendingHistoryNavigationUrl;
  String? windowsUnavailableReason;
  int browserHistoryIndex;
  bool nativeCanGoBack = false;
  bool nativeCanGoForward = false;
  bool loading = true;
  int progress = 0;
  bool canGoBack = false;
  bool canGoForward = false;

  _BrowserTabState({
    required this.id,
    required String initialUrl,
    required String defaultTitle,
    String? initialTitle,
    List<String>? initialHistory,
    int? initialHistoryIndex,
  }) : currentUrl = initialUrl,
       pageTitle = initialTitle?.trim().isNotEmpty == true
           ? initialTitle!.trim()
           : defaultTitle,
       browserHistory = _normalizedInitialHistory(initialUrl, initialHistory),
       browserHistoryIndex = _normalizedInitialHistoryIndex(
         initialUrl,
         initialHistory,
         initialHistoryIndex,
       ),
       addressController = TextEditingController(text: initialUrl);

  static List<String> _normalizedInitialHistory(
    String initialUrl,
    List<String>? initialHistory,
  ) {
    final history =
        initialHistory
            ?.map((url) => url.trim())
            .where((url) => url.isNotEmpty)
            .toList(growable: true) ??
        <String>[];
    if (history.isEmpty) {
      history.add(initialUrl);
    }
    if (!history.contains(initialUrl)) {
      history.add(initialUrl);
    }
    return history;
  }

  static int _normalizedInitialHistoryIndex(
    String initialUrl,
    List<String>? initialHistory,
    int? initialHistoryIndex,
  ) {
    final history = _normalizedInitialHistory(initialUrl, initialHistory);
    final requestedIndex = initialHistoryIndex;
    if (requestedIndex != null &&
        requestedIndex >= 0 &&
        requestedIndex < history.length) {
      return requestedIndex;
    }
    final currentIndex = history.lastIndexOf(initialUrl);
    return currentIndex < 0 ? history.length - 1 : currentIndex;
  }

  void dispose() {
    addressFocusNode.dispose();
    addressController.dispose();
    for (final subscription in windowsSubscriptions) {
      unawaited(subscription.cancel());
    }
    final controller = windowsController;
    if (controller != null) {
      unawaited(controller.dispose());
    }
  }
}
