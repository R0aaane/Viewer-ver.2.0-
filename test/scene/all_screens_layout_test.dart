import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf_viewer/app/app_theme.dart';
import 'package:pdf_viewer/database/tag_service.dart';
import 'package:pdf_viewer/models/folder.dart';
import 'package:pdf_viewer/models/mediaItem.dart';
import 'package:pdf_viewer/models/metadata_settings.dart';
import 'package:pdf_viewer/models/tag.dart';
import 'package:pdf_viewer/models/tag_with_id.dart';
import 'package:pdf_viewer/repository/generated_media_repository.dart';
import 'package:pdf_viewer/repository/generation_chat_repository.dart';
import 'package:pdf_viewer/repository/image_prompt_repository.dart';
import 'package:pdf_viewer/repository/mediaRepository.dart';
import 'package:pdf_viewer/scene/TagResults.dart';
import 'package:pdf_viewer/scene/artistTagIndex.dart';
import 'package:pdf_viewer/scene/generated_gallery_page.dart';
import 'package:pdf_viewer/scene/generation_chat_loras_page.dart';
import 'package:pdf_viewer/scene/generation_chat_page.dart';
import 'package:pdf_viewer/scene/generation_comparison_page.dart';
import 'package:pdf_viewer/scene/generation_jobs_page.dart';
import 'package:pdf_viewer/scene/image_prompt_page.dart';
import 'package:pdf_viewer/scene/import_to_host_dialog.dart';
import 'package:pdf_viewer/scene/metadata_settings_dialog.dart';
import 'package:pdf_viewer/scene/tag_assign_after_import.dart';
import 'package:pdf_viewer/scene/tag_management_page.dart';
import 'package:pdf_viewer/scene/url_import_dialog.dart';
import 'package:pdf_viewer/services/host_api_server_service.dart';
import 'package:pdf_viewer/widgets/design_parts.dart';
import 'package:pdf_viewer/xviewer/domain/models/auth_state.dart';
import 'package:pdf_viewer/xviewer/domain/models/login_mode.dart';
import 'package:pdf_viewer/xviewer/domain/models/save_location_type.dart';
import 'package:pdf_viewer/xviewer/domain/models/saved_media_record.dart';
import 'package:pdf_viewer/xviewer/features/auth/presentation/providers/auth_controller.dart';
import 'package:pdf_viewer/xviewer/features/auth/presentation/screens/login_screen.dart';
import 'package:pdf_viewer/xviewer/features/saved/presentation/providers/saved_media_controller.dart';
import 'package:pdf_viewer/xviewer/features/saved/presentation/screens/saved_media_detail_screen.dart';
import 'package:pdf_viewer/xviewer/features/saved/presentation/screens/saved_media_screen.dart';
import 'package:pdf_viewer/xviewer/features/settings/presentation/widgets/app_preferences_dialog.dart';
import 'package:pdf_viewer/xviewer/features/timeline/presentation/screens/timeline_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/ui_review_capture.dart';

final _png = img.encodePng(img.Image(width: 30, height: 40)..clear(img.ColorRgb8(70, 110, 120)));
final _items = [
  for (var i = 0; i < 4; i++)
    MediaItem(
      id: 'item-$i',
      displayName: '見本の作品 $i とても長い題名のときの折り返しを確かめる.pdf',
      kind: MediaKind.pdf,
      folderRaw: 'test',
    ),
];

class _Repo extends Fake implements MediaRepository {
  @override
  bool get isRemoteMode => false;
  @override
  Future<ThumbPair> readThumbPair(MediaItem item, {int maxWidth = 360}) async =>
      ThumbPair(front: _png);
  @override
  Future<List<MediaItem>> listMedia(
    FolderHandle folder, {
    void Function(int, int)? onProgress,
  }) async => _items;
  @override
  Future<List<MediaItem>> listMediaRecursiveFiles(
    FolderHandle folder, {
    void Function(int processed, int total)? onProgress,
  }) async => _items;
}

class _Tags extends Fake implements TagService {
  @override
  MetadataSettings get settings => const MetadataSettings();
  @override
  bool get isRemoteMode => false;
  @override
  void rememberItems(Iterable<MediaItem> items) {}
  List<TagWithId> _of(TagCategory category) => [
    for (var i = 0; i < 3; i++)
      TagWithId(
        tagId: category.index * 10 + i,
        tag: Tag(name: '見本の${category.name}$i', category: category),
      ),
  ];
  @override
  Future<List<TagWithId>> listTagMasterByCategory(
    TagCategory category, {
    String? contains,
    int limit = 200,
  }) async => _of(category);
  @override
  Future<List<Tag>> listTagsByCategory(
    TagCategory category, {
    String? contains,
    int limit = 200,
  }) async => [for (final e in _of(category)) e.tag];
  @override
  Future<Map<String, List<TagWithId>>> getDetailedTagsByItems(
    List<MediaItem> items,
  ) async => {for (final e in items) e.id: _of(TagCategory.artist)};
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString();
    if (name.contains('findMediaItems')) {
      return Future<List<MediaItem>>.value(_items);
    }
    return super.noSuchMethod(invocation);
  }
}

class _Host extends Fake implements HostApiServerService {
  @override
  HostServerStatus get status => HostServerStatus.initial();
  @override
  Future<void> refresh() async {}
  @override
  Future<String> resolveLibraryPath([MetadataSettings? settings]) async =>
      r'C:\sample\Library';
}

class _Generated extends GeneratedMediaRepository {
  _Generated() : super('http://fixture.invalid', 'test-token');
  @override
  Future<GalleryJson?> relayStatus() async => null;
  @override
  Future<List<GalleryJson>> presets() async => [
    {
      'id': 'fixture',
      'name': '見本',
      'parameters': {
        'positive': {'label': '描きたい内容', 'type': 'text', 'default': ''},
        'steps': {
          'label': 'ステップ数',
          'type': 'integer',
          'min': 1,
          'max': 40,
          'default': 20,
        },
      },
    },
  ];
  @override
  Future<List<GalleryJson>> jobs({double? before}) async => [
    {
      'id': 'job-1',
      'preset': 'fixture',
      'state': 'completed',
      'created': 1000,
      'mediaIds': <String>['a'],
    },
  ];
  @override
  Future<Uint8List> thumbnail(String id) async => _png;
}

class _Chat extends GenerationChatRepository {
  _Chat() : super('http://fixture.invalid', 'test-token');
  @override
  Future<GalleryJson> loras() async => {
    'options': {
      'sdxl': ['sample.safetensors'],
    },
    'items': [
      <String, dynamic>{
        'artist': '見本の作者',
        'family': 'sdxl',
        'lora': 'sample_model_with_a_long_file_name.safetensors',
        'modelStrength': 0.8,
        'clipStrength': 0.8,
      },
    ],
  };
}

class _Prompt extends ImagePromptRepository {
  _Prompt() : super('http://fixture.invalid', 'test-token');
  @override
  Future<PromptJson> load(String source, int page) async => {
    'version': 1,
    'latestJob': null,
    'document': {
      'jobId': 'job',
      'tags': [
        <String, dynamic>{
          'text': 'blue eyes',
          'category': 'appearance',
          'enabled': true,
          'sources': ['wd14'],
          'confidence': 0.9,
        },
      ],
      'disabledCategories': <String>[],
      'warnings': <String>[],
    },
  };
}

class _Auth extends AuthController {
  @override
  Future<AuthState> build() async => const AuthState(
    user: null,
    session: null,
    availableLoginMode: LoginMode.xOAuth,
  );
}

class _Saved extends SavedMediaController {
  @override
  Future<String> getStorageDirectory() async => '/sample/saved';
  @override
  Future<List<SavedMediaRecord>> build() async => [
    for (var i = 0; i < 4; i++)
      SavedMediaRecord(
        recordId: 'r$i',
        postId: 'p$i',
        mediaKey: 'm$i',
        authorName: 'Sample author $i',
        authorUsername: 'sample_$i',
        text: 'Sample text',
        imageUrl: '',
        sourceImageUrl: '',
        localSavedPath: '',
        previewFilePath: '',
        originalPostUrl: 'https://example.invalid/$i',
        createdAt: DateTime(2026),
        savedAt: DateTime(2026),
        saveLocationType: SaveLocationType.values.first,
        tags: const ['art', 'ref'],
      ),
  ];
}

Widget _x(Widget child) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(_Auth.new),
    savedMediaControllerProvider.overrideWith(_Saved.new),
  ],
  child: child,
);

final _screens = <String, Widget Function()>{
  'tags': () => TagManagementPage(
    tagService: _Tags(),
    repo: _Repo(),
    folderRaws: const ['test'],
  ),
  'tags_card': () => TagManagementPage(
    tagService: _Tags(),
    repo: _Repo(),
    folderRaws: const ['test'],
  ),
  'tag_results': () => TagResultsPage(
    tagService: _Tags(),
    repo: _Repo(),
    folderRaws: const ['test'],
    category: TagCategory.artist,
    tagName: '見本',
  ),
  'artists': () => ArtistTagIndexPage(
    tagService: _Tags(),
    repo: _Repo(),
    folderRaws: const ['test'],
  ),
  'tag_assign': () =>
      TagAssignAfterImportPage(items: _items, tagService: _Tags()),
  'url_import': () => const Scaffold(
    body: UrlImportDialog(title: 'URL から取り込む', description: '見本の説明です。'),
  ),
  'settings': () => Scaffold(
    body: MetadataSettingsDialog(
      tagService: _Tags(),
      hostServerService: _Host(),
    ),
  ),
  'import_to_host': () => Scaffold(
    body: ImportToHostSheet(
      tagService: _Tags(),
      initialSelection: ImportToHostSelection(
        sourceKind: ImportSourceKind.values.first,
        items: _items,
      ),
      onPickSelection: (_) async => null,
      supportsHostPdfConversion: true,
    ),
  ),
  'generation': () => GenerationJobsPage(repo: _Generated()),
  'comparison': () => GenerationComparisonPage(
    repo: _Generated(),
    images: const {'a': '候補A', 'b': '候補B'},
  ),
  'generated': () => GeneratedGalleryPage(
    baseUrl: 'http://fixture.invalid',
    checkComfy: () async => false,
  ),
  // The test HTTP client answers 400, so this shows the offline state.
  'chat': () => const GenerationChatPage(token: 'test-token'),
  'chat_loras': () =>
      GenerationChatLorasPage(repo: _Chat(), connectComfy: () async {}),
  'image_prompt': () => ImagePromptPage(
    source: 'pdf',
    title: '見本の作品',
    page: 2,
    repository: _Prompt(),
    image: () async => _png,
  ),
  'x_login': () => _x(const LoginScreen()),
  'x_timeline': () => _x(const TimelineScreen()),
  'x_saved': () => _x(const SavedMediaScreen()),
  'x_saved_detail': () => _x(const SavedMediaDetailScreen(recordId: 'r1')),
  'x_preferences': () => _x(const Scaffold(body: AppPreferencesDialog())),
};

void main() {
  for (final entry in _screens.entries) {
    for (final (width, scale, brightness) in [
      (320.0, 1.0, Brightness.light),
      (320.0, 2.0, Brightness.dark),
      // A phone on its side.
      (700.0, 1.5, Brightness.light),
      (600.0, 1.0, Brightness.dark),
      (840.0, 2.0, Brightness.light),
      (1200.0, 1.0, Brightness.light),
    ]) {
      testWidgets('${entry.key} fits at $width scale $scale', (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = Size(width, width == 700 ? 360 : 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await loadUiReviewFonts(tester);
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              fontFamily: captureUiReview ? 'ReviewFont' : null,
              brightness: brightness,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: RepaintBoundary(
                key: key,
                child: AppMessenger(child: child!),
              ),
            ),
            home: entry.value(),
          ),
        );
        if (entry.key == 'tags_card') {
          await tester.pump(const Duration(seconds: 1));
          await tester.ensureVisible(find.byTooltip('カードで表示'));
          await tester.tap(find.byTooltip('カードで表示'));
        }
        // Some screens keep a spinner or a poll running, so settle by time.
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 300));
        }
        await saveUiReview(
          tester,
          key,
          'all_${entry.key}_${width.toInt()}_${scale.toInt()}x',
        );
        expect(tester.takeException(), isNull);
        final small = <String>[];
        for (final type in [IconButton, FilledButton, OutlinedButton]) {
          for (final element in find.byType(type).evaluate()) {
            final size = element.size!;
            if (size.height < 48 || (type == IconButton && size.width < 48)) {
              small.add('$type $size ${element.widget}');
            }
          }
        }
        expect(small, isEmpty);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      });
    }
  }
}
