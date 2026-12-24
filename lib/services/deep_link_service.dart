import 'dart:async';

import 'package:app_links/app_links.dart';

/// Обработка deeplink-ссылок vartchat://
///   vartchat://username   — личный чат с пользователем
///   vartchat://#group     — группа
///   vartchat://&channel   — канал
class DeepLinkService {
  DeepLinkService._();

  static final DeepLinkService instance = DeepLinkService._();
  static const String scheme = 'vartchat';

  final StreamController<String> _targets = StreamController<String>.broadcast();
  Stream<String> get targets => _targets.stream;

  String? _pendingChatKey;
  StreamSubscription<String>? _sub;
  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final appLinks = AppLinks();
      final initial = await appLinks.getInitialLinkString();
      if (initial != null && initial.isNotEmpty) {
        _dispatch(initial);
      }
      _sub = appLinks.stringLinkStream.listen(
        _dispatch,
        onError: (e) => print('[DEEPLINK] Ошибка потока ссылок: $e'),
      );
    } catch (e) {
      // Платформа/плагин может быть недоступен (например, в тестах).
      print('[DEEPLINK] Инициализация недоступна: $e');
    }
  }

  /// Разбирает ссылку vartchat://... и возвращает ключ чата:
  /// username / #group / &channel. Возвращает null, если ссылка не наша.
  static String? parseChatKey(String raw) {
    final link = raw.trim();
    if (link.isEmpty) return null;
    final sep = link.indexOf('://');
    if (sep <= 0) return null;
    if (link.substring(0, sep).toLowerCase() != scheme) return null;

    var target = link.substring(sep + 3);
    target = target.replaceFirst(RegExp(r'^/+'), '');
    if (target.isEmpty) return null;
    try {
      target = Uri.decodeComponent(target);
    } catch (_) {
      // Оставляем строку как есть.
    }
    if (target.isEmpty) return null;

    if (target.startsWith('#') || target.startsWith('&')) {
      final marker = target[0];
      var name = target.substring(1).trim();
      while (name.endsWith('/')) {
        name = name.substring(0, name.length - 1);
      }
      if (name.isEmpty) return null;
      return '$marker$name';
    }

    // Личный чат: допускаем vartchat://@username и отбрасываем хвост/query.
    var username = target.split('/').first.split('?').first.trim();
    if (username.startsWith('@')) username = username.substring(1);
    if (username.isEmpty) return null;
    return username;
  }

  void _dispatch(String raw) {
    final chatKey = parseChatKey(raw);
    if (chatKey == null) {
      print('[DEEPLINK] Ссылка не распознана: $raw');
      return;
    }
    print('[DEEPLINK] Получена ссылка: $raw -> $chatKey');
    if (_targets.hasListener) {
      _targets.add(chatKey);
    } else {
      _pendingChatKey = chatKey;
    }
  }

  /// Забирает ссылку, пришедшую до открытия списка чатов (холодный старт/логин).
  String? takePending() {
    final value = _pendingChatKey;
    _pendingChatKey = null;
    return value;
  }
}
