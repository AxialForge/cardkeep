/// Links into CardKeep from outside the app on iPhone: the Home Screen and Lock
/// Screen widgets, the Control Center control (also on the Action button) and the
/// app icon's quick actions. They arrive as `cardkeep:///scan?mode=single`.
///
/// Only a short list of screens can be opened this way, with known options:
/// a link from anywhere else on the phone never reaches an arbitrary route.
String? appLinkLocation(String link) {
  final uri = Uri.tryParse(link.trim());
  if (uri == null || uri.scheme != 'cardkeep') return null;
  // cardkeep:///scan and cardkeep://scan both mean the scanner.
  final path = uri.host.isNotEmpty ? '/${uri.host}${uri.path}' : uri.path;
  switch (path) {
    case '/scan':
      final mode = uri.queryParameters['mode'];
      final known = const {'single', 'batch', 'pile', 'sweep'}.contains(mode) ? mode! : 'single';
      final pick = uri.queryParameters['pick'] == '1' && known == 'single';
      return '/scan?mode=$known${pick ? '&pick=1' : ''}';
    case '/queue':
      return '/queue';
    case '' || '/':
      return '/';
  }
  return null;
}
