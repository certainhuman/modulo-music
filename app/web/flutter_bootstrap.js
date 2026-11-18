{{flutter_js}}
{{flutter_build_config}}

// No service worker. The Modulo server has the browser check each file for
// a newer one, so an upgraded server is never shown with an old app.
_flutter.loader.load();
