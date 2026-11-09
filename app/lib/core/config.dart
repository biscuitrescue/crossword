/// Build-time configuration. Override with
/// `--dart-define=API_BASE_URL=https://api.example.com`.
class AppConfig {
  static const apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://localhost:8080',
  );

  /// Completions needed at one difficulty to unlock the next.
  static const unlockThreshold = 3;
}
