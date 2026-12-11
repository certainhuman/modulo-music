import 'package:web/web.dart' as web;

/// Each time the browser says it is online again: see
/// `networkChangesProvider`.
Stream<void> networkChanges() =>
    web.EventStreamProviders.onlineEvent.forTarget(web.window).map((_) {});
