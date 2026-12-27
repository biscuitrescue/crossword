{{flutter_js}}
{{flutter_build_config}}

// No serviceWorkerSettings: Flutter's own service worker is deprecated and
// would replace sw.js (registered in index.html), which makes the app work
// offline once installed.
_flutter.loader.load();
