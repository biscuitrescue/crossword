/// Build-time configuration. Override with
/// `--dart-define=API_BASE_URL=https://api.example.com`.
class AppConfig {
  static const apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://localhost:8080',
  );

  /// Served by the API server, so they work for every build of the app.
  static const privacyPolicyUrl = '$apiBaseUrl/privacy';
  static const accountDeletionUrl = '$apiBaseUrl/account/delete';

  /// Completions needed at one difficulty to unlock the next.
  static const unlockThreshold = 3;
}
