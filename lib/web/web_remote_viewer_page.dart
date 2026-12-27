// ignore_for_file: avoid_web_libraries_in_flutter

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:html' as html;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../app/design_tokens.dart';
import '../models/mediaItem.dart';
import '../models/metadata_settings.dart';
import '../models/reading_progress.dart';
import '../models/tag.dart';
import '../widgets/gallery_tag_picker.dart';
import '../widgets/pressable_card.dart';
import '../widgets/hitomi_search_controls.dart';
import '../scene/generated_gallery_page.dart';
import '../scene/widgets/pdf_range_bookmarks.dart';
import '../repository/mediaRepository.dart';
import '../services/app_settings_service.dart';
import '../services/item_name_service.dart';
import '../services/pdf_range_bookmark_store.dart';
import '../services/reading_progress_service.dart';
import 'web_remote_api_client.dart';
import 'web_remote_reading_progress_repository.dart';
import 'web_reader_keyboard_shortcuts.dart';
import 'web_pdf_page_editor.dart';
import 'web_gamepad_poller.dart';
import 'web_japanese_fonts.dart';
import 'web_performance_policy.dart';
import 'web_deferred_prefetch.dart';
import 'web_top_entries.dart';
import 'web_url_import_sheet.dart';
import 'web_url_import_tracker.dart';
import '../widgets/cover_parts.dart';
import '../widgets/design_parts.dart';
import '../widgets/reader_controls.dart';

final _webPerformance = WebPerformancePolicy.fromUserAgent(
  html.window.navigator.userAgent,
);

enum _WebRemoteSurface { home, browse, hitomiSearch, menu }

enum _WebBrowserDisplayMode {
  covers(label: '大きな表紙', icon: Icons.grid_view_outlined),
  threeUp(label: '3列', icon: Icons.view_module_outlined),
  tile(label: 'リスト', icon: Icons.view_agenda_outlined);

  final String label;
  final IconData icon;

  const _WebBrowserDisplayMode({
    required this.label,
    required this.icon,
  });
}

enum _WebBrowserSortMode {
  newest(label: '新着', icon: Icons.schedule_outlined),
  unread(label: '未読', icon: Icons.mark_email_unread_outlined),
  recentlyViewed(label: '最近閲覧', icon: Icons.history_rounded);

  final String label;
  final IconData icon;

  const _WebBrowserSortMode({required this.label, required this.icon});
}

enum _WebHomeMyListKind {
  recentlyAdded,
  favorites,
  unread,
  bookmarks,
  recentlyViewed,
  rating,
}

enum _WebGamepadAction {
  previousPage,
  nextPage,
  toggleTwoPage,
  openDetail,
  back,
}

enum _WebGamepadNavigationAction {
  left,
  right,
  up,
  down,
  activate,
  back,
  previousFocus,
  nextFocus,
}

class _WebGamepadNavigationShell extends StatefulWidget {
  final Widget child;

  const _WebGamepadNavigationShell({required this.child});

  @override
  State<_WebGamepadNavigationShell> createState() =>
      _WebGamepadNavigationShellState();
}

class _WebGamepadNavigationShellState
    extends State<_WebGamepadNavigationShell> {
  static const Duration _initialRepeatDelay = Duration(milliseconds: 320);
  static const Duration _repeatInterval = Duration(milliseconds: 120);

  final FocusNode _focusNode = FocusNode(debugLabel: 'web-gamepad-shell');
  final Set<_WebGamepadNavigationAction> _pressedActions =
      <_WebGamepadNavigationAction>{};
  final Map<_WebGamepadNavigationAction, DateTime> _nextRepeatAt =
      <_WebGamepadNavigationAction, DateTime>{};
  WebGamepadPoller? _pollTimer;
  bool _connected = false;

  @override
  void initState() {
    super.initState();
    _pollTimer = WebGamepadPoller(
      isActive: () => html.document.visibilityState != 'hidden' &&
          (ModalRoute.of(context)?.isCurrent ?? true),
      poll: () {
        _pollGamepad();
        return _connected;
      },
    );
  }

  @override
  void dispose() {
    _pollTimer?.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _pollGamepad() {
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      _pressedActions.clear();
      _nextRepeatAt.clear();
      return;
    }

    List<html.Gamepad?> gamepads;
    try {
      gamepads = html.window.navigator.getGamepads();
    } catch (_) {
      return;
    }
    final connected = gamepads
        .whereType<html.Gamepad>()
        .where((gamepad) => gamepad.connected == true)
        .toList(growable: false);
    final isConnected = connected.isNotEmpty;
    if (_connected != isConnected && mounted) {
      FocusManager.instance.highlightStrategy = isConnected
          ? FocusHighlightStrategy.alwaysTraditional
          : FocusHighlightStrategy.automatic;
      setState(() => _connected = isConnected);
    }
    if (!isConnected) {
      _pressedActions.clear();
      _nextRepeatAt.clear();
      return;
    }

    final actions = <_WebGamepadNavigationAction>{};
    for (final gamepad in connected) {
      final buttons = gamepad.buttons ?? const <html.GamepadButton>[];
      final axes = gamepad.axes ?? const <num>[];
      if ((axes.isNotEmpty && axes[0] < -0.6) ||
          _buttonPressed(buttons, 14)) {
        actions.add(_WebGamepadNavigationAction.left);
      }
      if ((axes.isNotEmpty && axes[0] > 0.6) ||
          _buttonPressed(buttons, 15)) {
        actions.add(_WebGamepadNavigationAction.right);
      }
      if ((axes.length > 1 && axes[1] < -0.6) ||
          _buttonPressed(buttons, 12)) {
        actions.add(_WebGamepadNavigationAction.up);
      }
      if ((axes.length > 1 && axes[1] > 0.6) ||
          _buttonPressed(buttons, 13)) {
        actions.add(_WebGamepadNavigationAction.down);
      }
      if (_buttonPressed(buttons, 0)) {
        actions.add(_WebGamepadNavigationAction.activate);
      }
      if (_buttonPressed(buttons, 1)) {
        actions.add(_WebGamepadNavigationAction.back);
      }
      if (_buttonPressed(buttons, 4)) {
        actions.add(_WebGamepadNavigationAction.previousFocus);
      }
      if (_buttonPressed(buttons, 5)) {
        actions.add(_WebGamepadNavigationAction.nextFocus);
      }
    }

    final now = DateTime.now();
    for (final action in actions) {
      final justPressed = _pressedActions.add(action);
      final repeatAt = _nextRepeatAt[action];
      if (justPressed ||
          (_isRepeatable(action) &&
              repeatAt != null &&
              !now.isBefore(repeatAt))) {
        _invoke(action);
        _nextRepeatAt[action] = now.add(
          justPressed ? _initialRepeatDelay : _repeatInterval,
        );
      }
    }
    _pressedActions.removeWhere((action) => !actions.contains(action));
    _nextRepeatAt.removeWhere((action, _) => !actions.contains(action));
  }

  bool _buttonPressed(List<html.GamepadButton> buttons, int index) {
    if (index >= buttons.length) return false;
    final button = buttons[index];
    return button.pressed == true || (button.value ?? 0) > 0.5;
  }

  bool _isRepeatable(_WebGamepadNavigationAction action) {
    return switch (action) {
      _WebGamepadNavigationAction.left ||
      _WebGamepadNavigationAction.right ||
      _WebGamepadNavigationAction.up ||
      _WebGamepadNavigationAction.down ||
      _WebGamepadNavigationAction.previousFocus ||
      _WebGamepadNavigationAction.nextFocus => true,
      _ => false,
    };
  }

  void _invoke(_WebGamepadNavigationAction action) {
    final primaryFocus = FocusManager.instance.primaryFocus;
    switch (action) {
      case _WebGamepadNavigationAction.left:
        _moveFocus(primaryFocus, TraversalDirection.left);
        return;
      case _WebGamepadNavigationAction.right:
        _moveFocus(primaryFocus, TraversalDirection.right);
        return;
      case _WebGamepadNavigationAction.up:
        _moveFocus(primaryFocus, TraversalDirection.up);
        return;
      case _WebGamepadNavigationAction.down:
        _moveFocus(primaryFocus, TraversalDirection.down);
        return;
      case _WebGamepadNavigationAction.activate:
        final targetContext = primaryFocus?.context;
        if (targetContext != null) {
          Actions.invoke(targetContext, const ActivateIntent());
        } else {
          FocusScope.of(context).nextFocus();
        }
        return;
      case _WebGamepadNavigationAction.back:
        final navigator = Navigator.maybeOf(context);
        if (navigator != null) {
          unawaited(navigator.maybePop().then<void>((_) {}));
        }
        return;
      case _WebGamepadNavigationAction.previousFocus:
        FocusScope.of(context).previousFocus();
        return;
      case _WebGamepadNavigationAction.nextFocus:
        FocusScope.of(context).nextFocus();
        return;
    }
  }

  void _moveFocus(FocusNode? primaryFocus, TraversalDirection direction) {
    if (primaryFocus == null || primaryFocus == _focusNode) {
      FocusScope.of(context).nextFocus();
      return;
    }
    primaryFocus.focusInDirection(direction);
  }

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        skipTraversal: true,
        child: Stack(
          children: <Widget>[
            widget.child,
            if (_connected)
              Positioned(
                right: Space.x12,
                bottom: Space.x12,
                child: IgnorePointer(child: _buildGamepadGuide(context)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGamepadGuide(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 8,
      shadowColor: Scrim.bg,
      borderRadius: BorderRadius.circular(Corner.x8),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 310),
        padding: const EdgeInsets.symmetric(horizontal: Space.x12, vertical: Space.x8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Corner.x8),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(Corner.x8),
              ),
              child: Icon(
                Icons.sports_esports_rounded,
                size: IconSize.x16,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: Space.x8),
            Flexible(
              child: Wrap(
                spacing: Space.x8,
                runSpacing: Space.x4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    'コントローラー',
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
                  _buildGamepadGuideItem('十字キー', '選択', scheme),
                  _buildGamepadGuideItem('A', '決定', scheme),
                  _buildGamepadGuideItem('B', '戻る', scheme),
                  _buildGamepadGuideItem('L1/R1', '前後', scheme),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGamepadGuideItem(
    String input,
    String action,
    ColorScheme scheme,
  ) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(Corner.x4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.x4, vertical: Space.x4),
        child: Text(
          '$input $action',
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

const String _fallbackWebViewerVersion = String.fromEnvironment(
  'PDF_VIEWER_APP_VERSION',
  defaultValue: '1.0.267+277',
);

class WebRemoteViewerPage extends StatefulWidget {
  final MetadataSettings initialSettings;
  final AppSettingsService settingsService;

  const WebRemoteViewerPage({
    super.key,
    required this.initialSettings,
    required this.settingsService,
  });

  @override
  State<WebRemoteViewerPage> createState() => _WebRemoteViewerPageState();
}

class _WebRemoteViewerPageState extends State<WebRemoteViewerPage> {
  static const int _browserPageSize = 10;
  static const Duration _remoteRefreshInterval = Duration(seconds: 15);
  static const String _ratingsPrefsKey = 'web.remoteViewer.ratingsJson.v1';

  late MetadataSettings _settings;
  late final TextEditingController _apiController;
  late final TextEditingController _tokenController;
  late final TextEditingController _searchController;
  Object? _homeSectionsCacheKey;
  List<_WebHomeSectionData> _homeSectionsCache = const [];
  final Map<TagCategory, Tag> _browserTagFilters = {};
  bool _browserTagsLoading = false;
  late final TextEditingController _hitomiSearchController;
  final FocusNode _hitomiSearchFocusNode = FocusNode();
  String _hitomiOrderingQuery = defaultHitomiSearchOrdering;

  WebRemoteApiClient? _client;
  List<WebRemoteFolder> _folders = const <WebRemoteFolder>[];
  List<WebRemoteEntry> _entries = const <WebRemoteEntry>[];
  List<WebRemoteEntry> _homeEntries = const <WebRemoteEntry>[];
  int _entriesTotal = 0;
  int _entriesLoadVersion = 0;
  // Page and order of the entries on screen, restored when the next page fails.
  int _loadedPage = 1;
  _WebBrowserSortMode _loadedSortMode = _WebBrowserSortMode.newest;
  // The home shelves' PDFs, not the whole library; see WebLibraryHome.
  WebLibraryHome? _home;
  int _homeLoadVersion = 0;
  int _rangeBookmarkShelfRevision = 0;
  Set<String> _webSeriesSuggestions = const <String>{};
  Map<String, ReadingProgressEntry> _homeRecentActivityById =
      const <String, ReadingProgressEntry>{};
  ReadingProgressService? _readingProgressService;
  WebRemoteEntry? _selectedEntry;
  bool _showBrowserInspector = false;
  WebRemoteFolder? _libraryRoot;
  String? _selectedFolderRaw;
  String _webViewerVersion = _fallbackWebViewerVersion;
  bool _isConnecting = false;
  bool _isLoading = false;
  bool _homeLoading = false;
  bool _actionBusy = false;
  String? _statusMessage;
  String? _errorMessage;
  String? _homeErrorMessage;
  _WebRemoteSurface _surface = _WebRemoteSurface.home;
  _WebBrowserSortMode _browserSortMode = _WebBrowserSortMode.newest;
  _WebBrowserDisplayMode _browserDisplayMode = _WebBrowserDisplayMode.covers;
  bool _browserSearchOpen = false;
  int _homeRatingShelfRating = 5;
  _WebHomeMyListKind _homeMyListKind = _WebHomeMyListKind.favorites;
  int _homeMyListShuffleSeed = Random().nextInt(1 << 30);
  _WebHomeMyListKind? _browseMyListKind;
  Set<String> _favorites = const <String>{};
  Map<String, int> _ratingsById = const <String, int>{};
  int _browserPage = 1;
  int _hitomiSearchPage = 0;
  int _hitomiSearchTotal = 0;
  String _hitomiSubmittedQuery = '';
  Timer? _remoteRefreshTimer;
  DateTime? _latestObservedLibraryScanAt;
  int _hitomiSearchLoadVersion = 0;
  bool _hitomiSearching = false;
  bool _hitomiImporting = false;
  UrlImportTracker<WebRemoteUrlImportResult>? _urlImportTracker;
  final ValueNotifier<UrlImportStatus<WebRemoteUrlImportResult>?>
  _urlImportProgress = ValueNotifier(null);
  final Map<int, WebHitomiSearchResult> _hitomiSelectedResults = {};
  Set<int> _hitomiImportedIds = {};
  bool _bulkSelectionMode = false;
  final Map<String, WebRemoteEntry> _bulkSelectedEntries =
      <String, WebRemoteEntry>{};
  String? _hitomiSearchErrorMessage;
  List<WebHitomiSearchResult> _hitomiSearchResults =
      const <WebHitomiSearchResult>[];

  @override
  void initState() {
    super.initState();
    _settings = _resolveInitialSettings(widget.initialSettings);
    _apiController = TextEditingController(text: _settings.clientApiBaseUrl);
    _tokenController = TextEditingController(text: _settings.authToken ?? '');
    _searchController = TextEditingController();
    _hitomiSearchController = TextEditingController(text: 'language:japanese');
    unawaited(_loadWebViewerVersion());
    unawaited(_loadRatings());
    if (_settings.clientApiBaseUrl.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _saveAndConnect(showSuccessMessage: false);
      });
    }
  }

  Map<String, int> _decodeRatings(String? raw) {
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, int>{};
      final ratings = <String, int>{};
      for (final entry in decoded.entries) {
        final key = entry.key?.toString();
        final value = entry.value;
        final rating = value is int ? value : int.tryParse(value.toString());
        if (key == null || rating == null || rating < 3 || rating > 5) {
          continue;
        }
        ratings[key] = rating;
      }
      return ratings;
    } catch (_) {
      return <String, int>{};
    }
  }

  Future<void> _loadRatings() async {
    final client = _client;
    final previous = _ratingsById;
    bool isCurrent() =>
        mounted && identical(client, _client) && identical(previous, _ratingsById);
    try {
      final prefs = await SharedPreferences.getInstance();
      var ratings = _decodeRatings(prefs.getString(_ratingsPrefsKey));
      if (client != null) {
        try {
          ratings = await client.fetchRatings();
          if (!isCurrent()) return;
          await prefs.setString(_ratingsPrefsKey, jsonEncode(ratings));
        } catch (_) {}
      }
      if (!isCurrent()) return;
      setState(() => _ratingsById = ratings);
    } catch (_) {}
  }

  Future<void> _loadFavorites() async {
    final client = _client;
    if (client == null) return;
    final previous = _favorites;
    try {
      final favorites = await client.fetchFavoriteIds();
      if (!mounted || !identical(client, _client) || !identical(previous, _favorites)) return;
      setState(() => _favorites = favorites);
    } catch (_) {}
  }

  bool _isFavoriteEntry(WebRemoteEntry entry) {
    return _favorites.contains(entry.mediaId) ||
        _favorites.contains(entry.stableId);
  }

  Future<void> _setFavoriteForEntry(
    WebRemoteEntry entry,
    bool isFavorite,
  ) async {
    final client = _client;
    if (client == null) return;
    final favoriteId = entry.mediaId ?? entry.stableId;
    final next = Set<String>.from(_favorites);
    if (isFavorite) {
      next.add(favoriteId);
    } else {
      next
        ..remove(favoriteId)
        ..remove(entry.stableId);
    }
    setState(() => _favorites = next);
    final remoteId = await client.setFavorite(favoriteId, isFavorite);
    if (remoteId != favoriteId) {
      if (isFavorite) {
        next
          ..remove(favoriteId)
          ..add(remoteId);
      } else {
        next.remove(remoteId);
      }
      if (mounted) setState(() => _favorites = next);
    }
    if (client == _client) {
      await _refreshHomeEntries(force: true, quiet: true);
    }
  }

  int? _ratingForEntry(WebRemoteEntry entry) {
    return _ratingsById[entry.mediaId] ?? _ratingsById[entry.stableId];
  }

  Future<void> _setRatingForEntry(WebRemoteEntry entry, int? rating) async {
    if (rating != null && (rating < 3 || rating > 5)) return;
    final next = Map<String, int>.from(_ratingsById);
    final ratingId = entry.mediaId ?? entry.stableId;
    if (rating == null) {
      next.remove(ratingId);
      next.remove(entry.stableId);
    } else {
      next[ratingId] = rating;
    }
    final client = _client;
    if (client != null) {
      await client.setRating(ratingId, rating);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_ratingsPrefsKey, jsonEncode(next));
    if (!mounted) return;
    setState(() => _ratingsById = next);
    if (client != null && client == _client) {
      await _refreshHomeEntries(force: true, quiet: true);
    }
  }

  @override
  void dispose() {
    _remoteRefreshTimer?.cancel();
    _urlImportTracker?.stop();
    _urlImportProgress.dispose();
    _apiController.dispose();
    _tokenController.dispose();
    _searchController.dispose();
    _hitomiSearchController.dispose();
    _hitomiSearchFocusNode.dispose();
    super.dispose();
  }

  MetadataSettings _resolveInitialSettings(MetadataSettings settings) {
    if (Uri.base.queryParameters.containsKey('token')) {
      final parameters = Map<String, String>.from(Uri.base.queryParameters)..remove('token');
      html.window.history.replaceState(null, '', Uri.base.replace(queryParameters: parameters).toString());
    }
    final apiFromUri = Uri.base.queryParameters['api']?.trim();
    final fallbackApiBaseUrl = _resolveInitialApiBaseUrl(
      settings,
      apiFromUri: apiFromUri,
    );
    return settings.copyWith(
      appMode: AppMode.client,
      clientApiBaseUrl: apiFromUri ?? fallbackApiBaseUrl,
      authToken: settings.authToken,
    );
  }

  String _resolveInitialApiBaseUrl(
    MetadataSettings settings, {
    required String? apiFromUri,
  }) {
    final apiFromQuery = apiFromUri?.trim();
    if (apiFromQuery != null && apiFromQuery.isNotEmpty) {
      return apiFromQuery;
    }

    final inferredApi = _inferApiBaseUrlFromCurrentLocation();
    if (inferredApi != null && inferredApi.isNotEmpty) {
      return inferredApi;
    }

    final storedApi = settings.clientApiBaseUrl.trim();
    if (storedApi.isNotEmpty) {
      return storedApi;
    }

    if (settings.isHostMode) {
      return settings.hostLoopbackApiBaseUrl;
    }

    return '';
  }

  Future<void> _loadWebViewerVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final version = info.version.trim();
      final build = info.buildNumber.trim();
      final label = build.isEmpty ? version : '$version+$build';
      if (label.trim().isEmpty || !mounted) {
        return;
      }
      setState(() => _webViewerVersion = label);
    } catch (error, stackTrace) {
      debugPrint('[WebRemoteViewerPage] Failed to load version: $error');
      debugPrintStack(
        label: '[WebRemoteViewerPage] _loadWebViewerVersion',
        stackTrace: stackTrace,
      );
    }
  }

  String? _inferApiBaseUrlFromCurrentLocation() {
    final currentUri = Uri.base;
    final host = currentUri.host.trim();
    if (host.isEmpty) {
      return null;
    }

    return currentUri.replace(path: '', query: '', fragment: '').toString();
  }

  bool _isLoopbackHost(String host) {
    final lowered = host.trim().toLowerCase();
    return lowered == 'localhost' ||
        lowered == '127.0.0.1' ||
        lowered == '::1' ||
        lowered == '[::1]';
  }

  String? _browserCompatibilityError(String apiBaseUrl) {
    final currentHost = Uri.base.host.trim();
    final currentScheme = Uri.base.scheme.trim().toLowerCase();
    final apiUri = Uri.tryParse(apiBaseUrl.trim());
    if (apiUri == null || !apiUri.hasScheme || apiUri.host.trim().isEmpty) {
      return null;
    }

    final apiScheme = apiUri.scheme.trim().toLowerCase();
    final apiHost = apiUri.host.trim();

    if (!_isLoopbackHost(currentHost) && _isLoopbackHost(apiHost)) {
      return 'この端末からは 127.0.0.1 / localhost の API に接続できません。PC の LAN IP またはホスト名を指定してください。';
    }

    if (currentScheme == 'https' && apiScheme == 'http') {
      return 'HTTPS の Web ページから HTTP API には接続できません。Safari では特にブロックされやすいため、Web ビューアーも HTTP で開くか、API 側を HTTPS で公開してください。';
    }

    return null;
  }

  Future<void> _saveAndConnect({bool showSuccessMessage = true}) async {
    final apiBaseUrl = _apiController.text.trim();
    final authToken = _tokenController.text.trim();
    final nextSettings = _settings.copyWith(
      appMode: AppMode.client,
      clientApiBaseUrl: apiBaseUrl,
      authToken: authToken,
      clearAuthToken: authToken.isEmpty,
    );

    setState(() {
      _settings = nextSettings;
      _errorMessage = null;
      _statusMessage = null;
      _isConnecting = true;
    });
    try {
      await widget.settingsService.saveMetadataSettings(nextSettings);
    } catch (_) {
      if (mounted) setState(() {
        _errorMessage = '接続設定を保存できませんでした。再試行してください';
        _isConnecting = false;
      });
      return;
    }

    if (!mounted) return;
    _stopUrlImportTracking();
    if (apiBaseUrl.isEmpty) {
      setState(() {
        _client = null;
        _readingProgressService = null;
        _folders = const <WebRemoteFolder>[];
        _entries = const <WebRemoteEntry>[];
        _entriesTotal = 0;
        _homeEntries = const <WebRemoteEntry>[];
        _homeRecentActivityById = const <String, ReadingProgressEntry>{};
        _libraryRoot = null;
        _selectedEntry = null;
        _selectedFolderRaw = null;
        _latestObservedLibraryScanAt = null;
        _isConnecting = false;
        _homeErrorMessage = null;
        _statusMessage = 'API URL を入力すると Web から閲覧できます';
      });
      _remoteRefreshTimer?.cancel();
      _remoteRefreshTimer = null;
      return;
    }

    final compatibilityError = _browserCompatibilityError(apiBaseUrl);
    if (compatibilityError != null) {
      if (!mounted) return;
      setState(() {
        _client = null;
        _readingProgressService = null;
        _folders = const <WebRemoteFolder>[];
        _entries = const <WebRemoteEntry>[];
        _entriesTotal = 0;
        _homeEntries = const <WebRemoteEntry>[];
        _homeRecentActivityById = const <String, ReadingProgressEntry>{};
        _libraryRoot = null;
        _selectedEntry = null;
        _selectedFolderRaw = null;
        _latestObservedLibraryScanAt = null;
        _isConnecting = false;
        _errorMessage = compatibilityError;
        _homeErrorMessage = compatibilityError;
      });
      _remoteRefreshTimer?.cancel();
      _remoteRefreshTimer = null;
      return;
    }

    if (!mounted) {
      return;
    }

    final client = WebRemoteApiClient(
      baseUrl: apiBaseUrl,
      authToken: authToken.isEmpty ? null : authToken,
      appVersion: _webViewerVersion == _fallbackWebViewerVersion
          ? null
          : _webViewerVersion,
    );

    try {
      final folders = await client.listFolders();
      final libraryRoot = _resolveLibraryRoot(folders);
      final selectedFolder = libraryRoot?.raw;
      if (!mounted) return;
      setState(() {
        _client = client;
        _readingProgressService = ReadingProgressService(
          WebRemoteReadingProgressRepository(client),
        );
        _folders = libraryRoot == null
            ? const <WebRemoteFolder>[]
            : <WebRemoteFolder>[libraryRoot];
        _libraryRoot = libraryRoot;
        _selectedFolderRaw = selectedFolder;
        _latestObservedLibraryScanAt = libraryRoot?.lastScannedAt;
        _surface = _WebRemoteSurface.home;
        _homeEntries = const <WebRemoteEntry>[];
        _homeRecentActivityById = const <String, ReadingProgressEntry>{};
        _homeLoading = false;
        _homeErrorMessage = null;
        _statusMessage = '接続済み: ${_settings.clientApiBaseUrl}';
      });
      unawaited(_loadFavorites());
      unawaited(_loadRatings());
      _restartRemoteRefreshTimer();
      if (selectedFolder != null) {
        unawaited(_refreshHomeEntries(force: true));
      }
      unawaited(_resumeUrlImport(client));
      if (!mounted || !showSuccessMessage) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Web 閲覧に接続しました: ${_settings.clientApiBaseUrl}')),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _client = null;
        _readingProgressService = null;
        _folders = const <WebRemoteFolder>[];
        _entries = const <WebRemoteEntry>[];
        _entriesTotal = 0;
        _homeEntries = const <WebRemoteEntry>[];
        _homeRecentActivityById = const <String, ReadingProgressEntry>{};
        _libraryRoot = null;
        _selectedEntry = null;
        _latestObservedLibraryScanAt = null;
        _errorMessage = error.toString();
        _homeErrorMessage = error.toString();
      });
      _remoteRefreshTimer?.cancel();
      _remoteRefreshTimer = null;
    } finally {
      if (mounted) {
        setState(() {
          _isConnecting = false;
        });
      }
    }
  }

  Future<void> _loadEntries({bool resetPage = true}) =>
      _loadEntriesPage(resetPage ? 1 : _browserPage);

  /// Loads one page of the list from the host. With [sameList], only the page
  /// or the order changes, so the current selection stays as it is.
  Future<void> _loadEntriesPage(int page, {bool sameList = false}) async {
    final loadVersion = ++_entriesLoadVersion;
    final client = _client;
    final folderRaw = _selectedFolderRaw;
    if (client == null || folderRaw == null || folderRaw.trim().isEmpty) {
      setState(() {
        _entries = const <WebRemoteEntry>[];
        _entriesTotal = 0;
        _selectedEntry = null;
        _isLoading = false;
      });
      return;
    }
    bool isCurrent() =>
        mounted && client == _client && loadVersion == _entriesLoadVersion;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      if (sameList) _browserPage = page;
    });

    final sortMode = _browserSortMode;
    try {
      final rawQuery = _searchController.text.trim();
      final myListKind = _browseMyListKind;
      final selectedTags = _browserTagFilters.values.toList();
      final selectedIds = sameList
          ? const <String>{}
          : <String>{
              ..._bulkSelectedEntries.keys,
              if (_selectedEntry?.mediaId case final String mediaId) mediaId,
            };
      final result = await client.fetchLibraryPage(
        _buildPdfOnlySearchQuery(rawQuery),
        folderRaw: folderRaw,
        sort: sortMode.name,
        limit: _browserPageSize,
        offset: (page - 1) * _browserPageSize,
        myList: myListKind?.name,
        rating: myListKind == _WebHomeMyListKind.rating
            ? _homeRatingShelfRating
            : null,
        tags: selectedTags,
        selectedIds: selectedIds,
        includeSeries: !sameList,
      );
      if (!isCurrent()) return;
      final loadedPage = result.offset ~/ _browserPageSize + 1;
      final previousSelectedId = _selectedEntry?.stableId;
      var nextSelected = _selectedEntry;
      if (!sameList && nextSelected != null) {
        nextSelected = result.selected
            .where((entry) => entry.stableId == previousSelectedId)
            .firstOrNull;
      }
      if (loadedPage == 1) nextSelected ??= result.entries.firstOrNull;
      setState(() {
        _entries = result.entries;
        _entriesTotal = result.total;
        _browserPage = _loadedPage = loadedPage;
        _loadedSortMode = sortMode;
        _selectedEntry = nextSelected;
        if (nextSelected?.stableId != previousSelectedId ||
            nextSelected == null ||
            nextSelected.isFolder) {
          _showBrowserInspector = false;
        }
        if (sameList) return;
        final stillListed = {
          for (final entry in result.selected) entry.mediaId: entry,
        };
        for (final mediaId in selectedIds) {
          // Skip entries that were deselected while the page was loading.
          if (!_bulkSelectedEntries.containsKey(mediaId)) continue;
          final entry = stillListed[mediaId];
          if (entry == null) {
            _bulkSelectedEntries.remove(mediaId);
          } else {
            _bulkSelectedEntries[mediaId] = entry;
          }
        }
        _webSeriesSuggestions = result.seriesNames;
        _statusMessage = myListKind == null
            ? rawQuery.isEmpty && selectedTags.isEmpty
                  ? 'PDF 一覧: ${result.total}件'
                  : 'PDF 検索: ${result.total}件'
            : 'マイリスト（${_webHomeMyListLabel(myListKind)}）: ${result.total}件';
      });
    } catch (error) {
      if (!isCurrent()) return;
      if (sameList) {
        // Keep the page on screen usable.
        setState(() {
          _browserPage = _loadedPage;
          _browserSortMode = _loadedSortMode;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(errorSnackBar(error.toString()));
        return;
      }
      setState(() {
        _entries = const <WebRemoteEntry>[];
        _entriesTotal = 0;
        _selectedEntry = null;
        _errorMessage = error.toString();
      });
    } finally {
      if (isCurrent()) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  DateTime? _recentSortDateForEntry(WebRemoteEntry entry) {
    return _recentActivityForEntry(entry)?.lastReadAt.toLocal() ??
        _lastViewedAtForEntry(entry);
  }

  /// With [quiet], the shown home stays as it is until the answer arrives.
  Future<void> _refreshHomeEntries({
    bool force = false,
    bool quiet = false,
  }) async {
    if (!mounted) return;
    final client = _client;
    final readingProgressService = _readingProgressService;
    final folderRaw = _libraryRoot?.raw ?? _selectedFolderRaw;
    if (client == null ||
        readingProgressService == null ||
        folderRaw == null ||
        folderRaw.trim().isEmpty) {
      setState(() {
        _homeEntries = const <WebRemoteEntry>[];
        _homeRecentActivityById = const <String, ReadingProgressEntry>{};
        _homeErrorMessage = null;
      });
      return;
    }
    if (!force && _homeEntries.isNotEmpty) {
      return;
    }

    final loadVersion = ++_homeLoadVersion;
    bool isCurrent() =>
        mounted && identical(client, _client) && loadVersion == _homeLoadVersion;
    final firstLoad = _homeEntries.isEmpty;
    if (!quiet) {
      setState(() {
        _homeLoading = true;
        _homeErrorMessage = null;
      });
    }

    try {
      final recentActivityFuture = readingProgressService
          .fetchRecent(limit: 200)
          .catchError((_) => const <ReadingProgressEntry>[]);
      final home = await client.fetchLibraryHome(folderRaw);
      final recentActivity = await recentActivityFuture;
      if (!isCurrent()) return;
      setState(() {
        _home = home;
        _homeEntries = home.entries;
        _homeRecentActivityById =
            _mapHomeRecentActivity(home.entries, recentActivity);
        _homeLoading = false;
        _homeErrorMessage = null;
        if (firstLoad && _surface == _WebRemoteSurface.home) {
          _webSeriesSuggestions = home.seriesNames;
        }
      });
    } catch (error) {
      if (!isCurrent()) return;
      setState(() {
        _homeLoading = false;
        // A background refresh keeps the last known home.
        if (!quiet) _homeErrorMessage = error.toString();
      });
    }
  }

  Map<String, ReadingProgressEntry> _mapHomeRecentActivity(
    List<WebRemoteEntry> entries,
    List<ReadingProgressEntry> activityEntries,
  ) {
    if (entries.isEmpty || activityEntries.isEmpty) {
      return const <String, ReadingProgressEntry>{};
    }

    final entryStableIdByKnownId = <String, String>{};
    for (final entry in entries) {
      final stableId = entry.stableId.trim();
      if (stableId.isNotEmpty) {
        entryStableIdByKnownId[stableId] = stableId;
      }
      final mediaId = entry.mediaId?.trim();
      if (mediaId != null && mediaId.isNotEmpty) {
        entryStableIdByKnownId[mediaId] = stableId;
      }
      final lookupKey = _activityLookupKey(entry.folderRaw, entry.displayName);
      if (lookupKey.isNotEmpty && stableId.isNotEmpty) {
        entryStableIdByKnownId[lookupKey] = stableId;
      }
    }
    final mapped = <String, ReadingProgressEntry>{};
    for (final activity in activityEntries) {
      final mediaId = activity.mediaId.trim();
      final stableId = entryStableIdByKnownId[mediaId] ??
          entryStableIdByKnownId[
            _activityLookupKey(activity.folderRaw, activity.title)
          ];
      if (stableId == null) {
        continue;
      }
      if (mediaId.isNotEmpty) {
        mapped.putIfAbsent(mediaId, () => activity);
      }
      mapped.putIfAbsent(stableId, () => activity);
    }
    return mapped;
  }

  String _activityLookupKey(String folderRaw, String title) {
    final normalizedFolder = folderRaw
        .trim()
        .replaceAll('/', '\\')
        .toLowerCase();
    final normalizedTitle = title.trim().toLowerCase();
    if (normalizedFolder.isEmpty || normalizedTitle.isEmpty) {
      return '';
    }
    return '$normalizedFolder|$normalizedTitle';
  }

  Future<void> _recordEntryView(WebRemoteEntry entry) async {
    final client = _client;
    final mediaId = entry.mediaId?.trim();
    if (!entry.isPdf || client == null || mediaId == null || mediaId.isEmpty) {
      return;
    }
    try {
      final stats = await client.recordMediaView(mediaId);
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = _replaceEntryStats(_entries, entry.stableId, stats);
        _homeEntries = _replaceEntryStats(_homeEntries, entry.stableId, stats);
        if (_selectedEntry?.stableId == entry.stableId) {
          _selectedEntry = _selectedEntry?.copyWith(stats: stats);
        }
      });
    } catch (error, stackTrace) {
      debugPrint('[WebRemoteViewerPage] Failed to record media view: $error');
      debugPrintStack(
        label: '[WebRemoteViewerPage] _recordEntryView',
        stackTrace: stackTrace,
      );
    }
  }

  List<WebRemoteEntry> _replaceEntryStats(
    List<WebRemoteEntry> entries,
    String stableId,
    WebRemoteMediaStats stats,
  ) {
    if (entries.isEmpty) {
      return entries;
    }
    return entries
        .map(
          (candidate) => candidate.stableId == stableId
              ? candidate.copyWith(stats: stats)
              : candidate,
        )
        .toList(growable: false);
  }

  /// Loads every PDF. Only the tag picker needs this, when it is opened.
  Future<List<WebRemoteEntry>> _loadPdfEntries(
    WebRemoteApiClient client, {
    required String folderRaw,
    required String rawQuery,
  }) async {
    final query = _buildPdfOnlySearchQuery(rawQuery);
    const pageSize = 1000;
    final entries = <WebRemoteEntry>[];
    var offset = 0;

    while (true) {
      final page = await client.search(
        query,
        folderRaw: folderRaw,
        kind: 'pdf',
        limit: pageSize,
        offset: offset,
      );
      entries.addAll(page.where((entry) => entry.isPdf));
      if (page.length < pageSize) break;
      offset += page.length;
    }

    return entries;
  }

  WebSearchQuery _buildPdfOnlySearchQuery(String rawQuery) {
    final parsed = WebSearchParser.parse(rawQuery);
    return WebSearchQuery(
      raw: parsed.raw,
      q: parsed.q,
      artist: parsed.artist,
      series: parsed.series,
      character: parsed.character,
      mediaType: 'pdf',
      name: parsed.name,
      untagged: parsed.untagged,
    );
  }

  Future<Map<String, List<Tag>>> _loadBrowserTags(
    WebRemoteApiClient client,
    List<WebRemoteEntry> entries,
  ) async {
    final folderRaw = _selectedFolderRaw;
    final ids = entries.where((entry) => entry.isPdf)
        .map((entry) => entry.resolvedMediaId).whereType<String>().toSet().toList();
    final result = <String, List<Tag>>{};
    // Bound concurrent requests; the API client reuses its item-tag cache.
    for (var offset = 0; offset < ids.length; offset += 8) {
      if (offset % 64 == 0) await Future<void>.delayed(Duration.zero);
      if (!mounted || client != _client || folderRaw != _selectedFolderRaw) return result;
      final batch = ids.skip(offset).take(8);
      final records = await Future.wait(batch.map((id) async =>
          MapEntry(id, await client.fetchItemTags(id))));
      if (!mounted || client != _client || folderRaw != _selectedFolderRaw) return result;
      result.addEntries(records);
    }
    return result;
  }

  Future<void> _openBrowserTagPicker() async {
    final client = _client;
    final folderRaw = _selectedFolderRaw;
    if (client == null || folderRaw == null || _browserTagsLoading) return;
    setState(() => _browserTagsLoading = true);
    try {
      final entries = await _loadPdfEntries(client, folderRaw: folderRaw, rawQuery: '');
      if (!mounted || client != _client || folderRaw != _selectedFolderRaw) return;
      final tagsById = await _loadBrowserTags(client, entries);
      if (!mounted || client != _client || folderRaw != _selectedFolderRaw) return;
      final previewIds = tagsById.keys.toList(growable: false);
      final candidates = galleryTagCandidates(tagsById.values);
      final tag = await showDialog<Tag>(
        context: context,
        builder: (_) => GalleryTagPicker(
          candidates: candidates,
          selected: Map.of(_browserTagFilters),
          // Omit page to avoid downloading/rendering a whole PDF as fallback.
          loadThumbnail: (index) => client.fetchThumbnail(
            previewIds[index], width: 80, height: 104,
          ),
        ),
      );
      if (!mounted || tag == null || client != _client || folderRaw != _selectedFolderRaw) return;
      setState(() => _browserTagFilters[tag.category] = tag);
      await _loadEntries();
    } catch (error) {
      if (!mounted || client != _client || folderRaw != _selectedFolderRaw) return;
      ScaffoldMessenger.of(context).showSnackBar(
        errorSnackBar('タグ候補を読み込めませんでした。再度お試しください。\n$error'),
      );
    } finally {
      if (mounted) setState(() => _browserTagsLoading = false);
    }
  }

  p.Context _pathContext(String raw) {
    return raw.contains('\\')
        ? p.Context(style: p.Style.windows)
        : p.Context(style: p.Style.posix);
  }

  String _folderName(String raw) {
    final context = _pathContext(raw);
    final name = context.basename(raw);
    return name.isEmpty ? raw : name;
  }

  int _browserTotalPages(int entryCount) {
    if (entryCount <= 0) {
      return 1;
    }
    return (entryCount + _browserPageSize - 1) ~/ _browserPageSize;
  }

  int _clampBrowserPage(int totalPages) {
    if (totalPages <= 1) {
      return 1;
    }
    return _browserPage.clamp(1, totalPages);
  }

  List<int?> _browserPagerItems(int currentPage, int totalPages) {
    if (totalPages <= 7) {
      return List<int?>.generate(totalPages, (index) => index + 1);
    }

    final anchors = <int>{
      1,
      2,
      currentPage - 1,
      currentPage,
      currentPage + 1,
      totalPages - 1,
      totalPages,
    }.where((page) => page >= 1 && page <= totalPages).toList()..sort();

    final out = <int?>[];
    for (final page in anchors) {
      if (out.isEmpty) {
        out.add(page);
        continue;
      }
      final previous = out.last;
      if (previous != null) {
        final gap = page - previous;
        if (gap == 2) {
          out.add(previous + 1);
        } else if (gap > 2) {
          out.add(null);
        }
      }
      out.add(page);
    }
    return out;
  }

  Widget _buildBrowserPager({
    required int currentPage,
    required int totalPages,
  }) {
    Widget pageButton(int page) {
      final selected = page == currentPage;
      return Semantics(
        selected: selected,
        child: TextButton(
          onPressed: selected
              ? null
              : () => _loadEntriesPage(page, sameList: true),
          style: TextButton.styleFrom(
            foregroundColor: context.colors.text,
            backgroundColor: selected ? context.colors.selected : null,
            disabledForegroundColor: context.colors.primaryText,
          ),
          child: Text('$page'),
        ),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Space.x4,
      runSpacing: Space.x4,
      children: <Widget>[
        IconButton(
          tooltip: '前のページ',
          onPressed: currentPage > 1
              ? () => _loadEntriesPage(currentPage - 1, sameList: true)
              : null,
          icon: const Icon(Icons.chevron_left),
        ),
        for (final item in _browserPagerItems(currentPage, totalPages))
          item == null
              ? Text('…', style: TextStyle(color: context.colors.textSub))
              : pageButton(item),
        IconButton(
          tooltip: '次のページ',
          onPressed: currentPage < totalPages
              ? () => _loadEntriesPage(currentPage + 1, sameList: true)
              : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  String? _parentFolder(String raw) {
    final context = _pathContext(raw);
    final parent = context.dirname(raw);
    if (parent == '.' || parent == raw) {
      return null;
    }
    return parent;
  }

  WebRemoteFolder? _resolveLibraryRoot(List<WebRemoteFolder> folders) {
    if (folders.isEmpty) {
      return null;
    }

    int scoreFolder(WebRemoteFolder folder) {
      final raw = folder.raw.trim();
      final displayName = folder.displayName.trim().toLowerCase();
      final baseName = _folderName(raw).trim().toLowerCase();
      var score = 0;
      if (displayName == 'library' || baseName == 'library') {
        score += 100;
      }
      if (displayName.contains('library') ||
          baseName.contains('library') ||
          raw.toLowerCase().contains('library')) {
        score += 30;
      }
      score -= raw.length ~/ 12;
      return score;
    }

    var best = folders.first;
    var bestScore = scoreFolder(best);
    for (final folder in folders.skip(1)) {
      final currentScore = scoreFolder(folder);
      if (currentScore > bestScore) {
        best = folder;
        bestScore = currentScore;
      }
    }
    return best;
  }

  void _restartRemoteRefreshTimer() {
    _remoteRefreshTimer?.cancel();
    if (_client == null || _libraryRoot == null) {
      _remoteRefreshTimer = null;
      return;
    }
    _remoteRefreshTimer = Timer.periodic(_remoteRefreshInterval, (_) {
      unawaited(_pollForRemoteLibraryChanges());
    });
  }

  Future<void> _pollForRemoteLibraryChanges() async {
    final client = _client;
    final currentRoot = _libraryRoot;
    if (!mounted ||
        client == null ||
        currentRoot == null ||
        _isConnecting ||
        _isLoading ||
        _homeLoading ||
        _actionBusy ||
        html.document.visibilityState == 'hidden' ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }

    try {
      final folders = await client.listFolders(refresh: true);
      final nextRoot = _resolveLibraryRoot(folders);
      if (!mounted || client != _client || nextRoot == null) {
        return;
      }

      final previousScanAt = _latestObservedLibraryScanAt;
      final nextScanAt = nextRoot.lastScannedAt;
      final hasNewScan =
          nextScanAt != null &&
          (previousScanAt == null || nextScanAt.isAfter(previousScanAt));
      if (!hasNewScan &&
          nextRoot.raw == currentRoot.raw &&
          nextRoot.displayName == currentRoot.displayName) {
        return;
      }

      setState(() {
        _folders = <WebRemoteFolder>[nextRoot];
        _libraryRoot = nextRoot;
        _latestObservedLibraryScanAt = nextScanAt ?? previousScanAt;
      });

      if (!hasNewScan) {
        return;
      }

      client.clearCaches();
      await _refreshHomeEntries(force: true);
      await _loadEntries(resetPage: false);
    } catch (_) {
      return;
    }
  }

  String _normalizePathForContext(String raw, p.Context context) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final normalized = context.normalize(trimmed);
    final rootPrefix = context.rootPrefix(normalized);
    var value = normalized;
    while (value.length > rootPrefix.length &&
        (value.endsWith('\\') || value.endsWith('/'))) {
      value = value.substring(0, value.length - 1);
    }
    final ignoreCase =
        trimmed.contains('\\') || RegExp(r'^[A-Za-z]:').hasMatch(trimmed);
    return ignoreCase ? value.toLowerCase() : value;
  }

  bool _isPathWithin(String raw, String rootRaw) {
    final context = _pathContext(rootRaw);
    final normalizedRaw = _normalizePathForContext(raw, context);
    final normalizedRoot = _normalizePathForContext(rootRaw, context);
    if (normalizedRaw.isEmpty || normalizedRoot.isEmpty) {
      return false;
    }
    if (normalizedRaw == normalizedRoot) {
      return true;
    }
    final separator =
        rootRaw.contains('\\') || RegExp(r'^[A-Za-z]:').hasMatch(rootRaw)
        ? '\\'
        : '/';
    return normalizedRaw.startsWith('$normalizedRoot$separator');
  }

  bool _isSamePath(String left, String right) {
    final context = _pathContext(left.trim().isNotEmpty ? left : right);
    return _normalizePathForContext(left, context) ==
        _normalizePathForContext(right, context);
  }

  String? _parentFolderWithinLibrary(String raw) {
    final parent = _parentFolder(raw);
    final libraryRootRaw = _libraryRoot?.raw;
    if (parent == null) {
      return null;
    }
    if (libraryRootRaw == null) {
      return parent;
    }
    return _isPathWithin(parent, libraryRootRaw) ? parent : null;
  }

  String _currentFolderLabel(String? folderRaw) {
    final libraryRoot = _libraryRoot;
    final trimmed = folderRaw?.trim();
    if (libraryRoot == null) {
      return trimmed == null || trimmed.isEmpty
          ? 'Library'
          : _folderName(trimmed);
    }
    if (trimmed == null ||
        trimmed.isEmpty ||
        _isSamePath(trimmed, libraryRoot.raw)) {
      return libraryRoot.displayName.trim().isEmpty
          ? _folderName(libraryRoot.raw)
          : libraryRoot.displayName.trim();
    }
    final context = _pathContext(libraryRoot.raw);
    final relative = context.relative(
      context.normalize(trimmed),
      from: context.normalize(libraryRoot.raw),
    );
    final parts = relative
        .split(RegExp(r'[\\/]'))
        .where((part) => part.trim().isNotEmpty)
        .toList(growable: false);
    final rootLabel = libraryRoot.displayName.trim().isEmpty
        ? _folderName(libraryRoot.raw)
        : libraryRoot.displayName.trim();
    if (parts.isEmpty) {
      return rootLabel;
    }
    return '$rootLabel / ${parts.join(' / ')}';
  }

  String? _urlImportTargetFolderRaw() {
    final selected = _selectedFolderRaw?.trim();
    if (selected != null && selected.isNotEmpty) {
      return selected;
    }
    final libraryRoot = _libraryRoot?.raw.trim();
    if (libraryRoot == null || libraryRoot.isEmpty) {
      return null;
    }
    return libraryRoot;
  }

  bool get _canAccessUrlImport {
    final folderRaw = _urlImportTargetFolderRaw();
    return _client != null && folderRaw != null && folderRaw.isNotEmpty;
  }

  void _setBrowserSortMode(_WebBrowserSortMode mode) {
    if (_browserSortMode == mode) {
      return;
    }
    setState(() {
      _browserSortMode = mode;
    });
    unawaited(_loadEntriesPage(1, sameList: true));
  }

  void _setBrowserDisplayMode(_WebBrowserDisplayMode mode) {
    if (_browserDisplayMode == mode) {
      return;
    }
    setState(() {
      _browserDisplayMode = mode;
    });
  }

  Future<void> _selectFolder(String folderRaw) async {
    final libraryRootRaw = _libraryRoot?.raw;
    if (libraryRootRaw != null && !_isPathWithin(folderRaw, libraryRootRaw)) {
      return;
    }
    setState(() {
      _surface = _WebRemoteSurface.browse;
      _selectedFolderRaw = folderRaw;
      _selectedEntry = null;
      _browseMyListKind = null;
    });
    await _loadEntries();
  }

  Future<void> _openDetailPage(
    WebRemoteEntry entry, {
    bool allowOpenPdfViewer = true,
  }) async {
    final client = _client;
    if (!mounted || client == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (pageContext) => _WebGamepadNavigationShell(
          child: Scaffold(
            body: SafeArea(
              top: false,
              child: WebMediaDetailView(
                  onClose: () => Navigator.of(pageContext).maybePop(),
                  client: client,
                  entry: entry,
                  isFavorite: _isFavoriteEntry(entry),
                  onFavoriteChanged: (isFavorite) =>
                      _setFavoriteForEntry(entry, isFavorite),
                  rating: _ratingForEntry(entry),
                  onRatingChanged: (rating) =>
                      _setRatingForEntry(entry, rating),
                  onApplyTagQuery: (query) async {
                    _searchController.text = query;
                    await _loadEntries();
                    if (pageContext.mounted) {
                      Navigator.of(pageContext).pop();
                    }
                  },
                  onRenameRequested: (name) => _renameEntry(entry, name),
                  onDeleteRequested: () => _deleteEntry(entry),
                  onOpenPdfViewerPage: allowOpenPdfViewer && entry.isPdf
                      ? (page) => _openPdfViewerPage(entry, initialPage: page)
                      : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openPdfViewerPage(
    WebRemoteEntry entry, {
    int? initialPage,
    BuildContext? navigationContext,
  }) async {
    final client = _client;
    if (!mounted || client == null || !entry.isPdf) return;
    unawaited(_recordEntryView(entry));
    await Navigator.of(navigationContext ?? context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => WebPdfViewerPage(
          client: client,
          entry: entry,
          initialPage: initialPage,
          rating: _ratingForEntry(entry),
          onRatingChanged: (rating) => _setRatingForEntry(entry, rating),
          onOpenDetail: () => _openDetailPage(entry, allowOpenPdfViewer: false),
          onOpenRelatedEntry: (relatedEntry) =>
              _openPdfViewerPage(relatedEntry),
        ),
      ),
    );
    if (mounted && client == _client) {
      setState(() => _rangeBookmarkShelfRevision++);
    }
    if (!mounted || client != _client) return;

    // Viewing a PDF updates its stats and progress without changing the library.
    await _refreshHomeEntries(force: true, quiet: true);
    if (!mounted || client != _client) return;
    if (_browseMyListKind != null && _searchController.text.trim().isEmpty) {
      await _loadEntries(resetPage: false);
    } else if (_browserSortMode != _WebBrowserSortMode.newest) {
      await _loadEntriesPage(_browserPage, sameList: true);
    }
  }

  Future<void> _handleEntryTap(
    WebRemoteEntry entry, {
    required bool splitView,
  }) async {
    if (entry.isFolder) {
      await _selectFolder(entry.fullPath ?? entry.entryId);
      return;
    }
    setState(() {
      _selectedEntry = entry;
      _showBrowserInspector = splitView;
    });
    if (splitView) {
      return;
    }
    await _openDetailPage(entry);
  }

  Future<void> _applyTagQuery(String query) async {
    _searchController.text = query;
    setState(() {
      _browserTagFilters.clear();
      _surface = _WebRemoteSurface.browse;
      _browseMyListKind = null;
    });
    await _loadEntries();
  }

  Future<void> _runHitomiSearch() async {
    final query = hitomiQueryWithOrdering(
      _hitomiSearchController.text,
      _hitomiOrderingQuery,
    );
    _hitomiSearchFocusNode.unfocus();
    ++_hitomiSearchLoadVersion;
    setState(() {
      _hitomiSubmittedQuery = query;
      _hitomiSelectedResults.clear();
      _hitomiImportedIds.clear();
      _hitomiSearchResults = const <WebHitomiSearchResult>[];
      _hitomiSearchPage = 0;
      _hitomiSearchTotal = 0;
      _hitomiSearchErrorMessage = null;
      _hitomiSearching = false;
    });
    if (query.isNotEmpty) await _loadHitomiSearchPage(0);
  }

  Future<void> _loadHitomiSearchPage(int page) async {
    final client = _client;
    final query = _hitomiSubmittedQuery;
    if (client == null || query.isEmpty) return;
    final loadVersion = ++_hitomiSearchLoadVersion;
    setState(() {
      _hitomiSearching = true;
      _hitomiSearchErrorMessage = null;
    });
    try {
      final result = await client.searchHitomiGalleryPage(
        query: query,
        offset: page * _browserPageSize,
        limit: _browserPageSize,
      );
      if (!mounted || loadVersion != _hitomiSearchLoadVersion) return;
      final lastPage = result.total == 0 ? 0 : (result.total - 1) ~/ _browserPageSize;
      if (page > lastPage) {
        await _loadHitomiSearchPage(lastPage);
        return;
      }
      setState(() {
        _hitomiSearching = false;
        _hitomiSearchResults = result.items;
        _hitomiSearchTotal = result.total;
        _hitomiSearchPage = page;
      });
      unawaited(_refreshHitomiImportedResults(loadVersion));
    } catch (error) {
      if (!mounted || loadVersion != _hitomiSearchLoadVersion) return;
      setState(() {
        _hitomiSearching = false;
        _hitomiSearchErrorMessage = error.toString();
      });
    }
  }

  Future<void> _refreshHitomiImportedResults(int loadVersion) async {
    final client = _client;
    if (client == null) return;
    final candidates = <int, WebHitomiSearchResult>{
      ..._hitomiSelectedResults,
      for (final result in _hitomiSearchResults) result.galleryId: result,
    };
    if (candidates.isEmpty) return;
    try {
      final ids = await client.fetchImportedHitomiIds(
        candidates.values.toList(growable: false),
      );
      if (!mounted || client != _client ||
          loadVersion != _hitomiSearchLoadVersion) {
        return;
      }
      setState(() {
        _hitomiImportedIds
          ..removeAll(candidates.keys)
          ..addAll(ids);
        _hitomiSelectedResults.removeWhere((id, _) => ids.contains(id));
      });
    } catch (error) {
      if (!mounted || client != _client ||
          loadVersion != _hitomiSearchLoadVersion) {
        return;
      }
      setState(() => _statusMessage = '取り込み済み状態を確認できませんでした: $error');
    }
  }

  Future<void> _importHitomiResults(List<WebHitomiSearchResult> results) async {
    if (_actionBusy || _hitomiImporting) return;
    final targets = results.where(
      (result) => !_hitomiImportedIds.contains(result.galleryId),
    ).toList();
    final folderRaw = _urlImportTargetFolderRaw();
    if (targets.isEmpty || folderRaw == null || folderRaw.isEmpty) return;
    setState(() => _hitomiImporting = true);
    try {
      final importResult = await _startUrlImport(
        workingStatus: 'Hitomi を取り込み中（${targets.length} 件）...',
        isHitomi: true,
        submit: (client, requestId) => client.downloadUrl(
          requestId: requestId,
          folderRaw: folderRaw,
          sourceUrl: targets.map((result) => result.galleryUrl).join('\n'),
          options: const UrlImportOptions(convertHitomiToPdf: true),
        ),
      );
      await _finishHitomiImport(importResult);
    } finally {
      if (mounted) setState(() => _hitomiImporting = false);
    }
  }

  Future<void> _finishHitomiImport(WebRemoteUrlImportResult? importResult) async {
    if (!mounted) return;
    // Reconcile actual files even after partial failures or a timeout.
    _client?.clearCaches();
    await _refreshHitomiImportedResults(_hitomiSearchLoadVersion);
    await _refreshHomeEntries(force: true);
    await _loadEntries();
    if (!mounted || importResult == null) return;
    final message = '取り込み完了: 追加 ${importResult.importedCount} 件 / '
        'スキップ ${importResult.skippedCount} 件 / 失敗 ${importResult.failedCount} 件';
    setState(() => _statusMessage = message);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<WebRemoteUrlImportResult?> _startUrlImport({
    required String workingStatus,
    required bool isHitomi,
    required Future<WebRemoteUrlImportResult> Function(
      WebRemoteApiClient client,
      String requestId,
    ) submit,
  }) async {
    final client = _client;
    if (client == null) return null;
    final pending = PendingUrlImport.create(client.baseUrl, isHitomi: isHitomi);
    return _followUrlImport(
      client,
      pending,
      workingStatus: workingStatus,
      submit: () async {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(PendingUrlImport.storageKey, pending.encode());
        } catch (_) {
          // The import still works; only reopening the page cannot find it.
        }
        return submit(client, pending.requestId);
      },
    );
  }

  /// Picks up an import that was running when the page was closed.
  Future<void> _resumeUrlImport(WebRemoteApiClient client) async {
    PendingUrlImport? pending;
    try {
      final prefs = await SharedPreferences.getInstance();
      pending = PendingUrlImport.decode(
        prefs.getString(PendingUrlImport.storageKey),
        client.baseUrl,
      );
    } catch (_) {}
    if (pending == null || !mounted || client != _client) return;
    final result = await _followUrlImport(
      client,
      pending,
      workingStatus: '前回の取り込みを確認中...',
    );
    if (result == null || !mounted || client != _client) return;
    if (pending.isHitomi) {
      await _finishHitomiImport(result);
    } else {
      await _finishUrlImport(result);
    }
  }

  Future<WebRemoteUrlImportResult?> _followUrlImport(
    WebRemoteApiClient client,
    PendingUrlImport pending, {
    required String workingStatus,
    Future<WebRemoteUrlImportResult> Function()? submit,
  }) async {
    if (_actionBusy) return null;
    final tracker = UrlImportTracker<WebRemoteUrlImportResult>(
      fetchStatus: () => client.fetchUrlImportStatus(pending.requestId),
      isHostAnswer: (error) =>
          error is WebRemoteException &&
          error.statusCode != null &&
          !const {408, 429, 502, 503, 504}.contains(error.statusCode),
      onProgress: (status) => _urlImportProgress.value = status,
    );
    setState(() {
      _urlImportTracker = tracker;
      _urlImportProgress.value = null;
      _actionBusy = true;
      _errorMessage = null;
      _statusMessage = workingStatus;
    });
    final outcome = await tracker.run(submission: submit?.call());
    // Another connection may have taken over in the meantime.
    if (!mounted || !identical(tracker, _urlImportTracker)) return null;
    setState(_stopUrlImportTracking);
    if (outcome case UrlImportUnverified(hostForgotIt: false)) {
      // Keep the record: the host may still answer after the page is reopened.
    } else {
      try {
        final prefs = await SharedPreferences.getInstance();
        // Another tab may have started its own import since.
        await prefs.reload();
        if (prefs.getString(PendingUrlImport.storageKey) == pending.encode()) {
          await prefs.remove(PendingUrlImport.storageKey);
        }
      } catch (_) {}
      if (!mounted) return null;
    }
    final String message;
    switch (outcome) {
      case null:
        return null;
      case UrlImportFinished(:final result):
        client.clearCaches();
        return result;
      case UrlImportFailed(:final error):
        message = error.toString();
      case UrlImportUnverified(hostForgotIt: true):
        message = '取り込みの結果を確認できません。ホストが再起動した可能性があります。一覧で取り込み結果を確認してください';
      case UrlImportUnverified():
        message = '取り込みの結果を確認できません。ホストに接続できるようになったら、ページを開き直してください';
    }
    setState(() => _errorMessage = message);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
    return null;
  }

  void _stopUrlImportTracking() {
    if (_urlImportTracker == null) return;
    _urlImportTracker!.stop();
    _urlImportTracker = null;
    _actionBusy = false;
  }

  Widget _buildUrlImportProgress() {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.pageMargin,
        vertical: Space.x8,
      ),
      child: ValueListenableBuilder(
        valueListenable: _urlImportProgress,
        builder: (context, status, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(status?.progressText ?? _statusMessage ?? '取り込み中'),
            const SizedBox(height: Space.x8),
            LinearProgressIndicator(value: status?.fraction),
          ],
        ),
      ),
    );
  }

  void _setHitomiOrderingQuery(String query) {
    _hitomiOrderingQuery = query;
    final text = _hitomiSearchController.text
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty && !isHitomiOrderingTerm(token))
        .join(' ');
    _hitomiSearchController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  String _selectedHitomiOrderingQuery() {
    final lower = _hitomiSearchController.text.toLowerCase();
    if (lower.contains('orderby:date orderbykey:added')) {
      return 'orderby:date orderbykey:added';
    }
    if (lower.contains('orderby:datepublished')) {
      return 'orderby:datepublished';
    }
    if (lower.contains('orderby:popular') &&
        lower.contains('orderbykey:today')) {
      return 'orderby:popular orderbykey:today';
    }
    if (lower.contains('orderby:popular') &&
        lower.contains('orderbykey:month')) {
      return 'orderby:popular orderbykey:month';
    }
    if (lower.contains('orderby:popular') &&
        lower.contains('orderbykey:year')) {
      return 'orderby:popular orderbykey:year';
    }
    if (lower.contains('orderby:random')) {
      return 'orderby:random';
    }
    if (lower.contains('orderby:popular') &&
        lower.contains('orderbykey:week')) {
      return 'orderby:popular orderbykey:week';
    }
    return _hitomiOrderingQuery;
  }

  String _hitomiTerm(String value) {
    return value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');
  }

  Future<T?> _runRemoteAction<T>({
    required String workingStatus,
    required Future<T> Function(WebRemoteApiClient client) action,
  }) async {
    final client = _client;
    if (client == null || _actionBusy) {
      return null;
    }

    setState(() {
      _actionBusy = true;
      _errorMessage = null;
      _statusMessage = workingStatus;
    });

    try {
      return await action(client);
    } catch (error) {
      if (!mounted) {
        return null;
      }
      setState(() {
        _errorMessage = error.toString();
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(errorSnackBar(error.toString()));
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _actionBusy = false;
        });
      }
    }
  }

  p.Context _pathContextFor(String rawPath) => p.Context(
    style: rawPath.contains('\\') ? p.Style.windows : p.Style.posix,
  );

  Future<void> _renameEntry(WebRemoteEntry entry, String editableName) async {
    final value = editableName.trim();
    final error = ItemNameService.validateEditableName(value);
    if (error != null) {
      throw WebRemoteException(error);
    }
    final extension = p.extension(entry.displayName);
    final newDisplayName = '$value$extension';
    final newPath = _pathContextFor(
      entry.fullPath ?? entry.folderRaw,
    ).join(entry.folderRaw, newDisplayName);
    final completed = await _runRemoteAction<bool>(
      workingStatus: '名前を変更中...',
      action: (client) async {
        await client.renameMedia(
          entry: entry,
          newPath: newPath,
          newDisplayName: newDisplayName,
        );
        return true;
      },
    );
    if (completed != true || !mounted) return;
    setState(() => _selectedEntry = null);
    await _refreshHomeEntries(force: true);
    await _loadEntries(resetPage: false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('「${entry.displayName}」の名前を変更しました')),
      );
    }
  }

  Future<void> _deleteEntry(WebRemoteEntry entry) async {
    final completed = await _runRemoteAction<bool>(
      workingStatus: '削除中...',
      action: (client) async {
        await client.deleteMedia(entry);
        return true;
      },
    );
    if (completed != true || !mounted) return;
    setState(() => _selectedEntry = null);
    await _refreshHomeEntries(force: true);
    await _loadEntries(resetPage: false);
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('「${entry.displayName}」を削除しました')));
    }
  }

  void _toggleBulkSelectionMode() {
    setState(() {
      _bulkSelectionMode = !_bulkSelectionMode;
      if (!_bulkSelectionMode) {
        _bulkSelectedEntries.clear();
      }
    });
  }

  void _toggleBulkSelection(WebRemoteEntry entry) {
    final mediaId = entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) return;
    setState(() {
      if (_bulkSelectedEntries.remove(mediaId) == null) {
        _bulkSelectedEntries[mediaId] = entry;
      }
    });
  }

  Future<void> _deleteSelectedEntries() async {
    final selectedEntries = _bulkSelectedEntries.values.toList(growable: false);
    if (selectedEntries.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('選択したメディアを削除しますか？'),
        content: Text(
          '${selectedEntries.length}件をホストのLibraryから完全に削除します。\nこの操作は元に戻せません。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            style: dangerButtonStyle(context),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('完全に削除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final completed = await _runRemoteAction<bool>(
      workingStatus: '${selectedEntries.length}件を削除中...',
      action: (client) async {
        await client.deleteMediaEntries(selectedEntries);
        return true;
      },
    );
    if (completed != true || !mounted) return;
    setState(() {
      _selectedEntry = null;
      _bulkSelectedEntries.clear();
      _bulkSelectionMode = false;
    });
    await _refreshHomeEntries(force: true);
    await _loadEntries(resetPage: false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${selectedEntries.length}件を削除しました')),
      );
    }
  }

  Future<void> _openTagManagement() async {
    final client = _client;
    if (client == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => WebTagManagementPage(client: client),
      ),
    );
    if (!mounted) return;
    await _refreshHomeEntries(force: true);
    await _loadEntries(resetPage: false);
  }

  Future<void> _importUrlToCurrentFolder() async {
    final folderRaw = _urlImportTargetFolderRaw();
    if (folderRaw == null || folderRaw.isEmpty) {
      return;
    }

    final request = await WebUrlImportSheet.show(
      context,
      folderName: _currentFolderLabel(folderRaw),
    );
    if (request == null || !request.hasAnySource) {
      return;
    }

    final result = await _startUrlImport(
      workingStatus: 'URL 取り込みを実行中...',
      isHitomi: false,
      submit: (client, requestId) => client.downloadUrl(
        requestId: requestId,
        folderRaw: folderRaw,
        sourceUrl: request.sourceUrl,
        options: request.options,
        importMetadata: request.importMetadata,
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    await _finishUrlImport(result);
  }

  Future<void> _finishUrlImport(WebRemoteUrlImportResult result) async {
    await _refreshHomeEntries(force: true);
    await _loadEntries();
    if (!mounted) {
      return;
    }

    final failureDetail = _formatUrlImportFailureDetail(result.failureSummary);
    final message =
        'URL 取り込み完了: 追加 ${result.importedCount} 件 / '
        '整理 ${result.organizedCount} 件 / '
        'スキップ ${result.skippedCount} 件 / '
        '失敗 ${result.failedCount} 件'
        '${failureDetail == null ? '' : ' / 原因: $failureDetail'}';
    setState(() {
      _statusMessage = message;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _organizeCurrentFolder() async {
    final folderRaw = _selectedFolderRaw?.trim();
    if (folderRaw == null || folderRaw.isEmpty) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('現在フォルダを整理'),
          content: Text('ホストに整理を依頼します。\n\n$folderRaw'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('整理する'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) {
      return;
    }

    final result = await _runRemoteAction<WebRemoteOrganizeResult>(
      workingStatus: 'フォルダ整理を実行中...',
      action: (client) => client.organizeLibrary(folderRaw),
    );
    if (result == null || !mounted) {
      return;
    }

    await _refreshHomeEntries(force: true);
    await _loadEntries();
    if (!mounted) {
      return;
    }

    final message =
        '整理完了: 移動 ${result.movedCount} 件 / '
        '再スキャン ${result.rescannedCount} 件';
    setState(() {
      _statusMessage = message;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _requestRescanCurrentFolder() async {
    final folderRaw = _selectedFolderRaw?.trim();

    final completed = await _runRemoteAction<bool>(
      workingStatus: folderRaw == null || folderRaw.isEmpty
          ? 'ホスト全体を再スキャン中...'
          : '現在フォルダを再スキャン中...',
      action: (client) async {
        await client.requestRescan(folderRaw: folderRaw);
        return true;
      },
    );
    if (completed != true || !mounted) {
      return;
    }

    await _refreshHomeEntries(force: true);
    await _loadEntries();
    if (!mounted) {
      return;
    }

    final message = folderRaw == null || folderRaw.isEmpty
        ? '再スキャンを完了しました'
        : '現在フォルダの再スキャンを完了しました';
    setState(() {
      _statusMessage = message;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _buildHitomiSearchPane() {
    final busy = _actionBusy || _hitomiImporting;
    final selected = _hitomiSelectedResults.length;
    final searchButton = _hitomiSearching ? null : _runHitomiSearch;
    // Once works are chosen, importing them is the main action.
    final search = selected == 0
        ? FilledButton.icon(
            onPressed: searchButton,
            icon: const Icon(Icons.search),
            label: const Text('検索'),
          )
        : OutlinedButton.icon(
            onPressed: searchButton,
            icon: const Icon(Icons.search),
            label: const Text('検索'),
          );
    final error = _hitomiSearchErrorMessage;
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final insets = context.pageInsets(constraints.maxWidth);
              final width = max(0.0, constraints.maxWidth - insets.horizontal);
              final phone = constraints.maxWidth < Breakpoint.medium;
              return CustomScrollView(
                key: ValueKey<int>(_hitomiSearchPage),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      insets.left,
                      Space.x8,
                      insets.right,
                      Space.x8,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          if (phone) ...<Widget>[
                            _buildHitomiSearchField(),
                            const SizedBox(height: Space.x8),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: <Widget>[
                                Expanded(child: _buildHitomiOrderingDropdown()),
                                const SizedBox(width: Space.x8),
                                search,
                              ],
                            ),
                          ] else
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: <Widget>[
                                Expanded(child: _buildHitomiSearchField()),
                                const SizedBox(width: Space.x8),
                                SizedBox(
                                  width: 190,
                                  child: _buildHitomiOrderingDropdown(),
                                ),
                                const SizedBox(width: Space.x8),
                                search,
                              ],
                            ),
                          if (_hitomiSearching)
                            const Padding(
                              padding: EdgeInsets.only(top: Space.x8),
                              child: LinearProgressIndicator(),
                            ),
                          if (_hitomiSearchResults.isNotEmpty) ...[
                            const SizedBox(height: Space.x8),
                            HitomiSearchPager(
                              page: _hitomiSearchPage,
                              pageSize: _browserPageSize,
                              itemCount: _hitomiSearchResults.length,
                              total: _hitomiSearchTotal,
                              onPageChanged: _hitomiSearching
                                  ? null
                                  : _loadHitomiSearchPage,
                            ),
                            if (error != null)
                              Text(
                                error,
                                style: TextStyle(color: context.colors.danger),
                              ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: busy ? null : _selectNewHitomiResults,
                                child: const Text('このページの未取り込みを選択'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (_hitomiSearchResults.isEmpty)
                    SliverToBoxAdapter(child: _buildHitomiSearchMessage())
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        insets.left,
                        0,
                        insets.right,
                        insets.bottom,
                      ),
                      sliver: SliverGrid.builder(
                        gridDelegate: CoverTile.gridDelegate(
                          context,
                          width,
                          footer: minTarget,
                        ),
                        itemCount: _hitomiSearchResults.length,
                        itemBuilder: (_, index) =>
                            _buildHitomiResultCard(_hitomiSearchResults[index]),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        if (selected > 0)
          Material(
            color: context.colors.surface,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: context.pageMargin,
                vertical: Space.x12,
              ),
              child: Row(
                children: [
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(_hitomiSelectedResults.clear),
                    child: const Text('選択解除'),
                  ),
                  const SizedBox(width: Space.x8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: busy || _urlImportTargetFolderRaw() == null
                          ? null
                          : () => _importHitomiResults(
                              _hitomiSelectedResults.values.toList(),
                            ),
                      icon: const Icon(Icons.download_outlined),
                      label: Text('$selected件を一括取り込み'),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  void _selectNewHitomiResults() => setState(() {
    for (final result in _hitomiSearchResults) {
      if (!_hitomiImportedIds.contains(result.galleryId)) {
        _hitomiSelectedResults[result.galleryId] = result;
      }
    }
  });

  Widget _buildHitomiSearchField() {
    return HitomiSearchField<String>(
      controller: _hitomiSearchController,
      focusNode: _hitomiSearchFocusNode,
      suggestions: _hitomiSuggestionsFor,
      queryFor: (value) => value,
      labelFor: (value) => value.replaceAll('_', ' '),
      onSearch: _runHitomiSearch,
    );
  }

  Iterable<String> _hitomiSuggestionsFor(String token) {
    final values = <String>{
      'language:japanese',
      'language:english',
      'type:doujinshi',
      'type:manga',
      'type:cg',
      'type:gamecg',
      'type:imageset',
      for (final result in _hitomiSearchResults) ...[
        for (final value in result.artists) 'artist:${_hitomiTerm(value)}',
        for (final value in result.groups) 'group:${_hitomiTerm(value)}',
        for (final value in result.series) 'series:${_hitomiTerm(value)}',
        for (final value in result.characters) 'character:${_hitomiTerm(value)}',
        for (final value in result.tags) 'tag:${_hitomiTerm(value)}',
      ],
    };
    return values.where((value) => value.contains(token)).take(20);
  }

  Widget _buildHitomiOrderingDropdown() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _hitomiSearchController,
      builder: (context, value, child) {
        final selectedOrdering = _selectedHitomiOrderingQuery();
        return LabeledField(label: '並び順', child: DropdownButtonFormField<String>(
          key: ValueKey<String>(selectedOrdering),
          initialValue: selectedOrdering,
          isExpanded: true,
          style: TextStyle(color: context.colors.text),
          decoration: const InputDecoration(
            contentPadding: EdgeInsets.symmetric(horizontal: Space.x12, vertical: Space.x12),
          ),
          items: const <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: 'orderby:date orderbykey:added',
              child: Text('Date Added'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:datepublished',
              child: Text('Date Published'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:today',
              child: Text('Popular: Today'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:week',
              child: Text('Popular: Week'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:month',
              child: Text('Popular: Month'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:popular orderbykey:year',
              child: Text('Popular: Year'),
            ),
            DropdownMenuItem<String>(
              value: 'orderby:random',
              child: Text('Random'),
            ),
          ],
          onChanged: (query) {
            if (query == null) return;
            setState(() => _setHitomiOrderingQuery(query));
          },
        ));
      },
    );
  }

  Widget _buildHitomiSearchMessage() {
    if (_hitomiSearching) {
      return _buildCenteredMessage(Icons.search, '検索結果を読み込み中…');
    }
    if (_hitomiSearchErrorMessage case final error?) {
      return _buildCenteredMessage(Icons.error_outline, error);
    }
    return _buildCenteredMessage(
      Icons.search,
      _hitomiSubmittedQuery.isEmpty
          ? '検索タグを入力してください。'
          : '条件に一致する作品がありませんでした。',
    );
  }

  Widget _buildHitomiResultCard(WebHitomiSearchResult result) {
    final id = result.galleryId;
    final imported = _hitomiImportedIds.contains(id);
    final busy = _actionBusy || _hitomiImporting;
    final selected = _hitomiSelectedResults.containsKey(id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CoverTile(
            cover: _HitomiThumbnail(
              key: ValueKey<int>(id),
              client: _client,
              galleryId: id,
            ),
            title: result.title,
            subtitle: _hitomiResultSubtitle(result),
            checked: imported ? null : selected,
            semanticLabel: imported ? null : '選択',
            onTap: imported || busy
                ? null
                : () => setState(() {
                    if (selected) {
                      _hitomiSelectedResults.remove(id);
                    } else {
                      _hitomiSelectedResults[id] = result;
                    }
                  }),
          ),
        ),
        SizedBox(
          height: minTarget,
          child: Row(
            children: [
              Expanded(
                child: imported
                    ? Row(
                        children: [
                          Icon(
                            Icons.check,
                            size: IconSize.x20,
                            color: context.colors.success,
                          ),
                          const SizedBox(width: Space.x4),
                          Flexible(
                            child: Text(
                              '取り込み済み',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.text.labelMedium?.copyWith(
                                color: context.colors.success,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      )
                    : OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.x4,
                          ),
                        ),
                        onPressed: _urlImportTargetFolderRaw() == null || busy
                            ? null
                            : () => _importHitomiResults([result]),
                        child: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('取り込み'),
                        ),
                      ),
              ),
              _buildHitomiResultMenu(result),
            ],
          ),
        ),
      ],
    );
  }

  /// The work's own page, and its tags as further search terms.
  Widget _buildHitomiResultMenu(WebHitomiSearchResult result) {
    final tags = <({String prefix, String value})>[
      for (final value in result.artists.take(2))
        (prefix: 'artist', value: value),
      for (final value in result.groups.take(2))
        (prefix: 'group', value: value),
      for (final value in result.series.take(2))
        (prefix: 'series', value: value),
      for (final value in result.characters.take(2))
        (prefix: 'character', value: value),
      for (final value in result.tags.take(8)) (prefix: 'tag', value: value),
    ];
    return PopupMenuButton<VoidCallback>(
      tooltip: '作品ページとタグ',
      icon: const Icon(Icons.more_horiz),
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        PopupMenuItem(
          value: () => html.window.open(result.galleryUrl, '_blank'),
          child: const Row(
            children: [
              Icon(Icons.open_in_new),
              SizedBox(width: Space.x12),
              Expanded(child: Text('作品ページを開く')),
            ],
          ),
        ),
        if (tags.isNotEmpty) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
            enabled: false,
            child: Text('検索条件に加える', style: context.text.bodySmall),
          ),
        ],
        for (final tag in tags)
          PopupMenuItem(
            value: () => _appendHitomiSearchTerm(
              '${tag.prefix}:${_hitomiTerm(tag.value)}',
            ),
            child: Text('${tag.prefix}: ${tag.value}'),
          ),
      ],
    );
  }

  String _hitomiResultSubtitle(WebHitomiSearchResult result) {
    final parts = <String>[
      if (result.artists.isNotEmpty) result.artists.join('、'),
      if (result.type?.isNotEmpty == true) result.type!,
      if (result.language?.isNotEmpty == true) result.language!,
      if (result.date?.isNotEmpty == true) result.date!,
      '#${result.galleryId}',
    ];
    return parts.join(' / ');
  }

  void _appendHitomiSearchTerm(String term) {
    final text = _hitomiSearchController.text.trim();
    if (text.split(RegExp(r'\s+')).contains(term)) return;
    final next = text.isEmpty ? '$term ' : '$text $term ';
    _hitomiSearchController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  Widget _buildCenteredMessage(IconData icon, String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.x24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: IconSize.x24),
            const SizedBox(height: Space.x12),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  static const _surfaces = <({IconData icon, IconData selectedIcon, String label})>[
    (icon: Icons.home_outlined, selectedIcon: Icons.home, label: 'ホーム'),
    (
      icon: Icons.picture_as_pdf_outlined,
      selectedIcon: Icons.picture_as_pdf,
      label: 'PDF一覧',
    ),
    (
      icon: Icons.travel_explore_outlined,
      selectedIcon: Icons.travel_explore,
      label: '検索ページ',
    ),
    (icon: Icons.menu, selectedIcon: Icons.menu, label: 'メニュー'),
  ];

  @override
  Widget build(BuildContext context) {
    return _WebGamepadNavigationShell(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final showSidebar = width >= Breakpoint.xlarge;
          final showTabs = width < Breakpoint.medium;
          final splitView = showSidebar;
          final canImportUrl =
              _canAccessUrlImport &&
              !_isConnecting &&
              !_isLoading &&
              !_actionBusy;
          final keyboardVisible = MediaQuery.of(context).viewInsets.bottom > 0;
          final mainContent = switch (_surface) {
            _WebRemoteSurface.home => _buildHomePane(),
            _WebRemoteSurface.hitomiSearch => _buildHitomiSearchPane(),
            _WebRemoteSurface.menu => _buildMenuPane(canImportUrl),
            _WebRemoteSurface.browse => Row(
              children: [
                Expanded(child: _buildBrowserPane(splitView)),
                if (splitView &&
                    _showBrowserInspector &&
                    _selectedEntry != null &&
                    !_selectedEntry!.isFolder &&
                    _client != null) ...[
                  const VerticalDivider(width: 1),
                  SizedBox(
                    width: Pane.detail,
                    child: _buildDetailPane(),
                  ),
                ],
              ],
            ),
          };

          return Scaffold(
            resizeToAvoidBottomInset: true,
            appBar: _buildAppBar(canImportUrl),
            bottomNavigationBar: showTabs && !keyboardVisible
                ? NavigationBar(
                    selectedIndex: _surface.index,
                    onDestinationSelected: (index) =>
                        _selectSurface(_WebRemoteSurface.values[index]),
                    destinations: [
                      for (final surface in _surfaces)
                        NavigationDestination(
                          icon: Icon(surface.icon),
                          selectedIcon: Icon(surface.selectedIcon),
                          label: surface.label,
                        ),
                    ],
                  )
                : null,
            body: SafeArea(
              child: Row(
                children: <Widget>[
                  if (showSidebar)
                    SizedBox(
                      width: Pane.sidebar,
                      child: RepaintBoundary(
                        child: _buildSidebar(canImportUrl),
                      ),
                    )
                  else if (!showTabs)
                    NavigationRail(
                      scrollable: true,
                      selectedIndex: _surface.index,
                      onDestinationSelected: (index) =>
                          _selectSurface(_WebRemoteSurface.values[index]),
                      destinations: [
                        for (final surface in _surfaces)
                          NavigationRailDestination(
                            icon: Icon(surface.icon),
                            selectedIcon: Icon(surface.selectedIcon),
                            label: Text(surface.label),
                          ),
                      ],
                    ),
                  if (!showTabs) const VerticalDivider(width: 1),
                  Expanded(
                    child: RepaintBoundary(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (_urlImportTracker != null)
                            _buildUrlImportProgress(),
                          Flexible(child: mainContent),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(bool canImportUrl) {
    final browsing = _surface == _WebRemoteSurface.browse;
    final bar = AppBar(
      toolbarHeight: 64,
      titleSpacing: context.pageMargin,
      title: Builder(
        builder: (context) => Text(
          _surfaces[_surface.index].label,
          style: context.text.titleLarge,
        ),
      ),
      actions: <Widget>[
        if (_isConnecting || _isLoading || _actionBusy)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: Space.x8),
            child: Center(
              child: SizedBox.square(
                dimension: IconSize.x20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: '処理中',
                ),
              ),
            ),
          ),
        if (_surface == _WebRemoteSurface.home) ...[
          IconButton(
            tooltip: 'ライブラリを検索',
            onPressed: _client == null ? null : _openLibrarySearch,
            icon: const Icon(Icons.search),
          ),
          IconButton(
            tooltip: 'URL取り込み',
            onPressed: canImportUrl ? _importUrlToCurrentFolder : null,
            icon: const Icon(Icons.download_outlined),
          ),
        ],
        if (browsing && _bulkSelectionMode)
          IconButton(
            tooltip: '${_bulkSelectedEntries.length}件を削除',
            color: context.colors.danger,
            onPressed: _bulkSelectedEntries.isEmpty || _actionBusy
                ? null
                : _deleteSelectedEntries,
            icon: const Icon(Icons.delete_outline),
          ),
        if (browsing) ...[
          if (!_bulkSelectionMode)
            IconButton(
              tooltip: _browserSearchVisible ? '検索を閉じる' : 'ライブラリを検索',
              isSelected: _browserSearchVisible,
              onPressed: _toggleBrowserSearch,
              icon: const Icon(Icons.search),
              selectedIcon: const Icon(Icons.search_off),
            ),
          IconButton(
            tooltip: _bulkSelectionMode ? '選択を終了' : '複数選択',
            isSelected: _bulkSelectionMode,
            onPressed: _actionBusy ? null : _toggleBulkSelectionMode,
            icon: Icon(_bulkSelectionMode ? Icons.close : Icons.checklist),
          ),
          if (!_bulkSelectionMode) _buildBrowserMenu(),
        ],
        const SizedBox(width: Space.x4),
      ],
    );
    // The cover at the top of the home screen continues up into the bar.
    return _surface == _WebRemoteSurface.home && _homeResume != null
        ? PreferredSize(
            preferredSize: bar.preferredSize,
            child: ReaderTheme(child: bar),
          )
        : bar;
  }

  _WebHomeResumeData? get _homeResume =>
      _client == null ? null : _buildHomeResumeData(_homeEntries);

  bool get _browserSearchVisible =>
      _browserSearchOpen ||
      _searchController.text.trim().isNotEmpty ||
      _browserTagFilters.isNotEmpty;

  /// Closing also drops the conditions, so no hidden filter stays behind.
  void _toggleBrowserSearch() {
    final close = _browserSearchVisible;
    final filtered =
        _searchController.text.trim().isNotEmpty ||
        _browserTagFilters.isNotEmpty;
    setState(() {
      _browserSearchOpen = !close;
      if (close) {
        _searchController.clear();
        _browserTagFilters.clear();
      }
    });
    if (close && filtered) unawaited(_loadEntries());
  }

  void _openLibrarySearch() {
    setState(() => _browserSearchOpen = true);
    _selectSurface(_WebRemoteSurface.browse);
  }

  Widget _buildBrowserMenu() {
    final folder = _selectedFolderRaw;
    final root = _libraryRoot?.raw;
    final parent = folder == null ? null : _parentFolderWithinLibrary(folder);
    final actions = <(IconData, String, VoidCallback?)>[
      if (folder != null && root != null && !_isSamePath(folder, root))
        (Icons.home_outlined, 'ライブラリ直下', () => _selectFolder(root)),
      if (parent != null)
        (Icons.arrow_upward, '親フォルダ', () => _selectFolder(parent)),
      if (_canAccessUrlImport)
        (Icons.download_outlined, 'URL取り込み', _importUrlToCurrentFolder),
      if (_client != null && folder != null)
        (Icons.auto_fix_high_outlined, 'フォルダを整理', _organizeCurrentFolder),
      if (_client != null)
        (Icons.refresh, '再スキャン', _requestRescanCurrentFolder),
    ];
    return PopupMenuButton<VoidCallback>(
      tooltip: '表示とフォルダの操作',
      icon: const Icon(Icons.more_horiz),
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        for (final mode in _WebBrowserDisplayMode.values)
          CheckedPopupMenuItem(
            value: () => _setBrowserDisplayMode(mode),
            checked: _browserDisplayMode == mode,
            child: Text(mode.label),
          ),
        const PopupMenuDivider(),
        for (final (icon, label, onPressed) in actions)
          PopupMenuItem(
            value: onPressed,
            enabled: !_actionBusy,
            child: Row(
              children: [
                Icon(icon, color: context.colors.textSub),
                const SizedBox(width: Space.x12),
                Expanded(child: Text(label)),
              ],
            ),
          ),
      ],
    );
  }

  void _openGeneratedGallery({bool startGeneration = false}) {
    final client = _client;
    if (client == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GeneratedGalleryPage(
          baseUrl: client.baseUrl,
          token: client.authToken,
          startGeneration: startGeneration,
        ),
      ),
    );
  }

  void _selectSurface(_WebRemoteSurface surface) {
    if (_surface == surface && _browseMyListKind == null) return;
    // The list is only fetched on demand, so the first visit has to load it.
    final reload =
        surface == _WebRemoteSurface.browse &&
        (_browseMyListKind != null || (_entries.isEmpty && !_isLoading));
    setState(() {
      _surface = surface;
      if (surface == _WebRemoteSurface.home) {
        _homeMyListShuffleSeed = Random().nextInt(1 << 30);
      }
      if (surface != _WebRemoteSurface.hitomiSearch) {
        _browseMyListKind = null;
      }
    });
    if (reload) unawaited(_loadEntries());
  }

  Widget _buildSidebar(bool canImportUrl) {
    final entries = <(IconData, String, VoidCallback?, bool)>[
      for (final (index, surface) in _surfaces.indexed)
        if (index != _WebRemoteSurface.menu.index)
          (
            _surface.index == index ? surface.selectedIcon : surface.icon,
            surface.label,
            () => _selectSurface(_WebRemoteSurface.values[index]),
            _surface.index == index,
          ),
      (
        Icons.auto_awesome_outlined,
        '画像生成',
        _client == null
            ? null
            : () => _openGeneratedGallery(startGeneration: true),
        false,
      ),
      (
        Icons.collections_outlined,
        '生成画像',
        _client == null ? null : _openGeneratedGallery,
        false,
      ),
      (
        Icons.sell_outlined,
        'タグ管理',
        _client == null || _actionBusy ? null : _openTagManagement,
        false,
      ),
    ];
    return Material(
      color: context.colors.bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(Space.x12),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.x12,
                    Space.x8,
                    Space.x12,
                    Space.x16,
                  ),
                  child: Text('紙魚', style: context.text.titleMedium),
                ),
                for (final (icon, label, onTap, selected) in entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Space.x4),
                    child: ListTile(
                      selected: selected,
                      enabled: onTap != null,
                      leading: Icon(icon),
                      title: Text(label),
                      onTap: onTap,
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(Space.x12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  onPressed: canImportUrl ? _importUrlToCurrentFolder : null,
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('URL取り込み'),
                ),
                const SizedBox(height: Space.x8),
                ListTile(
                  selected: _surface == _WebRemoteSurface.menu,
                  leading: const Icon(Icons.folder_outlined),
                  title: const Text('フォルダと接続'),
                  onTap: () => _selectSurface(_WebRemoteSurface.menu),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuPane(bool canImportUrl) {
    final connected = _client != null;
    final home = _homeEntries.isEmpty ? null : _home;
    final total = home?.total ?? 0;
    final unread = home?.unreadCount ?? 0;
    return LayoutBuilder(
      builder: (context, constraints) => ListView(
        padding: EdgeInsets.symmetric(
          horizontal: max(
            context.pageMargin,
            (constraints.maxWidth - Breakpoint.large) / 2,
          ),
          vertical: Space.x8,
        ),
        children: <Widget>[
          MenuTiles(
            children: [
              MenuTile(
                icon: Icons.download_outlined,
                label: 'URL取り込み',
                onTap: canImportUrl ? _importUrlToCurrentFolder : null,
              ),
              MenuTile(
                icon: Icons.auto_awesome_outlined,
                label: '画像生成',
                onTap: connected
                    ? () => _openGeneratedGallery(startGeneration: true)
                    : null,
              ),
              MenuTile(
                icon: Icons.collections_outlined,
                label: '生成画像',
                onTap: connected ? _openGeneratedGallery : null,
              ),
              MenuTile(
                icon: Icons.sell_outlined,
                label: 'タグ管理',
                onTap: connected && !_actionBusy ? _openTagManagement : null,
              ),
            ],
          ),
          const SizedBox(height: Space.x24),
          const SectionTitle('フォルダ'),
          if (_folders.isEmpty)
            Text(
              '接続後に閲覧可能なフォルダを表示します。',
              style: context.text.bodySmall,
            )
          else
            RowGroup(
              children: [
                for (final folder in _folders)
                  MenuRow(
                    icon: Icons.folder_outlined,
                    title: folder.displayName,
                    subtitle: folder.lastScannedAt == null
                        ? folder.raw
                        : '最終更新 ${_formatDateTime(folder.lastScannedAt)}',
                    trailing:
                        _selectedFolderRaw != null &&
                            _isPathWithin(_selectedFolderRaw!, folder.raw)
                        ? Icon(
                            Icons.check,
                            color: context.colors.primaryText,
                            semanticLabel: '表示中',
                          )
                        : null,
                    onTap: () => _selectFolder(folder.raw),
                  ),
              ],
            ),
          if (home != null) ...[
            const SizedBox(height: Space.x24),
            const SectionTitle('ライブラリ'),
            Wrap(
              spacing: Space.x32,
              runSpacing: Space.x12,
              children: <Widget>[
                for (final (label, value) in [
                  ('総PDF数', total),
                  ('未読', unread),
                  ('既読', total - unread),
                  ('7日以内', home.recentCount),
                ])
                  MergeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label, style: context.text.bodySmall),
                        Text('$value', style: context.text.titleLarge),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: Space.x24),
          const SectionTitle('ライブラリの手入れ'),
          RowGroup(
            children: [
              MenuRow(
                icon: Icons.auto_fix_high_outlined,
                title: 'フォルダを整理',
                subtitle: _selectedFolderRaw == null
                    ? null
                    : _folderName(_selectedFolderRaw!),
                onTap: !connected || _selectedFolderRaw == null || _actionBusy
                    ? null
                    : _organizeCurrentFolder,
              ),
              MenuRow(
                icon: Icons.document_scanner_outlined,
                title: '再スキャン',
                onTap: !connected || _actionBusy
                    ? null
                    : _requestRescanCurrentFolder,
              ),
              MenuRow(
                icon: Icons.refresh,
                title: 'ホームを更新',
                onTap: !connected || _homeLoading || _isConnecting || _actionBusy
                    ? null
                    : () => _refreshHomeEntries(force: true),
              ),
            ],
          ),
          const SizedBox(height: Space.x24),
          const SectionTitle('接続'),
          RowGroup(
            children: [
              Padding(
                padding: const EdgeInsets.all(Space.x16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _errorMessage != null
                          ? Icons.error_outline
                          : connected
                          ? Icons.check_circle_outline
                          : Icons.info_outline,
                      color: _errorMessage != null
                          ? context.colors.danger
                          : connected
                          ? context.colors.success
                          : context.colors.textSub,
                    ),
                    const SizedBox(width: Space.x12),
                    Expanded(
                      child: Text(
                        _errorMessage ??
                            _statusMessage ??
                            'API URL とトークンを設定すると、iPhone などのブラウザから閲覧できます',
                        style: TextStyle(
                          color: _errorMessage == null
                              ? null
                              : context.colors.danger,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              ExpansionTile(
                // Open until the first connection succeeds, then out of the way.
                key: ValueKey(_client == null),
                initiallyExpanded: _client == null,
                maintainState: true,
                tilePadding: const EdgeInsets.symmetric(horizontal: Space.x16),
                childrenPadding: const EdgeInsets.all(Space.x16),
                leading: const Icon(Icons.link),
                title: const Text('接続設定'),
                children: [
                  LabeledField(
                    label: 'API URL',
                    child: TextField(
                      controller: _apiController,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        label: FieldLabel('API URL'),
                        hintText: 'http://192.168.1.10:8000',
                      ),
                    ),
                  ),
                  const SizedBox(height: Space.x24),
                  LabeledField(
                    label: 'Bearer Token',
                    child: TextField(
                      controller: _tokenController,
                      decoration: const InputDecoration(
                        label: FieldLabel('Bearer Token'),
                        hintText: 'change-this-token',
                      ),
                    ),
                  ),
                  const SizedBox(height: Space.x16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _isConnecting ? null : _saveAndConnect,
                      child: Text(_isConnecting ? '接続中…' : '保存して接続'),
                    ),
                  ),
                ],
              ),
              ExpansionTile(
                tilePadding: const EdgeInsets.symmetric(horizontal: Space.x16),
                childrenPadding: const EdgeInsets.fromLTRB(
                  Space.x16,
                  0,
                  Space.x16,
                  Space.x8,
                ),
                leading: const Icon(Icons.info_outline),
                title: const Text('Web の注意点'),
                subtitle: Text('版 $_webViewerVersion'),
                children: _buildUnsupportedFeatures(),
              ),
            ],
          ),
          const SizedBox(height: Space.x24),
        ],
      ),
    );
  }

  DateTime _addedAtForEntry(WebRemoteEntry entry) {
    return (entry.stats?.addedAt ?? entry.modifiedAt ?? DateTime.now())
        .toLocal();
  }

  int _viewCountForEntry(WebRemoteEntry entry) {
    final recordedCount = entry.stats?.viewCount ?? 0;
    return _hasReadingProgressForEntry(entry)
        ? (recordedCount < 1 ? 1 : recordedCount)
        : recordedCount;
  }

  bool _hasReadingProgressForEntry(WebRemoteEntry entry) {
    return _recentActivityForEntry(entry) != null;
  }

  bool _isUnreadEntry(WebRemoteEntry entry) {
    return _viewCountForEntry(entry) == 0 &&
        !_hasReadingProgressForEntry(entry);
  }

  DateTime? _lastViewedAtForEntry(WebRemoteEntry entry) {
    return entry.stats?.lastViewedAt?.toLocal() ??
        _recentActivityForEntry(entry)?.lastReadAt.toLocal();
  }

  ReadingProgressEntry? _recentActivityForEntry(WebRemoteEntry entry) {
    return _homeRecentActivityById[entry.stableId];
  }

  List<WebRemoteEntry> _recentlyViewedEntries(List<WebRemoteEntry> entries, {int? limit}) {
    final recentActivityById = _homeRecentActivityById;
    final selected = entries.where((entry) => recentActivityById.containsKey(entry.stableId));
    int compare(WebRemoteEntry left, WebRemoteEntry right) {
        final rightViewed =
            recentActivityById[right.stableId]?.lastReadAt ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final leftViewed =
            recentActivityById[left.stableId]?.lastReadAt ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return rightViewed.compareTo(leftViewed);
      }
    return limit == null ? (selected.toList()..sort(compare)) : webTopEntries(selected, limit, compare);
  }

  _WebHomeResumeData? _buildHomeResumeData(List<WebRemoteEntry> entries) {
    final recentlyViewed = _recentlyViewedEntries(entries.where((entry) {
      final activity = _recentActivityForEntry(entry);
      return activity != null && ReadingProgressService.shouldShowContinueCard(activity);
    }).toList(), limit: 1);
    for (final entry in recentlyViewed) {
      final activity = _recentActivityForEntry(entry);
      if (activity == null ||
          !ReadingProgressService.shouldShowContinueCard(activity)) {
        continue;
      }
      return _WebHomeResumeData(entry: entry, activity: activity);
    }
    return null;
  }

  Widget _buildHomeRatingSection(List<WebRemoteEntry> entries) {
    final rating = _homeRatingShelfRating;
    final ratingEntries =
        webTopEntries(entries.where((entry) => _ratingForEntry(entry) == rating), 12,
            (left, right) =>
                _addedAtForEntry(right).compareTo(_addedAtForEntry(left)),
          );

    return _WebHomeSection(
      section: _WebHomeSectionData(
        title: '評価別',
        subtitle: '選択した評価のPDFを表示します。',
        entries: ratingEntries.take(12).toList(growable: false),
        emptyMessage: '評価$ratingのPDFはまだありません。',
      ),
      client: _client,
      isUnread: _isUnreadEntry,
      trailing: _buildRatingFilter(),
      onOpen: _openPdfFromHome,
    );
  }

  List<_WebHomeSectionData> _buildHomeSections(List<WebRemoteEntry> entries) {
    final key = (entries, _homeRecentActivityById);
    if (_homeSectionsCacheKey == key) return _homeSectionsCache;
    _homeSectionsCacheKey = key;
    return _homeSectionsCache = _computeHomeSections(entries);
  }

  List<_WebHomeSectionData> _computeHomeSections(List<WebRemoteEntry> entries) {
    final recentActivityById = _homeRecentActivityById;
    final recentlyAdded = webTopEntries(entries, 10,
        (left, right) =>
            _addedAtForEntry(right).compareTo(_addedAtForEntry(left)),
      );
    final recentlyViewed = _recentlyViewedEntries(entries, limit: 10);
    final viewed = entries
        .where((entry) => !_isUnreadEntry(entry))
        .toList(growable: false);
    final frequentlyViewed = webTopEntries(viewed, 12, (left, right) {
        final countCompare = _viewCountForEntry(
          right,
        ).compareTo(_viewCountForEntry(left));
        if (countCompare != 0) {
          return countCompare;
        }
        final rightViewed =
            _lastViewedAtForEntry(right) ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final leftViewed =
            _lastViewedAtForEntry(left) ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return rightViewed.compareTo(leftViewed);
      });
    final lightlyViewed = webTopEntries(viewed, 12, (left, right) {
        final countCompare = _viewCountForEntry(
          left,
        ).compareTo(_viewCountForEntry(right));
        if (countCompare != 0) {
          return countCompare;
        }
        final leftViewed =
            _lastViewedAtForEntry(left) ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final rightViewed =
            _lastViewedAtForEntry(right) ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return leftViewed.compareTo(rightViewed);
      });
    final unread = webTopEntries(entries.where(_isUnreadEntry), 12,
        (left, right) =>
            _addedAtForEntry(right).compareTo(_addedAtForEntry(left)),
      );

    return <_WebHomeSectionData>[
      _WebHomeSectionData(
        title: '新着',
        subtitle: '最近ライブラリに追加された PDF です。',
        entries: recentlyAdded.take(10).toList(growable: false),
      ),
      _WebHomeSectionData(
        title: '最近閲覧',
        subtitle: '最近開いた PDF と閲覧ページを同期表示します。',
        entries: recentlyViewed.take(10).toList(growable: false),
        activityByStableId: recentActivityById,
        resumeFromActivity: true,
      ),
      _WebHomeSectionData(
        title: 'よく見る作品',
        subtitle: '閲覧回数の多い PDF をまとめています。',
        entries: frequentlyViewed.take(12).toList(growable: false),
      ),
      _WebHomeSectionData(
        title: '少しだけ見た作品',
        subtitle: '少数回だけ開いた PDF です。',
        entries: lightlyViewed.take(12).toList(growable: false),
      ),
      _WebHomeSectionData(
        title: '未読',
        subtitle: 'まだ開いていない PDF です。',
        entries: unread.take(12).toList(growable: false),
      ),
    ];
  }

  String _webHomeMyListLabel(_WebHomeMyListKind kind) {
    switch (kind) {
      case _WebHomeMyListKind.recentlyAdded:
        return '最近追加';
      case _WebHomeMyListKind.favorites:
        return 'お気に入り';
      case _WebHomeMyListKind.unread:
        return '未読';
      case _WebHomeMyListKind.bookmarks:
        return 'しおり';
      case _WebHomeMyListKind.recentlyViewed:
        return '最近閲覧';
      case _WebHomeMyListKind.rating:
        return '評価別';
    }
  }

  List<WebRemoteEntry> _webHomeMyListEntries(
    List<WebRemoteEntry> entries,
    _WebHomeMyListKind kind, {
    int? limit,
  }) {
    final selected = switch (kind) {
      _WebHomeMyListKind.recentlyAdded => entries.toList(growable: false),
      _WebHomeMyListKind.favorites =>
        entries.where(_isFavoriteEntry).toList(growable: false),
      _WebHomeMyListKind.unread =>
        entries.where(_isUnreadEntry).toList(growable: false),
      _WebHomeMyListKind.bookmarks =>
        entries
            .where(
              (entry) => _recentActivityForEntry(entry)?.isBookmarked == true,
            )
            .toList(growable: false),
      _WebHomeMyListKind.recentlyViewed => _recentlyViewedEntries(entries),
      _WebHomeMyListKind.rating =>
        entries
            .where((entry) => _ratingForEntry(entry) == _homeRatingShelfRating)
            .toList(growable: false),
    }.toList(growable: true);
    int compare(WebRemoteEntry left, WebRemoteEntry right) {
      if (kind == _WebHomeMyListKind.recentlyViewed ||
          kind == _WebHomeMyListKind.bookmarks) {
        final rightViewed = _recentSortDateForEntry(right);
        final leftViewed = _recentSortDateForEntry(left);
        if (rightViewed != null && leftViewed != null) {
          return rightViewed.compareTo(leftViewed);
        }
      }
      return _addedAtForEntry(right).compareTo(_addedAtForEntry(left));
    }
    return limit == null ? (selected..sort(compare)) : webTopEntries(selected, limit, compare);
  }

  Future<void> _openWebHomeMyListBrowse() async {
    final root = _libraryRoot?.raw;
    if (root == null || root.isEmpty) {
      return;
    }
    setState(() {
      _browseMyListKind = _homeMyListKind;
      _selectedFolderRaw = root;
      _selectedEntry = null;
      _searchController.clear();
      _browserTagFilters.clear();
      _surface = _WebRemoteSurface.browse;
    });
    await _loadEntries();
  }

  WebRemoteEntry _bookmarkSourceEntry(PdfRangeBookmark bookmark) => WebRemoteEntry(
    entryId: bookmark.mediaId,
    displayName: bookmark.sourceTitle,
    folderRaw: bookmark.folder,
    kind: 'pdf',
    mediaId: bookmark.mediaId,
    fullPath: bookmark.sourcePath,
    sizeBytes: null,
    modifiedAt: null,
    stats: null,
  );

  Future<Uint8List> _loadWebBookmarkCover(
    WebRemoteApiClient client,
    PdfRangeBookmark bookmark,
  ) async {
    final cover = await client.pdfRangeBookmarks.readThumbnail(bookmark);
    return cover ?? await client.fetchThumbnail(
      bookmark.mediaId, width: 320, height: 440, page: bookmark.firstPage,
    );
  }

  Future<void> _openWebBookmark(
    BuildContext routeContext,
    WebRemoteApiClient client,
    PdfRangeBookmark bookmark,
  ) async {
    await openSavedBookmark(
      routeContext,
      bookmark,
      loadPdf: () => client.pdfRangeBookmarks.readPdf(bookmark),
      openSource: !bookmark.sourceAvailable ? null : (readerContext) => _openPdfViewerPage(
        _bookmarkSourceEntry(bookmark),
        navigationContext: readerContext,
      ),
    );
    if (mounted && _client == client) setState(() => _rangeBookmarkShelfRevision++);
  }

  Widget _buildWebRangeBookmarkShelf(WebRemoteApiClient client) {
    final compact = MediaQuery.sizeOf(context).width < Breakpoint.medium;
    return PdfRangeBookmarkShelf(
      scope: (client, _homeLoadVersion, _rangeBookmarkShelfRevision),
      load: client.pdfRangeBookmarks.list,
      onOpenList: _openPdfRangeBookmarks,
      height: CoverTile.heightOf(context, _WebHomePdfCard.widthOf(compact)),
      itemBuilder: (context, bookmark) => _WebHomePdfCard(
        client: client,
        entry: WebRemoteEntry(
          entryId: bookmark.key,
          displayName: bookmark.title,
          folderRaw: bookmark.pageLabel,
          kind: 'pdf',
          mediaId: null,
          fullPath: null,
          sizeBytes: null,
          modifiedAt: null,
          stats: null,
        ),
        cover: BookmarkCover(
          key: ValueKey((bookmark.key, bookmark.hasCopy)),
          load: () => _loadWebBookmarkCover(client, bookmark),
        ),
        compact: compact,
        onTap: () => _openWebBookmark(context, client, bookmark),
      ),
    );
  }

  Future<void> _openPdfRangeBookmarks() async {
    final client = _client;
    if (client == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PdfRangeBookmarksPage(
          store: client.pdfRangeBookmarks,
          loadThumbnail: (bookmark) => _loadWebBookmarkCover(client, bookmark),
          onOpenBookmark: (listContext, bookmark) async {
            if (!mounted || _client != client) return false;
            await _openWebBookmark(listContext, client, bookmark);
            return true;
          },
        ),
      ),
    );
  }

  Widget _buildWebHomeMyListSection(List<WebRemoteEntry> entries) {
    final kind = _homeMyListKind;
    final listEntries = _webHomeMyListEntries(entries, kind,
      limit: kind == _WebHomeMyListKind.favorites || kind == _WebHomeMyListKind.rating ? null : 12,
    );
    if (kind == _WebHomeMyListKind.favorites ||
        kind == _WebHomeMyListKind.rating) {
      listEntries.shuffle(Random(_homeMyListShuffleSeed));
    }
    final label = _webHomeMyListLabel(kind);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionTitle(
          'マイリスト',
          onShowAll: listEntries.isEmpty ? null : _openWebHomeMyListBrowse,
        ),
        const SizedBox(height: Space.x8),
        SizedBox(
          height: context.chipRowHeight,
          child: ListView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            children: <Widget>[
              for (final option in _WebHomeMyListKind.values)
                Padding(
                  padding: const EdgeInsets.only(right: Space.x8),
                  child: Center(
                    child: ChoiceChip(
                      label: Text(_webHomeMyListLabel(option)),
                      selected: option == kind,
                      showCheckmark: false,
                      onSelected: (_) =>
                          setState(() => _homeMyListKind = option),
                    ),
                  ),
                ),
              if (kind == _WebHomeMyListKind.rating)
                Center(child: _buildRatingFilter()),
            ],
          ),
        ),
        const SizedBox(height: Space.x12),
        _WebHomeSection(
          section: _WebHomeSectionData(
            title: label,
            subtitle: '$labelの PDF を表示します。',
            entries: listEntries.take(12).toList(growable: false),
            activityByStableId: _homeRecentActivityById,
            resumeFromActivity:
                kind == _WebHomeMyListKind.recentlyViewed ||
                kind == _WebHomeMyListKind.bookmarks,
            emptyMessage: '$labelの PDF はまだありません。',
          ),
          client: _client,
          isUnread: _isUnreadEntry,
          onOpen: _openPdfFromHome,
          showHeader: false,
        ),
        if (_client case final client?) ...[
          const SizedBox(height: Space.x32),
          _buildWebRangeBookmarkShelf(client),
        ],
      ],
    );
  }

  Widget _buildRatingFilter() => SelectBox(child: DropdownButton<int>(
    style: context.text.bodyLarge,
    value: _homeRatingShelfRating,
    items: const [
      DropdownMenuItem(value: 5, child: Text('評価5')),
      DropdownMenuItem(value: 4, child: Text('評価4')),
      DropdownMenuItem(value: 3, child: Text('評価3')),
    ],
    onChanged: (value) {
      if (value == null || value == _homeRatingShelfRating) return;
      setState(() => _homeRatingShelfRating = value);
    },
  ));

  Future<void> _openPdfFromHome(
    WebRemoteEntry entry, {
    ReadingProgressEntry? activity,
    bool resumeFromActivity = false,
  }) async {
    activity ??= _recentActivityForEntry(entry);
    setState(() {
      _selectedEntry = entry;
    });
    await _openPdfViewerPage(
      entry,
      initialPage: resumeFromActivity ? activity?.currentPage : null,
    );
  }

  Widget _buildHomePane() {
    if (_client == null) {
      return SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: context.pageMargin),
        child: _buildInfoCard(
          Icons.link_off,
          'ホストに接続していません',
          'ホスト API に接続すると PDF ライブラリの概要を表示できます。',
          actions: [
            FilledButton(
              onPressed: () => _selectSurface(_WebRemoteSurface.menu),
              child: const Text('接続設定を開く'),
            ),
          ],
        ),
      );
    }

    final entries = _homeEntries;
    final resume = _buildHomeResumeData(entries);
    final sections = _buildHomeSections(
      entries,
    ).where((section) => section.entries.isNotEmpty).toList();

    return RefreshIndicator(
      onRefresh: () async {
        await _refreshHomeEntries(force: true);
        if (_searchController.text.trim().isEmpty) {
          await _loadEntries();
        }
      },
      child: LayoutBuilder(
        builder: (context, constraints) => ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          children: <Widget>[
            if (resume != null) _buildResumeHero(resume),
            Padding(
              padding: context.pageInsets(constraints.maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _buildHomeSectionsBelowHero(entries, sections),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResumeHero(_WebHomeResumeData resume) {
    Widget picture({required bool backdrop}) => _RemoteThumbnail(
      client: _client,
      entry: resume.entry,
      width: 360,
      height: 480,
      borderRadius: 0,
      fill: true,
      backdrop: backdrop,
    );
    final activity = resume.activity;
    return ResumeHero(
      cover: picture(backdrop: false),
      backdrop: picture(backdrop: true),
      title: _entryDisplayTitle(resume.entry),
      detail:
          '${activity.totalPages == null ? '' : '全${activity.totalPages}ページ · '}'
          '最終閲覧 ${_formatBrowseDateTime(activity.lastReadAt)}',
      progress: activity.progress,
      pageLabel: '${activity.currentPage}ページ',
      onResume: () => _openPdfFromHome(
        resume.entry,
        activity: activity,
        resumeFromActivity: true,
      ),
    );
  }

  List<Widget> _buildHomeSectionsBelowHero(
    List<WebRemoteEntry> entries,
    List<_WebHomeSectionData> sections,
  ) => <Widget>[
            if (_homeLoading && entries.isEmpty)
              const SkeletonGrid(label: 'ホームを読み込み中')
            else if (_homeErrorMessage != null && entries.isEmpty)
              _buildInfoCard(
                Icons.error_outline,
                'ホームを読み込めませんでした',
                _homeErrorMessage!,
                isError: true,
                actions: [
                  OutlinedButton.icon(
                    onPressed: () => _refreshHomeEntries(force: true),
                    icon: const Icon(Icons.refresh),
                    label: const Text('再試行'),
                  ),
                ],
              )
            else if (entries.isEmpty)
              _buildInfoCard(
                Icons.picture_as_pdf_outlined,
                'PDF がありません',
                '接続中のライブラリに、ホームへ表示できる PDF がまだありません。',
              )
            else ...<Widget>[
              for (final section in sections.take(2)) ...[
                _WebHomeSection(
                  section: section,
                  client: _client,
                  isUnread: _isUnreadEntry,
                  onOpen: _openPdfFromHome,
                  onShowAll: switch (section.title) {
                    '新着' => () => _showBrowseSorted(_WebBrowserSortMode.newest),
                    '最近閲覧' => () => _showBrowseSorted(
                      _WebBrowserSortMode.recentlyViewed,
                    ),
                    '未読' => () => _showBrowseSorted(_WebBrowserSortMode.unread),
                    _ => null,
                  },
                ),
                const SizedBox(height: Space.x24),
              ],
              Builder(builder: (_) => _buildWebHomeMyListSection(entries)),
              const SizedBox(height: Space.x24),
              Builder(builder: (_) => _buildHomeRatingSection(entries)),
              const SizedBox(height: Space.x24),
              for (final section in sections.skip(2)) ...[
                _WebHomeSection(
                  section: section,
                  client: _client,
                  isUnread: _isUnreadEntry,
                  onOpen: _openPdfFromHome,
                  onShowAll: switch (section.title) {
                    '新着' => () => _showBrowseSorted(_WebBrowserSortMode.newest),
                    '最近閲覧' => () => _showBrowseSorted(
                      _WebBrowserSortMode.recentlyViewed,
                    ),
                    '未読' => () => _showBrowseSorted(_WebBrowserSortMode.unread),
                    _ => null,
                  },
                ),
                const SizedBox(height: Space.x24),
              ],
            ],
  ];

  Future<void> _showBrowseSorted(_WebBrowserSortMode mode) async {
    _browserSortMode = mode;
    _searchController.clear();
    _browserTagFilters.clear();
    await _openBrowseAll();
  }

  Future<void> _openBrowseAll() async {
    setState(() {
      _surface = _WebRemoteSurface.browse;
      _browseMyListKind = null;
    });
    await _loadEntries();
  }

  Widget _buildBrowserPane(bool splitView) {
    final parentFolder = _selectedFolderRaw == null
        ? null
        : _parentFolderWithinLibrary(_selectedFolderRaw!);
    final currentFolderRaw = _selectedFolderRaw ?? _libraryRoot?.raw;
    return _buildList(
      splitView,
      currentFolderRaw: currentFolderRaw,
      parentFolder: parentFolder,
    );
  }

  Widget _buildBrowserControls({
    required String? currentFolderRaw,
    required String? parentFolder,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (_browserSearchVisible) ...[
        _PinnedBrowserSearchBar(
          searchController: _searchController,
          seriesSuggestions: _webSeriesSuggestions,
          isLoading: _isLoading,
          onSearch: _loadEntries,
        ),
        const SizedBox(height: Space.x8),
        Wrap(
          spacing: Space.x8,
          runSpacing: Space.x4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _isLoading || _browserTagsLoading || _client == null
                  ? null : _openBrowserTagPicker,
              icon: _browserTagsLoading
                  ? const SizedBox(width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.manage_search_outlined),
              label: Text(_browserTagsLoading ? 'タグを読み込み中…' : 'タグから探す'),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _searchController,
              builder: (context, value, child) {
                if (value.text.trim().isEmpty && _browserTagFilters.isEmpty) {
                  return const SizedBox.shrink();
                }
                return TextButton.icon(
                  onPressed: _isLoading || _browserTagsLoading
                      ? null
                      : () {
                          _searchController.clear();
                          setState(_browserTagFilters.clear);
                          unawaited(_loadEntries());
                        },
                  icon: const Icon(Icons.clear_all),
                  label: const Text('検索条件を全解除'),
                );
              },
            ),
            for (final tag in _browserTagFilters.values)
              InputChip(
                label: Text('${galleryTagCategoryLabels[tag.category]}: ${tag.name}'),
                onDeleted: _isLoading || _browserTagsLoading ? null : () {
                  setState(() => _browserTagFilters.remove(tag.category));
                  unawaited(_loadEntries());
                },
              ),
          ],
        ),
        const SizedBox(height: Space.x8),
        ],
        SizedBox(
          height: context.chipRowHeight,
          child: ListView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            children: [
              for (final mode in _WebBrowserSortMode.values)
                Padding(
                  padding: const EdgeInsets.only(right: Space.x8),
                  child: Center(
                    child: ChoiceChip(
                      label: Text(mode.label),
                      showCheckmark: false,
                      selected: _browserSortMode == mode,
                      onSelected: (_) => _setBrowserSortMode(mode),
                    ),
                  ),
                ),
              if (_folders.isNotEmpty)
                Center(
                  child: MenuAnchor(
                    menuChildren: [
                      for (final folder in _folders)
                        MenuItemButton(
                          onPressed: () => _selectFolder(folder.raw),
                          child: Text(folder.displayName),
                        ),
                      if (parentFolder != null)
                        MenuItemButton(
                          onPressed: () => _selectFolder(parentFolder),
                          child: const Text('親フォルダ'),
                        ),
                    ],
                    builder: (context, menu, _) => ActionChip(
                      tooltip: currentFolderRaw,
                      avatar: const Icon(Icons.folder_outlined),
                      label: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_currentFolderLabel(currentFolderRaw)),
                          const Icon(Icons.arrow_drop_down, size: IconSize.x20),
                        ],
                      ),
                      onPressed: () =>
                          menu.isOpen ? menu.close() : menu.open(),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(left: Space.x12),
                child: Center(
                  child: Text(
                    '$_entriesTotal件',
                    style: context.text.bodySmall,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildList(
    bool splitView, {
    required String? currentFolderRaw,
    required String? parentFolder,
  }) {
    final list = _browserDisplayMode == _WebBrowserDisplayMode.tile;
    final columns = _browserDisplayMode == _WebBrowserDisplayMode.threeUp
        ? 3
        : null;
    final controls = _buildBrowserControls(
      currentFolderRaw: currentFolderRaw,
      parentFolder: parentFolder,
    );
    final totalPages = _browserTotalPages(_entriesTotal);
    final pager = _entries.isEmpty || totalPages <= 1
        ? null
        : _buildBrowserPager(
            currentPage: _clampBrowserPage(totalPages),
            totalPages: totalPages,
          );

    return RefreshIndicator(
      onRefresh: _loadEntries,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final insets = context.pageInsets(constraints.maxWidth);
          final contentWidth = max(
            0.0,
            constraints.maxWidth - insets.horizontal,
          );
          final compact = contentWidth < Breakpoint.medium;
          final gap = compact ? Space.x12 : Space.x16;

          Widget item(BuildContext context, int index) {
            final entry = _entries[index];
            // Without the side pane nothing shows what the highlight refers to.
            final selected =
                splitView && _selectedEntry?.stableId == entry.stableId;
            final batchSelected = _bulkSelectedEntries.containsKey(
              entry.mediaId,
            );
            void onTap() => _bulkSelectionMode && !entry.isFolder
                ? _toggleBulkSelection(entry)
                : _handleEntryTap(entry, splitView: splitView);
            return !list
                ? CoverTile(
                    key: ValueKey<String>('cover-${entry.stableId}'),
                    cover: _CoverThumbnail(client: _client, entry: entry),
                    title: _entryDisplayTitle(entry),
                    subtitle: _folderName(entry.folderRaw),
                    badge: !entry.isFolder && _isUnreadEntry(entry)
                        ? '未読'
                        : null,
                    selected: selected,
                    checked: _bulkSelectionMode && !entry.isFolder
                        ? batchSelected
                        : null,
                    onTap: onTap,
                  )
                : _EntrySingleTileCard(
                    key: ValueKey<String>('tile-${entry.stableId}'),
                    client: _client,
                    entry: entry,
                    compact: compact,
                    selected: selected,
                    selectionMode: _bulkSelectionMode,
                    batchSelected: batchSelected,
                    onTap: onTap,
                    folderName: _folderName,
                  );
          }

          Widget box(Widget child, {double bottom = 0}) => SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              insets.top,
              insets.right,
              bottom,
            ),
            sliver: SliverToBoxAdapter(child: child),
          );

          return CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: <Widget>[
              SliverPadding(
                padding: EdgeInsets.fromLTRB(insets.left, 0, insets.right, 0),
                sliver: SliverToBoxAdapter(child: controls),
              ),
              if (_entries.isEmpty)
                box(
                  _isLoading
                      ? !list
                            ? SkeletonGrid(
                                maxExtent: contentWidth / (columns ?? 2) + 1,
                                aspectRatio: coverAspect,
                                count: 6,
                                label: '一覧を読み込み中',
                              )
                            : const SkeletonList(
                                coverWidth: 96,
                                coverHeight: 128,
                                label: '一覧を読み込み中',
                              )
                      : _errorMessage != null
                      ? _buildInfoCard(
                          Icons.error_outline,
                          '一覧を読み込めませんでした',
                          _errorMessage!,
                          isError: true,
                          actions: [
                            OutlinedButton.icon(
                              onPressed: _loadEntries,
                              icon: const Icon(Icons.refresh),
                              label: const Text('再試行'),
                            ),
                          ],
                        )
                      : _buildInfoCard(
                          Icons.search_off,
                          'この表示では項目が見つかりません。',
                          '検索条件を変えるか、別のフォルダを選んでください。',
                        ),
                )
              else
                SliverPadding(
                  padding: insets,
                  sliver: SliverGrid(
                    gridDelegate: !list
                        ? CoverTile.gridDelegate(
                            context,
                            contentWidth,
                            columns: columns,
                          )
                        : SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: contentWidth >= Breakpoint.large
                                ? 2
                                : 1,
                            mainAxisSpacing: gap,
                            crossAxisSpacing: gap,
                            mainAxisExtent: _EntrySingleTileCard.heightOf(
                              context,
                              compact,
                            ),
                          ),
                    delegate: SliverChildBuilderDelegate(
                      item,
                      childCount: _entries.length,
                    ),
                  ),
                ),
              if (pager != null) box(pager, bottom: insets.bottom),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDetailPane() {
    final entry = _selectedEntry!;
    return WebMediaDetailView(
      key: ValueKey(entry.stableId),
      client: _client!,
      entry: entry,
      isFavorite: _isFavoriteEntry(entry),
      onFavoriteChanged: (isFavorite) =>
          _setFavoriteForEntry(entry, isFavorite),
      rating: _ratingForEntry(entry),
      onRatingChanged: (rating) => _setRatingForEntry(entry, rating),
      onApplyTagQuery: _applyTagQuery,
      onRenameRequested: (name) => _renameEntry(entry, name),
      onDeleteRequested: () => _deleteEntry(entry),
      onOpenPdfViewerPage: entry.isPdf
          ? (page) => _openPdfViewerPage(entry, initialPage: page)
          : null,
      onClose: () => setState(() => _showBrowserInspector = false),
      inPane: true,
    );
  }

  Widget _buildInfoCard(
    IconData icon,
    String title,
    String message, {
    bool isError = false,
    List<Widget> actions = const [],
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.x32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Pane.form),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                icon,
                color: isError ? context.colors.danger : context.colors.textSub,
              ),
              const SizedBox(height: Space.x12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: context.text.titleMedium,
              ),
              const SizedBox(height: Space.x8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: isError
                      ? context.colors.danger
                      : context.colors.textSub,
                ),
              ),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: Space.x16),
                Wrap(
                  spacing: Space.x8,
                  runSpacing: Space.x8,
                  alignment: WrapAlignment.center,
                  children: actions,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildUnsupportedFeatures() => [
    for (final note in const [
      'ローカル Library の直接追加、フォルダ選択、端末ファイルの一括読み込みには未対応です',
      'Host API の構築やローカル DB の保守は引き続きネイティブ側の役割です',
      'URL 取り込みはホストへ依頼できますが、ブラウザ端末のローカル cookie / URL 一覧ファイル参照には未対応です',
      'PDF は Web 側でのページ描画に依存するため、新しいタブ表示と詳細表示で挙動差が出る場合があります',
      'HTTPS の Web ページから HTTP API へはブラウザ制約で接続できません',
    ])
      Padding(
        padding: const EdgeInsets.only(bottom: Space.x8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('・', style: context.text.bodySmall),
            Expanded(child: Text(note, style: context.text.bodySmall)),
          ],
        ),
      ),
  ];

  String _formatDateTime(DateTime? value) {
    if (value == null) return '未取得';
    final local = value.toLocal();
    final two = (int number) => number.toString().padLeft(2, '0');
    return '${local.year}/${two(local.month)}/${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }

  String? _formatUrlImportFailureDetail(String? detail) {
    final normalized = detail?.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized == null || normalized.isEmpty) {
      return null;
    }
    const maxLength = 240;
    if (normalized.length <= maxLength) {
      return normalized;
    }
    return '${normalized.substring(0, maxLength)}...';
  }
}

class _WebHomeSectionData {
  final String title;
  final String subtitle;
  final List<WebRemoteEntry> entries;
  final Map<String, ReadingProgressEntry> activityByStableId;
  final bool resumeFromActivity;
  final String emptyMessage;

  const _WebHomeSectionData({
    required this.title,
    required this.subtitle,
    required this.entries,
    this.activityByStableId = const <String, ReadingProgressEntry>{},
    this.resumeFromActivity = false,
    this.emptyMessage = 'このセクションに一致する PDF はまだありません。',
  });
}

class _WebHomeResumeData {
  final WebRemoteEntry entry;
  final ReadingProgressEntry activity;

  const _WebHomeResumeData({required this.entry, required this.activity});
}

class _WebHomeSection extends StatelessWidget {
  final _WebHomeSectionData section;
  final WebRemoteApiClient? client;
  final Widget? trailing;
  final VoidCallback? onShowAll;
  final bool Function(WebRemoteEntry entry) isUnread;
  final bool showHeader;
  final Future<void> Function(
    WebRemoteEntry entry, {
    ReadingProgressEntry? activity,
    bool resumeFromActivity,
  })
  onOpen;

  const _WebHomeSection({
    required this.section,
    required this.client,
    this.trailing,
    this.onShowAll,
    required this.isUnread,
    this.showHeader = true,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < Breakpoint.medium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showHeader) ...<Widget>[
          SectionTitle(
            section.title,
            trailing: trailing,
            onShowAll: onShowAll,
          ),
          const SizedBox(height: Space.x8),
        ],
        if (section.entries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.x16),
            child: Text(
              section.emptyMessage,
              style: TextStyle(color: context.colors.textSub),
            ),
          )
        else
          SizedBox(
            height: CoverTile.heightOf(
              context,
              _WebHomePdfCard.widthOf(compact),
            ),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              itemCount: section.entries.length,
              separatorBuilder: (context, index) => const SizedBox(width: Space.x16),
              itemBuilder: (context, index) {
                final entry = section.entries[index];
                final activity = section.activityByStableId[entry.stableId];
                return _WebHomePdfCard(
                  client: client,
                  entry: entry,
                  activity: activity,
                  showRecentActivity: section.resumeFromActivity,
                  unread: isUnread(entry),
                  compact: compact,
                  onTap: () => onOpen(
                    entry,
                    activity: activity,
                    resumeFromActivity: section.resumeFromActivity,
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _WebHomePdfCard extends StatelessWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final ReadingProgressEntry? activity;
  final bool showRecentActivity;
  final bool unread;
  final bool compact;
  final Future<void> Function() onTap;
  final Widget? cover;

  const _WebHomePdfCard({
    required this.client,
    required this.entry,
    this.activity,
    this.showRecentActivity = false,
    this.unread = false,
    required this.compact,
    required this.onTap,
    this.cover,
  });

  static double widthOf(bool compact) => compact ? 144 : 176;

  @override
  Widget build(BuildContext context) {
    final page = activity?.currentPage;
    final reading = showRecentActivity && page != null;
    return SizedBox(
      width: widthOf(compact),
      child: CoverTile(
        cover: cover ?? _CoverThumbnail(client: client, entry: entry),
        title: _entryDisplayTitle(entry),
        subtitle: reading
            ? '${page}ページまで · ${_formatBrowseDateTime(activity!.lastReadAt.toLocal())}'
            : entry.folderRaw.split(RegExp(r'[\\/]')).last,
        badge: unread ? '未読' : null,
        progress: reading ? activity!.progress : null,
        onTap: () => onTap(),
        semanticLabel: reading ? '${page}ページから開く' : '開く',
      ),
    );
  }
}


/// Covers in shelves and grids all ask the host for one size, whatever the
/// screen width, so a cover is made and downloaded once.
class _CoverThumbnail extends StatelessWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;

  const _CoverThumbnail({required this.client, required this.entry});

  @override
  Widget build(BuildContext context) => _RemoteThumbnail(
    client: client,
    entry: entry,
    width: 164,
    height: 228,
    borderRadius: 0,
    fill: true,
  );
}

class _PinnedBrowserSearchBar extends StatelessWidget {
  final TextEditingController searchController;
  final Set<String> seriesSuggestions;
  final bool isLoading;
  final Future<void> Function() onSearch;

  const _PinnedBrowserSearchBar({
    required this.searchController,
    required this.seriesSuggestions,
    required this.isLoading,
    required this.onSearch,
  });

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < Breakpoint.medium;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: <Widget>[
        Expanded(
          child: LabeledField(label: '検索', child: _WebSeriesSearchField(
            controller: searchController,
            seriesSuggestions: seriesSuggestions,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => onSearch(),
            decoration: InputDecoration(
              label: FieldLabel('検索'),
              hintText: 'artist:"作家名"  type:pdf  #tag  untagged',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: compact
                  ? IconButton(
                      tooltip: '検索',
                      onPressed: isLoading ? null : onSearch,
                      icon: const Icon(Icons.arrow_forward),
                    )
                  : null,
            ),
          )),
        ),
        if (!compact) ...<Widget>[
          const SizedBox(width: Space.x8),
          OutlinedButton(
            onPressed: isLoading ? null : onSearch,
            child: const Text('検索'),
          ),
        ],
      ],
    );
  }
}

class _WebSeriesSearchField extends StatefulWidget {
  final TextEditingController controller;
  final Set<String> seriesSuggestions;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final InputDecoration decoration;

  const _WebSeriesSearchField({
    required this.controller,
    required this.seriesSuggestions,
    required this.decoration,
    this.textInputAction,
    this.onSubmitted,
  });

  @override
  State<_WebSeriesSearchField> createState() => _WebSeriesSearchFieldState();
}

class _WebSeriesSearchFieldState extends State<_WebSeriesSearchField> {
  final FocusNode _focusNode = FocusNode();

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RawAutocomplete<String>(
      textEditingController: widget.controller,
      focusNode: _focusNode,
      optionsBuilder: (value) => _seriesOptions(value.text),
      onSelected: _replaceCurrentToken,
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
        return TextField(
          controller: controller,
          focusNode: focusNode,
          textInputAction: widget.textInputAction,
          onSubmitted: widget.onSubmitted,
          decoration: widget.decoration,
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        final values = options.toList(growable: false);
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(Corner.x8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 260),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: values.length,
                itemBuilder: (context, index) {
                  final value = values[index];
                  return ListTile(
                    leading: const Icon(Icons.collections_bookmark_outlined),
                    title: Text(value),
                    onTap: () => onSelected(value),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Iterable<String> _seriesOptions(String raw) {
    final token = _currentToken(raw).toLowerCase();
    if (token.isEmpty || widget.seriesSuggestions.isEmpty) {
      return const <String>[];
    }
    final needle = token.startsWith('series:') ? token.substring(7) : token;
    return widget.seriesSuggestions
        .where((name) => name.toLowerCase().contains(needle))
        .take(20)
        .map((name) => 'series:${_quoteSearchValue(name)}');
  }

  String _currentToken(String raw) {
    final selection = widget.controller.selection;
    final caret = selection.isValid ? selection.baseOffset : raw.length;
    final safeCaret = caret.clamp(0, raw.length).toInt();
    final before = raw.substring(0, safeCaret);
    final start = before.lastIndexOf(RegExp(r'\s')) + 1;
    final endMatch = RegExp(r'\s').firstMatch(raw.substring(safeCaret));
    final end = endMatch == null ? raw.length : safeCaret + endMatch.start;
    return raw.substring(start, end);
  }

  void _replaceCurrentToken(String option) {
    final text = widget.controller.text;
    final selection = widget.controller.selection;
    final caret = selection.isValid ? selection.baseOffset : text.length;
    final safeCaret = caret.clamp(0, text.length).toInt();
    final before = text.substring(0, safeCaret);
    final start = before.lastIndexOf(RegExp(r'\s')) + 1;
    final endMatch = RegExp(r'\s').firstMatch(text.substring(safeCaret));
    final end = endMatch == null ? text.length : safeCaret + endMatch.start;
    final next = '${text.substring(0, start)}$option ${text.substring(end)}';
    widget.controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + option.length + 1),
    );
  }

  String _quoteSearchValue(String value) {
    final escaped = value.replaceAll('"', r'\"');
    return value.contains(RegExp(r'\s')) ? '"$escaped"' : escaped;
  }
}

String _formatBrowseDateTime(DateTime? value) {
  if (value == null) {
    return '未取得';
  }
  final local = value.toLocal();
  final two = (int number) => number.toString().padLeft(2, '0');
  return '${local.year}/${two(local.month)}/${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

MediaKind _entryMediaKind(WebRemoteEntry entry) {
  if (entry.isFolder) {
    return MediaKind.folder;
  }
  return entry.isPdf ? MediaKind.pdf : MediaKind.image;
}

String _entryDisplayTitle(WebRemoteEntry entry) {
  return ItemNameService.formatMediaTitle(
    entry.displayName,
    kind: _entryMediaKind(entry),
  );
}

String _tagCategoryLabel(TagCategory category) {
  switch (category) {
    case TagCategory.artist:
      return '作家';
    case TagCategory.series:
      return '作品';
    case TagCategory.mediaType:
      return '種別';
    case TagCategory.character:
      return 'キャラクター';
    case TagCategory.free:
      return '自由タグ';
  }
}

class WebTagManagementPage extends StatefulWidget {
  final WebRemoteApiClient client;

  const WebTagManagementPage({super.key, required this.client});

  @override
  State<WebTagManagementPage> createState() => _WebTagManagementPageState();
}

class _WebTagManagementPageState extends State<WebTagManagementPage> {
  final TextEditingController _searchController = TextEditingController();
  TagCategory _category = TagCategory.artist;
  late Future<List<WebRemoteTagRecord>> _tagsFuture;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _reload() {
    setState(() {
      _tagsFuture = widget.client.listMasterTags(
        _category,
        contains: _searchController.text,
      );
    });
  }

  Future<void> _runAction(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) _reload();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(errorSnackBar(error.toString()));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename(WebRemoteTagRecord record) async {
    final controller = TextEditingController(text: record.tag.name);
    final targetName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('タグ名を変更'),
        content: LabeledField(label: '新しいタグ名', child: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            label: FieldLabel('新しいタグ名'),
            helperText: '同名タグがある場合は関連付けを統合します。',
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        )),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('変更'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (targetName == null || targetName.trim().isEmpty) return;
    await _runAction(() => widget.client.renameMasterTag(record, targetName));
  }

  Future<void> _delete(WebRemoteTagRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('タグを削除しますか？'),
        content: Text('「${record.tag.name}」と関連付けを削除します。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            style: dangerButtonStyle(context),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('削除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _runAction(() => widget.client.deleteMasterTag(record.tagId));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('タグ管理'),
        actions: <Widget>[
          IconButton(
            tooltip: '更新',
            onPressed: _busy ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.all(context.pageMargin),
          child: Column(
            children: <Widget>[
              LabeledField(label: 'カテゴリ', child: DropdownButtonFormField<TagCategory>(
                isExpanded: true,
                style: context.text.bodyLarge,
                key: ValueKey<TagCategory>(_category),
                initialValue: _category,
                decoration: const InputDecoration(label: FieldLabel('カテゴリ')),
                items: TagCategory.values
                    .map(
                      (value) => DropdownMenuItem<TagCategory>(
                        value: value,
                        child: Text(_tagCategoryLabel(value)),
                      ),
                    )
                    .toList(growable: false),
                onChanged: _busy
                    ? null
                    : (value) {
                        if (value == null) return;
                        setState(() => _category = value);
                        _reload();
                      },
              )),
              const SizedBox(height: Space.x24),
              LabeledField(label: 'タグを検索', child: TextField(
                controller: _searchController,
                decoration: InputDecoration(
                  label: FieldLabel('タグを検索'),
                  suffixIcon: IconButton(
                    tooltip: '検索',
                    onPressed: _busy ? null : _reload,
                    icon: const Icon(Icons.search),
                  ),
                ),
                onSubmitted: (_) => _reload(),
              )),
              const SizedBox(height: Space.x12),
              Expanded(
                child: FutureBuilder<List<WebRemoteTagRecord>>(
                  future: _tagsFuture,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const SingleChildScrollView(
                        child: SkeletonList(label: 'タグを読み込み中'),
                      );
                    }
                    if (snapshot.hasError) {
                      return Center(
                        child: Text('タグを読み込めませんでした: ${snapshot.error}'),
                      );
                    }
                    final records =
                        snapshot.data ?? const <WebRemoteTagRecord>[];
                    if (records.isEmpty) {
                      return const Center(child: Text('該当するタグはありません。'));
                    }
                    return ListView.separated(
                      itemCount: records.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final record = records[index];
                        return ListTile(
                          title: Text(record.tag.name),
                          subtitle: Text(
                            _tagCategoryLabel(record.tag.category),
                          ),
                          trailing: Wrap(
                            spacing: Space.x4,
                            children: <Widget>[
                              IconButton(
                                tooltip: '名前を変更',
                                onPressed: _busy ? null : () => _rename(record),
                                icon: const Icon(Icons.edit_outlined),
                              ),
                              IconButton(
                                tooltip: '削除',
                                onPressed: _busy ? null : () => _delete(record),
                                icon: const Icon(Icons.delete_outline),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntrySingleTileCard extends StatelessWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final bool compact;
  final bool selected;
  final bool selectionMode;
  final bool batchSelected;
  final VoidCallback onTap;
  final String Function(String raw) folderName;

  const _EntrySingleTileCard({
    super.key,
    required this.client,
    required this.entry,
    required this.compact,
    required this.selected,
    required this.selectionMode,
    required this.batchSelected,
    required this.onTap,
    required this.folderName,
  });

  // The cover keeps the size the host has already cached thumbnails for.
  static Size _coverSize(bool compact) =>
      compact ? const Size(122, 174) : const Size(164, 228);

  static double heightOf(BuildContext context, bool compact) {
    final scale = MediaQuery.textScalerOf(context).scale(TypeSize.x16) / TypeSize.x16;
    // Four title lines and three detail lines.
    final text = (4 * 24 + 3 * 20) * scale + Space.x8;
    return max(_coverSize(compact).height, text.ceilToDouble()) + Space.x16 * 2;
  }

  @override
  Widget build(BuildContext context) {
    final cover = _coverSize(compact);
    return PressableCard(
      onTap: onTap,
      selected: selectionMode ? batchSelected : selected,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _RemoteThumbnail(
            client: client,
            entry: entry,
            width: cover.width,
            height: cover.height,
            borderRadius: Corner.x8,
          ),
          const SizedBox(width: Space.x16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _entryDisplayTitle(entry),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.titleSmall,
                ),
                const SizedBox(height: Space.x8),
                Text(
                  folderName(entry.folderRaw),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodySmall,
                ),
                Text(
                  entry.isFolder
                      ? 'フォルダ'
                      : entry.isPdf
                      ? 'PDF'
                      : '画像',
                  style: context.text.bodySmall,
                ),
                Text(
                  _formatBrowseDateTime(entry.modifiedAt),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodySmall,
                ),
              ],
            ),
          ),
          if (selectionMode && !entry.isFolder)
            Icon(
              batchSelected ? Icons.check_circle : Icons.circle_outlined,
              color: batchSelected
                  ? context.colors.primaryText
                  : context.colors.textSub,
            ),
        ],
      ),
    );
  }
}

class WebMediaDetailView extends StatefulWidget {
  final WebRemoteApiClient client;
  final WebRemoteEntry entry;
  final bool isFavorite;
  final Future<void> Function(bool isFavorite)? onFavoriteChanged;
  final int? rating;
  final Future<void> Function(int? rating)? onRatingChanged;
  final Future<void> Function(String query) onApplyTagQuery;
  final Future<void> Function(String editableName) onRenameRequested;
  final Future<void> Function() onDeleteRequested;
  final void Function(int? page)? onOpenPdfViewerPage;
  final VoidCallback onClose;

  /// Beside the list rather than on a page of its own.
  final bool inPane;

  const WebMediaDetailView({
    super.key,
    required this.client,
    required this.entry,
    this.isFavorite = false,
    this.onFavoriteChanged,
    this.rating,
    this.onRatingChanged,
    required this.onApplyTagQuery,
    required this.onRenameRequested,
    required this.onDeleteRequested,
    this.onOpenPdfViewerPage,
    required this.onClose,
    this.inPane = false,
  });

  @override
  State<WebMediaDetailView> createState() => _WebMediaDetailViewState();
}

class _WebMediaDetailViewState extends State<WebMediaDetailView> {
  static const int _pdfPreviewRenderWidth = 1200;

  late Future<List<WebRemoteTagRecord>> _tagsFuture;
  late Future<WebRemoteMediaMeta> _metaFuture;
  late Future<Uint8List> _imageFuture;
  MemoryImage? _pdfPageImageProvider;
  String? _pdfPageError;
  int _pdfPageNo = 1;
  int? _pdfTotalPages;
  late bool _isFavorite;
  int? _rating;
  bool _loadingPdfPage = false;
  int _pdfPageRequestSerial = 0;
  int _detailGeneration = 0;

  Future<void> _editPdfPages() async {
    final mediaId = widget.entry.resolvedMediaId;
    if (mediaId == null) return;
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => WebPdfPageEditor(
        client: widget.client, mediaId: mediaId,
        title: _entryDisplayTitle(widget.entry), initialPage: _pdfPageNo,
      ),
    );
    if (changed == true && mounted) setState(_refresh);
  }

  @override
  void initState() {
    super.initState();
    _isFavorite = widget.isFavorite;
    _rating = widget.rating;
    _refresh();
  }

  @override
  void didUpdateWidget(covariant WebMediaDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rating != widget.rating) {
      _rating = widget.rating;
    }
    if (oldWidget.isFavorite != widget.isFavorite) {
      _isFavorite = widget.isFavorite;
    }
    if (oldWidget.entry.stableId != widget.entry.stableId) {
      _isFavorite = widget.isFavorite;
      _rating = widget.rating;
      _refresh();
    }
  }

  @override
  void dispose() {
    _clearPdfPreviewImage();
    super.dispose();
  }

  void _clearPdfPreviewImage() {
    final provider = _pdfPageImageProvider;
    _pdfPageImageProvider = null;
    if (provider != null) {
      unawaited(provider.evict());
    }
  }

  void _refresh() {
    _detailGeneration += 1;
    final mediaId = widget.entry.mediaId?.trim();
    final missingMediaIdError = StateError(
      'Missing mediaId for ${widget.entry.displayName}',
    );
    _pdfPageRequestSerial += 1;
    _clearPdfPreviewImage();
    if (mediaId == null || mediaId.isEmpty) {
      _tagsFuture = Future<List<WebRemoteTagRecord>>.value(
        const <WebRemoteTagRecord>[],
      );
      _metaFuture = Future<WebRemoteMediaMeta>.error(missingMediaIdError);
      _imageFuture = Future<Uint8List>.error(missingMediaIdError);
      _pdfPageError = missingMediaIdError.toString();
      _pdfPageNo = 1;
      _pdfTotalPages = null;
      _loadingPdfPage = false;
      return;
    }
    _tagsFuture = widget.client.fetchItemTagRecords(mediaId);
    _metaFuture = widget.client.fetchMediaMeta(mediaId);
    _imageFuture = widget.entry.isPdf
        ? Future<Uint8List>.value(Uint8List(0))
        : widget.client.fetchImageDownload(mediaId);
    _pdfPageError = null;
    _pdfPageNo = 1;
    _pdfTotalPages = null;
    _loadingPdfPage = false;
    if (widget.entry.isPdf) {
      _loadPdfPageCount();
      _loadPdfPage(1);
    }
  }

  Future<void> _loadPdfPageCount() async {
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) return;
    final stableId = widget.entry.stableId;
    final generation = _detailGeneration;
    try {
      final meta = await _metaFuture;
      final pageCountInfo = await widget.client.resolvePdfPageCountInfo(
        mediaId,
        pageCountHint: meta.pageCount,
      );
      if (!mounted ||
          widget.entry.stableId != stableId ||
          generation != _detailGeneration) return;
      setState(() {
        _pdfTotalPages = pageCountInfo.isReliable || pageCountInfo.count > 1
            ? pageCountInfo.count
            : null;
        if (_pdfTotalPages != null) {
          _pdfPageNo = _pdfPageNo.clamp(1, _pdfTotalPages!);
        }
      });
    } catch (_) {
      // Keep the preview usable even when the server cannot report page counts.
    }
  }

  Future<void> _loadPdfPage(int pageNo) async {
    final stableId = widget.entry.stableId;
    final requestSerial = ++_pdfPageRequestSerial;
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) {
      setState(() {
        _pdfPageError = 'Missing mediaId for ${widget.entry.displayName}';
        _loadingPdfPage = false;
      });
      return;
    }
    final totalPages = _pdfTotalPages;
    if (totalPages != null && pageNo > totalPages) {
      setState(() {
        _pdfPageError =
            'Page $pageNo is out of range for ${widget.entry.displayName}';
        _loadingPdfPage = false;
      });
      return;
    }
    setState(() {
      _loadingPdfPage = true;
      _pdfPageError = null;
    });
    try {
      final bytes = await widget.client.fetchRenderedPdfPage(
        mediaId,
        pageNo,
        width: _pdfPreviewRenderWidth,
      );
      if (!mounted ||
          widget.entry.stableId != stableId ||
          _pdfPageRequestSerial != requestSerial) {
        return;
      }
      _clearPdfPreviewImage();
      setState(() {
        _pdfPageNo = pageNo;
        _pdfPageImageProvider = MemoryImage(bytes);
      });
    } catch (error, stackTrace) {
      debugPrint(
        '[WebMediaDetailView] Failed to load PDF page: mediaId=$mediaId page=$pageNo error=$error',
      );
      debugPrintStack(
        label: '[WebMediaDetailView] _loadPdfPage',
        stackTrace: stackTrace,
      );
      if (!mounted ||
          widget.entry.stableId != stableId ||
          _pdfPageRequestSerial != requestSerial) {
        return;
      }
      setState(() {
        _pdfPageError =
            'Failed to load page $pageNo for ${widget.entry.displayName}: $error';
      });
    } finally {
      if (mounted &&
          widget.entry.stableId == stableId &&
          _pdfPageRequestSerial == requestSerial) {
        setState(() {
          _loadingPdfPage = false;
        });
      }
    }
  }

  String _formatDateTime(DateTime? value) {
    if (value == null) return '未取得';
    final local = value.toLocal();
    final two = (int number) => number.toString().padLeft(2, '0');
    return '${local.year}/${two(local.month)}/${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }

  String _formatBytes(int? bytes) {
    if (bytes == null) return '未取得';
    if (bytes < 1024) return '$bytes B';
    const units = <String>['KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var index = -1;
    while (value >= 1024 && index < units.length - 1) {
      value /= 1024;
      index += 1;
    }
    final digits = value >= 100 ? 0 : 1;
    return '${value.toStringAsFixed(digits)} ${units[index]}';
  }

  String _tagLabel(Tag tag) {
    switch (tag.category) {
      case TagCategory.artist:
        return 'artist:${tag.name}';
      case TagCategory.series:
        return 'series:${tag.name}';
      case TagCategory.mediaType:
        return 'type:${tag.name}';
      case TagCategory.character:
        return 'character:${tag.name}';
      case TagCategory.free:
        return '#${tag.name}';
    }
  }

  Future<void> _runDetailAction(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(errorSnackBar(error.toString()));
    }
  }

  void _refreshTags() {
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty || !mounted) return;
    setState(() {
      _tagsFuture = widget.client.fetchItemTagRecords(mediaId);
    });
  }

  Future<void> _showRenameDialog() async {
    final controller = TextEditingController(
      text: p.basenameWithoutExtension(widget.entry.displayName),
    );
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('名前を変更'),
        content: LabeledField(label: '新しい名前', child: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            label: FieldLabel('新しい名前'),
            helperText: '拡張子は維持されます。',
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        )),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('変更'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null) return;
    await _runDetailAction(() => widget.onRenameRequested(value));
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('メディアを削除しますか？'),
        content: Text(
          '「${widget.entry.displayName}」をホストのLibraryから完全に削除します。\nこの操作は元に戻せません。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            style: dangerButtonStyle(context),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('完全に削除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _runDetailAction(widget.onDeleteRequested);
  }

  Future<Tag?> _showAddTagDialog() async {
    final controller = TextEditingController();
    var category = TagCategory.free;
    final tag = await showDialog<Tag>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('タグを追加'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              LabeledField(label: 'カテゴリ', child: DropdownButtonFormField<TagCategory>(
                isExpanded: true,
                style: context.text.bodyLarge,
                initialValue: category,
                decoration: const InputDecoration(label: FieldLabel('カテゴリ')),
                items: TagCategory.values
                    .map(
                      (value) => DropdownMenuItem<TagCategory>(
                        value: value,
                        child: Text(_tagCategoryLabel(value)),
                      ),
                    )
                    .toList(growable: false),
                onChanged: (value) {
                  if (value != null) setDialogState(() => category = value);
                },
              )),
              const SizedBox(height: Space.x24),
              LabeledField(label: 'タグ名', child: TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(label: FieldLabel('タグ名')),
                onSubmitted: (value) => Navigator.of(
                  dialogContext,
                ).pop(Tag(name: value.trim(), category: category)),
              )),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(
                dialogContext,
              ).pop(Tag(name: controller.text.trim(), category: category)),
              child: const Text('追加'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (tag == null || tag.name.isEmpty) return null;
    return tag;
  }

  Future<void> _addTag() async {
    final tag = await _showAddTagDialog();
    final mediaId = widget.entry.mediaId?.trim();
    if (tag == null || mediaId == null || mediaId.isEmpty) return;
    await _runDetailAction(() async {
      await widget.client.addTagToItem(mediaId, tag);
      _refreshTags();
    });
  }

  Future<void> _deleteTag(WebRemoteTagRecord record) async {
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) return;
    await _runDetailAction(() async {
      await widget.client.deleteItemTag(mediaId, record.tagId);
      _refreshTags();
    });
  }

  Widget _detailRow(String label, String value, {bool selectable = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.x8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 56,
            child: Text(
              label,
              style: TextStyle(
                color: context.colors.textSub,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: selectable
                ? SelectableText(
                    value,
                    style: TextStyle(color: context.colors.textSub),
                  )
                : Text(value, style: TextStyle(color: context.colors.textSub)),
          ),
        ],
      ),
    );
  }

  void _setRating(int? value) {
    setState(() => _rating = value);
    unawaited(widget.onRatingChanged?.call(value));
  }

  void _toggleFavorite() {
    setState(() => _isFavorite = !_isFavorite);
    unawaited(widget.onFavoriteChanged?.call(_isFavorite));
  }

  Widget _buildCover() {
    Widget message(String text, {bool error = false}) => Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.x16),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: error ? context.colors.danger : null),
        ),
      ),
    );
    const loading = Center(child: CircularProgressIndicator());
    if (widget.entry.isPdf) {
      final page = _pdfPageImageProvider;
      if (page != null) {
        return Image(image: page, gaplessPlayback: true, fit: BoxFit.contain);
      }
      return _loadingPdfPage
          ? loading
          : message(_pdfPageError ?? 'PDF プレビューを読み込めませんでした', error: true);
    }
    return FutureBuilder<Uint8List>(
      future: _imageFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) return loading;
        if (snapshot.hasError) {
          return message('画像を読み込めませんでした: ${snapshot.error}', error: true);
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) return message('画像データがありません');
        return InteractiveViewer(
          minScale: 0.7,
          maxScale: 5,
          child: Image.memory(bytes, gaplessPlayback: true, fit: BoxFit.contain),
        );
      },
    );
  }

  Widget _buildHero() => ReaderTheme(
    child: Builder(
      builder: (context) => Stack(
        children: [
          Positioned.fill(child: CoverBackdrop(image: _pdfPageImageProvider)),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(Space.x4),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: widget.inPane ? '詳細を閉じる' : '戻る',
                        onPressed: widget.onClose,
                        icon: Icon(
                          widget.inPane ? Icons.close : Icons.arrow_back_ios_new,
                        ),
                      ),
                      const Spacer(),
                      if (widget.entry.isPdf)
                        IconButton(
                          tooltip: '別タブで開く',
                          onPressed: !widget.entry.hasMediaId
                              ? null
                              : () => widget.client.openPdfInNewTab(
                                  widget.entry.resolvedMediaId!,
                                ),
                          icon: const Icon(Icons.open_in_new),
                        ),
                      PopupMenuButton<VoidCallback>(
                        tooltip: '作品の操作',
                        icon: const Icon(Icons.more_horiz),
                        onSelected: (action) => action(),
                        itemBuilder: (context) => [
                          for (final (icon, label, action, danger) in [
                            (
                              Icons.drive_file_rename_outline,
                              '名前を変更',
                              _showRenameDialog,
                              false,
                            ),
                            if (widget.entry.isPdf)
                              (
                                Icons.edit_document,
                                'ページを削除・編集',
                                widget.entry.hasMediaId && !_loadingPdfPage
                                    ? _editPdfPages
                                    : null,
                                false,
                              ),
                            (Icons.delete_outline, '削除', _confirmDelete, true),
                          ])
                            PopupMenuItem(
                              value: action,
                              enabled: action != null,
                              child: Row(
                                children: [
                                  Icon(
                                    icon,
                                    color: danger ? context.colors.danger : null,
                                  ),
                                  const SizedBox(width: Space.x12),
                                  Expanded(
                                    child: Text(
                                      label,
                                      style: danger
                                          ? TextStyle(color: context.colors.danger)
                                          : null,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: context.pageMargin),
                  child: Column(
                    children: [
                      SizedBox(
                        height: widget.entry.isPdf ? 304 : 400,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(Corner.x8),
                          child: _buildCover(),
                        ),
                      ),
                      const SizedBox(height: Space.x16),
                      Semantics(
                        header: true,
                        child: Text(
                          _entryDisplayTitle(widget.entry),
                          textAlign: TextAlign.center,
                          style: context.text.titleLarge,
                        ),
                      ),
                      const SizedBox(height: Space.x4),
                      Text(
                        [
                          widget.entry.folderRaw.split(RegExp(r'[\\/]')).last,
                          if (_pdfTotalPages != null) '${_pdfTotalPages}ページ',
                        ].join(' · '),
                        textAlign: TextAlign.center,
                        style: context.text.bodySmall?.copyWith(
                          color: Scrim.text,
                        ),
                      ),
                      const SizedBox(height: Space.x24),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _buildActions() {
    final favorite = OutlinedButton.icon(
      onPressed: _toggleFavorite,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: Space.x12),
      ),
      icon: Icon(
        _isFavorite ? Icons.star : Icons.star_border,
        color: context.colors.rating,
      ),
      label: Text(_isFavorite ? 'お気に入り済み' : 'お気に入り'),
    );
    final open = widget.onOpenPdfViewerPage;
    if (open == null) return favorite;
    return ActionPair(
      FilledButton.icon(
        onPressed: () => open(null),
        icon: const Icon(Icons.play_arrow_rounded),
        label: const Text('読む'),
      ),
      favorite,
    );
  }

  Widget _buildRatingSelector() => Wrap(
    spacing: Space.x8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.only(right: Space.x8),
        child: Text('評価', style: context.text.titleSmall),
      ),
      for (final value in const <int>[3, 4, 5])
        ChoiceChip(
          label: Text('$value'),
          selected: _rating == value,
          showCheckmark: false,
          avatar: Icon(
            _rating == value ? Icons.star : Icons.star_border,
            size: IconSize.x16,
            color: context.colors.rating,
          ),
          onSelected: (_) => _setRating(value),
        ),
      if (_rating != null)
        IconButton(
          tooltip: '評価をクリア',
          onPressed: () => _setRating(null),
          icon: const Icon(Icons.clear),
        ),
    ],
  );

  Widget _buildPages(int count) => SizedBox(
    height: 112 + Space.x4 + context.chipRowHeight - Space.x24,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      itemCount: count,
      separatorBuilder: (_, _) => const SizedBox(width: Space.x12),
      itemBuilder: (context, index) {
        final page = index + 1;
        return SizedBox(
          width: 84,
          child: PressableCard(
            flat: true,
            padding: EdgeInsets.zero,
            selected: widget.onOpenPdfViewerPage == null && page == _pdfPageNo,
            semanticLabel: 'ページを開く',
            onTap: () => widget.onOpenPdfViewerPage == null
                ? _loadPdfPage(page)
                : widget.onOpenPdfViewerPage!(page),
            child: Column(
              children: [
                SizedBox(
                  height: 112,
                  width: double.infinity,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(Corner.x8),
                    child: _RemoteThumbnail(
                      key: ValueKey((widget.entry.stableId, page)),
                      client: widget.client,
                      entry: widget.entry,
                      page: page,
                      width: 96,
                      height: 128,
                      borderRadius: 0,
                      fill: true,
                    ),
                  ),
                ),
                const SizedBox(height: Space.x4),
                Text('$page', style: context.text.bodySmall),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _buildTags() => FutureBuilder<List<WebRemoteTagRecord>>(
    future: _tagsFuture,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting) {
        return const SkeletonList(count: 1, label: 'タグを読み込み中');
      }
      if (snapshot.hasError) {
        return Text(
          'タグを読み込めませんでした: ${snapshot.error}',
          style: TextStyle(color: context.colors.danger),
        );
      }
      final records = snapshot.data ?? const <WebRemoteTagRecord>[];
      if (records.isEmpty) {
        return Text(
          'タグはまだ付いていません。',
          style: TextStyle(color: context.colors.textSub),
        );
      }
      return Wrap(
        spacing: Space.x8,
        runSpacing: Space.x4,
        children: records
            .map(
              (record) => InputChip(
                label: Text(
                  _tagLabel(record.tag),
                  style: TextStyle(color: context.colors.tag(record.tag.category)),
                ),
                onPressed: () => widget.onApplyTagQuery(
                  WebSearchParser.formatTagQuery(record.tag),
                ),
                onDeleted: () => _deleteTag(record),
              ),
            )
            .toList(growable: false),
      );
    },
  );

  Widget _buildInformation() => RowGroup(
    children: [
      ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: Space.x16),
        childrenPadding: const EdgeInsets.fromLTRB(
          Space.x16,
          0,
          Space.x16,
          Space.x8,
        ),
        title: const Text('作品情報'),
        children: [
          FutureBuilder<WebRemoteMediaMeta>(
            future: _metaFuture,
            builder: (context, snapshot) {
              final meta = snapshot.data;
              final stats = widget.entry.stats;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _detailRow('場所', widget.entry.folderRaw, selectable: true),
                  _detailRow(
                    '作品ID',
                    widget.entry.resolvedMediaId ?? '未登録',
                    selectable: widget.entry.hasMediaId,
                  ),
                  _detailRow('種別', widget.entry.isPdf ? 'PDF' : '画像'),
                  _detailRow(
                    '追加',
                    _formatDateTime(stats?.addedAt ?? widget.entry.modifiedAt),
                  ),
                  _detailRow(
                    '更新',
                    _formatDateTime(meta?.modifiedAt ?? widget.entry.modifiedAt),
                  ),
                  _detailRow(
                    '閲覧',
                    stats?.lastViewedAt == null
                        ? '${stats?.viewCount ?? 0}回'
                        : '${stats!.viewCount}回 · 最終 ${_formatDateTime(stats.lastViewedAt)}',
                  ),
                  _detailRow(
                    'サイズ',
                    _formatBytes(meta?.sizeBytes ?? widget.entry.sizeBytes),
                  ),
                  _detailRow('MIME', meta?.mimeType ?? '未取得'),
                ],
              );
            },
          ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.bg,
    child: LayoutBuilder(
      builder: (context, constraints) => ListView(
        padding: EdgeInsets.zero,
        children: <Widget>[
          _buildHero(),
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: max(
                Space.x16,
                (constraints.maxWidth - Pane.form) / 2,
              ),
              vertical: Space.x16,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildActions(),
                const SizedBox(height: Space.x16),
                _buildRatingSelector(),
                const SizedBox(height: Space.x16),
                SectionTitle(
                  'タグ',
                  trailing: TextButton.icon(
                    onPressed: _addTag,
                    icon: const Icon(Icons.add),
                    label: const Text('タグを追加'),
                  ),
                ),
                _buildTags(),
                if (_pdfTotalPages case final count?) ...[
                  const SizedBox(height: Space.x16),
                  const SectionTitle('ページ'),
                  _buildPages(count),
                ],
                const SizedBox(height: Space.x24),
                _buildInformation(),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class WebPdfViewerPage extends StatelessWidget {
  final WebRemoteApiClient client;
  final WebRemoteEntry entry;
  final int? initialPage;
  final PdfRangeBookmark? rangeBookmark;
  final int? rating;
  final Future<void> Function(int? rating)? onRatingChanged;
  final Future<void> Function()? onOpenDetail;
  final Future<void> Function(WebRemoteEntry entry)? onOpenRelatedEntry;

  const WebPdfViewerPage({
    super.key,
    required this.client,
    required this.entry,
    this.initialPage,
    this.rangeBookmark,
    this.rating,
    this.onRatingChanged,
    this.onOpenDetail,
    this.onOpenRelatedEntry,
  });

  @override
  Widget build(BuildContext context) => ReaderTheme(
    child: _WebPdfViewerView(
      client: client,
      entry: entry,
      initialPage: initialPage,
      rangeBookmark: rangeBookmark,
      rating: rating,
      onRatingChanged: onRatingChanged,
      onOpenDetail: onOpenDetail,
      onOpenRelatedEntry: onOpenRelatedEntry,
    ),
  );
}

class _WebPdfViewerView extends StatefulWidget {
  final WebRemoteApiClient client;
  final WebRemoteEntry entry;
  final int? initialPage;
  final PdfRangeBookmark? rangeBookmark;
  final int? rating;
  final Future<void> Function(int? rating)? onRatingChanged;
  final Future<void> Function()? onOpenDetail;
  final Future<void> Function(WebRemoteEntry entry)? onOpenRelatedEntry;

  const _WebPdfViewerView({
    required this.client,
    required this.entry,
    this.initialPage,
    this.rangeBookmark,
    this.rating,
    this.onRatingChanged,
    this.onOpenDetail,
    this.onOpenRelatedEntry,
  });

  @override
  State<_WebPdfViewerView> createState() => _WebPdfViewerPageState();
}

class _WebPdfViewerPageState extends State<_WebPdfViewerView> {
  static const String _twoPagePrefsKey = 'prefs.readerTwoPage';
  static const int _pdfViewerRenderWidth = 1280;
  static const Duration _gamepadInitialRepeatDelay = Duration(
    milliseconds: 320,
  );
  static const Duration _gamepadRepeatInterval = Duration(milliseconds: 120);
  late final ReadingProgressService _readingProgressService =
      ReadingProgressService(WebRemoteReadingProgressRepository(widget.client));

  Object? _loadError;
  bool _loading = false;
  int _page = 1;
  int _totalPages = 1;
  bool _pageCountReliable = false;
  bool _twoPage = false;
  bool _focusReading = false;
  final _WebPdfRenderQueue _renderQueue = _WebPdfRenderQueue(maxConcurrent: 2);
  final _deferredPrefetch = WebDeferredPrefetch();
  bool _initialPrefetchPending = true;
  final Map<int, Future<Uint8List>> _pageFutureCache =
      <int, Future<Uint8List>>{};
  final Map<int, Uint8List> _pageBytesCache = <int, Uint8List>{};
  final Map<int, MemoryImage> _pageImageProviders = <int, MemoryImage>{};
  int _viewerGeneration = 0;
  String? _activeViewerMediaId;
  String? _activeViewerStableId;
  Future<Uint8List>? _leftFuture;
  Future<Uint8List>? _rightFuture;
  Timer? _activityPersistDebounce;
  String? _lastPersistedProgressKey;
  bool _canPersistReadingProgress = false;
  bool _hasMovedPageSinceLoad = false;
  int? _rating;
  Future<List<WebRemoteEntry>>? _relatedEntriesFuture;
  StreamSubscription<html.Event>? _visibilitySubscription;
  WebGamepadPoller? _gamepadPollTimer;
  final Set<_WebGamepadAction> _pressedGamepadActions =
      <_WebGamepadAction>{};
  final Map<_WebGamepadAction, DateTime> _gamepadNextRepeatAt =
      <_WebGamepadAction, DateTime>{};
  bool _gamepadConnected = false;
  String? _loadedPdfRevision;

  void _onPdfEdited() {
    final mediaId = widget.entry.resolvedMediaId;
    final revision = mediaId == null ? null : widget.client.pdfEditRevision(mediaId);
    if (!mounted || revision == _loadedPdfRevision) return;
    _loadedPdfRevision = revision;
    _activityPersistDebounce?.cancel();
    _lastPersistedProgressKey = null;
    _clearViewerPageCaches();
    _loadViewer();
  }

  @override
  void initState() {
    super.initState();
    _rating = widget.rating;
    _visibilitySubscription = html.document.onVisibilityChange.listen((_) {
      if (html.document.visibilityState == 'hidden') {
        unawaited(_persistCurrentActivity(force: true));
      }
    });
    _loadedPdfRevision = widget.client.pdfEditRevision(widget.entry.resolvedMediaId ?? '');
    widget.client.pdfChanges.addListener(_onPdfEdited);
    _gamepadPollTimer = WebGamepadPoller(
      isActive: () => html.document.visibilityState != 'hidden' &&
          (ModalRoute.of(context)?.isCurrent ?? true),
      poll: () {
        _pollGamepad();
        return _gamepadConnected;
      },
    );
    _loadViewer();
  }

  @override
  void didUpdateWidget(covariant _WebPdfViewerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) {
      oldWidget.client.pdfChanges.removeListener(_onPdfEdited);
      widget.client.pdfChanges.addListener(_onPdfEdited);
    }
    if (oldWidget.entry.stableId != widget.entry.stableId || oldWidget.client != widget.client) {
      _loadedPdfRevision = widget.client.pdfEditRevision(widget.entry.resolvedMediaId ?? '');
      _activityPersistDebounce?.cancel();
      _lastPersistedProgressKey = null;
      _canPersistReadingProgress = false;
      _hasMovedPageSinceLoad = false;
      _clearViewerPageCaches();
      _page = 1;
      _totalPages = 1;
      _pageCountReliable = false;
      _leftFuture = null;
      _rightFuture = null;
      _relatedEntriesFuture = null;
      _loadViewer();
    }
    if (oldWidget.rating != widget.rating) {
      _rating = widget.rating;
    }
  }

  @override
  void dispose() {
    _visibilitySubscription?.cancel();
    widget.client.pdfChanges.removeListener(_onPdfEdited);
    _gamepadPollTimer?.dispose();
    _activityPersistDebounce?.cancel();
    unawaited(_persistCurrentActivity(force: true));
    _viewerGeneration += 1;
    _activeViewerMediaId = null;
    _activeViewerStableId = null;
    _clearViewerPageCaches();
    super.dispose();
  }

  void _pollGamepad() {
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      _pressedGamepadActions.clear();
      _gamepadNextRepeatAt.clear();
      return;
    }
    List<html.Gamepad?> gamepads;
    try {
      gamepads = html.window.navigator.getGamepads();
    } catch (_) {
      return;
    }

    final connected = gamepads
        .whereType<html.Gamepad>()
        .where((gamepad) => gamepad.connected == true)
        .toList(growable: false);
    final isConnected = connected.isNotEmpty;
    if (_gamepadConnected != isConnected && mounted) {
      setState(() => _gamepadConnected = isConnected);
    }
    if (!isConnected) {
      _pressedGamepadActions.clear();
      _gamepadNextRepeatAt.clear();
      return;
    }

    final actions = <_WebGamepadAction>{};
    for (final gamepad in connected) {
      final buttons = gamepad.buttons ?? const <html.GamepadButton>[];
      final axes = gamepad.axes ?? const <num>[];
      final left = (axes.isNotEmpty && axes.first < -0.6) ||
          _gamepadButtonPressed(buttons, 14) ||
          _gamepadButtonPressed(buttons, 4);
      final right = (axes.isNotEmpty && axes.first > 0.6) ||
          _gamepadButtonPressed(buttons, 15) ||
          _gamepadButtonPressed(buttons, 5) ||
          _gamepadButtonPressed(buttons, 0);
      if (left) actions.add(_WebGamepadAction.previousPage);
      if (right) actions.add(_WebGamepadAction.nextPage);
      if (_gamepadButtonPressed(buttons, 2)) {
        actions.add(_WebGamepadAction.toggleTwoPage);
      }
      if (_gamepadButtonPressed(buttons, 1)) {
        actions.add(_WebGamepadAction.back);
      }
      if (_gamepadButtonPressed(buttons, 3) ||
          _gamepadButtonPressed(buttons, 9)) {
        actions.add(_WebGamepadAction.openDetail);
      }
    }

    final now = DateTime.now();
    for (final action in actions) {
      final justPressed = _pressedGamepadActions.add(action);
      final repeatAt = _gamepadNextRepeatAt[action];
      if (justPressed ||
          (_isRepeatableGamepadAction(action) &&
              repeatAt != null &&
              !now.isBefore(repeatAt))) {
        _invokeGamepadAction(action);
        _gamepadNextRepeatAt[action] = now.add(
          justPressed ? _gamepadInitialRepeatDelay : _gamepadRepeatInterval,
        );
      }
    }
    _pressedGamepadActions.removeWhere((action) => !actions.contains(action));
    _gamepadNextRepeatAt.removeWhere(
      (action, _) => !actions.contains(action),
    );
  }

  bool _gamepadButtonPressed(List<html.GamepadButton> buttons, int index) {
    if (index >= buttons.length) return false;
    final button = buttons[index];
    return button.pressed == true || (button.value ?? 0) > 0.5;
  }

  bool _isRepeatableGamepadAction(_WebGamepadAction action) {
    return action == _WebGamepadAction.previousPage ||
        action == _WebGamepadAction.nextPage;
  }

  void _invokeGamepadAction(_WebGamepadAction action) {
    if (action == _WebGamepadAction.back) {
      final navigator = Navigator.maybeOf(context);
      if (navigator != null) {
        unawaited(navigator.maybePop().then<void>((_) {}));
      }
      return;
    }
    if (_loading) return;
    switch (action) {
      case _WebGamepadAction.previousPage:
        _prev();
        return;
      case _WebGamepadAction.nextPage:
        _next();
        return;
      case _WebGamepadAction.toggleTwoPage:
        unawaited(_toggleTwoPage());
        return;
      case _WebGamepadAction.openDetail:
        unawaited(_openDetailPage());
        return;
      case _WebGamepadAction.back:
        return;
    }
  }

  void _evictPageImageProvider(int pageNumber) {
    final provider = _pageImageProviders.remove(pageNumber);
    if (provider != null) {
      unawaited(provider.evict());
    }
  }

  void _clearViewerPageCaches() {
    _deferredPrefetch.cancel();
    final pages = <int>{
      ..._pageFutureCache.keys,
      ..._pageBytesCache.keys,
      ..._pageImageProviders.keys,
    }.toList(growable: false);
    for (final pageNumber in pages) {
      _renderQueue.cancel(pageNumber);
      _pageFutureCache.remove(pageNumber);
      _pageBytesCache.remove(pageNumber);
      _evictPageImageProvider(pageNumber);
    }
  }

  void _pruneViewerPageCaches() {
    final keepPages = _keptPageNumbers();

    final cachedPages = <int>{
      ..._pageFutureCache.keys,
      ..._pageBytesCache.keys,
      ..._pageImageProviders.keys,
    }.toList(growable: false);
    for (final pageNumber in cachedPages) {
      if (keepPages.contains(pageNumber)) {
        continue;
      }
      _renderQueue.cancel(pageNumber);
      _pageFutureCache.remove(pageNumber);
      _pageBytesCache.remove(pageNumber);
      _evictPageImageProvider(pageNumber);
    }
  }

  Set<int> _keptPageNumbers() {
    final keepPages = <int>{};
    final forwardWindow = _twoPage ? 4 : 3;
    for (
      var pageNumber = _page - 2;
      pageNumber <= _page + forwardWindow;
      pageNumber += 1
    ) {
      if (pageNumber < 1) {
        continue;
      }
      if (_pageCountReliable && pageNumber > _totalPages) {
        continue;
      }
      keepPages.add(pageNumber);
    }
    return keepPages;
  }

  bool _shouldKeepPage(int pageNumber) =>
      _keptPageNumbers().contains(pageNumber);

  void _schedulePersistCurrentActivity() {
    if (widget.rangeBookmark != null) return;
    if (!_canPersistReadingProgress && !_hasMovedPageSinceLoad) {
      return;
    }
    _activityPersistDebounce?.cancel();
    _activityPersistDebounce = Timer(
      const Duration(milliseconds: 350),
      () => unawaited(_persistCurrentActivity()),
    );
  }

  Future<void> _persistCurrentActivity({bool force = false}) async {
    if (widget.rangeBookmark != null) return;
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) {
      return;
    }
    if (!_canPersistReadingProgress && !_hasMovedPageSinceLoad) {
      return;
    }

    final page = (_twoPage ? _page + 1 : _page).clamp(1, _totalPages);
    final currentPage = page < 1 ? 1 : page;
    final totalPages = _totalPages > 0 ? _totalPages : null;
    final progressKey = '$currentPage/${totalPages ?? 0}';
    if (!force && _lastPersistedProgressKey == progressKey) {
      return;
    }

    try {
      await _readingProgressService.saveProgress(
        mediaId: mediaId,
        currentPage: currentPage,
        totalPages: totalPages,
      );
      _lastPersistedProgressKey = progressKey;
    } catch (_) {}
  }

  MemoryImage _pageImageProviderFor(int pageNumber, Uint8List bytes) {
    return _pageImageProviders.putIfAbsent(
      pageNumber,
      () => MemoryImage(bytes),
    );
  }

  bool _isCurrentViewerRequest({
    required int generation,
    required String mediaId,
    required String stableId,
  }) {
    return mounted &&
        _viewerGeneration == generation &&
        _activeViewerMediaId == mediaId &&
        _activeViewerStableId == stableId &&
        widget.entry.stableId == stableId &&
        widget.entry.mediaId?.trim() == mediaId;
  }

  Future<void> _loadViewer() async {
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) {
      setState(() {
        _loadError = StateError('PDF を表示するための mediaId がありません');
        _loading = false;
        _leftFuture = null;
        _rightFuture = null;
      });
      return;
    }

    final stableId = widget.entry.stableId;
    final generation = ++_viewerGeneration;
    _activeViewerMediaId = mediaId;
    _activeViewerStableId = stableId;
    _lastPersistedProgressKey = null;
    _canPersistReadingProgress = false;
    _hasMovedPageSinceLoad = false;
    _initialPrefetchPending = true;
    _clearViewerPageCaches();
    setState(() {
      _loading = true;
      _loadError = null;
      _page = widget.rangeBookmark?.firstPage ??
          max(1, widget.initialPage ?? 1);
      _totalPages = widget.rangeBookmark?.lastPage ?? 1;
      _pageCountReliable = false;
      _leftFuture = null;
      _rightFuture = null;
      _syncPageFutures();
    });

    try {
      final twoPageFuture = SharedPreferences.getInstance()
          .then((prefs) => prefs.getBool(_twoPagePrefsKey))
          .catchError((Object error, StackTrace stackTrace) {
            debugPrint(
              '[WebPdfViewerPage] Failed to load reader prefs: $error',
            );
            debugPrintStack(
              label: '[WebPdfViewerPage] _loadViewer',
              stackTrace: stackTrace,
            );
            return null;
          });
      final progressFuture = _readingProgressService
          .fetchProgress(mediaId)
          .catchError((_) => null);
      final client = widget.client;
      final metaFuture = client.fetchMediaMeta(mediaId).then<WebRemoteMediaMeta?>(
        (value) => value,
        onError: (Object _, StackTrace _) => null,
      );
      final twoPage = await twoPageFuture;
      final progress = await progressFuture;
      if (!_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        return;
      }
      final savedTotalPages = progress?.totalPages;
      final effectivePage = !_hasMovedPageSinceLoad && progress != null &&
              widget.rangeBookmark == null
          ? (progress.isCompleted ? 1 : progress.currentPage)
          : _page;
      setState(() {
        _twoPage = twoPage ?? _twoPage;
        _page = effectivePage < 1 ? 1 : effectivePage;
        _totalPages = max(_page, widget.rangeBookmark?.lastPage ?? savedTotalPages ?? 1);
        _syncPageFutures();
      });

      final meta = await metaFuture;
      if (!_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        return;
      }
      final visiblePage = _leftFuture;
      if (meta != null && (meta.pageCount ?? 0) <= 0 && visiblePage != null) {
        // Older hosts may need several render requests to determine page count.
        await visiblePage.then<void>((_) {}, onError: (Object _, StackTrace _) {});
        if (!_isCurrentViewerRequest(
          generation: generation,
          mediaId: mediaId,
          stableId: stableId,
        )) return;
      }
      final pageCountInfo = meta == null
          ? WebRemotePdfPageCountInfo(count: _totalPages, isReliable: false)
          : await client.resolvePdfPageCountInfo(
              mediaId,
              pageCountHint: meta.pageCount,
            );
      if (!_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        return;
      }
      final effectiveTotalPages = pageCountInfo.isReliable ? pageCountInfo.count : [
        pageCountInfo.count.clamp(1, 1 << 30),
        if (savedTotalPages != null && savedTotalPages > 0) savedTotalPages,
        if (widget.rangeBookmark case final bookmark?) bookmark.lastPage,
      ].reduce((left, right) => left > right ? left : right);
      setState(() {
        _totalPages = effectiveTotalPages;
        _pageCountReliable =
            pageCountInfo.isReliable ||
            (savedTotalPages != null && savedTotalPages > 0);
        _page = _page.clamp(_firstPdfPage, _lastPdfPage);
        _canPersistReadingProgress = true;
        _syncPageFutures();
      });
      _schedulePersistCurrentActivity();
    } catch (error) {
      if (!_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        return;
      }
      if (_leftFuture == null) {
        setState(() {
          _loadError = error;
          _leftFuture = null;
          _rightFuture = null;
        });
      }
    } finally {
      if (_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        setState(() {
          _loading = false;
        });
        _schedulePagePrefetch();
      }
    }
  }

  Future<Uint8List> _loadPageBytes(int pageNo, {bool prefetch = false}) {
    final mediaId = _activeViewerMediaId ?? widget.entry.mediaId?.trim();
    final stableId = _activeViewerStableId ?? widget.entry.stableId;
    final generation = _viewerGeneration;
    if (mediaId == null || mediaId.isEmpty) {
      return Future<Uint8List>.error(StateError('PDF を表示するための mediaId がありません'));
    }
    if (_pageCountReliable && pageNo > _totalPages) {
      return Future<Uint8List>.error(
        RangeError.range(pageNo, 1, _totalPages, 'pageNo'),
      );
    }
    final existing = _pageFutureCache[pageNo];
    if (existing != null) {
      if (!prefetch) {
        _renderQueue.promote(pageNo);
      }
      return existing;
    }
    final cachedBytes = _pageBytesCache[pageNo];
    if (cachedBytes != null) {
      return _pageFutureCache[pageNo] = Future<Uint8List>.value(cachedBytes);
    }

    final future = _renderQueue
        .schedule(
          pageNo,
          () => widget.client.fetchRenderedPdfPage(
            mediaId,
            pageNo,
            width: _pdfViewerRenderWidth,
          ),
          priority: prefetch
              ? _WebPdfRenderPriority.background
              : _WebPdfRenderPriority.foreground,
        )
        .then((bytes) {
          if (_isCurrentViewerRequest(
                generation: generation,
                mediaId: mediaId,
                stableId: stableId,
              ) &&
              _shouldKeepPage(pageNo)) {
            _pageBytesCache[pageNo] = bytes;
            _pageImageProviderFor(pageNo, bytes);
          }
          return bytes;
        });
    _pageFutureCache[pageNo] = future;
    unawaited(
      future.catchError((_) {
        if (_isCurrentViewerRequest(
              generation: generation,
              mediaId: mediaId,
              stableId: stableId,
            ) &&
            identical(_pageFutureCache[pageNo], future)) {
          // Keep visible errors until retry. Metadata updates also resync the
          // visible page and must not automatically reissue a failed request.
          if (!identical(_leftFuture, future) && !identical(_rightFuture, future)) {
            _pageFutureCache.remove(pageNo);
          }
          _pageBytesCache.remove(pageNo);
          _evictPageImageProvider(pageNo);
        }
        return Uint8List(0);
      }),
    );
    return future;
  }

  void _syncPageFutures() {
    _leftFuture = _isRatingPage(_page) ? null : _loadPageBytes(_page);
    if (_twoPage) {
      final nextPage = _page + 1;
      _rightFuture = nextPage <= _lastPdfPage ? _loadPageBytes(nextPage) : null;
    } else {
      _rightFuture = null;
    }
    _schedulePagePrefetch();
    _pruneViewerPageCaches();
  }

  void _schedulePagePrefetch() {
    _deferredPrefetch.cancel();
    if (_loading || _leftFuture == null) return;
    if (!_initialPrefetchPending && !_webPerformance.reduceEffects) {
      _prefetchAdjacentPages();
      return;
    }
    _deferredPrefetch.schedule([
      _leftFuture!,
      if (_rightFuture != null) _rightFuture!,
    ], () {
      if (!mounted || html.document.visibilityState == 'hidden' ||
          !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      _initialPrefetchPending = false;
      _prefetchAdjacentPages();
    });
  }

  void _prefetchAdjacentPages() {
    final pages = <int>{_page - 1, _page + 1, _page + 2};
    if (_twoPage) {
      pages.add(_page + 3);
    }
    for (final pageNumber in pages) {
      if (pageNumber < 1) {
        continue;
      }
      if (_pageCountReliable && pageNumber > _totalPages) {
        continue;
      }
      unawaited(
        _loadPageBytes(
          pageNumber,
          prefetch: true,
        ).then<void>((_) {}, onError: (_, _) {}),
      );
    }
  }

  int get _ratingPage => _totalPages + 1;

  int get _firstPdfPage =>
      (widget.rangeBookmark?.firstPage ?? 1).clamp(1, _totalPages);

  int get _lastPdfPage =>
      (widget.rangeBookmark?.lastPage ?? _totalPages).clamp(1, _totalPages);

  int get _lastSelectablePage =>
      widget.rangeBookmark == null && _pageCountReliable
      ? _ratingPage
      : _lastPdfPage;

  bool _isRatingPage(int page) =>
      widget.rangeBookmark == null && _pageCountReliable && page == _ratingPage;

  void _setCurrentPage(int page) {
    setState(() {
      _hasMovedPageSinceLoad = true;
      _page = page.clamp(_firstPdfPage, _lastSelectablePage);
      _syncPageFutures();
    });
    _schedulePersistCurrentActivity();
  }

  Future<bool> _tryOpenPage(int page) async {
    if (page < 1) {
      return false;
    }
    if (_pageCountReliable && page > _ratingPage) {
      return false;
    }
    if (_isRatingPage(page)) {
      _setCurrentPage(page);
      return true;
    }
    if (page <= _totalPages) {
      _setCurrentPage(page);
      return true;
    }
    if (_pageCountReliable || _loading) {
      return false;
    }
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) {
      return false;
    }
    final stableId = widget.entry.stableId;
    final generation = _viewerGeneration;

    setState(() {
      _loading = true;
    });
    try {
      final bytes = await _loadPageBytes(page);
      if (!_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        return false;
      }
      setState(() {
        _pageBytesCache[page] = bytes;
        _pageFutureCache.remove(page);
        _pageImageProviderFor(page, bytes);
        _totalPages = page;
        _page = page;
        _syncPageFutures();
      });
      _schedulePersistCurrentActivity();
      return true;
    } catch (_) {
      if (!_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        return false;
      }
      setState(() {
        _pageCountReliable = true;
        _totalPages = page > 1 ? page - 1 : 1;
        _page = _page.clamp(1, _totalPages);
        _pageFutureCache.remove(page);
        _pageBytesCache.remove(page);
        _evictPageImageProvider(page);
        _syncPageFutures();
      });
      return false;
    } finally {
      if (_isCurrentViewerRequest(
        generation: generation,
        mediaId: mediaId,
        stableId: stableId,
      )) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  void _next() {
    final step = _twoPage && _rightFuture == null ? 1 : (_twoPage ? 2 : 1);
    final next = _page + step;
    if (widget.rangeBookmark != null) {
      if (next <= _lastPdfPage) _setCurrentPage(next);
      return;
    }
    if (_pageCountReliable && next <= _ratingPage) {
      _setCurrentPage(next);
      return;
    }
    if (next <= _totalPages) {
      _setCurrentPage(next);
      return;
    }
    if (!_pageCountReliable) {
      unawaited(_tryOpenPage(next));
    }
  }

  void _prev() {
    final step = _twoPage && _rightFuture == null ? 1 : (_twoPage ? 2 : 1);
    final prev = _page - step;
    if (prev >= _firstPdfPage ||
        (widget.rangeBookmark != null && _page > _firstPdfPage)) {
      _setCurrentPage(prev);
    }
  }

  Future<void> _toggleTwoPage() async {
    final nextValue = !_twoPage;
    setState(() {
      _twoPage = nextValue;
      _syncPageFutures();
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_twoPagePrefsKey, nextValue);
    } catch (error, stackTrace) {
      debugPrint('[WebPdfViewerPage] Failed to save reader prefs: $error');
      debugPrintStack(
        label: '[WebPdfViewerPage] _toggleTwoPage',
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _handleOpenDetail([BuildContext? context]) async {
    if (context != null) {
      final navigator = Navigator.of(context);
      if (navigator.canPop()) {
        navigator.pop();
        return;
      }
    }
    final onOpenDetail = widget.onOpenDetail;
    if (onOpenDetail == null) return;
    await onOpenDetail();
  }

  Future<void> _openDetailPage() async {
    final onOpenDetail = widget.onOpenDetail;
    if (onOpenDetail == null) return;
    await onOpenDetail();
  }

  Future<List<WebRemoteEntry>> _loadRelatedEntries() async {
    final mediaId = widget.entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) {
      return const <WebRemoteEntry>[];
    }
    final tags = await widget.client.fetchItemTags(mediaId);
    final authorNames = tags
        .where((tag) => tag.category == TagCategory.artist)
        .map((tag) => tag.name.trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final seriesNames = tags
        .where((tag) => tag.category == TagCategory.series)
        .map((tag) => tag.name.trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final related = <WebRemoteEntry>[];
    final seen = <String>{widget.entry.stableId};

    Future<void> addMatches(
      Iterable<String> values, {
      required bool series,
    }) async {
      for (final value in values) {
        if (related.length >= 4) return;
        final results = await widget.client.search(
          WebSearchQuery(
            raw: '',
            artist: series ? null : value,
            series: series ? value : null,
            mediaType: 'pdf',
          ),
          limit: 12,
        );
        for (final entry in results) {
          if (!entry.isPdf || !seen.add(entry.stableId)) continue;
          related.add(entry);
          if (related.length >= 4) return;
        }
      }
    }

    await addMatches(authorNames, series: false);
    if (related.length < 4) {
      await addMatches(seriesNames, series: true);
    }
    return related;
  }

  Widget _buildLoadError(String message, {required VoidCallback onRetry}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.x24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.cloud_off_outlined,
              color: context.colors.textSub,
              size: IconSize.x24,
            ),
            const SizedBox(height: Space.x12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.colors.textSub),
            ),
            const SizedBox(height: Space.x12),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('再試行'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPageImage(
    Future<Uint8List>? future, {
    required Alignment align,
    required bool isSpread,
    required int pageNumber,
  }) {
    if (future == null) {
      return const SizedBox.shrink();
    }

    return FutureBuilder<Uint8List>(
      key: ValueKey<String>(
        'pdf:${widget.entry.stableId}:$pageNumber:${identityHashCode(future)}',
      ),
      future: future,
      initialData: _pageBytesCache[pageNumber],
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildLoadError(
            'ページ画像の読み込みに失敗しました。\n${snapshot.error}',
            onRetry: () {
              setState(() {
                _pageFutureCache.remove(pageNumber);
                _pageBytesCache.remove(pageNumber);
                _evictPageImageProvider(pageNumber);
                _syncPageFutures();
              });
            },
          );
        }

        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final image = Image(
          image: _pageImageProviderFor(pageNumber, snapshot.data!),
          fit: isSpread ? BoxFit.fitHeight : BoxFit.fitWidth,
          alignment: align,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
        );

        return InteractiveViewer(
          minScale: 0.5,
          maxScale: 6,
          alignment: align,
          child: Align(
            alignment: align,
            child: DecoratedBox(
              decoration: const BoxDecoration(color: Paper.page),
              child: image,
            ),
          ),
        );
      },
    );
  }

  Widget _buildRatingPage() {
    return Center(child: SingleChildScrollView(child: _buildRatingPanel()));
  }

  Widget _buildRatingPanel() {
    final current = _rating;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.colors.surface,
            borderRadius: BorderRadius.circular(Corner.x16),
            border: Border.all(color: context.colors.divider),
          ),
          child: Padding(
            padding: const EdgeInsets.all(Space.x24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.star_rate_rounded,
                  color: context.colors.rating,
                  size: IconSize.x24,
                ),
                const SizedBox(height: Space.x12),
                Text(
                  _entryDisplayTitle(widget.entry),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: context.colors.text,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: Space.x16),
                Text('評価', style: TextStyle(color: context.colors.textSub)),
                const SizedBox(height: Space.x12),
                Wrap(
                  spacing: Space.x8,
                  children: <Widget>[
                    for (final value in const <int>[3, 4, 5])
                      ChoiceChip(
                        label: Text('$value'),
                        selected: current == value,
                        showCheckmark: false,
                        avatar: Icon(
                          current == value ? Icons.star : Icons.star_border,
                          size: IconSize.x16,
                          color: current == value
                              ? context.colors.primaryText
                              : context.colors.rating,
                        ),
                        onSelected: (_) {
                          setState(() => _rating = value);
                          unawaited(widget.onRatingChanged?.call(value));
                        },
                      ),
                  ],
                ),
                const SizedBox(height: Space.x12),
                TextButton.icon(
                  onPressed: current == null
                      ? null
                      : () {
                          setState(() => _rating = null);
                          unawaited(widget.onRatingChanged?.call(null));
                        },
                  icon: const Icon(Icons.clear),
                  label: const Text('評価をクリア'),
                ),
                FutureBuilder<List<WebRemoteEntry>>(
                  future: _relatedEntriesFuture ??= _loadRelatedEntries(),
                  builder: (context, snapshot) {
                    final entries = snapshot.data ?? const <WebRemoteEntry>[];
                    if (entries.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: Space.x16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '関連作品',
                            style: TextStyle(
                              color: context.colors.textSub,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: Space.x8),
                          Wrap(
                            spacing: Space.x8,
                            runSpacing: Space.x8,
                            children: [
                              for (final entry in entries)
                                SizedBox(
                                  width: 178,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.all(Space.x8),
                                    ),
                                    onPressed: widget.onOpenRelatedEntry == null
                                        ? null
                                        : () => unawaited(
                                            widget.onOpenRelatedEntry!(entry),
                                          ),
                                    icon: _RemoteThumbnail(
                                      key: ValueKey(entry.stableId),
                                      client: widget.client,
                                      entry: entry,
                                      width: 64,
                                      height: 88,
                                      borderRadius: Corner.x8,
                                    ),
                                    label: Text(
                                      _entryDisplayTitle(entry),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.left,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildViewerBody() {
    if (_loading && _leftFuture == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_loadError != null) {
      return _buildLoadError(
        'PDF 表示ページを読み込めませんでした。\n$_loadError',
        onRetry: _loadViewer,
      );
    }
    return Stack(
      children: <Widget>[
        Center(
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (_isRatingPage(_page)) {
                return _buildRatingPage();
              }
              final gap = constraints.maxWidth < Breakpoint.medium ? Space.x4 : Space.x12;
              final isSpread = _twoPage;
              final pageWidth = isSpread
                  ? (constraints.maxWidth - gap) / 2.0
                  : constraints.maxWidth;

              return Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  SizedBox(
                    width: pageWidth,
                    child: _buildPageImage(
                      _leftFuture,
                      align: isSpread
                          ? Alignment.centerRight
                          : Alignment.center,
                      isSpread: isSpread,
                      pageNumber: _page,
                    ),
                  ),
                  if (isSpread) ...<Widget>[
                    SizedBox(width: gap),
                    SizedBox(
                      width: pageWidth,
                      child: _isRatingPage(_page + 1)
                          ? _buildRatingPage()
                          : _buildPageImage(
                              _rightFuture,
                              align: Alignment.centerLeft,
                              isSpread: isSpread,
                              pageNumber: _page + 1,
                            ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
        Positioned.fill(
          child: Row(
            children: [
              Expanded(
                flex: 22,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _prev,
                ),
              ),
              const Spacer(flex: 56),
              Expanded(
                flex: 22,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _next,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _addRangeBookmark() async {
    final mediaId = widget.entry.resolvedMediaId;
    if (!_canAddRangeBookmark || mediaId == null) return;
    await showPdfRangeBookmarkDialog(
      context,
      store: widget.client.pdfRangeBookmarks,
      mediaId: mediaId,
      folder: widget.entry.folderRaw,
      sourceTitle: _entryDisplayTitle(widget.entry),
      currentPage: _page,
      totalPages: _totalPages,
      loadPage: (page) => widget.client.fetchRenderedPdfPage(mediaId, page, width: 720),
    );
  }

  bool get _canAddRangeBookmark =>
      !_loading && _pageCountReliable && widget.entry.hasMediaId;

  Widget _buildPageSelector({required bool compact}) {
    final totalPagesText = widget.rangeBookmark != null
        ? '$_firstPdfPage–$_lastPdfPage'
        : _pageCountReliable
        ? '$_totalPages + 評価'
        : '$_totalPages+';
    final pageText = _isRatingPage(_page) ? '評価' : '$_page / $totalPagesText';
    final selectedPage = _page.clamp(_firstPdfPage, _lastSelectablePage);
    final selectableCount = _lastSelectablePage - _firstPdfPage + 1;

    if ((widget.rangeBookmark == null &&
            (!_pageCountReliable || _totalPages <= 1)) ||
        selectableCount <= 1) {
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? Space.x12 : Space.x16,
          vertical: compact ? Space.x8 : Space.x12,
        ),
        decoration: BoxDecoration(
          color: context.colors.raised,
          borderRadius: BorderRadius.circular(Corner.x8),
          border: Border.all(color: context.colors.divider),
        ),
        child: Text(
          pageText,
          style: TextStyle(
            color: context.colors.text,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? Space.x8 : Space.x12),
      decoration: BoxDecoration(
        color: context.colors.raised,
        borderRadius: BorderRadius.circular(Corner.x8),
        border: Border.all(color: context.colors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: selectedPage,
          isDense: true,
          menuMaxHeight: compact ? 320 : 420,
          dropdownColor: Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(Corner.x12),
          iconEnabledColor: context.colors.textSub,
          // This style replaces the theme's, so name the bundled font here;
          // otherwise '評価' downloads a fallback font and stalls the reader.
          style: TextStyle(
            color: context.colors.text,
            fontFamily: 'Roboto', // The font the digits already used.
            fontFamilyFallback: [webJapaneseFontFamily],
            fontWeight: FontWeight.w700,
          ),
          selectedItemBuilder: (context) =>
              List<Widget>.generate(selectableCount, (index) {
                final pageNumber = index + _firstPdfPage;
                return Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? Space.x4 : Space.x8,
                      vertical: compact ? Space.x8 : Space.x8,
                    ),
                    child: Text(
                      _isRatingPage(pageNumber)
                          ? '評価'
                          : '$pageNumber / ${widget.rangeBookmark != null ? totalPagesText : _totalPages}',
                      // Roboto's line height: the bundled font is taller, and the
                      // tallest entry would push the page number out of view.
                      style: _isRatingPage(pageNumber)
                          ? const TextStyle(height: 1.17)
                          : null,
                    ),
                  ),
                );
              }),
          items: List<DropdownMenuItem<int>>.generate(selectableCount, (index) {
            final pageNumber = index + _firstPdfPage;
            return DropdownMenuItem<int>(
              value: pageNumber,
              child: Text(_isRatingPage(pageNumber) ? '評価' : 'ページ $pageNumber'),
            );
          }),
          onChanged: _loading
              ? null
              : (value) {
                  if (value == null || value == _page) {
                    return;
                  }
                  _setCurrentPage(value);
                },
        ),
      ),
    );
  }

  Widget _buildToolbar() {
    final canPrev = _page > 1;
    final canNext =
        !_loading &&
        (!_pageCountReliable || _page + (_twoPage ? 2 : 1) <= _ratingPage);

    return Wrap(
      spacing: Space.x8,
      runSpacing: Space.x8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        OutlinedButton.icon(
          onPressed: canPrev ? _prev : null,
          icon: const Icon(Icons.chevron_left),
          label: const Text('前'),
        ),
        _buildPageSelector(compact: false),
        OutlinedButton.icon(
          onPressed: canNext ? _next : null,
          icon: const Icon(Icons.chevron_right),
          label: const Text('次'),
        ),
        TextButton.icon(
          onPressed: _toggleTwoPage,
          icon: const Icon(Icons.swap_horiz),
          label: Text(_twoPage ? '見開き ON' : '見開き OFF'),
        ),
      ],
    );
  }

  Widget _buildViewerControls() {
    final canPrev = _page > _firstPdfPage;
    final canNext =
        !_loading &&
        (widget.rangeBookmark != null
            ? _page + (_twoPage ? 2 : 1) <= _lastPdfPage
            : !_pageCountReliable || _page + (_twoPage ? 2 : 1) <= _ratingPage);
    return ReaderControls(
      page: _page,
      firstPage: _firstPdfPage,
      lastPage: widget.rangeBookmark != null || _pageCountReliable
          ? _lastSelectablePage
          : _firstPdfPage,
      labelOf: (page) => _isRatingPage(page) ? '評価' : '${page}ページ',
      onPage: _loading ? null : _setCurrentPage,
      onPrevious: canPrev ? _prev : null,
      onNext: canNext ? _next : null,
      pageSelector: _buildPageSelector(compact: true),
      actions: [
        ReaderAction(
          icon: Icons.bookmark_add_outlined,
          label: '範囲しおり',
          tooltip: addPdfRangeBookmarkLabel,
          onPressed: _canAddRangeBookmark ? _addRangeBookmark : null,
        ),
        ReaderAction(
          icon: Icons.menu_book_rounded,
          label: '見開き',
          tooltip: _twoPage ? '見開きをオフ' : '見開きをオン',
          selected: _twoPage,
          onPressed: _toggleTwoPage,
        ),
        ReaderAction(
          icon: Icons.fullscreen,
          label: '集中表示',
          onPressed: () => setState(() => _focusReading = true),
        ),
      ],
    );
  }

  Widget _buildCompactViewerHeader(BuildContext context) {
    final canReturn =
        Navigator.of(context).canPop() || widget.onOpenDetail != null;

    return Material(
      color: context.colors.bg,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 56,
          child: Row(
            children: <Widget>[
              const SizedBox(width: Space.x4),
              IconButton(
                onPressed: canReturn ? () => _handleOpenDetail(context) : null,
                tooltip: '戻る',
                icon: const Icon(Icons.arrow_back_ios_new_rounded),
              ),
              const SizedBox(width: Space.x4),
              Expanded(
                child: Text(
                  _entryDisplayTitle(widget.entry),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.titleSmall,
                ),
              ),
              if (_gamepadConnected)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.x8),
                  child: Tooltip(
                    message: 'A / →: 次  B: 戻る  ← / L1: 前  X: 見開き  Y / Start: 作品詳細',
                    child: Icon(
                      Icons.sports_esports_rounded,
                      size: IconSize.x20,
                      color: Theme.of(context).colorScheme.secondary,
                    ),
                  ),
                ),
              if (widget.onOpenDetail != null)
                IconButton(
                  onPressed: _openDetailPage,
                  tooltip: '作品詳細',
                  icon: const Icon(Icons.info_outline),
                ),
              const SizedBox(width: Space.x4),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return WebReaderKeyboardShortcuts(
      enabled: !_loading,
      onPreviousPage: _prev,
      onEscape: _focusReading
          ? () => setState(() => _focusReading = false)
          : null,
      onNextPage: _next,
      child: _buildViewerScaffold(context),
    );
  }

  Widget _buildViewerScaffold(BuildContext context) {
    if (widget.entry.isPdf) {
      return Scaffold(
        backgroundColor: context.colors.bg,
        body: Column(
          children: <Widget>[
            if (!_focusReading) _buildCompactViewerHeader(context),
            Expanded(
              child: ColoredBox(
                color: context.colors.bg,
                child: SafeArea(
                  top: _focusReading,
                  bottom: _focusReading,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _buildViewerBody(),
                      if (_focusReading)
                        Positioned(
                          top: Space.x8,
                          right: Space.x8,
                          child: IconButton.filledTonal(
                            tooltip: '集中表示を解除',
                            autofocus: true,
                            onPressed: () =>
                                setState(() => _focusReading = false),
                            icon: const Icon(Icons.fullscreen_exit),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (!_focusReading) _buildViewerControls(),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: <Widget>[
            if (widget.onOpenDetail != null) ...[
              TextButton.icon(
                onPressed: _handleOpenDetail,
                style: TextButton.styleFrom(foregroundColor: context.colors.text),
                icon: const Icon(Icons.description_outlined),
                label: const Text('PDF詳細'),
              ),
              const SizedBox(width: Space.x12),
            ],
            Expanded(
              child: Text(
                _entryDisplayTitle(widget.entry),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            onPressed: !widget.entry.hasMediaId
                ? null
                : () => widget.client.openPdfInNewTab(
                    widget.entry.resolvedMediaId!,
                  ),
            tooltip: '新しいタブで開く',
            icon: const Icon(Icons.open_in_new),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.x16, Space.x12, Space.x16, Space.x16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: Space.x8,
                runSpacing: Space.x8,
                children: <Widget>[
                  const Chip(
                    avatar: Icon(Icons.picture_as_pdf_outlined, size: IconSize.x20),
                    label: Text('PDF'),
                  ),
                  Chip(
                    avatar: const Icon(Icons.folder_open, size: IconSize.x20),
                    label: Text(widget.entry.folderRaw),
                  ),
                  Chip(
                    avatar: const Icon(Icons.menu_book_outlined, size: IconSize.x20),
                    label: Text('$_totalPages ページ'),
                  ),
                ],
              ),
              const SizedBox(height: Space.x12),
              _buildToolbar(),
              const SizedBox(height: Space.x12),
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.colors.surface,
                    borderRadius: BorderRadius.circular(Corner.x12),
                    border: Border.all(color: context.colors.divider),
                  ),
                  child: _buildViewerBody(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _WebPdfRenderPriority { foreground, background }

class _WebPdfRenderQueue {
  final int maxConcurrent;
  final Queue<_QueuedWebPdfRender> _foreground = Queue<_QueuedWebPdfRender>();
  final Queue<_QueuedWebPdfRender> _background = Queue<_QueuedWebPdfRender>();
  final Map<int, _QueuedWebPdfRender> _pendingByPage =
      <int, _QueuedWebPdfRender>{};
  int _activeForeground = 0;
  int _activeBackground = 0;

  _WebPdfRenderQueue({required this.maxConcurrent});

  Future<Uint8List> schedule(
    int pageNumber,
    Future<Uint8List> Function() operation, {
    required _WebPdfRenderPriority priority,
  }) {
    final task = _QueuedWebPdfRender(pageNumber, operation, priority);
    _pendingByPage[pageNumber] = task;
    _queueFor(priority).add(task);
    _pump();
    return task.completer.future;
  }

  void promote(int pageNumber) {
    final task = _pendingByPage[pageNumber];
    if (task == null || task.priority == _WebPdfRenderPriority.foreground) {
      return;
    }
    _background.remove(task);
    task.priority = _WebPdfRenderPriority.foreground;
    _foreground.add(task);
    _pump();
  }

  void cancel(int pageNumber) {
    final task = _pendingByPage.remove(pageNumber);
    if (task == null) {
      return;
    }
    if (_queueFor(task.priority).remove(task)) {
      task.completer.completeError(const _WebPdfRenderCancelled());
    }
  }

  Queue<_QueuedWebPdfRender> _queueFor(_WebPdfRenderPriority priority) =>
      priority == _WebPdfRenderPriority.foreground ? _foreground : _background;

  void _pump() {
    while (_activeForeground + _activeBackground < maxConcurrent) {
      if (_foreground.isNotEmpty) {
        _start(_foreground.removeFirst(), _WebPdfRenderPriority.foreground);
      } else if (_activeBackground == 0 && _background.isNotEmpty) {
        _start(_background.removeFirst(), _WebPdfRenderPriority.background);
      } else {
        return;
      }
    }
  }

  void _start(_QueuedWebPdfRender task, _WebPdfRenderPriority priority) {
    _pendingByPage.remove(task.pageNumber);
    if (priority == _WebPdfRenderPriority.foreground) {
      _activeForeground++;
    } else {
      _activeBackground++;
    }
    unawaited(() async {
      try {
        task.completer.complete(await task.operation());
      } catch (error, stackTrace) {
        task.completer.completeError(error, stackTrace);
      } finally {
        if (priority == _WebPdfRenderPriority.foreground) {
          _activeForeground--;
        } else {
          _activeBackground--;
        }
        _pump();
      }
    }());
  }
}

class _QueuedWebPdfRender {
  final int pageNumber;
  final Future<Uint8List> Function() operation;
  final Completer<Uint8List> completer = Completer<Uint8List>();
  _WebPdfRenderPriority priority;

  _QueuedWebPdfRender(this.pageNumber, this.operation, this.priority);
}

class _WebPdfRenderCancelled implements Exception {
  const _WebPdfRenderCancelled();
}

class _HitomiThumbnail extends StatefulWidget {
  final WebRemoteApiClient? client;
  final int galleryId;

  const _HitomiThumbnail({
    super.key,
    required this.client,
    required this.galleryId,
  });

  @override
  State<_HitomiThumbnail> createState() => _HitomiThumbnailState();
}

class _HitomiThumbnailState extends State<_HitomiThumbnail> {
  Future<Uint8List>? _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _HitomiThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client ||
        oldWidget.galleryId != widget.galleryId) {
      _load();
    }
  }

  void _load() {
    final client = widget.client;
    _future = client?.fetchHitomiThumbnail(widget.galleryId);
  }

  Widget _frame(Widget child) {
    return Container(
      color: context.colors.raised,
      alignment: Alignment.center,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final future = _future;
    if (future == null) {
      return _frame(const Icon(Icons.image_not_supported_outlined));
    }
    return FutureBuilder<Uint8List>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _frame(
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        final bytes = snapshot.data;
        if (snapshot.hasError || bytes == null || bytes.isEmpty) {
          return _frame(const Icon(Icons.image_not_supported_outlined));
        }
        return Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
      },
    );
  }
}

class _RemoteThumbnail extends StatefulWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final double width;
  final double height;
  final double borderRadius;

  final int page;

  /// Takes the size of its parent; width and height only choose the picture.
  final bool fill;

  /// Draws only the colours of the cover, as a ground for text.
  final bool backdrop;

  const _RemoteThumbnail({
    super.key,
    required this.client,
    required this.entry,
    this.width = 132,
    this.height = 184,
    this.borderRadius = Corner.x8,
    this.page = 1,
    this.fill = false,
    this.backdrop = false,
  });

  @override
  State<_RemoteThumbnail> createState() => _RemoteThumbnailState();
}

class _RemoteThumbnailState extends State<_RemoteThumbnail> {
  static final _loads = _WebPdfRenderQueue(maxConcurrent: 2);
  static int _nextRequestId = 0;
  int? _requestId;
  Future<Uint8List>? _future;
  int _retryCount = 0;
  bool _retryScheduled = false;
  String? _loadedPdfRevision;

  void _onPdfEdited() {
    final revision = widget.client?.pdfEditRevision(widget.entry.resolvedMediaId ?? '');
    if (!mounted || revision == _loadedPdfRevision) return;
    setState(() {
      _retryCount = 0;
      _refreshFuture();
    });
  }

  @override
  void initState() {
    super.initState();
    _refreshFuture();
    widget.client?.pdfChanges.addListener(_onPdfEdited);
  }

  @override
  void didUpdateWidget(covariant _RemoteThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client) {
      oldWidget.client?.pdfChanges.removeListener(_onPdfEdited);
      widget.client?.pdfChanges.addListener(_onPdfEdited);
    }
    if (oldWidget.entry.stableId != widget.entry.stableId ||
        oldWidget.client != widget.client ||
        oldWidget.width != widget.width ||
        oldWidget.height != widget.height) {
      _retryCount = 0;
      _retryScheduled = false;
      _refreshFuture();
    }
  }

  void _refreshFuture({bool refresh = false}) {
    final previous = _requestId;
    if (previous != null) _loads.cancel(previous);
    final requestId = _requestId = ++_nextRequestId;
    final client = widget.client;
    _loadedPdfRevision = client?.pdfEditRevision(widget.entry.resolvedMediaId ?? '');
    if (client == null ||
        widget.entry.isFolder ||
        !widget.entry.hasMediaId) {
      _future = null;
      return;
    }
    final mediaId = widget.entry.resolvedMediaId!;
    final width = _webPerformance.thumbnailDimension(widget.width);
    final height = _webPerformance.thumbnailDimension(widget.height);
    final page = widget.entry.isPdf ? widget.page : null;
    Future<Uint8List> load() => client.fetchThumbnail(
      mediaId, width: width, height: height, page: page, refresh: refresh,
    );
    _future = !_webPerformance.reduceEffects ? load() : () async {
      // Wait outside the queue so scrolling tiles cannot block other requests.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      Future<void> waitForIdle() async {
        while (mounted && _requestId == requestId &&
            (Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ?? false)) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (!mounted || _requestId != requestId) {
          throw const _WebPdfRenderCancelled();
        }
      }

      await waitForIdle();
      final bytes = await _loads.schedule(
        requestId,
        load,
        priority: _WebPdfRenderPriority.foreground,
      );
      // Network completion must not trigger image decoding during a fling.
      await waitForIdle();
      return bytes;
    }();
    // Queued work may be cancelled before FutureBuilder is attached.
    unawaited(_future!.then<void>((_) {}, onError: (Object _, StackTrace __) {}));
  }

  void _scheduleRetry() {
    if (_retryScheduled || _retryCount >= 1) {
      return;
    }
    _retryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (!mounted) {
        return;
      }
      setState(() {
        _retryScheduled = false;
        _retryCount += 1;
        _refreshFuture(refresh: true);
      });
    });
  }

  @override
  void dispose() {
    if (_requestId != null) _loads.cancel(_requestId!);
    widget.client?.pdfChanges.removeListener(_onPdfEdited);
    super.dispose();
  }

  double? get _width => widget.fill ? null : widget.width;
  double? get _height => widget.fill ? null : widget.height;

  Widget _shell(Widget child) {
    if (widget.backdrop) return const CoverBackdrop();
    return Container(
      width: _width,
      height: _height,
      decoration: BoxDecoration(
        color: context.colors.raised,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        border: widget.fill ? null : Border.all(color: context.colors.divider),
      ),
      alignment: Alignment.center,
      child: child,
    );
  }

  Widget _loadingPlaceholder() => _shell(
    Icon(Icons.image_outlined, color: context.colors.textSub),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.entry.isFolder) {
      return _shell(
        Icon(Icons.folder_copy_outlined, size: IconSize.x24, color: context.colors.textSub),
      );
    }

    if (_future == null) {
      return _shell(
        Icon(
          Icons.broken_image_outlined,
          size: IconSize.x24,
          color: context.colors.textSub,
        ),
      );
    }

    return RepaintBoundary(
      child: FutureBuilder<Uint8List>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return _loadingPlaceholder();
          }
          if (snapshot.hasError) {
            _scheduleRetry();
            if (_retryScheduled) {
              return _loadingPlaceholder();
            }
            return _shell(
              Icon(
                widget.entry.isPdf
                    ? Icons.picture_as_pdf
                    : Icons.image_not_supported_outlined,
                size: IconSize.x24,
                color: context.colors.textSub,
              ),
            );
          }
          final bytes = snapshot.data;
          if (bytes == null || bytes.isEmpty) {
            _scheduleRetry();
            if (_retryScheduled) {
              return _loadingPlaceholder();
            }
            return _shell(
              Icon(
                Icons.image_not_supported_outlined,
                size: IconSize.x24,
                color: context.colors.textSub,
              ),
            );
          }
          if (widget.backdrop) return CoverBackdrop(image: MemoryImage(bytes));
          return ClipRRect(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            child: Image.memory(
              bytes,
              width: _width,
              height: _height,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
          );
        },
      ),
    );
  }
}

extension _IterableFirstOrNull<E> on Iterable<E> {
  E? get firstOrNull => isEmpty ? null : first;
}
