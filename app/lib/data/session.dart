import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/models.dart';

class Session {
  Session({required this.accessToken, required this.refreshToken, required this.user});

  factory Session.fromTokenResponse(Map<String, dynamic> j) => Session(
        accessToken: j['accessToken'] as String,
        refreshToken: j['refreshToken'] as String,
        user: User.fromJson(j['user'] as Map<String, dynamic>),
      );

  final String accessToken;
  final String refreshToken;
  final User user;

  Session withUser(User user) => Session(accessToken: accessToken, refreshToken: refreshToken, user: user);
}

/// Keeps the current session in memory, persisted in secure storage
/// (Keychain / Keystore / libsecret / WebCrypto-backed storage on web).
class SessionStore {
  SessionStore([FlutterSecureStorage? storage])
      : _storage = storage ??
            // The legacy macOS keychain needs no keychain-access-groups
            // entitlement, so unsigned/ad-hoc macOS builds can store tokens.
            const FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false));

  static const _key = 'crossword_daily.session';
  final FlutterSecureStorage _storage;
  Session? current;

  Future<Session?> load() async {
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return null;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      current = Session(
        accessToken: j['accessToken'] as String,
        refreshToken: j['refreshToken'] as String,
        user: User.fromJson(j['user'] as Map<String, dynamic>),
      );
    } catch (_) {
      // Unreadable or missing keyring: behave as a guest.
      current = null;
    }
    return current;
  }

  Future<void> save(Session session) async {
    current = session;
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode({
          'accessToken': session.accessToken,
          'refreshToken': session.refreshToken,
          'user': session.user.toJson(),
        }),
      );
    } catch (_) {
      // Session still works for this run even if persisting fails.
    }
  }

  Future<void> clear() async {
    current = null;
    try {
      await _storage.delete(key: _key);
    } catch (_) {}
  }
}
