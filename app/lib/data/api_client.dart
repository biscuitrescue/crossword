import 'package:dio/dio.dart';

import '../core/config.dart';
import '../core/models.dart';
import 'session.dart';

/// Typed wrapper around the REST API. Attaches the bearer token and
/// transparently refreshes it once on a 401.
class ApiClient {
  ApiClient(this._sessions, {this.onSessionExpired, String? baseUrl})
      : _dio = Dio(BaseOptions(
          baseUrl: '${baseUrl ?? AppConfig.apiBaseUrl}/v1',
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 20),
          contentType: Headers.jsonContentType,
        )) {
    _dio.interceptors.add(_AuthInterceptor(this));
  }

  final SessionStore _sessions;
  final Dio _dio;
  void Function()? onSessionExpired;
  Future<Session?>? _refreshing;

  Future<T> _call<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on DioException catch (e) {
      throw _toApiError(e);
    }
  }

  static ApiError _toApiError(DioException e) {
    final res = e.response;
    if (res == null) {
      return ApiError('Can\'t reach the server. You can keep solving offline.');
    }
    final data = res.data;
    if (data is Map && data['error'] is Map) {
      final err = data['error'] as Map;
      return ApiError(
        (err['message'] ?? 'Request failed') as String,
        code: err['code'] as String?,
        status: res.statusCode,
        details: err['details'],
      );
    }
    if (res.statusCode == 429) {
      return ApiError('Too many attempts. Wait a minute and try again.', code: 'rate_limited', status: 429);
    }
    return ApiError('Request failed (${res.statusCode})', status: res.statusCode);
  }

  /// Single-flight refresh shared by concurrent 401s.
  Future<Session?> _refresh() {
    return _refreshing ??= () async {
      final session = _sessions.current;
      if (session == null) return null;
      try {
        final res = await Dio(BaseOptions(baseUrl: _dio.options.baseUrl, contentType: Headers.jsonContentType))
            .post<Map<String, dynamic>>('/auth/refresh', data: {'refreshToken': session.refreshToken});
        final next = Session.fromTokenResponse(res.data!);
        await _sessions.save(next);
        return next;
      } on DioException catch (e) {
        if (e.response?.statusCode == 401) {
          await _sessions.clear();
          onSessionExpired?.call();
        }
        return null;
      } finally {
        _refreshing = null;
      }
    }();
  }

  // ---- auth ----

  Future<Session> login(String email, String password) => _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/auth/login', data: {'email': email, 'password': password});
        return Session.fromTokenResponse(res.data!);
      });

  Future<Session> register(String email, String password, String? displayName) => _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/auth/register',
            data: {'email': email, 'password': password, 'displayName': displayName});
        return Session.fromTokenResponse(res.data!);
      });

  Future<void> logout(String refreshToken) =>
      _call(() => _dio.post<void>('/auth/logout', data: {'refreshToken': refreshToken}));

  Future<User> me() => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/auth/me');
        return User.fromJson(res.data!);
      });

  /// Deletes the account and everything the server stores for it.
  Future<void> deleteAccount(String password) =>
      _call(() => _dio.delete<void>('/auth/me', data: {'password': password}));

  /// Changes the password, which logs out every other device. Returns the
  /// new session for this one.
  Future<Session> changePassword(String currentPassword, String newPassword) => _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/auth/password/change',
            data: {'currentPassword': currentPassword, 'newPassword': newPassword});
        return Session.fromTokenResponse(res.data!);
      });

  /// Emails a reset link if the address has an account.
  Future<void> forgotPassword(String email) =>
      _call(() => _dio.post<void>('/auth/password/forgot', data: {'email': email}));

  Future<void> resendVerification() => _call(() => _dio.post<void>('/auth/email/resend'));

  // ---- puzzles ----

  Future<List<Category>> categories() => _call(() async {
        final res = await _dio.get<List<dynamic>>('/categories');
        return [for (final c in res.data!) Category.fromJson(c as Map<String, dynamic>)];
      });

  Future<List<PuzzleSummary>> puzzles({String? category, Difficulty? difficulty}) => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/puzzles', queryParameters: {
          'limit': 200,
          'category': ?category,
          'difficulty': ?difficulty?.name,
        });
        return [for (final p in res.data!['items'] as List) PuzzleSummary.fromJson(p as Map<String, dynamic>)];
      });

  Future<Map<String, dynamic>> todayJson() => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/puzzles/today');
        return res.data!;
      });

  Future<Map<String, dynamic>> puzzleJson(String id) => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/puzzles/$id');
        return res.data!;
      });

  Future<Map<int, String>> reveal(String puzzleId, List<int> cells) => _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/puzzles/$puzzleId/reveal', data: {'cells': cells});
        return {
          for (final c in res.data!['cells'] as List) (c as Map)['index'] as int: c['letter'] as String,
        };
      });

  // ---- progress ----

  Future<List<ServerProgress>> progress() => _call(() async {
        final res = await _dio.get<List<dynamic>>('/progress');
        return [for (final p in res.data!) ServerProgress.fromJson(p as Map<String, dynamic>)];
      });

  Future<({ServerProgress progress, Streak streak, bool applied})> putProgress(
    String puzzleId, {
    required Map<String, dynamic> state,
    required int timeSeconds,
    required int hintsUsed,
    required bool completed,
    required String updatedAt,
  }) =>
      _call(() async {
        final res = await _dio.put<Map<String, dynamic>>('/progress/$puzzleId', data: {
          'state': state,
          'timeSeconds': timeSeconds,
          'hintsUsed': hintsUsed,
          'completed': completed,
          'updatedAt': updatedAt,
        });
        final data = res.data!;
        return (
          progress: ServerProgress.fromJson(data['progress'] as Map<String, dynamic>),
          streak: Streak.fromJson(data['streak'] as Map<String, dynamic>),
          applied: data['applied'] as bool,
        );
      });

  Future<Map<String, dynamic>> stats() => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/stats');
        return res.data!;
      });

  // ---- admin ----

  Future<List<AdminPuzzle>> adminPuzzles({String? status, String? category, String? from, String? to, String? q}) =>
      _call(() async {
        final res = await _dio.get<List<dynamic>>('/admin/puzzles', queryParameters: {
          'status': ?status,
          'category': ?category,
          'from': ?from,
          'to': ?to,
          if (q != null && q.isNotEmpty) 'q': q,
        });
        return [for (final p in res.data!) AdminPuzzle.fromJson(p as Map<String, dynamic>)];
      });

  Future<AdminPuzzle> adminPuzzle(String id) => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/admin/puzzles/$id');
        return AdminPuzzle.fromJson(res.data!);
      });

  Future<AdminPuzzle> savePuzzle(AdminPuzzle p) => _call(() async {
        final res = p.id == null
            ? await _dio.post<Map<String, dynamic>>('/admin/puzzles', data: p.toInput())
            : await _dio.put<Map<String, dynamic>>('/admin/puzzles/${p.id}', data: p.toInput());
        return AdminPuzzle.fromJson(res.data!);
      });

  Future<void> deletePuzzle(String id) => _call(() => _dio.delete<void>('/admin/puzzles/$id'));

  Future<AdminPuzzle> duplicatePuzzle(String id) => _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/admin/puzzles/$id/duplicate');
        return AdminPuzzle.fromJson(res.data!);
      });

  Future<Map<String, dynamic>> importPuzzles(Object body) => _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/admin/puzzles/import', data: body);
        return res.data!;
      });

  /// Fetches a public Crossword Labs puzzle on the server and saves it as a draft.
  Future<AdminPuzzle> importCrosswordLabs(String url, {required String category, required Difficulty difficulty}) =>
      _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/admin/puzzles/import/crosswordlabs',
            data: {'url': url, 'category': category, 'difficulty': difficulty.name});
        return AdminPuzzle.fromJson(res.data!);
      });

  Future<List<dynamic>> exportPuzzles({String? status, String? category}) => _call(() async {
        final res = await _dio.get<List<dynamic>>('/admin/puzzles/export',
            queryParameters: {'status': ?status, 'category': ?category});
        return res.data!;
      });

  Future<Map<String, dynamic>> validatePuzzle(List<String> grid, Map<String, dynamic> clues) => _call(() async {
        final res = await _dio.post<Map<String, dynamic>>('/admin/puzzles/validate', data: {'grid': grid, 'clues': clues});
        return res.data!;
      });

  Future<List<String>> words(String pattern, {int limit = 40}) => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/admin/words', queryParameters: {'pattern': pattern, 'limit': limit});
        return (res.data!['words'] as List).cast<String>();
      });

  Future<Map<String, dynamic>> analytics() => _call(() async {
        final res = await _dio.get<Map<String, dynamic>>('/admin/analytics');
        return res.data!;
      });
}

String? _errorCode(DioException e) {
  final data = e.response?.data;
  return data is Map && data['error'] is Map ? (data['error'] as Map)['code'] as String? : null;
}

class _AuthInterceptor extends QueuedInterceptor {
  _AuthInterceptor(this.client);

  final ApiClient client;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final token = client._sessions.current?.accessToken;
    if (token != null) options.headers['Authorization'] = 'Bearer $token';
    handler.next(options);
  }

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final opts = err.requestOptions;
    final hadToken = opts.headers.containsKey('Authorization');
    // A 401 from a password check means a wrong password, not an expired token.
    final passwordCheck = (opts.path == '/auth/me' && opts.method == 'DELETE') || opts.path == '/auth/password/change';
    final wrongPassword = passwordCheck && _errorCode(err) == 'invalid_credentials';
    if (err.response?.statusCode != 401 || !hadToken || wrongPassword || opts.extra['retried'] == true) {
      return handler.next(err);
    }
    final session = await client._refresh();
    if (session == null) {
      // Retry anonymously so guest-accessible endpoints still work.
      opts.headers.remove('Authorization');
    } else {
      opts.headers['Authorization'] = 'Bearer ${session.accessToken}';
    }
    opts.extra['retried'] = true;
    try {
      handler.resolve(await client._dio.fetch(opts));
    } on DioException catch (e) {
      handler.next(e);
    }
  }
}
