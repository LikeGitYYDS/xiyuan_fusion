import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';

import '../auth_gate.dart';
import 'resource_device.dart';
import 'resource_models.dart';

class ResourceException implements Exception {
  const ResourceException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ResourceClient {
  ResourceClient({Dio? dio, ResourceDevice? device})
      : _dio = dio ?? Dio(),
        _device = device ?? const ResourceDevice();

  static final shared = ResourceClient();
  static const origin = 'https://con.wxxydouge.icu';
  static const _resources = '/api/v1/resources';
  static const _uploads = '/api/v1/resource-uploads';
  static const maxUploadBytes = 80 * 1024 * 1024;
  static const _timeout = Duration(seconds: 12);

  final Dio _dio;
  final ResourceDevice _device;
  Future<String>? _registration;

  Future<String> _register(String? invalidToken) async {
    final token = await _device.readToken();
    if (token != null && token.isNotEmpty && token != invalidToken) {
      return token;
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '$origin/api/v1/devices/register',
      data: await _device.registration(),
      options: _options(),
    );
    _check(response, '设备登记失败');
    final fresh = resourceString(response.data?['token']);
    if (fresh.isEmpty) throw const ResourceException('设备登记失败，请稍后重试');
    await _device.saveToken(fresh);
    return fresh;
  }

  Future<String> _token([String? invalidToken]) =>
      _registration ??= _register(invalidToken).whenComplete(() {
        _registration = null;
      });

  Future<R> _authorized<T, R>(
    Future<Response<T>> Function(String token) request,
    R Function(Response<T>) result,
  ) async {
    try {
      if (!await AuthGate.isLoggedIn()) {
        throw const ResourceException('请登录统一认证后使用资源中心');
      }
      final token = await _token();
      var response = await request(token);
      if (response.statusCode == 401) {
        if (response.data case final ResponseBody body) {
          await body.stream.listen(null).cancel();
        }
        response = await request(await _token(token));
      }
      return result(response);
    } on DioException catch (error) {
      throw ResourceException(switch (error.type) {
        DioExceptionType.cancel => '已取消',
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout =>
          '资源服务请求超时，请稍后重试',
        DioExceptionType.connectionError => '无法连接资源服务，请检查网络',
        _ => '资源服务请求失败，请稍后重试',
      });
    }
  }

  Options _options({
    String? token,
    bool stream = false,
    bool upload = false,
  }) =>
      Options(
        headers: {
          if (token != null) HttpHeaders.authorizationHeader: 'Device $token'
        },
        followRedirects: false,
        validateStatus: (_) => true,
        responseType: stream ? ResponseType.stream : ResponseType.json,
        connectTimeout: _timeout,
        receiveTimeout: upload ? const Duration(minutes: 2) : _timeout,
        sendTimeout: upload ? const Duration(minutes: 2) : _timeout,
      );

  void _check(Response response, String action) {
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 300) return;
    final data = response.data;
    final error = data is Map ? data['error'] : null;
    final message = error is Map ? resourceString(error['message']) : '';
    throw ResourceException(switch (status) {
      401 => '资源服务未接受设备身份，请稍后重试',
      403 => message.isEmpty ? '当前设备无法使用此资源' : message,
      _ => message.isEmpty ? '$action（HTTP $status）' : message,
    });
  }

  Future<Map<String, dynamic>> _get(String path) => _authorized(
        (token) => _dio.get('$origin$path', options: _options(token: token)),
        (response) {
          _check(response, '读取资源数据失败');
          final data = response.data;
          if (data is Map<String, dynamic>) return data;
          throw const ResourceException('资源服务返回的数据格式有误');
        },
      );

  Future<Map<String, dynamic>> catalog() => _get(_resources);
  Future<Map<String, dynamic>> quota() => _get('$_resources/quota');
  Future<Map<String, dynamic>> uploads() => _get('$_uploads/mine');
  Future<Map<String, dynamic>> previewText(int fileId) =>
      _get('$_resources/files/$fileId/text');

  Future<void> report(
    ResourceFile file,
    String reason,
    String detail,
  ) =>
      _authorized(
        (token) => _dio.post(
          '$origin$_resources/reports',
          options: _options(token: token),
          data: {
            'uploadId': file.uploadId,
            'fileId': file.id,
            'reason': reason,
            'detail': detail,
          },
        ),
        (response) => _check(response, '提交反馈失败'),
      );

  Future<void> upload({
    required String course,
    required String book,
    required bool exam,
    required List<PlatformFile> files,
    required List<PlatformFile> answers,
    required String contributor,
    required String note,
    required CancelToken cancel,
    required ProgressCallback onProgress,
  }) async {
    final data = FormData.fromMap({
      'course_name': course.trim(),
      'book_name': book.trim(),
      'area': exam ? 'exam' : 'textbook',
      'contributor': contributor.trim(),
      'note': note.trim(),
    });
    for (final (key, list) in [('files', files), ('answer_files', answers)]) {
      for (final file in list) {
        final path = file.path;
        if (path == null || !await File(path).exists()) {
          throw const ResourceException('文件已无法读取，请重新选择');
        }
        data.files.add(MapEntry(
            key, await MultipartFile.fromFile(path, filename: file.name)));
      }
    }
    final size = data.files.fold(0, (sum, file) => sum + file.value.length);
    if (files.isEmpty || size <= 0 || size > maxUploadBytes) {
      throw const ResourceException('请选择文件，单次提交总大小须在 80 MB 以内');
    }
    await _authorized(
      (token) => _dio.post(
        '$origin$_uploads',
        data: data.clone(),
        options: _options(token: token, upload: true),
        cancelToken: cancel,
        onSendProgress: onProgress,
      ),
      (response) {
        _check(response, '上传失败');
        final data = response.data;
        if (data is! Map || data['ok'] != true) {
          throw const ResourceException('服务端未确认收到资源，请查看上传记录');
        }
      },
    );
  }

  Future<void> download(
    ResourceFile file,
    File destination, {
    required bool preview,
    required CancelToken cancel,
    required ProgressCallback onProgress,
  }) async {
    const maxBytes = 100 * 1024 * 1024;
    try {
      final url = Uri.parse('$origin$_resources/files/${file.id}');
      var response = await _authorized<ResponseBody, Response<ResponseBody>>(
        (token) => _dio.getUri(
          url.replace(
              queryParameters: {'mode': preview ? 'preview' : 'download'}),
          options: _options(token: token, stream: true),
          cancelToken: cancel,
        ),
        (response) => response,
      );
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.data?.stream.listen(null).cancel();
        final redirect = location == null ? null : Uri.tryParse(location);
        final target = redirect == null ? null : url.resolveUri(redirect);
        if (target == null ||
            target.scheme != 'https' ||
            target.userInfo.isNotEmpty ||
            target.port != 443 ||
            !{'static.wxxydouge.icu', url.host}.contains(target.host)) {
          throw const ResourceException('资源下载地址无效');
        }
        response = await _dio.getUri(
          target,
          options: _options(stream: true),
          cancelToken: cancel,
        );
      }
      final body = response.data;
      if (body == null) throw const ResourceException('未收到资源文件');
      final length = int.tryParse(
          response.headers.value(HttpHeaders.contentLengthHeader) ?? '');
      if (response.statusCode != 200 ||
          (response.headers.value(HttpHeaders.contentTypeHeader) ?? '')
              .toLowerCase()
              .startsWith('text/html') ||
          (length != null && length > maxBytes)) {
        await body.stream.listen(null).cancel();
        throw ResourceException(switch (response.statusCode) {
          429 => '今日下载额度已用完',
          404 || 410 => '资源已下架或文件已移除',
          200 => '文件内容无效或超过下载大小上限',
          final status => '下载失败（HTTP $status）',
        });
      }

      final output = await destination.open(mode: FileMode.write);
      var received = 0;
      try {
        await for (final bytes in body.stream.timeout(_timeout)) {
          received += bytes.length;
          if (received > maxBytes) {
            throw const ResourceException('文件超过下载大小上限');
          }
          await output.writeFrom(bytes);
          onProgress(received, length ?? -1);
        }
      } finally {
        await output.close();
      }
      if (cancel.isCancelled) throw const ResourceException('已取消');
      if (received == 0 || (length != null && received != length)) {
        throw const ResourceException('下载不完整，请重试');
      }
      if (file.extension == 'pdf') {
        final pdf = await destination.open();
        try {
          final header = String.fromCharCodes(await pdf.read(1024));
          if (!header.contains('%PDF-')) {
            throw const ResourceException('收到的文件不是有效的 PDF');
          }
        } finally {
          await pdf.close();
        }
      }
    } on ResourceException {
      rethrow;
    } catch (_) {
      throw ResourceException(cancel.isCancelled ? '已取消' : '下载中断，请检查网络和存储空间');
    }
  }
}
