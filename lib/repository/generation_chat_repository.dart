import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'generated_media_repository.dart';

class GenerationChatReference {
  final String source;
  final String title;
  final int page;
  final List<String> authors;
  final Future<Uint8List> Function() image;

  const GenerationChatReference({
    required this.source,
    required this.title,
    required this.page,
    this.authors = const [],
    required this.image,
  });
}

class GenerationChatRepository {
  GenerationChatRepository(String baseUrl, String token)
    : _client = Dio(
        BaseOptions(
          baseUrl: '$baseUrl/generated/chat',
          headers: {'Authorization': 'Bearer $token'},
          connectTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );

  final Dio _client;

  static String requestId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<List<GalleryJson>> sessions({double? before}) async =>
      ((await _client.get<GalleryJson>(
                '/sessions',
                queryParameters: {'before': ?before},
              )).data!['items']
              as List)
          .cast<GalleryJson>();

  Future<GalleryJson> create() async =>
      (await _client.post<GalleryJson>('/sessions')).data!;

  Future<GalleryJson> open(String id) async =>
      (await _client.get<GalleryJson>('/sessions/$id')).data!;

  Future<GalleryJson> send(
    GalleryJson session,
    String text,
    String requestId,
  ) async => (await _client.post<GalleryJson>(
    '/sessions/${session['id']}/messages',
    data: {
      'revision': session['revision'],
      'text': text,
      'requestId': requestId,
    },
  )).data!;

  Future<GalleryJson> approve(
    GalleryJson session,
    String turn,
    GalleryJson edits,
  ) async => (await _client.post<GalleryJson>(
    '/sessions/${session['id']}/turns/$turn/approve',
    data: {'revision': session['revision'], 'parameters': edits},
  )).data!;

  Future<GalleryJson> attach(
    GalleryJson session,
    String role,
    GenerationChatReference reference,
    String target,
    Uint8List bytes,
  ) async {
    if (bytes.length > 10 * 1024 * 1024) throw StateError('参照画像は10 MBまでです');
    return (await _client.put<GalleryJson>(
      '/sessions/${session['id']}/references/$role',
      data: FormData.fromMap({
        'revision': session['revision'],
        'metadata': jsonEncode({
          'source': reference.source,
          'title': String.fromCharCodes(reference.title.runes.take(160)),
          'page': reference.page,
          'authors': reference.authors.take(50).toList(),
          'target': target,
        }),
        'image': MultipartFile.fromBytes(bytes, filename: 'reference-image'),
      }),
    )).data!;
  }

  Future<GalleryJson> remove(GalleryJson session, String role) async =>
      (await _client.delete<GalleryJson>(
        '/sessions/${session['id']}/references/$role',
        queryParameters: {'revision': session['revision']},
      )).data!;

  Future<GalleryJson> chooseAuthor(GalleryJson session, String author) async =>
      (await _client.put<GalleryJson>(
        '/sessions/${session['id']}/style-author',
        data: {'revision': session['revision'], 'author': author},
      )).data!;

  Future<GalleryJson> loras() async =>
      (await _client.get<GalleryJson>('/loras')).data!;

  Future<bool> hasReferenceWorkflow(Iterable<String> roles) async =>
      (await _client.get<GalleryJson>(
        '/reference-workflows',
        queryParameters: {'roles': roles.toList()},
      )).data?['available'] ==
      true;

  Future<GalleryJson> saveLora(GalleryJson mapping) async =>
      (await _client.put<GalleryJson>('/loras', data: mapping)).data!;

  Future<GalleryJson> removeLora(GalleryJson mapping) async =>
      (await _client.delete<GalleryJson>(
        '/loras',
        queryParameters: {
          'artist': mapping['artist'],
          'family': mapping['family'],
        },
      )).data!;

  void close() => _client.close(force: true);
}

String generationChatError(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    if (error.response?.statusCode == 404 &&
        data is Map &&
        data['detail'] == 'Not Found') {
      return '対話型画像生成を使うには、このPCのローカル生成ワーカーを新しい版で起動し直してください。';
    }
    if (data is Map && data['detail'] is String) {
      return data['detail'] as String;
    }
    return 'ローカル生成サービスと通信できませんでした。更新して再試行してください';
  }
  if (error is StateError) return error.message;
  return '操作に失敗しました。参照元と生成サービスの状態を確認してください';
}
