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

import '../models/mediaItem.dart';
import '../models/metadata_settings.dart';
import '../models/reading_progress.dart';
import '../models/tag.dart';
import '../widgets/gallery_tag_picker.dart';
import '../widgets/hitomi_search_controls.dart';
import '../scene/generated_gallery_page.dart';
import '../scene/widgets/inspector_pane.dart';
import '../scene/widgets/pdf_range_bookmarks.dart';
import '../scene/widgets/reading_resume_card.dart';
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
import 'web_performance_policy.dart';
import 'web_deferred_prefetch.dart';
import 'web_top_entries.dart';
import 'web_url_import_sheet.dart';
import 'web_url_import_tracker.dart';

final _webPerformance = WebPerformancePolicy.fromUserAgent(
  html.window.navigator.userAgent,
);

enum _WebMediaFilter {
  pdf('PDF');

  final String label;
  const _WebMediaFilter(this.label);
}

enum _WebRemoteSurface { home, browse, hitomiSearch }

enum _WebBrowserDisplayMode {
  list(label: 'リスト', compactLabel: '一覧', icon: Icons.view_agenda_outlined),
  tile(label: 'タイル', compactLabel: '1枚', icon: Icons.crop_portrait_rounded),
  threeUp(label: '3列', compactLabel: '3列', icon: Icons.grid_view_rounded);

  final String label;
  final String compactLabel;
  final IconData icon;

  const _WebBrowserDisplayMode({
    required this.label,
    required this.compactLabel,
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
                right: 12,
                bottom: 12,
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
      shadowColor: Colors.black54,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 310),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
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
                borderRadius: BorderRadius.circular(7),
              ),
              child: Icon(
                Icons.sports_esports_rounded,
                size: 17,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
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
        borderRadius: BorderRadius.circular(5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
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
  defaultValue: '1.0.264+274',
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
  final _scaffoldKey = GlobalKey<ScaffoldState>();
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
  List<WebRemoteEntry> _homePreviewEntries = const <WebRemoteEntry>[];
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
  _WebMediaFilter _filter = _WebMediaFilter.pdf;
  _WebRemoteSurface _surface = _WebRemoteSurface.home;
  _WebBrowserSortMode _browserSortMode = _WebBrowserSortMode.newest;
  _WebBrowserDisplayMode _browserDisplayMode = _WebBrowserDisplayMode.tile;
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
  int _webSeriesSuggestionLoadVersion = 0;
  int _hitomiSearchLoadVersion = 0;
  bool _hitomiSearching = false;
  bool _hitomiImporting = false;
  UrlImportTracker<WebRemoteUrlImportResult>? _urlImportTracker;
  final ValueNotifier<UrlImportStatus<WebRemoteUrlImportResult>?>
  _urlImportProgress = ValueNotifier(null);
  final Map<int, WebHitomiSearchResult> _hitomiSelectedResults = {};
  Set<int> _hitomiImportedIds = {};
  bool _bulkSelectionMode = false;
  final Set<String> _selectedMediaIds = <String>{};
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
        _homePreviewEntries = const <WebRemoteEntry>[];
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

  Future<void> _loadEntries({
    bool reuseHomeOnEmptyQuery = true,
    bool resetPage = true,
  }) async {
    final client = _client;
    final folderRaw = _selectedFolderRaw;
    if (client == null || folderRaw == null || folderRaw.trim().isEmpty) {
      setState(() {
        _entries = const <WebRemoteEntry>[];
        _selectedEntry = null;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final rawQuery = _searchController.text.trim();
      final myListKind = _browseMyListKind;
      List<WebRemoteEntry> fetched;
      if (myListKind != null) {
        fetched = _webHomeMyListEntries(_homeEntries, myListKind);
        if (rawQuery.isNotEmpty) {
          final searched = await _loadPdfEntries(
            client,
            folderRaw: folderRaw,
            rawQuery: rawQuery,
          );
          final searchedIds = searched.map((entry) => entry.stableId).toSet();
          fetched = fetched
              .where((entry) => searchedIds.contains(entry.stableId))
              .toList(growable: false);
        }
      } else {
        fetched =
            rawQuery.isEmpty && reuseHomeOnEmptyQuery && _homeEntries.isNotEmpty
            ? _homeEntries
            : _sortedPdfEntries(
                await _loadPdfEntries(
                  client,
                  folderRaw: folderRaw,
                  rawQuery: rawQuery,
                ),
              );
      }
      final selectedTags = _browserTagFilters.values.toList();
      if (selectedTags.isNotEmpty) {
        final tagsById = await _loadBrowserTags(client, fetched);
        if (!mounted || client != _client || folderRaw != _selectedFolderRaw) return;
        fetched = fetched.where((entry) => matchesGalleryTags(
          tagsById[entry.resolvedMediaId] ?? const <Tag>[],
          selectedTags,
        )).toList();
      }
      final filtered = _sortBrowserEntries(_applyFilter(fetched));
      final previousSelectedId = _selectedEntry?.stableId;
      WebRemoteEntry? nextSelected = _selectedEntry;
      if (nextSelected != null) {
        final stableId = nextSelected.stableId;
        nextSelected = filtered
            .where((entry) => entry.stableId == stableId)
            .cast<WebRemoteEntry?>()
            .firstOrNull;
      }
      nextSelected ??= filtered.cast<WebRemoteEntry?>().firstOrNull;
      if (!mounted) return;
      setState(() {
        _entries = filtered;
        _selectedMediaIds.removeWhere(
          (mediaId) => !filtered.any((entry) => entry.mediaId == mediaId),
        );
        _selectedEntry = nextSelected;
        if (nextSelected?.stableId != previousSelectedId ||
            nextSelected == null ||
            nextSelected.isFolder) {
          _showBrowserInspector = false;
        }
        if (resetPage) {
          _browserPage = 1;
        }
        if (rawQuery.isEmpty && myListKind == null && selectedTags.isEmpty) {
          _homeEntries = filtered;
          _homeErrorMessage = null;
        }
        _statusMessage = myListKind == null
            ? rawQuery.isEmpty && selectedTags.isEmpty
                  ? 'PDF 一覧: ${filtered.length}件'
                  : 'PDF 検索: ${filtered.length}件'
            : 'マイリスト（${_webHomeMyListLabel(myListKind)}）: ${filtered.length}件';
      });
      unawaited(_refreshWebSeriesSuggestions(filtered));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _entries = const <WebRemoteEntry>[];
        _selectedEntry = null;
        _errorMessage = error.toString();
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  List<WebRemoteEntry> _sortedPdfEntries(Iterable<WebRemoteEntry> entries) {
    final sorted = entries.toList(growable: false);
    sorted.sort(_compareEntriesByModifiedThenName);
    return sorted;
  }

  int _compareEntriesByModifiedThenName(
    WebRemoteEntry left,
    WebRemoteEntry right,
  ) {
    final leftModified = left.modifiedAt?.millisecondsSinceEpoch ?? 0;
    final rightModified = right.modifiedAt?.millisecondsSinceEpoch ?? 0;
    final modifiedCompare = rightModified.compareTo(leftModified);
    if (modifiedCompare != 0) {
      return modifiedCompare;
    }
    return left.displayName.toLowerCase().compareTo(
      right.displayName.toLowerCase(),
    );
  }

  DateTime? _recentSortDateForEntry(WebRemoteEntry entry) {
    return _recentActivityForEntry(entry)?.lastReadAt.toLocal() ??
        _lastViewedAtForEntry(entry);
  }

  List<WebRemoteEntry> _sortBrowserEntries(Iterable<WebRemoteEntry> entries) {
    final sorted = entries.toList(growable: false);
    switch (_browserSortMode) {
      case _WebBrowserSortMode.newest:
        sorted.sort((left, right) {
          final addedCompare = _addedAtForEntry(
            right,
          ).compareTo(_addedAtForEntry(left));
          if (addedCompare != 0) {
            return addedCompare;
          }
          return _compareEntriesByModifiedThenName(left, right);
        });
        break;
      case _WebBrowserSortMode.unread:
        sorted.sort((left, right) {
          final leftUnread = _isUnreadEntry(left);
          final rightUnread = _isUnreadEntry(right);
          if (leftUnread != rightUnread) {
            return rightUnread ? 1 : -1;
          }
          final addedCompare = _addedAtForEntry(
            right,
          ).compareTo(_addedAtForEntry(left));
          if (addedCompare != 0) {
            return addedCompare;
          }
          return _compareEntriesByModifiedThenName(left, right);
        });
        break;
      case _WebBrowserSortMode.recentlyViewed:
        sorted.sort((left, right) {
          final leftViewed = _recentSortDateForEntry(left);
          final rightViewed = _recentSortDateForEntry(right);
          final leftHasViewed = leftViewed != null;
          final rightHasViewed = rightViewed != null;
          if (leftHasViewed != rightHasViewed) {
            return rightHasViewed ? 1 : -1;
          }
          if (leftViewed != null && rightViewed != null) {
            final viewedCompare = rightViewed.compareTo(leftViewed);
            if (viewedCompare != 0) {
              return viewedCompare;
            }
          }
          final addedCompare = _addedAtForEntry(
            right,
          ).compareTo(_addedAtForEntry(left));
          if (addedCompare != 0) {
            return addedCompare;
          }
          return _compareEntriesByModifiedThenName(left, right);
        });
        break;
    }
    return sorted;
  }

  Future<void> _refreshHomeEntries({bool force = false}) async {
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
    final showPreview = _homeEntries.isEmpty;
    setState(() {
      _homeLoading = true;
      _homePreviewEntries = const <WebRemoteEntry>[];
      _homeErrorMessage = null;
    });

    try {
      final recentActivityFuture = readingProgressService
          .fetchRecent(limit: 200)
          .catchError((_) => const <ReadingProgressEntry>[]);
      final fetched = await _loadPdfEntries(
        client,
        folderRaw: folderRaw,
        rawQuery: '',
        onFirstPage: showPreview
            ? (entries) {
                if (!isCurrent()) return;
                setState(() => _homePreviewEntries = entries);
              }
            : null,
      );
      if (!isCurrent()) return;
      final sorted = _sortedPdfEntries(fetched);
      setState(() {
        _homeEntries = sorted;
        _homePreviewEntries = const <WebRemoteEntry>[];
        _homeLoading = false;
      });
      if (showPreview && _surface == _WebRemoteSurface.home) {
        unawaited(_refreshWebSeriesSuggestions(sorted));
      }

      final recentActivity = await recentActivityFuture;
      if (!isCurrent()) return;
      setState(() {
        _homeRecentActivityById =
            _mapHomeRecentActivity(_homeEntries, recentActivity);
      });
    } catch (error) {
      if (!isCurrent()) return;
      setState(() {
        _homeLoading = false;
        _homeErrorMessage = error.toString();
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

  Future<List<WebRemoteEntry>> _loadPdfEntries(
    WebRemoteApiClient client, {
    required String folderRaw,
    required String rawQuery,
    ValueChanged<List<WebRemoteEntry>>? onFirstPage,
  }) async {
    final query = _buildPdfOnlySearchQuery(rawQuery);
    const pageSize = 1000;
    final entries = <WebRemoteEntry>[];
    var offset = 0;

    while (true) {
      final firstPage = offset == 0 && onFirstPage != null;
      final limit = firstPage ? 24 : pageSize;
      final page = await client.search(
        query,
        folderRaw: folderRaw,
        kind: 'pdf',
        limit: limit,
        offset: offset,
      );
      entries.addAll(page.where((entry) => entry.isPdf));
      if (page.length < limit) break;
      if (firstPage && entries.isNotEmpty) {
        onFirstPage?.call(entries.take(10).toList(growable: false));
      }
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

  Future<void> _refreshWebSeriesSuggestions(
    List<WebRemoteEntry> entries,
  ) async {
    final loadVersion = ++_webSeriesSuggestionLoadVersion;
    final client = _client;
    final folderRaw = _selectedFolderRaw;
    if (client == null || entries.isEmpty) {
      if (mounted) {
        setState(() => _webSeriesSuggestions = const <String>{});
      }
      return;
    }

    final next = <String>{};
    var processed = 0;
    for (final entry in entries.take(300)) {
      if (++processed % 64 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      if (!mounted || client != _client || folderRaw != _selectedFolderRaw ||
          loadVersion != _webSeriesSuggestionLoadVersion) {
        return;
      }
      final mediaId = entry.mediaId?.trim();
      if (mediaId == null || mediaId.isEmpty) continue;
      try {
        final tags = await client.fetchItemTags(mediaId);
        if (!mounted || client != _client || folderRaw != _selectedFolderRaw ||
            loadVersion != _webSeriesSuggestionLoadVersion) {
          return;
        }
        for (final tag in tags) {
          if (tag.category != TagCategory.series) continue;
          final name = tag.name.trim();
          if (name.isNotEmpty) next.add(name);
        }
      } catch (_) {}
    }
    if (!mounted || client != _client || folderRaw != _selectedFolderRaw ||
        loadVersion != _webSeriesSuggestionLoadVersion) {
      return;
    }
    if (next.length == _webSeriesSuggestions.length &&
        next.containsAll(_webSeriesSuggestions)) {
      return;
    }
    setState(() => _webSeriesSuggestions = next);
  }

  List<WebRemoteEntry> _applyFilter(List<WebRemoteEntry> items) {
    return items.where((entry) => entry.isPdf).toList();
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
        SnackBar(content: Text('タグ候補を読み込めませんでした。再度お試しください。\n$error')),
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

  int _browserGridColumnCount(double width) {
    return 3;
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

  List<WebRemoteEntry> _browserEntriesForPage(
    List<WebRemoteEntry> entries,
    int page,
  ) {
    if (entries.isEmpty) {
      return const <WebRemoteEntry>[];
    }
    final start = (page - 1) * _browserPageSize;
    if (start >= entries.length) {
      return const <WebRemoteEntry>[];
    }
    final end = (start + _browserPageSize).clamp(0, entries.length);
    return entries.sublist(start, end);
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
    final compact = MediaQuery.of(context).size.width < 720;
    final items = _browserPagerItems(currentPage, totalPages);

    Widget pageButton(int page) {
      final selected = page == currentPage;
      final onPressed = selected
          ? null
          : () {
              setState(() {
                _browserPage = page;
              });
            };
      if (selected) {
        return FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            minimumSize: Size(compact ? 34 : 40, compact ? 34 : 40),
            padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12),
          ),
          child: Text('$page'),
        );
      }
      return OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: Size(compact ? 34 : 40, compact ? 34 : 40),
          padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12),
        ),
        child: Text('$page'),
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 12,
          vertical: compact ? 10 : 12,
        ),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: compact ? 6 : 8,
          runSpacing: compact ? 6 : 8,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: currentPage > 1
                  ? () {
                      setState(() {
                        _browserPage = currentPage - 1;
                      });
                    }
                  : null,
              icon: const Icon(Icons.chevron_left),
              label: const Text('前'),
            ),
            for (final item in items)
              item == null
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Text(
                        '...',
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.72),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  : pageButton(item),
            OutlinedButton.icon(
              onPressed: currentPage < totalPages
                  ? () {
                      setState(() {
                        _browserPage = currentPage + 1;
                      });
                    }
                  : null,
              icon: const Icon(Icons.chevron_right),
              label: const Text('次'),
            ),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.05),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: Text(
                'Web ビューアー版: $_webViewerVersion',
                style: const TextStyle(
                  color: Colors.white70,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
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
      await _loadEntries();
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
      _entries = _sortBrowserEntries(_entries);
      _browserPage = 1;
    });
  }

  void _setBrowserDisplayMode(_WebBrowserDisplayMode mode) {
    if (mode == _WebBrowserDisplayMode.list || _browserDisplayMode == mode) {
      return;
    }
    setState(() {
      _browserDisplayMode = mode;
    });
  }

  Future<void> _selectFolder(String folderRaw) async {
    _scaffoldKey.currentState?.closeDrawer();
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
            appBar: AppBar(title: Text(_entryDisplayTitle(entry))),
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: WebMediaDetailView(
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
                      ? () => _openPdfViewerPage(entry)
                      : null,
                ),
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
    final readingProgressService = _readingProgressService;
    if (!mounted || client != _client || readingProgressService == null) {
      return;
    }

    // Viewing a PDF updates its stats and progress without changing the library.
    final homeLoadVersion = _homeLoadVersion;
    try {
      final activity = await readingProgressService.fetchRecent(limit: 200);
      if (!mounted || client != _client || homeLoadVersion != _homeLoadVersion) {
        return;
      }
      setState(() {
        _homeRecentActivityById = _mapHomeRecentActivity(_homeEntries, activity);
        if (_browserSortMode != _WebBrowserSortMode.newest) {
          _entries = _sortBrowserEntries(_entries);
        }
      });
      if (_browseMyListKind != null && _searchController.text.trim().isEmpty) {
        await _loadEntries(resetPage: false);
      }
    } catch (_) {
      // Keep the last known reading history if the host cannot be reached.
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
      padding: const EdgeInsets.only(bottom: 12),
      child: ValueListenableBuilder(
        valueListenable: _urlImportProgress,
        builder: (context, status, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(status?.progressText ?? _statusMessage ?? '取り込み中'),
            const SizedBox(height: 6),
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
      ).showSnackBar(SnackBar(content: Text(error.toString())));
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
        _selectedMediaIds.clear();
      }
    });
  }

  void _toggleBulkSelection(WebRemoteEntry entry) {
    final mediaId = entry.mediaId?.trim();
    if (mediaId == null || mediaId.isEmpty) return;
    setState(() {
      if (!_selectedMediaIds.add(mediaId)) {
        _selectedMediaIds.remove(mediaId);
      }
    });
  }

  Future<void> _deleteSelectedEntries() async {
    final selectedEntries = _entries
        .where((entry) => _selectedMediaIds.contains(entry.mediaId))
        .toList(growable: false);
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
      _selectedMediaIds.clear();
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
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: <Widget>[
          if (constraints.maxWidth < 720) ...<Widget>[
            _buildHitomiSearchField(),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(child: _buildHitomiOrderingDropdown()),
                const SizedBox(width: 8),
                SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: _hitomiSearching ? null : _runHitomiSearch,
                    icon: const Icon(Icons.search),
                    label: const Text('検索'),
                  ),
                ),
              ],
            ),
          ] else
            Row(
              children: <Widget>[
                Expanded(child: _buildHitomiSearchField()),
                const SizedBox(width: 8),
                SizedBox(width: 190, child: _buildHitomiOrderingDropdown()),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _hitomiSearching ? null : _runHitomiSearch,
                  icon: const Icon(Icons.search),
                  label: const Text('検索'),
                ),
              ],
            ),
          if (_hitomiSearching)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _actionBusy || _hitomiImporting ||
                    _hitomiSelectedResults.isEmpty ||
                    _urlImportTargetFolderRaw() == null
                    ? null
                    : () => _importHitomiResults(_hitomiSelectedResults.values.toList()),
                icon: const Icon(Icons.download_outlined),
                label: Text('${_hitomiSelectedResults.length}件を一括取り込み'),
              ),
              TextButton(
                onPressed: _actionBusy || _hitomiImporting || _hitomiSearchResults.isEmpty
                    ? null : () => setState(() {
                        for (final result in _hitomiSearchResults) {
                          if (!_hitomiImportedIds.contains(result.galleryId)) {
                            _hitomiSelectedResults[result.galleryId] = result;
                          }
                        }
                      }),
                child: const Text('このページの未取り込みを選択'),
              ),
              TextButton(
                onPressed: _actionBusy || _hitomiImporting || _hitomiSelectedResults.isEmpty
                    ? null : () => setState(_hitomiSelectedResults.clear),
                child: const Text('選択解除'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(child: _buildHitomiSearchResults()),
        ],
      ),
    );
  }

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
        return DropdownButtonFormField<String>(
          key: ValueKey<String>(selectedOrdering),
          initialValue: selectedOrdering,
          isExpanded: true,
          style: const TextStyle(color: Color(0xFFE8E8EA)),
          decoration: const InputDecoration(
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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
        );
      },
    );
  }

  Widget _buildHitomiSearchResults() {
    final error = _hitomiSearchErrorMessage;
    if (_hitomiSearchResults.isEmpty) {
      if (_hitomiSearching) {
        return _buildCenteredMessage(Icons.search, '検索結果を読み込み中…');
      }
      if (error != null) {
        return _buildCenteredMessage(Icons.error_outline, error);
      }
      return _buildCenteredMessage(
        Icons.search,
        _hitomiSubmittedQuery.isEmpty
            ? '検索タグを入力してください。'
            : '条件に一致する作品がありませんでした。',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HitomiSearchPager(
          page: _hitomiSearchPage,
          pageSize: _browserPageSize,
          itemCount: _hitomiSearchResults.length,
          total: _hitomiSearchTotal,
          onPageChanged: _hitomiSearching ? null : _loadHitomiSearchPage,
        ),
        if (error != null)
          Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        Expanded(
          child: ListView.separated(
            key: ValueKey<int>(_hitomiSearchPage),
            itemCount: _hitomiSearchResults.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, index) => _buildHitomiResultCard(_hitomiSearchResults[index]),
          ),
        ),
      ],
    );
  }

  Widget _buildHitomiResultCard(WebHitomiSearchResult result) {
    final imported = _hitomiImportedIds.contains(result.galleryId);
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Checkbox(
              value: _hitomiSelectedResults.containsKey(result.galleryId),
              semanticLabel: '${result.title}を選択',
              onChanged: imported || _actionBusy || _hitomiImporting ? null : (selected) {
                setState(() {
                  if (selected == true) {
                    _hitomiSelectedResults[result.galleryId] = result;
                  } else {
                    _hitomiSelectedResults.remove(result.galleryId);
                  }
                });
              },
            ),
            _buildHitomiThumbnail(result),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    result.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _hitomiResultSubtitle(result),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  _buildHitomiTagWrap(result),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: <Widget>[
                      TextButton.icon(
                        onPressed: () =>
                            html.window.open(result.galleryUrl, '_blank'),
                        icon: const Icon(Icons.open_in_new),
                        label: const Text('開く'),
                      ),
                      TextButton.icon(
                        onPressed:
                            _urlImportTargetFolderRaw() == null || _actionBusy || _hitomiImporting || imported
                            ? null
                            : () => _importHitomiResults([result]),
                        icon: Icon(imported ? Icons.check_circle : Icons.download_outlined),
                        label: Text(imported ? '取り込み済み' : '取り込み'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHitomiThumbnail(WebHitomiSearchResult result) {
    return _HitomiThumbnail(
      key: ValueKey<int>(result.galleryId),
      client: _client,
      galleryId: result.galleryId,
    );
  }

  Widget _buildHitomiTagWrap(WebHitomiSearchResult result) {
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
    if (tags.isEmpty) {
      return const SizedBox.shrink();
    }
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: <Widget>[
        for (final tag in tags)
          ActionChip(
            visualDensity: VisualDensity.compact,
            label: Text(tag.value, overflow: TextOverflow.ellipsis),
            onPressed: () => _appendHitomiSearchTerm(
              '${tag.prefix}:${_hitomiTerm(tag.value)}',
            ),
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
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 40),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _WebGamepadNavigationShell(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showSidebar = constraints.maxWidth >= 980;
          final splitView = constraints.maxWidth >= 1180;
          final compactScreen = constraints.maxWidth < 720;
          final canImportUrl =
              _canAccessUrlImport &&
              !_isConnecting &&
              !_isLoading &&
              !_actionBusy;
          final keyboardVisible = MediaQuery.of(context).viewInsets.bottom > 0;
          final contentPadding = EdgeInsets.fromLTRB(
            compactScreen ? 10 : 16,
            compactScreen ? 10 : 16,
            compactScreen ? 10 : 16,
            keyboardVisible ? 10 : 16,
          );
          final mainContent = switch (_surface) {
            _WebRemoteSurface.home => _buildHomePane(),
            _WebRemoteSurface.hitomiSearch => _buildHitomiSearchPane(),
            _WebRemoteSurface.browse => Row(
              children: [
                Expanded(child: _buildBrowserPane(splitView)),
                if (splitView &&
                    _showBrowserInspector &&
                    _selectedEntry != null &&
                    !_selectedEntry!.isFolder &&
                    _client != null) ...[
                  const SizedBox(width: 12),
                  const VerticalDivider(width: 1),
                  SizedBox(
                    width: 340,
                    child: InspectorPane(
                      title: '作品詳細',
                      onClose: () =>
                          setState(() => _showBrowserInspector = false),
                      child: _buildDetailPane(),
                    ),
                  ),
                ],
              ],
            ),
          };

          return Scaffold(
            key: _scaffoldKey,
            resizeToAvoidBottomInset: true,
            appBar: AppBar(
              title: Text(
                _surface == _WebRemoteSurface.hitomiSearch
                    ? '検索ページ'
                    : 'Web メディアビューア',
              ),
              leading: showSidebar
                  ? null
                  : Builder(
                      builder: (context) => IconButton(
                        icon: const Icon(Icons.menu),
                        onPressed: () => Scaffold.of(context).openDrawer(),
                      ),
                    ),
              actions: <Widget>[
                if (_surface == _WebRemoteSurface.browse && _bulkSelectionMode)
                  IconButton(
                    tooltip: '${_selectedMediaIds.length}件を削除',
                    onPressed: _selectedMediaIds.isEmpty || _actionBusy
                        ? null
                        : _deleteSelectedEntries,
                    icon: const Icon(Icons.delete_outline),
                  ),
                if (_surface == _WebRemoteSurface.browse)
                  IconButton(
                    tooltip: _bulkSelectionMode ? '選択を終了' : '複数選択',
                    onPressed: _actionBusy ? null : _toggleBulkSelectionMode,
                    icon: Icon(
                      _bulkSelectionMode
                          ? Icons.check_box
                          : Icons.check_box_outline_blank,
                    ),
                  ),
                if (_client != null && _surface == _WebRemoteSurface.home)
                  IconButton(
                    tooltip: '生成画像',
                    icon: const Icon(Icons.collections_outlined),
                    onPressed: _openGeneratedGallery,
                  ),
                IconButton(
                  tooltip: 'タグ管理',
                  onPressed: _client == null || _actionBusy
                      ? null
                      : _openTagManagement,
                  icon: const Icon(Icons.sell_outlined),
                ),
                IconButton(
                  tooltip: 'URL取り込み',
                  onPressed: canImportUrl ? _importUrlToCurrentFolder : null,
                  icon: const Icon(Icons.download_outlined),
                ),
                if (_isConnecting || _isLoading || _actionBusy)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
              ],
            ),
            bottomNavigationBar: compactScreen && !keyboardVisible
                ? NavigationBar(
                    selectedIndex: _surface.index,
                    onDestinationSelected: (index) =>
                        _selectSurface(_WebRemoteSurface.values[index]),
                    destinations: const [
                      NavigationDestination(
                        icon: Icon(Icons.home_outlined),
                        label: 'ホーム',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.picture_as_pdf_outlined),
                        label: 'PDF一覧',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.travel_explore_outlined),
                        label: '検索ページ',
                      ),
                    ],
                  )
                : null,
            drawer: showSidebar
                ? null
                : Drawer(child: RepaintBoundary(child: _buildSidebar())),
            body: SafeArea(
              child: Row(
                children: <Widget>[
                  if (showSidebar)
                    SizedBox(
                      width: 320,
                      child: RepaintBoundary(child: _buildSidebar()),
                    ),
                  if (showSidebar) const VerticalDivider(width: 1),
                  Expanded(
                    child: RepaintBoundary(
                      child: Padding(
                        padding: contentPadding,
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
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _openGeneratedGallery() {
    final client = _client;
    if (client == null) return;
    _scaffoldKey.currentState?.closeDrawer();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GeneratedGalleryPage(
          baseUrl: client.baseUrl,
          token: client.authToken,
        ),
      ),
    );
  }

  void _selectSurface(_WebRemoteSurface surface) {
    _scaffoldKey.currentState?.closeDrawer();
    if (_surface == surface && _browseMyListKind == null) return;
    final reload =
        surface == _WebRemoteSurface.browse && _browseMyListKind != null;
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

  Widget _buildSidebar() {
    return Container(
      color: const Color(0xFF101114),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          const Text(
            'Web 接続',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _apiController,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'API URL',
              hintText: 'http://192.168.1.10:8000',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _tokenController,
            decoration: const InputDecoration(
              labelText: 'Bearer Token',
              hintText: 'change-this-token',
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _isConnecting ? null : _saveAndConnect,
            icon: const Icon(Icons.link),
            label: const Text('保存して接続'),
          ),
          const SizedBox(height: 12),
          _buildInfoCard(
            '接続状態',
            _errorMessage ??
                _statusMessage ??
                'API URL とトークンを設定すると、iPhone などのブラウザから閲覧できます',
            _errorMessage == null ? Colors.white70 : Colors.red.shade200,
          ),
          const SizedBox(height: 16),
          const Text(
            'フォルダ',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const Text(
            'Navigation',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: <Widget>[
                ListTile(
                  selected: _surface == _WebRemoteSurface.home,
                  leading: const Icon(Icons.home_outlined),
                  title: const Text('ホーム'),
                  subtitle: const Text('新着 / 未読 / よく見る作品'),
                  onTap: () => _selectSurface(_WebRemoteSurface.home),
                ),
                ListTile(
                  selected: _surface == _WebRemoteSurface.browse,
                  leading: const Icon(Icons.picture_as_pdf_outlined),
                  title: const Text('PDF一覧'),
                  subtitle: const Text('PDF を検索して詳細を確認'),
                  onTap: () => _selectSurface(_WebRemoteSurface.browse),
                ),
                ListTile(
                  selected: _surface == _WebRemoteSurface.hitomiSearch,
                  leading: const Icon(Icons.travel_explore_outlined),
                  title: const Text('検索ページ'),
                  subtitle: const Text('タグで作品を検索して取り込み'),
                  onTap: () => _selectSurface(_WebRemoteSurface.hitomiSearch),
                ),
                ListTile(
                  leading: const Icon(Icons.auto_awesome_outlined),
                  title: const Text('画像生成'),
                  enabled: _client != null,
                  onTap: _client == null ? null : _openGeneratedGallery,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Library',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          if (_folders.isEmpty)
            const Text(
              '接続後に閲覧可能なフォルダを表示します。',
              style: TextStyle(color: Colors.white60),
            ),
          for (final folder in _folders)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                selected:
                    _selectedFolderRaw != null &&
                    _isPathWithin(_selectedFolderRaw!, folder.raw),
                leading: const Icon(Icons.folder_outlined),
                title: Text(folder.displayName),
                subtitle: folder.lastScannedAt == null
                    ? Text(
                        folder.raw,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    : Text('最終更新 ${_formatDateTime(folder.lastScannedAt)}'),
                onTap: () => _selectFolder(folder.raw),
              ),
            ),
          const SizedBox(height: 16),
          _buildUnsupportedFeaturesCard(),
          const SizedBox(height: 10),
          _buildWebViewerVersionCard(),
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
        icon: Icons.star_rate_rounded,
        entries: ratingEntries.take(12).toList(growable: false),
        emptyMessage: '評価$ratingのPDFはまだありません。',
      ),
      client: _client,
      trailing: DropdownButton<int>(
        value: rating,
        items: const [
          DropdownMenuItem(value: 5, child: Text('評価5')),
          DropdownMenuItem(value: 4, child: Text('評価4')),
          DropdownMenuItem(value: 3, child: Text('評価3')),
        ],
        onChanged: (value) {
          if (value == null || value == _homeRatingShelfRating) return;
          setState(() => _homeRatingShelfRating = value);
        },
      ),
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
        icon: Icons.schedule_outlined,
        entries: recentlyAdded.take(10).toList(growable: false),
      ),
      _WebHomeSectionData(
        title: '最近閲覧',
        subtitle: '最近開いた PDF と閲覧ページを同期表示します。',
        icon: Icons.history_rounded,
        entries: recentlyViewed.take(10).toList(growable: false),
        activityByStableId: recentActivityById,
        resumeFromActivity: true,
      ),
      _WebHomeSectionData(
        title: 'よく見る作品',
        subtitle: '閲覧回数の多い PDF をまとめています。',
        icon: Icons.local_fire_department_outlined,
        entries: frequentlyViewed.take(12).toList(growable: false),
      ),
      _WebHomeSectionData(
        title: '少しだけ見た作品',
        subtitle: '少数回だけ開いた PDF です。',
        icon: Icons.visibility_outlined,
        entries: lightlyViewed.take(12).toList(growable: false),
      ),
      _WebHomeSectionData(
        title: '未読',
        subtitle: 'まだ開いていない PDF です。',
        icon: Icons.mark_email_unread_outlined,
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
    final compact = MediaQuery.sizeOf(context).width < 720;
    return PdfRangeBookmarkShelf(
      scope: (client, _homeLoadVersion, _rangeBookmarkShelfRevision),
      load: client.pdfRangeBookmarks.list,
      onOpenList: _openPdfRangeBookmarks,
      height: compact ? 308 : 332,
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
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Expanded(
                  child: Text(
                    'マイリスト',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  ),
                ),
                if (kind == _WebHomeMyListKind.rating)
                  DropdownButton<int>(
                    value: _homeRatingShelfRating,
                    items: const <DropdownMenuItem<int>>[
                      DropdownMenuItem(value: 5, child: Text('評価5')),
                      DropdownMenuItem(value: 4, child: Text('評価4')),
                      DropdownMenuItem(value: 3, child: Text('評価3')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _homeRatingShelfRating = value);
                      }
                    },
                  ),
                if (listEntries.isNotEmpty)
                  TextButton.icon(
                    onPressed: _openWebHomeMyListBrowse,
                    icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                    label: const Text('すべて表示'),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final option in _WebHomeMyListKind.values)
                  ChoiceChip(
                    label: Text(_webHomeMyListLabel(option)),
                    selected: option == kind,
                    onSelected: (_) => setState(() => _homeMyListKind = option),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            _WebHomeSection(
              section: _WebHomeSectionData(
                title: label,
                subtitle: '$labelの PDF を表示します。',
                icon: Icons.collections_bookmark_outlined,
                entries: listEntries.take(12).toList(growable: false),
                activityByStableId: _homeRecentActivityById,
                resumeFromActivity:
                    kind == _WebHomeMyListKind.recentlyViewed ||
                    kind == _WebHomeMyListKind.bookmarks,
                emptyMessage: '$labelの PDF はまだありません。',
              ),
              client: _client,
              onOpen: _openPdfFromHome,
              showHeader: false,
            ),
            if (_client case final client?) ...[
              const SizedBox(height: 16),
              _buildWebRangeBookmarkShelf(client),
            ],
          ],
        ),
      ),
    );
  }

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
      return _buildInfoCard(
        'ホーム',
        'ホスト API に接続すると PDF ライブラリの概要を表示できます。',
        Colors.white70,
      );
    }

    final entries = _homeEntries;
    final recentCutoff = DateTime.now().subtract(const Duration(days: 7));
    var unreadCount = 0;
    var recentCount = 0;
    for (final entry in entries) {
      if (_isUnreadEntry(entry)) unreadCount++;
      if (_addedAtForEntry(entry).isAfter(recentCutoff)) recentCount++;
    }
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
      child: ListView(
        padding: EdgeInsets.all(
          MediaQuery.of(context).size.width < 720 ? 10 : 16,
        ),
        children: <Widget>[
          _PinnedBrowserSearchBar(
            searchController: _searchController,
            seriesSuggestions: _webSeriesSuggestions,
            isLoading: _isLoading || _isConnecting,
            onSearch: () async {
              setState(() {
                _surface = _WebRemoteSurface.browse;
                _browseMyListKind = null;
              });
              await _loadEntries();
            },
          ),
          const SizedBox(height: 16),
          _WebHomeHeroCard(
            totalCount: entries.isEmpty && (_homeLoading || _homePreviewEntries.isNotEmpty)
                ? null
                : entries.length,
            unreadCount: unreadCount,
            viewedCount: entries.length - unreadCount,
            recentCount: recentCount,
            isBusy: _homeLoading || _isConnecting || _actionBusy,
            onImportUrl: _canAccessUrlImport && !_actionBusy
                ? _importUrlToCurrentFolder
                : null,
            onBrowseAll: () {
              setState(() {
                _surface = _WebRemoteSurface.browse;
                _browseMyListKind = null;
              });
              unawaited(_loadEntries());
            },
            onRefresh: () => _refreshHomeEntries(force: true),
          ),
          const SizedBox(height: 16),
          if (_homePreviewEntries.isNotEmpty)
            _WebHomeSection(
              section: _WebHomeSectionData(
                title: '読み込んだ作品',
                subtitle: _homeErrorMessage ?? '残りのライブラリを読み込み中です。',
                icon: Icons.picture_as_pdf_outlined,
                entries: _homePreviewEntries,
              ),
              client: _client,
              onOpen: _openPdfFromHome,
            )
          else if (_homeLoading && entries.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (_homeErrorMessage != null && entries.isEmpty)
            _buildInfoCard('ホームエラー', _homeErrorMessage!, Colors.red.shade200)
          else if (entries.isEmpty)
            _buildInfoCard(
              'PDF がありません',
              '接続中のライブラリに、ホームへ表示できる PDF がまだありません。',
              Colors.white70,
            )
          else ...<Widget>[
            if (resume != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: ReadingResumeCard(
                  title: _entryDisplayTitle(resume.entry),
                  preview: _RemoteThumbnail(
                    client: _client,
                    entry: resume.entry,
                    width: 120,
                    height: 156,
                    borderRadius: 10,
                    backgroundColor: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerLow,
                  ),
                  progress: resume.activity.progress,
                  pageLabel: resume.activity.totalPages == null
                      ? 'p.${resume.activity.currentPage}'
                      : 'p.${resume.activity.currentPage} / ${resume.activity.totalPages}',
                  description:
                      '最終閲覧 ${_formatBrowseDateTime(resume.activity.lastReadAt)}',
                  onResume: () => _openPdfFromHome(
                    resume.entry,
                    activity: resume.activity,
                    resumeFromActivity: true,
                  ),
                ),
              ),
            for (final section in sections.take(2))
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: _WebHomeSection(
                  section: section,
                  client: _client,
                  onOpen: _openPdfFromHome,
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Builder(
                builder: (_) => _buildWebHomeMyListSection(entries),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Builder(builder: (_) => _buildHomeRatingSection(entries)),
            ),
            for (final section in sections.skip(2))
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: _WebHomeSection(
                  section: section,
                  client: _client,
                  onOpen: _openPdfFromHome,
                ),
              ),
          ],
        ],
      ),
    );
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
    final rootLabel = _currentFolderLabel(currentFolderRaw);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _PinnedBrowserSearchBar(
          searchController: _searchController,
          seriesSuggestions: _webSeriesSuggestions,
          isLoading: _isLoading,
          onSearch: _loadEntries,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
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
        const SizedBox(height: 12),
        _ResponsiveBrowserHeader(
          folderName: '$rootLabel / PDF',
          folderPath: currentFolderRaw,
          itemCount: _entries.length,
          searchController: _searchController,
          seriesSuggestions: _webSeriesSuggestions,
          isLoading: _isLoading,
          actionsBusy: _actionBusy,
          onGoRoot:
              currentFolderRaw == null ||
                  _libraryRoot == null ||
                  _isSamePath(currentFolderRaw, _libraryRoot!.raw)
              ? null
              : () => _selectFolder(_libraryRoot!.raw),
          parentFolderAvailable: parentFolder != null,
          onSearch: _loadEntries,
          onGoParent: parentFolder == null
              ? null
              : () => _selectFolder(parentFolder),
          onImportUrl: _canAccessUrlImport && !_actionBusy
              ? _importUrlToCurrentFolder
              : null,
          onOrganizeFolder:
              _client == null || _selectedFolderRaw == null || _actionBusy
              ? null
              : _organizeCurrentFolder,
          onRescan: _client == null || _actionBusy
              ? null
              : _requestRescanCurrentFolder,
          filter: _filter,
          onFilterChanged: (filter) {
            setState(() {
              _filter = filter;
            });
            _loadEntries();
          },
          sortMode: _browserSortMode,
          onSortModeChanged: _setBrowserSortMode,
          showSearchField: false,
        ),
        const SizedBox(height: 12),
        _BrowserDisplayModeCard(
          mode: _browserDisplayMode,
          onChanged: _setBrowserDisplayMode,
        ),
      ],
    );
  }

  Widget _buildList(
    bool splitView, {
    required String? currentFolderRaw,
    required String? parentFolder,
  }) {
    if (_browserDisplayMode == _WebBrowserDisplayMode.tile) {
      return _buildSingleTileList(
        splitView,
        currentFolderRaw: currentFolderRaw,
        parentFolder: parentFolder,
      );
    }

    if (_browserDisplayMode == _WebBrowserDisplayMode.threeUp) {
      return _buildThreeUpGrid(
        splitView,
        currentFolderRaw: currentFolderRaw,
        parentFolder: parentFolder,
      );
    }

    final compact = MediaQuery.of(context).size.width < 720;
    final listPadding = EdgeInsets.all(compact ? 10 : 16);
    final controls = _buildBrowserControls(
      currentFolderRaw: currentFolderRaw,
      parentFolder: parentFolder,
    );
    final totalPages = _browserTotalPages(_entries.length);
    final currentPage = _clampBrowserPage(totalPages);
    final pageEntries = _browserEntriesForPage(_entries, currentPage);

    return RefreshIndicator(
      onRefresh: _loadEntries,
      child: _entries.isEmpty && !_isLoading
          ? ListView(
              padding: listPadding,
              children: <Widget>[
                controls,
                const SizedBox(height: 12),
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Column(
                      children: <Widget>[
                        Icon(
                          Icons.travel_explore,
                          size: 52,
                          color: Colors.white30,
                        ),
                        SizedBox(height: 12),
                        Text(
                          'この表示では項目が見つかりません。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            )
          : ListView.separated(
              padding: listPadding,
              itemCount:
                  pageEntries.length +
                  1 +
                  (_entries.length > _browserPageSize ? 1 : 0),
              separatorBuilder: (context, index) =>
                  SizedBox(height: compact ? 10 : 12),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return controls;
                }
                if (index == 1 && _entries.length > _browserPageSize) {
                  return _buildBrowserPager(
                    currentPage: currentPage,
                    totalPages: totalPages,
                  );
                }
                final entryIndex =
                    index - 1 - (_entries.length > _browserPageSize ? 1 : 0);
                final entry = pageEntries[entryIndex];
                final selected = _selectedEntry?.stableId == entry.stableId;
                return _EntryCard(
                  key: ValueKey<String>(entry.stableId),
                  client: _client,
                  entry: entry,
                  selected: selected,
                  selectionMode: _bulkSelectionMode,
                  batchSelected: _selectedMediaIds.contains(entry.mediaId),
                  onTap: () => _bulkSelectionMode && !entry.isFolder
                      ? _toggleBulkSelection(entry)
                      : _handleEntryTap(entry, splitView: splitView),
                  folderName: _folderName,
                  onApplyTagQuery: _applyTagQuery,
                );
              },
            ),
    );
  }

  Widget _buildSingleTileList(
    bool splitView, {
    required String? currentFolderRaw,
    required String? parentFolder,
  }) {
    final compact = MediaQuery.of(context).size.width < 720;
    final listPadding = EdgeInsets.all(compact ? 10 : 16);
    final controls = _buildBrowserControls(
      currentFolderRaw: currentFolderRaw,
      parentFolder: parentFolder,
    );
    final totalPages = _browserTotalPages(_entries.length);
    final currentPage = _clampBrowserPage(totalPages);
    final pageEntries = _browserEntriesForPage(_entries, currentPage);

    return RefreshIndicator(
      onRefresh: _loadEntries,
      child: _entries.isEmpty && !_isLoading
          ? ListView(
              padding: listPadding,
              children: <Widget>[
                controls,
                const SizedBox(height: 12),
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Column(
                      children: <Widget>[
                        Icon(
                          Icons.travel_explore,
                          size: 52,
                          color: Colors.white30,
                        ),
                        SizedBox(height: 12),
                        Text(
                          'この表示では項目が見つかりません。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            )
          : ListView.separated(
              padding: listPadding,
              itemCount:
                  pageEntries.length +
                  1 +
                  (_entries.length > _browserPageSize ? 1 : 0),
              separatorBuilder: (context, index) =>
                  SizedBox(height: compact ? 10 : 14),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return controls;
                }
                if (index == 1 && _entries.length > _browserPageSize) {
                  return _buildBrowserPager(
                    currentPage: currentPage,
                    totalPages: totalPages,
                  );
                }
                final entryIndex =
                    index - 1 - (_entries.length > _browserPageSize ? 1 : 0);
                final entry = pageEntries[entryIndex];
                final selected = _selectedEntry?.stableId == entry.stableId;
                return _EntrySingleTileCard(
                  key: ValueKey<String>('tile-${entry.stableId}'),
                  client: _client,
                  entry: entry,
                  selected: selected,
                  selectionMode: _bulkSelectionMode,
                  batchSelected: _selectedMediaIds.contains(entry.mediaId),
                  onTap: () => _bulkSelectionMode && !entry.isFolder
                      ? _toggleBulkSelection(entry)
                      : _handleEntryTap(entry, splitView: splitView),
                  folderName: _folderName,
                );
              },
            ),
    );
  }

  Widget _buildThreeUpGrid(
    bool splitView, {
    required String? currentFolderRaw,
    required String? parentFolder,
  }) {
    final compact = MediaQuery.of(context).size.width < 720;
    final listPadding = EdgeInsets.all(compact ? 10 : 16);
    final controls = _buildBrowserControls(
      currentFolderRaw: currentFolderRaw,
      parentFolder: parentFolder,
    );
    final totalPages = _browserTotalPages(_entries.length);
    final currentPage = _clampBrowserPage(totalPages);
    final pageEntries = _browserEntriesForPage(_entries, currentPage);

    return RefreshIndicator(
      onRefresh: _loadEntries,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final contentWidth = (constraints.maxWidth - listPadding.horizontal)
              .clamp(0.0, double.infinity);
          final columns = _browserGridColumnCount(contentWidth.toDouble());

          return CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: <Widget>[
              SliverPadding(
                padding: listPadding,
                sliver: SliverToBoxAdapter(child: controls),
              ),
              if (_entries.isNotEmpty && totalPages > 1)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    listPadding.left,
                    12,
                    listPadding.right,
                    0,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _buildBrowserPager(
                      currentPage: currentPage,
                      totalPages: totalPages,
                    ),
                  ),
                ),
              if (_entries.isEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    listPadding.left,
                    12,
                    listPadding.right,
                    listPadding.bottom,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _isLoading
                        ? const Card(
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Center(child: CircularProgressIndicator()),
                            ),
                          )
                        : const Card(
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Column(
                                children: <Widget>[
                                  Icon(
                                    Icons.travel_explore,
                                    size: 52,
                                    color: Colors.white30,
                                  ),
                                  SizedBox(height: 12),
                                  Text(
                                    'この表示では項目が見つかりません。',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Colors.white70),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    listPadding.left,
                    12,
                    listPadding.right,
                    listPadding.bottom,
                  ),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisSpacing: compact ? 8 : 16,
                      crossAxisSpacing: compact ? 8 : 16,
                      childAspectRatio: compact ? 0.67 : 0.70,
                    ),
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final entry = pageEntries[index];
                      final selected =
                          _selectedEntry?.stableId == entry.stableId;
                      return _EntryGridTileCard(
                        key: ValueKey<String>('grid-${entry.stableId}'),
                        client: _client,
                        entry: entry,
                        selected: selected,
                        selectionMode: _bulkSelectionMode,
                        batchSelected: _selectedMediaIds.contains(
                          entry.mediaId,
                        ),
                        onTap: () => _bulkSelectionMode && !entry.isFolder
                            ? _toggleBulkSelection(entry)
                            : _handleEntryTap(entry, splitView: splitView),
                      );
                    }, childCount: pageEntries.length),
                  ),
                ),
              if (_entries.isNotEmpty && totalPages > 1)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    listPadding.left,
                    12,
                    listPadding.right,
                    listPadding.bottom,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _buildBrowserPager(
                      currentPage: currentPage,
                      totalPages: totalPages,
                    ),
                  ),
                ),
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
      onOpenPdfViewerPage: entry.isPdf ? () => _openPdfViewerPage(entry) : null,
    );
  }

  Widget _buildInfoCard(String title, String message, Color color) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            Text(message, style: TextStyle(color: color)),
          ],
        ),
      ),
    );
  }

  Widget _buildWebViewerVersionCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Text(
        'Web ビューアー版: $_webViewerVersion',
        style: const TextStyle(
          color: Colors.white70,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildUnsupportedFeaturesCard() {
    Widget bullet(String text) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text('- ', style: TextStyle(color: Colors.white70)),
            Expanded(
              child: Text(text, style: const TextStyle(color: Colors.white70)),
            ),
          ],
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Web の注意点',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            bullet('ローカル Library の直接追加、フォルダ選択、端末ファイルの一括読み込みには未対応です'),
            bullet('Host API の構築やローカル DB の保守は引き続きネイティブ側の役割です'),
            bullet(
              'URL 取り込みはホストへ依頼できますが、ブラウザ端末のローカル cookie / URL 一覧ファイル参照には未対応です',
            ),
            bullet('PDF は Web 側でのページ描画に依存するため、新しいタブ表示と詳細表示で挙動差が出る場合があります'),
            bullet('HTTPS の Web ページから HTTP API へはブラウザ制約で接続できません'),
          ],
        ),
      ),
    );

  }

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
  final IconData icon;
  final List<WebRemoteEntry> entries;
  final Map<String, ReadingProgressEntry> activityByStableId;
  final bool resumeFromActivity;
  final String emptyMessage;

  const _WebHomeSectionData({
    required this.title,
    required this.subtitle,
    required this.icon,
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

class _WebHomeHeroCard extends StatelessWidget {
  final int? totalCount;
  final int unreadCount;
  final int viewedCount;
  final int recentCount;
  final bool isBusy;
  final VoidCallback? onImportUrl;
  final VoidCallback onBrowseAll;
  final Future<void> Function() onRefresh;

  const _WebHomeHeroCard({
    required this.totalCount,
    required this.unreadCount,
    required this.viewedCount,
    required this.recentCount,
    required this.isBusy,
    required this.onImportUrl,
    required this.onBrowseAll,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                const Text(
                  'PDF ホーム',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
                if (isBusy)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '新着、未読、よく見る PDF をここからまとめて確認できます。',
              style: TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: <Widget>[
                _WebHomeMetricChip(
                  label: '総PDF数',
                  value: totalCount?.toString() ?? '—',
                  icon: Icons.picture_as_pdf_outlined,
                ),
                _WebHomeMetricChip(
                  label: '未読',
                  value: totalCount == null ? '—' : '$unreadCount',
                  icon: Icons.mark_email_unread_outlined,
                ),
                _WebHomeMetricChip(
                  label: '既読',
                  value: totalCount == null ? '—' : '$viewedCount',
                  icon: Icons.visibility_outlined,
                ),
                _WebHomeMetricChip(
                  label: '7日以内',
                  value: totalCount == null ? '—' : '$recentCount',
                  icon: Icons.schedule_outlined,
                ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: isBusy ? null : onImportUrl,
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('URL取り込み'),
                ),
                FilledButton.icon(
                  onPressed: onBrowseAll,
                  icon: const Icon(Icons.grid_view_rounded),
                  label: const Text('PDF一覧へ'),
                ),
                OutlinedButton.icon(
                  onPressed: isBusy ? null : () => onRefresh(),
                  icon: const Icon(Icons.refresh),
                  label: const Text('ホームを更新'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _WebHomeMetricChip extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;

  const _WebHomeMetricChip({
    required this.label,
    required this.value,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 140,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF141922),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 18, color: Colors.white70),
          const SizedBox(height: 10),
          Text(
            value,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(color: Colors.white60)),
        ],
      ),
    );
  }
}

class _WebHomeSection extends StatelessWidget {
  final _WebHomeSectionData section;
  final WebRemoteApiClient? client;
  final Widget? trailing;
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
    this.showHeader = true,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.of(context).size.width < 720;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showHeader) ...<Widget>[
          Row(
            children: <Widget>[
              Icon(section.icon, color: Colors.white70),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      section.title,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      section.subtitle,
                      style: const TextStyle(color: Colors.white60),
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 12), trailing!],
            ],
          ),
          const SizedBox(height: 12),
        ],
        if (section.entries.isEmpty)
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Text(
                section.emptyMessage,
                style: const TextStyle(color: Colors.white60),
              ),
            ),
          )
        else
          SizedBox(
            height: compact ? 308 : 332,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: section.entries.length,
              separatorBuilder: (context, index) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final entry = section.entries[index];
                final activity = section.activityByStableId[entry.stableId];
                return _WebHomePdfCard(
                  client: client,
                  entry: entry,
                  activity: activity,
                  showRecentActivity: section.resumeFromActivity,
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
  final bool compact;
  final Future<void> Function() onTap;
  final Widget? cover;

  const _WebHomePdfCard({
    required this.client,
    required this.entry,
    this.activity,
    this.showRecentActivity = false,
    required this.compact,
    required this.onTap,
    this.cover,
  });

  @override
  Widget build(BuildContext context) {
    final addedAt = (entry.stats?.addedAt ?? entry.modifiedAt)?.toLocal();
    final lastViewedAt = entry.stats?.lastViewedAt?.toLocal();
    final viewCount = entry.stats?.viewCount ?? 0;
    final recentViewedAt = activity?.lastReadAt.toLocal();
    final recentPage = activity?.currentPage;
    final recentTotalPages = activity?.totalPages;
    final recentPageText = recentPage == null
        ? null
        : recentTotalPages != null
        ? 'p.$recentPage / $recentTotalPages'
        : 'p.$recentPage';
    final recentProgressText = activity == null
        ? null
        : '${(activity!.progress * 100).round()}%';
    final openLabel = showRecentActivity && recentPageText != null
        ? '$recentPageText から開く'
        : '開く';

    return SizedBox(
      width: compact ? 236 : 270,
      child: Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => onTap(),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: cover == null
                      ? _RemoteThumbnail(
                          client: client,
                          entry: entry,
                          width: compact ? 184 : 214,
                          height: compact ? 150 : 170,
                          borderRadius: 12,
                          backgroundColor: const Color(0xFF151721),
                        )
                      : SizedBox(
                          width: compact ? 184 : 214,
                          height: compact ? 150 : 170,
                          child: cover,
                        ),
                ),
                const SizedBox(height: 12),
                Text(
                  _entryDisplayTitle(entry),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  entry.folderRaw,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60),
                ),
                const SizedBox(height: 10),
                /*
                if (showRecentActivity) ...[
                  _WebHomeStatLine(
                    label: '追加',
                    value: _formatBrowseDateTime(addedAt),
                  ),
                  _WebHomeStatLine(
                    label: 'ページ',
                    value: recentPageText ?? '記録なし',
                  ),
                  _WebHomeStatLine(
                    label: '進捗',
                    value: recentProgressText ?? '0%',
                  ),
                  _WebHomeStatLine(
                    label: '最終閲覧',
                    value: recentViewedAt == null
                        ? '未読'
                        : _formatBrowseDateTime(recentViewedAt),
                  ),
                ] else ...[
                _WebHomeStatLine(
                  label: '追加',
                  value: _formatBrowseDateTime(addedAt),
                ),
                _WebHomeStatLine(label: '閲覧', value: '$viewCount'),
                _WebHomeStatLine(
                  label: '最終',
                  value: lastViewedAt == null
                      ? '未読'
                      : _formatBrowseDateTime(lastViewedAt),
                ),
                ],
                */
                if (showRecentActivity) ...[
                  _WebHomeStatLine(
                    label: '追加',
                    value: _formatBrowseDateTime(addedAt),
                  ),
                  _WebHomeStatLine(
                    label: 'ページ',
                    value: recentPageText ?? '記録なし',
                  ),
                  _WebHomeStatLine(
                    label: '進捗',
                    value: recentProgressText ?? '0%',
                  ),
                  _WebHomeStatLine(
                    label: '最終閲覧',
                    value: recentViewedAt == null
                        ? '未読'
                        : _formatBrowseDateTime(recentViewedAt),
                  ),
                ] else if (cover == null) ...[
                  _WebHomeStatLine(
                    label: '追加',
                    value: _formatBrowseDateTime(addedAt),
                  ),
                  _WebHomeStatLine(label: '閲覧', value: '$viewCount'),
                  _WebHomeStatLine(
                    label: '最終',
                    value: lastViewedAt == null
                        ? '未読'
                        : _formatBrowseDateTime(lastViewedAt),
                  ),
                ],
                const Spacer(),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: () => onTap(),
                    icon: const Icon(Icons.menu_book_rounded),
                    label: Text(openLabel),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WebHomeStatLine extends StatelessWidget {
  final String label;
  final String value;

  const _WebHomeStatLine({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 52,
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white54,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }
}

enum _BrowserHeaderMenuAction { goRoot, goParent, importUrl, organize, rescan }

class _ResponsiveBrowserHeader extends StatelessWidget {
  final String folderName;
  final String? folderPath;
  final int itemCount;
  final TextEditingController searchController;
  final Set<String> seriesSuggestions;
  final bool isLoading;
  final bool actionsBusy;
  final VoidCallback? onGoRoot;
  final bool parentFolderAvailable;
  final Future<void> Function() onSearch;
  final VoidCallback? onGoParent;
  final VoidCallback? onImportUrl;
  final VoidCallback? onOrganizeFolder;
  final VoidCallback? onRescan;
  final _WebMediaFilter filter;
  final ValueChanged<_WebMediaFilter> onFilterChanged;
  final _WebBrowserSortMode sortMode;
  final ValueChanged<_WebBrowserSortMode> onSortModeChanged;
  final bool showSearchField;

  const _ResponsiveBrowserHeader({
    required this.folderName,
    required this.folderPath,
    required this.itemCount,
    required this.searchController,
    required this.seriesSuggestions,
    required this.isLoading,
    required this.actionsBusy,
    required this.onGoRoot,
    required this.parentFolderAvailable,
    required this.onSearch,
    required this.onGoParent,
    required this.onImportUrl,
    required this.onOrganizeFolder,
    required this.onRescan,
    required this.filter,
    required this.onFilterChanged,
    required this.sortMode,
    required this.onSortModeChanged,
    this.showSearchField = true,
  });

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final compact = mediaQuery.size.width < 720;
    final keyboardVisible = mediaQuery.viewInsets.bottom > 0;
    final title = folderName;
    final menuActions = <PopupMenuEntry<_BrowserHeaderMenuAction>>[
      if (onGoRoot != null)
        const PopupMenuItem<_BrowserHeaderMenuAction>(
          value: _BrowserHeaderMenuAction.goRoot,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.home_outlined),
            title: Text('ライブラリ直下'),
          ),
        ),
      if (parentFolderAvailable)
        const PopupMenuItem<_BrowserHeaderMenuAction>(
          value: _BrowserHeaderMenuAction.goParent,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.arrow_upward),
            title: Text('親フォルダ'),
          ),
        ),
      if (onImportUrl != null)
        const PopupMenuItem<_BrowserHeaderMenuAction>(
          value: _BrowserHeaderMenuAction.importUrl,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.download_outlined),
            title: Text('URL取り込み'),
          ),
        ),
      if (onOrganizeFolder != null)
        const PopupMenuItem<_BrowserHeaderMenuAction>(
          value: _BrowserHeaderMenuAction.organize,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.auto_fix_high_outlined),
            title: Text('整理'),
          ),
        ),
      if (onRescan != null)
        const PopupMenuItem<_BrowserHeaderMenuAction>(
          value: _BrowserHeaderMenuAction.rescan,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.refresh),
            title: Text('再スキャン'),
          ),
        ),
    ];

    void handleMenu(_BrowserHeaderMenuAction action) {
      switch (action) {
        case _BrowserHeaderMenuAction.goRoot:
          onGoRoot?.call();
          break;
        case _BrowserHeaderMenuAction.goParent:
          onGoParent?.call();
          break;
        case _BrowserHeaderMenuAction.importUrl:
          onImportUrl?.call();
          break;
        case _BrowserHeaderMenuAction.organize:
          onOrganizeFolder?.call();
          break;
        case _BrowserHeaderMenuAction.rescan:
          onRescan?.call();
          break;
      }
    }

    if (compact) {
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.all(keyboardVisible ? 10 : 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (showSearchField) ...<Widget>[
                TextField(
                  controller: searchController,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => onSearch(),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: '検索',
                    hintText: 'artist:"作家名"  type:pdf  #tag',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(
                      onPressed: isLoading ? null : onSearch,
                      icon: const Icon(Icons.arrow_forward),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A2432),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$itemCount',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (menuActions.isNotEmpty)
                    PopupMenuButton<_BrowserHeaderMenuAction>(
                      enabled: !actionsBusy,
                      onSelected: handleMenu,
                      itemBuilder: (context) => menuActions,
                      icon: const Icon(Icons.more_horiz),
                    ),
                ],
              ),
              if (folderPath != null &&
                  folderPath!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  folderPath!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _WebBrowserSortMode.values
                    .map(
                      (mode) => ChoiceChip(
                        avatar: Icon(mode.icon, size: 18),
                        label: Text(mode.label),
                        selected: sortMode == mode,
                        onSelected: (_) => onSortModeChanged(mode),
                      ),
                    )
                    .toList(growable: false),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (showSearchField) ...<Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: searchController,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => onSearch(),
                      decoration: const InputDecoration(
                        labelText: '検索',
                        hintText: 'artist:"作家名"  type:pdf  #tag  untagged',
                        prefixIcon: Icon(Icons.search),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: isLoading ? null : onSearch,
                    child: const Text('検索'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                Chip(
                  avatar: const Icon(Icons.folder_open, size: 18),
                  label: Text(title),
                ),
                if (folderPath != null && folderPath!.trim().isNotEmpty)
                  Chip(
                    avatar: const Icon(Icons.route_outlined, size: 18),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: Text(folderPath!, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                if (onGoRoot != null)
                  OutlinedButton.icon(
                    onPressed: onGoRoot,
                    icon: const Icon(Icons.home_outlined),
                    label: const Text('ライブラリ直下'),
                  ),
                if (parentFolderAvailable)
                  OutlinedButton.icon(
                    onPressed: onGoParent,
                    icon: const Icon(Icons.arrow_upward),
                    label: const Text('親フォルダ'),
                  ),
                Text(
                  '$itemCount 件',
                  style: const TextStyle(color: Colors.white60),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: actionsBusy ? null : onImportUrl,
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('URL取り込み'),
                ),
                OutlinedButton.icon(
                  onPressed: actionsBusy ? null : onOrganizeFolder,
                  icon: const Icon(Icons.auto_fix_high_outlined),
                  label: const Text('整理'),
                ),
                OutlinedButton.icon(
                  onPressed: actionsBusy ? null : onRescan,
                  icon: const Icon(Icons.refresh),
                  label: const Text('再スキャン'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _WebBrowserSortMode.values
                  .map(
                    (mode) => ChoiceChip(
                      avatar: Icon(mode.icon, size: 18),
                      label: Text(mode.label),
                      selected: sortMode == mode,
                      onSelected: (_) => onSortModeChanged(mode),
                    ),
                  )
                  .toList(growable: false),
            ),
          ],
        ),
      ),
    );
  }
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
    final compact = MediaQuery.of(context).size.width < 720;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 14),
        child: Row(
          children: <Widget>[
            Expanded(
              child: _WebSeriesSearchField(
                controller: searchController,
                seriesSuggestions: seriesSuggestions,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => onSearch(),
                decoration: InputDecoration(
                  isDense: compact,
                  labelText: '検索',
                  hintText: 'artist:"作家名"  type:pdf  #tag  untagged',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: compact
                      ? IconButton(
                          onPressed: isLoading ? null : onSearch,
                          icon: const Icon(Icons.arrow_forward),
                        )
                      : null,
                ),
              ),
            ),
            if (!compact) ...<Widget>[
              const SizedBox(width: 12),
              FilledButton(
                onPressed: isLoading ? null : onSearch,
                child: const Text('検索'),
              ),
            ],
          ],
        ),
      ),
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
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 260),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: values.length,
                itemBuilder: (context, index) {
                  final value = values[index];
                  return ListTile(
                    dense: true,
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

String _formatBrowseBytes(int? bytes) {
  if (bytes == null) {
    return '未取得';
  }
  if (bytes < 1024) {
    return '$bytes B';
  }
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
        ).showSnackBar(SnackBar(content: Text(error.toString())));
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
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '新しいタグ名',
            helperText: '同名タグがある場合は関連付けを統合します。',
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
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
          padding: const EdgeInsets.all(16),
          child: Column(
            children: <Widget>[
              DropdownButtonFormField<TagCategory>(
                key: ValueKey<TagCategory>(_category),
                initialValue: _category,
                decoration: const InputDecoration(labelText: 'カテゴリ'),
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
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _searchController,
                decoration: InputDecoration(
                  labelText: 'タグを検索',
                  suffixIcon: IconButton(
                    tooltip: '検索',
                    onPressed: _busy ? null : _reload,
                    icon: const Icon(Icons.search),
                  ),
                ),
                onSubmitted: (_) => _reload(),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: FutureBuilder<List<WebRemoteTagRecord>>(
                  future: _tagsFuture,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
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
                            spacing: 2,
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

Color _entryAccentColor(WebRemoteEntry entry) {
  if (entry.isFolder) {
    return const Color(0xFF94A7BD);
  }
  const palette = <Color>[
    Color(0xFFD0A2A5),
    Color(0xFFD4B18E),
    Color(0xFFBF97C9),
    Color(0xFF96A9CC),
    Color(0xFF95B69A),
  ];
  final index = (entry.stableId.hashCode & 0x7fffffff) % palette.length;
  return palette[index];
}

class _BrowserDisplayModeCard extends StatelessWidget {
  final _WebBrowserDisplayMode mode;
  final ValueChanged<_WebBrowserDisplayMode> onChanged;

  const _BrowserDisplayModeCard({required this.mode, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.of(context).size.width < 720;
    const selectableModes = <_WebBrowserDisplayMode>[
      _WebBrowserDisplayMode.tile,
      _WebBrowserDisplayMode.threeUp,
    ];
    final selectedMode = selectableModes.contains(mode)
        ? mode
        : _WebBrowserDisplayMode.tile;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(compact ? 12 : 14),
        child: Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text(
              '表示モード',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            SegmentedButton<_WebBrowserDisplayMode>(
              showSelectedIcon: false,
              segments: selectableModes
                  .map(
                    (candidate) => ButtonSegment<_WebBrowserDisplayMode>(
                      value: candidate,
                      icon: Icon(candidate.icon),
                      label: Text(
                        compact ? candidate.compactLabel : candidate.label,
                      ),
                    ),
                  )
                  .toList(growable: false),
              selected: <_WebBrowserDisplayMode>{selectedMode},
              onSelectionChanged: (selection) {
                final next = selection.firstOrNull;
                if (next != null) {
                  onChanged(next);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _EntryCard extends StatelessWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final bool selected;
  final bool selectionMode;
  final bool batchSelected;
  final VoidCallback onTap;
  final String Function(String raw) folderName;
  final Future<void> Function(String query)? onApplyTagQuery;

  const _EntryCard({
    super.key,
    required this.client,
    required this.entry,
    required this.selected,
    required this.selectionMode,
    required this.batchSelected,
    required this.onTap,
    required this.folderName,
    this.onApplyTagQuery,
  });

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 920;
    final accent = _entryAccentColor(entry);
    final borderColor = selected
        ? Color.lerp(accent, const Color(0xFF4B2B33), 0.30)!
        : accent.withOpacity(0.58);
    final backgroundColor = selected
        ? const Color(0xFFFDF7F4)
        : const Color(0xFFF7F0EC);

    final preview = _EntryThumbnailStack(
      client: client,
      entry: entry,
      accent: accent,
      compact: compact,
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _EntryTitleBand(entry: entry, accent: accent, selected: selected),
        const SizedBox(height: 8),
        _EntryMetadataSummary(
          client: client,
          entry: entry,
          accent: accent,
          folderName: folderName,
          onApplyTagQuery: onApplyTagQuery,
        ),
      ],
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: borderColor, width: selected ? 1.6 : 1),
            boxShadow: _webPerformance.reduceEffects ? const [] : <BoxShadow>[
              BoxShadow(
                color: accent.withOpacity(selected ? 0.18 : 0.10),
                blurRadius: selected ? 24 : 18,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Align(alignment: Alignment.centerLeft, child: preview),
                    const SizedBox(height: 16),
                    details,
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    preview,
                    const SizedBox(width: 22),
                    Expanded(child: details),
                    const SizedBox(width: 12),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Icon(
                        selectionMode && !entry.isFolder
                            ? (batchSelected
                                  ? Icons.check_circle
                                  : Icons.circle_outlined)
                            : (entry.isFolder
                                  ? Icons.arrow_forward
                                  : Icons.chevron_right),
                        color: const Color(0xFF6E5354),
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
  final bool selected;
  final bool selectionMode;
  final bool batchSelected;
  final VoidCallback onTap;
  final String Function(String raw) folderName;

  const _EntrySingleTileCard({
    super.key,
    required this.client,
    required this.entry,
    required this.selected,
    required this.selectionMode,
    required this.batchSelected,
    required this.onTap,
    required this.folderName,
  });

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.of(context).size.width < 720;
    final accent = _entryAccentColor(entry);
    final borderColor = selected
        ? Color.lerp(accent, Colors.white, 0.24) ?? accent
        : Colors.white.withOpacity(0.10);
    final backgroundColor = selected
        ? Theme.of(context).colorScheme.primaryContainer
        : const Color(0xFF131922);
    final folderLabel = folderName(entry.folderRaw);
    final updatedLabel = _formatBrowseDateTime(entry.modifiedAt);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: EdgeInsets.all(compact ? 12 : 16),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: borderColor, width: selected ? 1.8 : 1),
            boxShadow: _webPerformance.reduceEffects ? const [] : <BoxShadow>[
              BoxShadow(
                color: accent.withOpacity(selected ? 0.16 : 0.08),
                blurRadius: selected ? 24 : 18,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _RemoteThumbnail(
                client: client,
                entry: entry,
                width: compact ? 122 : 164,
                height: compact ? 174 : 228,
                borderRadius: 18,
                backgroundColor: const Color(0xFF0E141C),
              ),
              SizedBox(width: compact ? 12 : 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withOpacity(0.88),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.picture_as_pdf_outlined,
                                size: 14,
                                color: Color(0xFF2E2323),
                              ),
                              SizedBox(width: 4),
                              Text(
                                'PDF',
                                style: TextStyle(
                                  color: Color(0xFF2E2323),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Text(
                            folderLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _entryDisplayTitle(entry),
                      maxLines: compact ? 3 : 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: compact ? 18 : 22,
                        fontWeight: FontWeight.w800,
                        height: 1.18,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      updatedLabel,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'クリックで詳細表示・閲覧へ進みます',
                      style: TextStyle(
                        color: accent.withOpacity(0.90),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              if (selectionMode && !entry.isFolder)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(
                    batchSelected ? Icons.check_circle : Icons.circle_outlined,
                    color: batchSelected
                        ? Colors.lightBlueAccent
                        : Colors.white70,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntryGridTileCard extends StatelessWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final bool selected;
  final bool selectionMode;
  final bool batchSelected;
  final VoidCallback onTap;

  const _EntryGridTileCard({
    super.key,
    required this.client,
    required this.entry,
    required this.selected,
    required this.selectionMode,
    required this.batchSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accent = _entryAccentColor(entry);
    final borderColor = selected
        ? Color.lerp(accent, Colors.white, 0.22) ?? accent
        : Colors.white.withOpacity(0.10);
    final shadowColor = accent.withOpacity(selected ? 0.14 : 0.08);
    final radius = BorderRadius.circular(18);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          decoration: BoxDecoration(
            color: const Color(0xFF0E141C),
            borderRadius: radius,
            border: Border.all(color: borderColor, width: selected ? 1.8 : 1),
            boxShadow: _webPerformance.reduceEffects ? const [] : <BoxShadow>[
              BoxShadow(
                color: shadowColor,
                blurRadius: selected ? 20 : 14,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Stack(
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(17),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return _RemoteThumbnail(
                      client: client,
                      entry: entry,
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      borderRadius: 17,
                      backgroundColor: const Color(0xFF0E141C),
                    );
                  },
                ),
              ),
              if (selectionMode && !entry.isFolder)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Icon(
                    batchSelected ? Icons.check_circle : Icons.circle_outlined,
                    color: batchSelected
                        ? Colors.lightBlueAccent
                        : Colors.white,
                    shadows: const <Shadow>[
                      Shadow(color: Colors.black54, blurRadius: 4),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntryTitleBand extends StatelessWidget {
  final WebRemoteEntry entry;
  final Color accent;
  final bool selected;

  const _EntryTitleBand({
    required this.entry,
    required this.accent,
    required this.selected,
  });

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.of(context).size.width < 560;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: selected ? accent : accent.withOpacity(0.84),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        _entryDisplayTitle(entry),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: Colors.white,
          fontSize: compact ? 22 : 28,
          fontWeight: FontWeight.w800,
          height: 1.04,
        ),
      ),
    );
  }
}

class _EntryThumbnailStack extends StatelessWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final Color accent;
  final bool compact;

  const _EntryThumbnailStack({
    required this.client,
    required this.entry,
    required this.accent,
    required this.compact,
  });

  @override
  Widget build(BuildContext context) {
    final veryCompact = MediaQuery.of(context).size.width < 560;
    final width = veryCompact
        ? 172.0
        : compact
        ? 206.0
        : 250.0;
    final height = veryCompact
        ? 196.0
        : compact
        ? 230.0
        : 280.0;
    final thumbWidth = veryCompact
        ? 110.0
        : compact
        ? 134.0
        : 164.0;
    final thumbHeight = veryCompact
        ? 150.0
        : compact
        ? 188.0
        : 228.0;

    if (entry.isFolder) {
      return _FolderPreviewPanel(
        client: client,
        entry: entry,
        accent: accent,
        width: width,
        height: height,
      );
    }

    Widget panel({
      required double left,
      required double top,
      required double angle,
      required Color color,
    }) {
      return Positioned(
        left: left,
        top: top,
        child: Transform.rotate(
          angle: angle,
          child: Container(
            width: thumbWidth,
            height: thumbHeight,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          panel(
            left: veryCompact ? 10 : 18,
            top: veryCompact ? 12 : 18,
            angle: -0.06,
            color: const Color(0xFF2A2734),
          ),
          panel(
            left: veryCompact ? 28 : 48,
            top: veryCompact ? 8 : 12,
            angle: 0.03,
            color: const Color(0xFF242230),
          ),
          panel(
            left: veryCompact ? 46 : 78,
            top: veryCompact ? 4 : 6,
            angle: -0.02,
            color: const Color(0xFF1D1B29),
          ),
          Positioned(
            left: veryCompact ? 52 : 84,
            top: veryCompact ? 22 : 38,
            child: _RemoteThumbnail(
              client: client,
              entry: entry,
              width: thumbWidth,
              height: thumbHeight,
              borderRadius: 10,
              backgroundColor: const Color(0xFF151721),
            ),
          ),
          Positioned(
            left: 10,
            right: 0,
            bottom: 0,
            child: Container(
              height: 18,
              decoration: BoxDecoration(
                color: accent.withOpacity(0.30),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FolderPreviewPanel extends StatefulWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final Color accent;
  final double width;
  final double height;

  const _FolderPreviewPanel({
    required this.client,
    required this.entry,
    required this.accent,
    required this.width,
    required this.height,
  });

  @override
  State<_FolderPreviewPanel> createState() => _FolderPreviewPanelState();
}

class _FolderPreviewPanelState extends State<_FolderPreviewPanel> {
  Future<List<WebRemoteEntry>>? _previewFuture;

  @override
  void initState() {
    super.initState();
    _refreshPreview();
  }

  @override
  void didUpdateWidget(covariant _FolderPreviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.stableId != widget.entry.stableId ||
        oldWidget.client != widget.client) {
      _refreshPreview();
    }
  }

  void _refreshPreview() {
    final client = widget.client;
    final folderRaw = (widget.entry.fullPath ?? widget.entry.entryId).trim();
    if (client == null || folderRaw.isEmpty) {
      _previewFuture = null;
      return;
    }
    _previewFuture = _loadPreview(client, folderRaw);
  }

  Future<List<WebRemoteEntry>> _loadPreview(
    WebRemoteApiClient client,
    String folderRaw,
  ) async {
    final children = await client.listFolderChildren(folderRaw, limit: 24);
    final mediaEntries = children.where((entry) => !entry.isFolder).toList();
    mediaEntries.sort((left, right) {
      final leftModified = left.modifiedAt?.millisecondsSinceEpoch ?? 0;
      final rightModified = right.modifiedAt?.millisecondsSinceEpoch ?? 0;
      final modifiedCompare = rightModified.compareTo(leftModified);
      if (modifiedCompare != 0) {
        return modifiedCompare;
      }
      return left.displayName.toLowerCase().compareTo(
        right.displayName.toLowerCase(),
      );
    });
    return mediaEntries.take(3).toList(growable: false);
  }

  Widget _frame(Widget child) {
    return Container(
      width: widget.width,
      height: widget.height,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF171A23),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white12),
      ),
      child: Stack(
        children: <Widget>[
          Positioned.fill(child: child),
          Positioned(
            left: 0,
            top: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: widget.accent.withOpacity(0.92),
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.folder_open, size: 14, color: Color(0xFF352324)),
                  SizedBox(width: 4),
                  Text(
                    'フォルダ',
                    style: TextStyle(
                      color: Color(0xFF352324),
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _placeholder({Widget? child}) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF242633),
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child:
          child ??
          const Icon(Icons.insert_drive_file_outlined, color: Colors.white38),
    );
  }

  Widget _grid(List<WebRemoteEntry> entries) {
    final lead = entries.first;
    final second = entries.length > 1 ? entries[1] : null;
    final third = entries.length > 2 ? entries[2] : null;

    return _frame(
      LayoutBuilder(
        builder: (context, constraints) {
          final gap = constraints.maxWidth < 190 ? 6.0 : 8.0;
          final mainWidth = constraints.maxWidth * 0.58;
          final sideWidth = (constraints.maxWidth - mainWidth - gap).clamp(
            0.0,
            constraints.maxWidth,
          );
          final sideHeight = ((constraints.maxHeight - gap) / 2).clamp(
            0.0,
            constraints.maxHeight,
          );

          return Row(
            children: <Widget>[
              _RemoteThumbnail(
                key: ValueKey<String>('folder-main-${lead.stableId}'),
                client: widget.client,
                entry: lead,
                width: mainWidth,
                height: constraints.maxHeight,
                borderRadius: 12,
                backgroundColor: const Color(0xFF12141B),
              ),
              SizedBox(width: gap),
              SizedBox(
                width: sideWidth,
                child: Column(
                  children: <Widget>[
                    if (second != null)
                      _RemoteThumbnail(
                        key: ValueKey<String>(
                          'folder-side-a-${second.stableId}',
                        ),
                        client: widget.client,
                        entry: second,
                        width: sideWidth,
                        height: sideHeight,
                        borderRadius: 12,
                        backgroundColor: const Color(0xFF12141B),
                      )
                    else
                      SizedBox(
                        width: sideWidth,
                        height: sideHeight,
                        child: _placeholder(),
                      ),
                    SizedBox(height: gap),
                    if (third != null)
                      _RemoteThumbnail(
                        key: ValueKey<String>(
                          'folder-side-b-${third.stableId}',
                        ),
                        client: widget.client,
                        entry: third,
                        width: sideWidth,
                        height: sideHeight,
                        borderRadius: 12,
                        backgroundColor: const Color(0xFF12141B),
                      )
                    else
                      SizedBox(
                        width: sideWidth,
                        height: sideHeight,
                        child: _placeholder(
                          child: const Icon(
                            Icons.picture_as_pdf_outlined,
                            color: Colors.white38,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final future = _previewFuture;
    if (future == null) {
      return _frame(
        _placeholder(
          child: const Icon(
            Icons.folder_copy_outlined,
            size: 42,
            color: Colors.white60,
          ),
        ),
      );
    }

    return FutureBuilder<List<WebRemoteEntry>>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _frame(
            const Center(
              child: SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final entries = snapshot.data ?? const <WebRemoteEntry>[];
        if (entries.isEmpty) {
          return _frame(
            _placeholder(
              child: const Icon(
                Icons.folder_copy_outlined,
                size: 42,
                color: Colors.white60,
              ),
            ),
          );
        }
        return _grid(entries);
      },
    );
  }
}

class _EntryMetadataSummary extends StatefulWidget {
  final WebRemoteApiClient? client;
  final WebRemoteEntry entry;
  final Color accent;
  final String Function(String raw) folderName;
  final Future<void> Function(String query)? onApplyTagQuery;

  const _EntryMetadataSummary({
    required this.client,
    required this.entry,
    required this.accent,
    required this.folderName,
    this.onApplyTagQuery,
  });

  @override
  State<_EntryMetadataSummary> createState() => _EntryMetadataSummaryState();
}

class _EntryMetadataSummaryState extends State<_EntryMetadataSummary> {
  late Future<_EntrySummaryData> _summaryFuture;

  @override
  void initState() {
    super.initState();
    _summaryFuture = _loadSummary();
  }

  @override
  void didUpdateWidget(covariant _EntryMetadataSummary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.stableId != widget.entry.stableId ||
        oldWidget.client != widget.client) {
      _summaryFuture = _loadSummary();
    }
  }

  Future<_EntrySummaryData> _loadSummary() async {
    if (widget.entry.isFolder ||
        widget.client == null ||
        !widget.entry.hasMediaId) {
      return _EntrySummaryData.forFolder(widget.entry);
    }

    final mediaId = widget.entry.resolvedMediaId!;
    final metaFuture = widget.client!.fetchMediaMeta(mediaId);
    final tagsFuture = widget.client!.fetchItemTags(mediaId);
    final meta = await metaFuture;
    final tags = await tagsFuture;
    return _EntrySummaryData.fromRemoteData(
      entry: widget.entry,
      meta: meta,
      tags: tags,
    );
  }

  Widget _badge(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: const Color(0xFFF4E3DE),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: widget.accent.withOpacity(0.36)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 15, color: const Color(0xFF654A4B)),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF4C3838),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, String value, {int maxLines = 1}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 86,
            child: Text(
              label,
              style: const TextStyle(
                color: Color(0xFF5D4747),
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF3E2E2E),
                fontWeight: FontWeight.w700,
                fontSize: 15,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tag(Tag tag) {
    final onPressed = widget.onApplyTagQuery;
    final label = tag.name.trim();
    if (label.isEmpty) {
      return const SizedBox.shrink();
    }
    if (onPressed == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: const Color(0xFF908E95),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        ),
      );
    }
    return ActionChip(
      onPressed: () => onPressed(WebSearchParser.formatTagQuery(tag)),
      backgroundColor: const Color(0xFF908E95),
      side: BorderSide.none,
      label: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
    );
  }

  Widget _loadingBody(String folderLabel) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: widget.accent.withOpacity(0.36),
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Text(
            'メタデータを読み込み中...',
            style: TextStyle(
              color: Color(0xFF4F393A),
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _badge(
              widget.entry.isFolder
                  ? Icons.folder_outlined
                  : widget.entry.isPdf
                  ? Icons.picture_as_pdf_outlined
                  : Icons.image_outlined,
              widget.entry.isFolder
                  ? 'フォルダ'
                  : widget.entry.isPdf
                  ? 'PDF'
                  : '画像',
            ),
            _badge(Icons.folder_open_outlined, folderLabel),
          ],
        ),
      ],
    );
  }

  Widget _errorBody(String folderLabel, Object error) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: widget.accent.withOpacity(0.36),
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Text(
            'メタデータの読み込みに失敗しました',
            style: TextStyle(
              color: Color(0xFF4F393A),
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _badge(
              widget.entry.isPdf
                  ? Icons.picture_as_pdf_outlined
                  : Icons.image_outlined,
              widget.entry.isPdf ? 'PDF' : '画像',
            ),
            _badge(Icons.folder_open_outlined, folderLabel),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          error.toString(),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: Colors.red.shade400,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _contentBody(_EntrySummaryData data) {
    final folderLabel = widget.folderName(widget.entry.folderRaw);
    final badges = <Widget>[
      _badge(
        widget.entry.isFolder
            ? Icons.folder_outlined
            : widget.entry.isPdf
            ? Icons.picture_as_pdf_outlined
            : Icons.image_outlined,
        data.mediaType,
      ),
      _badge(Icons.folder_open_outlined, folderLabel),
    ];
    if (data.pageInfo != null) {
      badges.add(_badge(Icons.menu_book_outlined, data.pageInfo!));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: widget.accent.withOpacity(0.36),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            data.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFF4F393A),
              fontWeight: FontWeight.w800,
              fontSize: 16,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: badges),
        const SizedBox(height: 14),
        if (data.isFolder) ...<Widget>[
          _row('場所', data.location, maxLines: 2),
          _row('更新', data.updatedAt),
          const SizedBox(height: 8),
          const Text(
            'タップするとこのフォルダを開きます',
            style: TextStyle(
              color: Color(0xFF6E5959),
              fontWeight: FontWeight.w600,
            ),
          ),
        ] else ...<Widget>[
          _row('作家', data.artist),
          _row('シリーズ', data.series),
          _row('種別', data.mediaType),
          _row('言語', data.language),
          _row('保存先', data.location, maxLines: 2),
          const SizedBox(height: 8),
          const Text(
            'タグ',
            style: TextStyle(
              color: Color(0xFF5D4747),
              fontWeight: FontWeight.w800,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 8),
          if (data.tags.isEmpty)
            const Text(
              'タグはまだありません',
              style: TextStyle(
                color: Color(0xFF6E5959),
                fontWeight: FontWeight.w600,
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final tag in data.tags) _tag(tag),
                if (data.extraTagCount > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF908E95),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '+${data.extraTagCount}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
            ),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 14,
          runSpacing: 8,
          children: <Widget>[
            Text(
              data.updatedAt,
              style: TextStyle(
                color: Color.lerp(widget.accent, const Color(0xFF7D5858), 0.20),
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
            Text(
              data.sizeLabel,
              style: const TextStyle(
                color: Color(0xFF6E5959),
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final folderLabel = widget.folderName(widget.entry.folderRaw);
    return FutureBuilder<_EntrySummaryData>(
      future: _summaryFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _loadingBody(folderLabel);
        }
        if (snapshot.hasError) {
          return _errorBody(folderLabel, snapshot.error!);
        }
        final data = snapshot.data ?? _EntrySummaryData.forFolder(widget.entry);
        return _contentBody(data);
      },
    );
  }
}

class _EntrySummaryData {
  final bool isFolder;
  final String subtitle;
  final String artist;
  final String series;
  final String mediaType;
  final String language;
  final String location;
  final String updatedAt;
  final String sizeLabel;
  final String? pageInfo;
  final List<Tag> tags;
  final int extraTagCount;

  const _EntrySummaryData({
    required this.isFolder,
    required this.subtitle,
    required this.artist,
    required this.series,
    required this.mediaType,
    required this.language,
    required this.location,
    required this.updatedAt,
    required this.sizeLabel,
    required this.pageInfo,
    required this.tags,
    required this.extraTagCount,
  });

  factory _EntrySummaryData.forFolder(WebRemoteEntry entry) {
    final location = (entry.fullPath ?? entry.entryId).trim();
    return _EntrySummaryData(
      isFolder: true,
      subtitle: 'Open folder',
      artist: '未設定',
      series: '未設定',
      mediaType: 'フォルダ',
      language: '未設定',
      location: location.isEmpty ? entry.folderRaw : location,
      updatedAt: _formatBrowseDateTime(entry.modifiedAt),
      sizeLabel: '-',
      pageInfo: null,
      tags: const <Tag>[],
      extraTagCount: 0,
    );
  }

  factory _EntrySummaryData.fromRemoteData({
    required WebRemoteEntry entry,
    required WebRemoteMediaMeta meta,
    required List<Tag> tags,
  }) {
    List<String> valuesFor(TagCategory category) {
      final seen = <String>{};
      final out = <String>[];
      for (final tag in tags) {
        if (tag.category != category) {
          continue;
        }
        final value = tag.name.trim();
        if (value.isEmpty || !seen.add(value.toLowerCase())) {
          continue;
        }
        out.add(value);
      }
      return out;
    }

    String joinOrFallback(List<String> values, {String fallback = '未設定'}) {
      if (values.isEmpty) {
        return fallback;
      }
      return values.take(2).join(' / ');
    }

    String resolveLanguage(List<Tag> values) {
      final normalized = values
          .map((tag) => tag.name.trim().toLowerCase())
          .where((name) => name.isNotEmpty)
          .toList(growable: false);
      bool hasLanguage(Iterable<String> keywords) {
        return normalized.any(
          (name) => keywords.any((keyword) => name.contains(keyword)),
        );
      }

      if (hasLanguage(const <String>['japanese'])) {
        return '日本語';
      }
      if (hasLanguage(const <String>['english'])) {
        return '英語';
      }
      if (hasLanguage(const <String>['chinese'])) {
        return '中国語';
      }
      if (hasLanguage(const <String>['korean'])) {
        return '韓国語';
      }
      return '未設定';
    }

    final artists = valuesFor(TagCategory.artist);
    final seriesValues = valuesFor(TagCategory.series);
    final mediaTypeValues = valuesFor(TagCategory.mediaType);
    final tagCandidates = <Tag>[];
    final seenTags = <String>{};
    for (final tag in tags) {
      if (tag.category == TagCategory.mediaType) {
        continue;
      }
      final label = tag.name.trim();
      final key = '${tag.category.name}\u0000${label.toLowerCase()}';
      if (label.isEmpty || !seenTags.add(key)) {
        continue;
      }
      tagCandidates.add(Tag(name: label, category: tag.category));
    }

    final subtitle =
        artists.firstOrNull ??
        seriesValues.firstOrNull ??
        (entry.folderRaw.trim().isEmpty
            ? _entryDisplayTitle(entry)
            : entry.folderRaw);
    final pageInfo =
        entry.isPdf && meta.pageCount != null && meta.pageCount! > 0
        ? '${meta.pageCount} pages'
        : null;

    return _EntrySummaryData(
      isFolder: false,
      subtitle: subtitle,
      artist: joinOrFallback(artists),
      series: joinOrFallback(seriesValues),
      mediaType:
          mediaTypeValues.firstOrNull ??
          (entry.isPdf
              ? 'PDF'
              : entry.isImage
              ? '画像'
              : 'メディア'),
      language: resolveLanguage(tags),
      location: entry.folderRaw,
      updatedAt: _formatBrowseDateTime(meta.modifiedAt ?? entry.modifiedAt),
      sizeLabel: _formatBrowseBytes(meta.sizeBytes ?? entry.sizeBytes),
      pageInfo: pageInfo,
      tags: tagCandidates.take(9).toList(growable: false),
      extraTagCount: tagCandidates.length > 9 ? tagCandidates.length - 9 : 0,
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
  final VoidCallback? onOpenPdfViewerPage;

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
  });

  @override
  State<WebMediaDetailView> createState() => _WebMediaDetailViewState();
}

class _WebMediaDetailViewState extends State<WebMediaDetailView> {
  static const int _pdfPreviewRenderWidth = 1200;

  late Future<List<WebRemoteTagRecord>> _tagsFuture;
  late Future<WebRemoteMediaMeta> _metaFuture;
  late Future<Uint8List> _imageFuture;
  Uint8List? _pdfPageBytes;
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
      _pdfPageBytes = null;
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
    _pdfPageBytes = null;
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
        _pdfPageBytes = bytes;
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
      ).showSnackBar(SnackBar(content: Text(error.toString())));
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
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '新しい名前',
            helperText: '拡張子は維持されます。',
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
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
              DropdownButtonFormField<TagCategory>(
                initialValue: category,
                decoration: const InputDecoration(labelText: 'カテゴリ'),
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
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'タグ名'),
                onSubmitted: (value) => Navigator.of(
                  dialogContext,
                ).pop(Tag(name: value.trim(), category: category)),
              ),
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
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 56,
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white60,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: selectable
                ? SelectableText(
                    value,
                    style: const TextStyle(color: Colors.white70),
                  )
                : Text(value, style: const TextStyle(color: Colors.white70)),
          ),
        ],
      ),
    );
  }

  Widget _buildRatingSelector() {
    final current = _rating;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF121A26),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        children: <Widget>[
          const Icon(Icons.star_rate_rounded, color: Colors.amber),
          const SizedBox(width: 8),
          const Text('評価', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(width: 12),
          for (final value in const <int>[3, 4, 5])
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('$value'),
                selected: current == value,
                avatar: Icon(
                  current == value ? Icons.star : Icons.star_border,
                  size: 16,
                  color: current == value ? Colors.black87 : Colors.amber,
                ),
                onSelected: (_) {
                  setState(() => _rating = value);
                  unawaited(widget.onRatingChanged?.call(value));
                },
              ),
            ),
          const Spacer(),
          IconButton(
            tooltip: '評価をクリア',
            onPressed: current == null
                ? null
                : () {
                    setState(() => _rating = null);
                    unawaited(widget.onRatingChanged?.call(null));
                  },
            icon: const Icon(Icons.clear),
          ),
        ],
      ),
    );
  }

  Widget _buildFavoriteSelector() {
    final isFavorite = _isFavorite;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF121A26),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            isFavorite ? Icons.star : Icons.star_border,
            color: Colors.amber,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('お気に入り', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          Switch(
            value: isFavorite,
            onChanged: (value) {
              setState(() => _isFavorite = value);
              unawaited(widget.onFavoriteChanged?.call(value));
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canOpenPreviousPdfPage = _pdfPageNo > 1;
    final canOpenNextPdfPage =
        !_loadingPdfPage &&
        (_pdfTotalPages == null || _pdfPageNo < _pdfTotalPages!);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ListView(
          children: <Widget>[
            Text(
              _entryDisplayTitle(widget.entry),
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                Chip(
                  avatar: Icon(
                    widget.entry.isPdf
                        ? Icons.picture_as_pdf_outlined
                        : Icons.image_outlined,
                    size: 18,
                  ),
                  label: Text(widget.entry.isPdf ? 'PDF' : '画像'),
                ),
                Chip(
                  avatar: const Icon(Icons.folder_open, size: 18),
                  label: Text(widget.entry.folderRaw),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: _showRenameDialog,
                  icon: const Icon(Icons.drive_file_rename_outline),
                  label: const Text('名前を変更'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade200,
                  ),
                  onPressed: _confirmDelete,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('削除'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _detailRow(
              '作品ID',
              widget.entry.resolvedMediaId ?? '未登録',
              selectable: widget.entry.hasMediaId,
            ),
            const SizedBox(height: 8),
            _buildFavoriteSelector(),
            const SizedBox(height: 16),
            _buildRatingSelector(),
            const SizedBox(height: 16),
            if (widget.entry.isPdf)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: canOpenPreviousPdfPage
                            ? () => _loadPdfPage(_pdfPageNo - 1)
                            : null,
                        icon: const Icon(Icons.chevron_left),
                        label: const Text('前へ'),
                      ),
                      OutlinedButton.icon(
                        onPressed: canOpenNextPdfPage
                            ? () => _loadPdfPage(_pdfPageNo + 1)
                            : null,
                        icon: const Icon(Icons.chevron_right),
                        label: const Text('次へ'),
                      ),
                      Text(
                        _pdfTotalPages == null
                            ? 'ページ $_pdfPageNo'
                            : 'ページ $_pdfPageNo / $_pdfTotalPages',
                        style: const TextStyle(color: Colors.white70),
                      ),
                      OutlinedButton.icon(
                        onPressed: widget.entry.hasMediaId && !_loadingPdfPage ? _editPdfPages : null,
                        icon: const Icon(Icons.edit_document),
                        label: const Text('ページを削除・編集'),
                      ),
                      if (widget.onOpenPdfViewerPage != null)
                        FilledButton.icon(
                          onPressed: widget.onOpenPdfViewerPage,
                          icon: const Icon(Icons.open_in_full),
                          label: const Text('PDF 表示ページ'),
                        ),
                      FilledButton.icon(
                        onPressed: !widget.entry.hasMediaId
                            ? null
                            : () => widget.client.openPdfInNewTab(
                                widget.entry.resolvedMediaId!,
                              ),
                        icon: const Icon(Icons.open_in_new),
                        label: const Text('別タブで開く'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    constraints: const BoxConstraints(minHeight: 320),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E1117),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: _loadingPdfPage && _pdfPageBytes == null
                        ? const SizedBox(
                            height: 360,
                            child: Center(child: CircularProgressIndicator()),
                          )
                        : _pdfPageImageProvider != null
                        ? InteractiveViewer(
                            minScale: 0.7,
                            maxScale: 4,
                            child: Image(
                              image: _pdfPageImageProvider!,
                              gaplessPlayback: true,
                              fit: BoxFit.contain,
                            ),
                          )
                        : Center(
                            child: Text(
                              _pdfPageError ?? 'PDF プレビューを読み込めませんでした',
                              style: TextStyle(color: Colors.red.shade200),
                            ),
                          ),
                  ),
                ],
              )
            else
              FutureBuilder<Uint8List>(
                future: _imageFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const SizedBox(
                      height: 360,
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (snapshot.hasError) {
                    return Container(
                      height: 240,
                      decoration: BoxDecoration(
                        color: const Color(0xFF0E1117),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Colors.white12),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '画像を読み込めませんでした: ${snapshot.error}',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.red.shade200),
                      ),
                    );
                  }
                  final bytes = snapshot.data;
                  if (bytes == null || bytes.isEmpty) {
                    return const SizedBox(
                      height: 240,
                      child: Center(
                        child: Text(
                          '画像データがありません',
                          style: TextStyle(color: Colors.white60),
                        ),
                      ),
                    );
                  }
                  return Container(
                    constraints: const BoxConstraints(minHeight: 320),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E1117),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: InteractiveViewer(
                      minScale: 0.7,
                      maxScale: 5,
                      child: Image.memory(
                        bytes,
                        gaplessPlayback: true,
                        fit: BoxFit.contain,
                      ),
                    ),
                  );
                },
              ),
            const SizedBox(height: 16),
            FutureBuilder<WebRemoteMediaMeta>(
              future: _metaFuture,
              builder: (context, snapshot) {
                final meta = snapshot.data;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _detailRow('種別', widget.entry.isPdf ? 'PDF' : '画像'),
                    _detailRow(
                      '更新',
                      _formatDateTime(
                        meta?.modifiedAt ?? widget.entry.modifiedAt,
                      ),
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
            const SizedBox(height: 16),
            const Text(
              'タグ',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _addTag,
              icon: const Icon(Icons.add),
              label: const Text('タグを追加'),
            ),
            const SizedBox(height: 10),
            FutureBuilder<List<WebRemoteTagRecord>>(
              future: _tagsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Text(
                    'タグを読み込めませんでした: ${snapshot.error}',
                    style: TextStyle(color: Colors.red.shade200),
                  );
                }
                final records = snapshot.data ?? const <WebRemoteTagRecord>[];
                if (records.isEmpty) {
                  return const Text(
                    'タグはまだ付いていません。',
                    style: TextStyle(color: Colors.white60),
                  );
                }
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: records
                      .map(
                        (record) => InputChip(
                          label: Text(_tagLabel(record.tag)),
                          onPressed: () => widget.onApplyTagQuery(
                            WebSearchParser.formatTagQuery(record.tag),
                          ),
                          onDeleted: () => _deleteTag(record),
                        ),
                      )
                      .toList(growable: false),
                );
              },
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF121A26),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white12),
              ),
              child: const Text(
                'Web 版では PDF の簡易プレビューに加えて、同じタブ内の PDF 表示ページと別タブ表示を使い分けられます。',
                style: TextStyle(color: Colors.white70),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class WebPdfViewerPage extends StatefulWidget {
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
  State<WebPdfViewerPage> createState() => _WebPdfViewerPageState();
}

class _WebPdfViewerPageState extends State<WebPdfViewerPage> {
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
  void didUpdateWidget(covariant WebPdfViewerPage oldWidget) {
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
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.cloud_off_outlined,
              color: Colors.white70,
              size: 34,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 12),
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
              decoration: const BoxDecoration(color: Colors.white),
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
            color: const Color(0xFF121A26),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white12),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(
                  Icons.star_rate_rounded,
                  color: Colors.amber,
                  size: 36,
                ),
                const SizedBox(height: 10),
                Text(
                  _entryDisplayTitle(widget.entry),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 16),
                const Text('評価', style: TextStyle(color: Colors.white70)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    for (final value in const <int>[3, 4, 5])
                      ChoiceChip(
                        label: Text('$value'),
                        selected: current == value,
                        avatar: Icon(
                          current == value ? Icons.star : Icons.star_border,
                          size: 16,
                          color: current == value
                              ? Colors.black87
                              : Colors.amber,
                        ),
                        onSelected: (_) {
                          setState(() => _rating = value);
                          unawaited(widget.onRatingChanged?.call(value));
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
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
                      padding: const EdgeInsets.only(top: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '関連作品',
                            style: TextStyle(
                              color: Colors.white70,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final entry in entries)
                                SizedBox(
                                  width: 178,
                                  child: OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.all(8),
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
                                      borderRadius: 8,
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
              final gap = constraints.maxWidth < 720 ? 6.0 : 12.0;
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
          horizontal: compact ? 12 : 14,
          vertical: compact ? 8 : 10,
        ),
        decoration: BoxDecoration(
          color: Colors.white12,
          borderRadius: BorderRadius.circular(compact ? 14 : 999),
          border: Border.all(color: Colors.white10),
        ),
        child: Text(
          pageText,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
      decoration: BoxDecoration(
        color: Colors.white12,
        borderRadius: BorderRadius.circular(compact ? 14 : 999),
        border: Border.all(color: Colors.white10),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: selectedPage,
          isDense: true,
          menuMaxHeight: compact ? 320 : 420,
          dropdownColor: Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          iconEnabledColor: Colors.white70,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
          selectedItemBuilder: (context) =>
              List<Widget>.generate(selectableCount, (index) {
                final pageNumber = index + _firstPdfPage;
                return Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 4 : 6,
                      vertical: compact ? 6 : 8,
                    ),
                    child: Text(
                      _isRatingPage(pageNumber)
                          ? '評価'
                          : '$pageNumber / ${widget.rangeBookmark != null ? totalPagesText : _totalPages}',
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
      spacing: 8,
      runSpacing: 8,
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

  Widget _buildCompactViewerHeader(BuildContext context) {
    final canPrev = _page > _firstPdfPage;
    final canNext =
        !_loading &&
        (widget.rangeBookmark != null
            ? _page + (_twoPage ? 2 : 1) <= _lastPdfPage
            : !_pageCountReliable || _page + (_twoPage ? 2 : 1) <= _ratingPage);
    final canReturn =
        Navigator.of(context).canPop() || widget.onOpenDetail != null;

    return Material(
      color: Colors.black,
      child: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) => SizedBox(
            height: 56,
            child: Row(
              children: <Widget>[
                constraints.maxWidth >= 620
                    ? TextButton.icon(
                        onPressed: canReturn
                            ? () => _handleOpenDetail(context)
                            : null,
                        icon: const Icon(Icons.arrow_back_ios_new_rounded),
                        label: const Text('戻る'),
                      )
                    : IconButton(
                        onPressed: canReturn
                            ? () => _handleOpenDetail(context)
                            : null,
                        tooltip: '戻る',
                        icon: const Icon(Icons.arrow_back_ios_new_rounded),
                      ),
                if (widget.onOpenDetail != null)
                  constraints.maxWidth >= 520
                      ? TextButton.icon(
                          onPressed: _openDetailPage,
                          icon: const Icon(Icons.description_outlined),
                          label: const Text('作品詳細'),
                        )
                      : IconButton(
                          onPressed: _openDetailPage,
                          tooltip: '作品詳細',
                          icon: const Icon(Icons.description_outlined),
                        ),
                IconButton(
                  onPressed: canPrev ? _prev : null,
                  tooltip: '前のページ',
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                IconButton(
                  onPressed: canNext ? _next : null,
                  tooltip: '次のページ',
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
                if (constraints.maxWidth < 400)
                  PopupMenuButton<int>(
                    tooltip: '表示オプション',
                    icon: const Icon(Icons.tune_outlined),
                    onSelected: (option) {
                      switch (option) {
                        case 0:
                          _toggleTwoPage();
                        case 1:
                          setState(() => _focusReading = true);
                        case 2:
                          _addRangeBookmark();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 0,
                        child: Text(_twoPage ? '見開きをオフ' : '見開きをオン'),
                      ),
                      const PopupMenuItem(value: 1, child: Text('集中表示')),
                      PopupMenuItem(
                        value: 2,
                        enabled: _canAddRangeBookmark,
                        child: const Text(addPdfRangeBookmarkLabel),
                      ),
                    ],
                  )
                else ...[
                  IconButton(
                    onPressed: _canAddRangeBookmark ? _addRangeBookmark : null,
                    tooltip: addPdfRangeBookmarkLabel,
                    icon: const Icon(Icons.bookmark_add_outlined),
                  ),
                  IconButton(
                    onPressed: _toggleTwoPage,
                    tooltip: _twoPage ? '見開きをオフ' : '見開きをオン',
                    icon: Icon(
                      _twoPage
                          ? Icons.chrome_reader_mode_rounded
                          : Icons.menu_book_rounded,
                    ),
                  ),
                  IconButton(
                    onPressed: () => setState(() => _focusReading = true),
                    tooltip: '集中表示',
                    icon: const Icon(Icons.fullscreen),
                  ),
                ],
                if (_gamepadConnected && constraints.maxWidth >= 520)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Tooltip(
                      message: 'A / →: 次  B: 戻る  ← / L1: 前  X: 見開き  Y / Start: 作品詳細',
                      child: Icon(
                        Icons.sports_esports_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: _buildPageSelector(compact: true),
                      ),
                    ),
                  ),
                ),
              ],
            ),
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
        backgroundColor: Colors.black,
        body: Column(
          children: <Widget>[
            if (!_focusReading) _buildCompactViewerHeader(context),
            Expanded(
              child: ColoredBox(
                color: const Color(0xFF0E1117),
                child: SafeArea(
                  top: _focusReading,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _buildViewerBody(),
                      if (_focusReading)
                        Positioned(
                          top: 8,
                          right: 8,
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
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                icon: const Icon(Icons.description_outlined),
                label: const Text('PDF詳細'),
              ),
              const SizedBox(width: 12),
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
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  const Chip(
                    avatar: Icon(Icons.picture_as_pdf_outlined, size: 18),
                    label: Text('PDF'),
                  ),
                  Chip(
                    avatar: const Icon(Icons.folder_open, size: 18),
                    label: Text(widget.entry.folderRaw),
                  ),
                  Chip(
                    avatar: const Icon(Icons.menu_book_outlined, size: 18),
                    label: Text('$_totalPages ページ'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _buildToolbar(),
              const SizedBox(height: 12),
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E1117),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Colors.white12),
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
      width: 112,
      height: 156,
      color: Colors.black26,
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
        return ClipRect(
          child: Image.memory(
            bytes,
            width: 112,
            height: 156,
            fit: BoxFit.cover,
            gaplessPlayback: true,
          ),
        );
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
  final Color backgroundColor;

  const _RemoteThumbnail({
    super.key,
    required this.client,
    required this.entry,
    this.width = 132,
    this.height = 184,
    this.borderRadius = 14,
    this.backgroundColor = const Color(0xFF0F141C),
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
    final page = widget.entry.isPdf ? 1 : null;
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

  Widget _shell(Widget child) {
    return Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: widget.backgroundColor,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        border: Border.all(color: Colors.white12),
      ),
      alignment: Alignment.center,
      child: child,
    );
  }

  Widget _loadingPlaceholder() => _shell(
    SizedBox(
      width: 28,
      height: 28,
      child: _webPerformance.reduceEffects
          ? const Icon(Icons.image_outlined, color: Colors.white30)
          : const CircularProgressIndicator(strokeWidth: 2),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.entry.isFolder) {
      return _shell(
        const Icon(Icons.folder_copy_outlined, size: 48, color: Colors.white70),
      );
    }

    if (_future == null) {
      return _shell(
        const Icon(
          Icons.broken_image_outlined,
          size: 40,
          color: Colors.white54,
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
                size: 40,
                color: Colors.white54,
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
              const Icon(
                Icons.image_not_supported_outlined,
                size: 40,
                color: Colors.white54,
              ),
            );
          }
          return ClipRRect(
            borderRadius: BorderRadius.circular(widget.borderRadius),
            child: Image.memory(
              bytes,
              width: widget.width,
              height: widget.height,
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
