import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_rustore_update/flutter_rustore_update.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import '../services/websocket_service.dart';
import '../services/protocol.dart';
import '../services/crypto_service.dart';
import '../services/database_service.dart';
import '../services/storage_service.dart';
import '../services/fcm_service.dart';
import '../services/deep_link_service.dart';
import '../models/message.dart';
import '../models/group_state.dart';
import 'chat_screen.dart';
import 'login_screen.dart';
import 'settings_screen.dart';
import 'group_profile_screen.dart';
import 'entity_search_screen.dart';

enum ViewMode { chats, contacts, groups, channels }

typedef _OutboxItem = ({
String chatKey,
String text,
int replyToId,
int timestamp,
int clientMsgId,
});

class ChatListScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String username;

  const ChatListScreen({
    super.key,
    required this.wsService,
    required this.username,
  });

  @override
  State<ChatListScreen> createState() => _ChatListScreenState();
}

class _ChatListScreenState extends State<ChatListScreen>
    with WidgetsBindingObserver {
  static const int _historyPageSize = 1000;
  static const double _scrollTopThreshold = 400;
  static const Duration _getMsgBatchDelay = Duration(milliseconds: 150);


  List<({String phone, String username, String displayName, String firstName, String lastName})> _contacts = [];
  final Map<String, ({String firstName, String lastName})> _localContacts = {};
  List<String> _groups = [];
  final Map<String, bool> _groupMembership = {};
  final Map<String, String> _groupCreators = {};
  final Map<String, String> _groupDisplayNames = {};
  List<String> _channels = [];

  final Set<String> _onlineUsers = {};
  final Map<String, int> _lastSeen = {};
  Map<String, ({String creator, bool isSubscribed, String role, Set<String> permissions})> _channelInfo = {};

  String? _selectedChat;
  String? _lastRenderedChat;
  bool _chatOpen = false;

  StreamSubscription? _subscription;
  StreamSubscription? _sharingSub;
  StreamSubscription<String>? _deepLinkSub;
  Timer? _reconnectTimer;
  Timer? _periodicTimer;
  int _reconnectAttempts = 0;
  bool _isConnecting = true;
  String _serverAddress = 'не задан';
  ViewMode _currentView = ViewMode.chats;

  bool _wasInBackground = false;
  bool _reconnectInProgress = false;

  final Map<String, TextEditingController> _draftControllers = {};
  final FocusNode _chatFocusNode = FocusNode();
  final Map<String, ScrollController> _scrollControllers = {};

  final Map<String, List<ChatMsg>> _messages = {};

  /// Сообщения чата, которые получили подтверждение с сервера (id != 0)
  /// или пришли в истории. Используются для чистки устаревшего кэша.
  final Map<String, Set<int>> _serverConfirmedIds = {};

  /// id сообщения, к которому нужно прокрутить после открытия чата
  /// (переход из поиска). Расходуется при построении ChatScreen.
  int? _pendingScrollToMsgId;

  /// Закреплённые сообщения по чатам (ответ /pinned): [{id, sender, text}].
  final Map<String, List<({int id, String sender, String text})>> _pinnedByChat =
      {};

  /// Для какого чата сейчас ожидается ответ /pinned.
  String? _pinnedRequestFor;

  final Map<int, ReplyPreview> _replyCache = {};
  final Set<int> _requestedReplyIds = {};
  final Map<int, Set<int>> _pendingGetMsg = {};
  Timer? _getMsgTimer;
  final Map<String, int> _replyToMsgId = {};

  final Map<String, bool> _fullyLoaded = {};
  final Set<String> _historyLoading = {};

  final List<_OutboxItem> _outbox = [];

  static const List<int> _reconnectDelays = [1, 5, 10, 30, 60];
  final Map<String, Set<String>> _typingUsers = {};
  final Map<String, Timer> _typingTimers = {};

  int _getDelayForAttempt(int attempt) {
    if (attempt < _reconnectDelays.length) return _reconnectDelays[attempt];
    return 60;
  }

  TextEditingController _getController(String chatKey) {
    return _draftControllers.putIfAbsent(
      chatKey,
          () => TextEditingController(),
    );
  }

  ScrollController _getScrollController(String chatKey) {
    return _scrollControllers.putIfAbsent(chatKey, () {
      final sc = ScrollController();
      sc.addListener(() => _onScroll(chatKey, sc));
      return sc;
    });
  }

  void _disposeScrollController(String chatKey) {
    final sc = _scrollControllers.remove(chatKey);
    sc?.dispose();
    _fullyLoaded.remove(chatKey);
    _historyLoading.remove(chatKey);
    _replyToMsgId.remove(chatKey);
  }

  String _resolveDisplayName(String username) {
    if (username == 'system') return 'VartChat System';
    for (final c in _contacts) {
      if (c.username == username) return c.displayName;
    }
    return username;
  }

  int _kindForChat(String chatKey) {
    if (chatKey.startsWith('#')) return Protocol.MSG_KIND_GROUP;
    if (chatKey.startsWith('&')) return Protocol.MSG_KIND_CHANNEL;
    return Protocol.MSG_KIND_PERSONAL;
  }

  String _chatKeyFor(String sender, String recipient, bool isMe) {
    if (recipient.startsWith('#')) return _canonicalGroupKey(recipient);
    if (recipient.startsWith('&')) return recipient;
    return isMe ? recipient : sender;
  }

  /// Ключ группы всегда `#<ссылка>`. Старые сообщения могли сохраниться
  /// с названием вместо ссылки — иначе одна группа двоится в списке.
  String _canonicalGroupKey(String key) {
    if (!key.startsWith('#')) return key;
    final raw = key.substring(1);
    if (_groupDisplayNames.containsKey(raw)) return '#$raw';
    // Старые ключи хранили название группы («Test»), а ссылка
    // латиницей может отличаться регистром от названия.
    final lower = raw.toLowerCase();
    for (final slug in _groupDisplayNames.keys) {
      if (slug.toLowerCase() == lower) return '#$slug';
    }
    for (final entry in _groupDisplayNames.entries) {
      if (entry.value.toLowerCase() == lower) {
        return '#${entry.key}';
      }
    }
    return key;
  }

  /// Переносит уже накопленные сообщения под канонические ключи групп.
  void _normalizeGroupKeys() {
    if (_groupDisplayNames.isEmpty) return;
    final toMove = <String, List<ChatMsg>>{};
    _messages.forEach((key, list) {
      final canonical = _canonicalGroupKey(key);
      if (canonical != key) {
        toMove.putIfAbsent(canonical, () => []).addAll(list);
      }
    });
    if (toMove.isEmpty) return;
    toMove.forEach((canonical, list) {
      _messages.putIfAbsent(canonical, () => []).addAll(list);
      list.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    });
    _messages.removeWhere((key, _) => _canonicalGroupKey(key) != key);
  }

  /// Данные отдельной группы сильнее общего списка: сразу обновляем
  /// кэш групп, не дожидаясь нового ответа /listgroups.
  void _applyGroupState(GroupState state) {
    final slug = state.group;
    if (slug.isEmpty) return;
    setState(() {
      if (!_groups.contains(slug)) _groups.add(slug);
      if (state.groupName.isNotEmpty) {
        _groupDisplayNames[slug] = state.groupName;
      }
      if (state.creator.isNotEmpty) {
        _groupCreators[slug] = state.creator;
      }
      _normalizeGroupKeys();
    });
  }

  /// Стабильный порядок сообщений в чате: строго по времени, при
  /// равном времени — по id. Смешение id и timestamp в одном
  /// компараторе давало нестабильную сортировку дней.
  static int _byTimeThenId(ChatMsg a, ChatMsg b) {
    final t = a.timestamp.compareTo(b.timestamp);
    if (t != 0) return t;
    return a.id.compareTo(b.id);
  }

  /// Профиль пользователя сильнее общего списка контактов: обновляем
  /// отображаемое имя сразу, не дожидаясь нового синка.
  void _applyUserProfile(String username, String displayName) {
    if (username.isEmpty) return;
    final index = _contacts.indexWhere((c) => c.username == username);
    if (index < 0) return;
    final contact = _contacts[index];
    final name = displayName.trim();
    if (name.isEmpty || name == contact.displayName) return;
    setState(() {
      _contacts[index] = (
        phone: contact.phone,
        username: contact.username,
        displayName: name,
        firstName: contact.firstName,
        lastName: contact.lastName,
      );
    });
  }

  String _recipientFor(ChatMsg m, String chatKey) {
    if (chatKey.startsWith('#') || chatKey.startsWith('&')) return chatKey;
    return m.isMe ? chatKey : widget.username;
  }

  bool _hasMessageById(String chatKey, int id) {
    final msgs = _messages[chatKey];
    if (msgs == null) return false;
    return msgs.any((m) => m.id == id);
  }

  ReplyPreview? _getReplyData(String chatKey) {
    final id = _replyToMsgId[chatKey];
    if (id == null) return null;
    final msgs = _messages[chatKey];
    if (msgs != null) {
      for (final m in msgs) {
        if (m.id == id) {
          return (sender: m.sender, text: m.text, isMe: m.isMe);
        }
      }
    }
    return _replyCache[id];
  }

  ReplyPreview? _resolveReplyFor(String chatKey, int replyToId) {
    final msgs = _messages[chatKey];
    if (msgs != null) {
      for (final m in msgs) {
        if (m.id == replyToId) {
          return (sender: m.sender, text: m.text, isMe: m.isMe);
        }
      }
    }
    return _replyCache[replyToId];
  }

  int _unreadFor(String chatKey) {
    final msgs = _messages[chatKey];
    if (msgs == null || msgs.isEmpty) return 0;
    final kind = _kindForChat(chatKey);
    if (kind == Protocol.MSG_KIND_CHANNEL) return 0;

    int count = 0;
    for (final m in msgs) {
      if (m.isMe) continue;
      if (kind == Protocol.MSG_KIND_PERSONAL && !m.readMe) count++;
      if (kind == Protocol.MSG_KIND_GROUP && !m.readAny) count++;
    }
    return count;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _loadServerAddress();
    _loadMessagesFromHive();
    _subscribeToMessages();
    _refreshChats();

    _initSharingListener();
    _initDeepLinkListener();

    _checkPendingReply();

    _checkForRuStoreUpdates();

    _periodicTimer = Timer.periodic(const Duration(seconds: 3), (timer) {
      if (!widget.wsService.isConnected) {
        _scheduleReconnect();
      }
    });

    Future.delayed(const Duration(seconds: 5), () {
      if (mounted && _isConnecting) {
        setState(() => _isConnecting = false);
      }
    });
  }

  Future<void> _checkForRuStoreUpdates() async {
    if (!Platform.isAndroid) return;
    try {
      final info = await RustoreUpdateClient.info();
      if (info.updateAvailabilityValue == UpdateAvailability.available) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Доступно обновление VartChat'),
            action: SnackBarAction(
              label: 'Обновить',
              onPressed: () async {
                try {
                  await RustoreUpdateClient.download();
                } catch (e) {
                  print('>>> [RuStore] download error: $e');
                }
              },
            ),
          ),
        );
      }
    } catch (e) {
      print('>>> [RuStore] info error: $e');
    }
  }

  Future<void> _checkPendingReply() async {
    final pending = await StorageService.getPendingReply();
    if (pending != null && pending['chatKey'] != null && pending['text'] != null) {
      print(">>> [UI] Найден отложенный ответ, отправляем: ${pending['text']}");
      _sendMessage(pending['chatKey']!, pending['text']!);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _periodicTimer?.cancel();
    _reconnectTimer?.cancel();
    _getMsgTimer?.cancel();
    _pendingGetMsg.clear();
    _replyCache.clear();
    _requestedReplyIds.clear();
    _outbox.clear();
    _sharingSub?.cancel();
    _deepLinkSub?.cancel();
    for (final c in _draftControllers.values) {
      c.dispose();
    }
    for (final sc in _scrollControllers.values) {
      sc.dispose();
    }
    _chatFocusNode.dispose();
    _subscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _wasInBackground = true;
      _reconnectTimer?.cancel();
      widget.wsService.disconnect();
      return;
    }
    if (state != AppLifecycleState.resumed) return;

    final wasBg = _wasInBackground;
    _wasInBackground = false;

    if (wasBg) {
      _reconnectAttempts = 0;
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _isConnecting = false;
      _reconnectInProgress = false;
      _performReconnect();
    }

    _checkPendingReply();
  }

  Future<void> _loadServerAddress() async {
    final addr = await StorageService.getServer();
    if (addr != null) setState(() => _serverAddress = addr);
  }

  void _loadMessagesFromHive() {
    final allMessages = DatabaseService.getAllMessages();
    allMessages.sort((a, b) {
      final t = a.timestamp.compareTo(b.timestamp);
      if (t != 0) return t;
      return a.id.compareTo(b.id);
    });
    for (var msg in allMessages) {
      final chatKey = _chatKeyFor(msg.sender, msg.recipient, msg.isMe);
      _messages.putIfAbsent(chatKey, () => []);
      _messages[chatKey]!.add((
      id: msg.id,
      clientMsgId: 0,
      sender: msg.sender,
      text: msg.text,
      isMe: msg.isMe,
      timestamp: msg.timestamp.millisecondsSinceEpoch,
      replyToId: msg.replyToId,
      readMe: msg.readMe,
      readAny: msg.readAny,
      views: msg.views,
      edited: msg.edited,
      reactionsJson: msg.reactionsJson,
      ));
    }
  }

  void _mergeMessage(
      int id,
      int clientMsgId,
      String sender,
      String recipient,
      String text,
      bool isMe,
      int timestamp,
      int replyToId,
      bool readMe,
      bool readAny,
      int? views,
      bool edited,
      ) {
    final chatKey = _chatKeyFor(sender, recipient, isMe);
    final list = _messages.putIfAbsent(chatKey, () => []);

    if (id != 0) _serverConfirmedIds.putIfAbsent(chatKey, () => {}).add(id);

    int idx = -1;

    if (clientMsgId != 0) {
      idx = list.indexWhere((m) => m.clientMsgId == clientMsgId);
    }

    if (idx < 0 && id != 0) {
      idx = list.indexWhere((m) => m.id == id);
    }

    ChatMsg merged;
    if (idx >= 0) {
      final old = list[idx];
      final newText = edited ? text : old.text;
      final newEdited = old.edited || edited;
      merged = (
      id: id != 0 ? id : old.id,
      clientMsgId: old.clientMsgId,
      sender: old.sender,
      text: newText,
      isMe: old.isMe,
      timestamp: old.timestamp,
      replyToId: old.replyToId != 0 ? old.replyToId : replyToId,
      readMe: old.readMe || readMe,
      readAny: old.readAny || readAny,
      views: views ?? old.views,
      edited: newEdited,
      reactionsJson: old.reactionsJson,
      );
      list[idx] = merged;
    } else {
      merged = (
      id: id,
      clientMsgId: clientMsgId,
      sender: sender,
      text: text,
      isMe: isMe,
      timestamp: timestamp,
      replyToId: replyToId,
      readMe: readMe,
      readAny: readAny,
      views: views,
      edited: edited,
      reactionsJson: '{}',
      );
      list.add(merged);
      list.sort(_byTimeThenId);
    }

    if (merged.id == 0) return;

    final message = ChatMessage(
      id: merged.id,
      sender: merged.sender,
      recipient: _recipientFor(merged, chatKey),
      text: merged.text,
      isMe: merged.isMe,
      timestamp: DateTime.fromMillisecondsSinceEpoch(merged.timestamp),
      replyToId: merged.replyToId,
      readMe: merged.readMe,
      readAny: merged.readAny,
      views: merged.views,
      edited: merged.edited,
      reactionsJson: merged.reactionsJson,
    );
    DatabaseService.saveMessage(message);
  }

  /// Удаляет локальные сообщения чата, которые не подтверждены сервером
  /// (пришлась полная история, а этих сообщений в ней нет → устаревший кэш).
  void _purgeUnconfirmed(String chatKey) {
    final confirmed = _serverConfirmedIds[chatKey] ?? const <int>{};
    final list = _messages[chatKey];
    if (list == null || list.isEmpty) return;

    final retained = <ChatMsg>[];
    final toDeleteIds = <int>[];
    for (final m in list) {
      // Сообщения без id (ещё не отправлены/не подтверждены) — не трогаем.
      if (m.id == 0) {
        retained.add(m);
        continue;
      }
      // Сообщение есть на сервере (пришло в истории/подтверждено) — оставляем.
      if (confirmed.contains(m.id)) {
        retained.add(m);
        continue;
      }
      // Сообщение есть у нас, но не пришло с сервера → удаляем из кэша.
      toDeleteIds.add(m.id);
    }

    if (toDeleteIds.isEmpty) return;
    // Удаляем из БД.
    for (final id in toDeleteIds) {
      DatabaseService.deleteMessage(id);
    }
    setState(() {
      _messages[chatKey] = retained;
    });
    print('>>> [SYNC] purge unconfirmed for $chatKey: ${toDeleteIds.length}');
  }

  void _sendReadForChat(String chatKey) {
    final msgs = _messages[chatKey];
    if (msgs == null || msgs.isEmpty) return;
    final kind = _kindForChat(chatKey);
    final ids = <int>[];
    for (final m in msgs) {
      if (m.isMe || m.id == 0) continue;
      if (kind == Protocol.MSG_KIND_PERSONAL && m.readMe) continue;
      if (kind == Protocol.MSG_KIND_GROUP && m.readAny) continue;
      ids.add(m.id);
    }
    if (ids.isEmpty) return;
    final items = ids.map((id) => (kind: kind, msgId: id)).toList();
    try {
      widget.wsService.sendRead(items);
    } catch (e) {
      return;
    }
    _markLocalRead(chatKey, ids);
  }

  void _markRead(String chatKey, List<int> msgIds) {
    if (msgIds.isEmpty) return;
    final kind = _kindForChat(chatKey);
    final items = msgIds.map((id) => (kind: kind, msgId: id)).toList();
    try {
      widget.wsService.sendRead(items);
    } catch (e) {
      return;
    }
    _markLocalRead(chatKey, msgIds);
  }

  void _markLocalRead(String chatKey, List<int> ids) {
    if (!mounted) return;
    final list = _messages[chatKey];
    if (list == null) return;

    final kind = _kindForChat(chatKey);

    setState(() {
      for (final id in ids) {
        final idx = list.indexWhere((m) => m.id == id);
        if (idx < 0) continue;
        final m = list[idx];
        if (m.readMe && (kind != Protocol.MSG_KIND_GROUP || m.readAny)) continue;

        final updated = (
        id: m.id,
        clientMsgId: m.clientMsgId,
        sender: m.sender,
        text: m.text,
        isMe: m.isMe,
        timestamp: m.timestamp,
        replyToId: m.replyToId,
        readMe: true,
        readAny: (kind == Protocol.MSG_KIND_GROUP) ? true : m.readAny,
        views: m.views,
        edited: m.edited,
        reactionsJson: m.reactionsJson,
        );
        list[idx] = updated;
        DatabaseService.saveMessage(
          ChatMessage(
            id: m.id,
            sender: m.sender,
            recipient: _recipientFor(m, chatKey),
            text: m.text,
            isMe: m.isMe,
            timestamp: DateTime.fromMillisecondsSinceEpoch(m.timestamp),
            replyToId: m.replyToId,
            readMe: true,
            readAny: (kind == Protocol.MSG_KIND_GROUP) ? true : m.readAny,
            views: m.views,
            edited: m.edited,
            reactionsJson: m.reactionsJson,
          ),
        );
      }
    });
  }

  void _handleReadIncoming(Uint8List payload) {
    final items = Protocol.parseReadPacket(payload);
    if (items.isEmpty || !mounted) return;

    setState(() {
      for (final it in items) {
        for (final entry in _messages.entries) {
          final list = entry.value;
          for (var i = 0; i < list.length; i++) {
            final m = list[i];
            if (m.id != it.msgId || m.readAny) continue;
            list[i] = (
            id: m.id,
            clientMsgId: m.clientMsgId,
            sender: m.sender,
            text: m.text,
            isMe: m.isMe,
            timestamp: m.timestamp,
            replyToId: m.replyToId,
            readMe: m.readMe,
            readAny: true,
            views: m.views,
            edited: m.edited,
            reactionsJson: m.reactionsJson,
            );
            DatabaseService.saveMessage(
              ChatMessage(
                id: m.id,
                sender: m.sender,
                recipient: _recipientFor(m, entry.key),
                text: m.text,
                isMe: m.isMe,
                timestamp: DateTime.fromMillisecondsSinceEpoch(m.timestamp),
                replyToId: m.replyToId,
                readMe: m.readMe,
                readAny: true,
                views: m.views,
                edited: m.edited,
                reactionsJson: m.reactionsJson,
              ),
            );
          }
        }
      }
    });
  }

  void _scheduleGetMsg(int kind, int msgId) {
    if (msgId == 0 || _requestedReplyIds.contains(msgId)) return;
    _requestedReplyIds.add(msgId);
    _pendingGetMsg.putIfAbsent(kind, () => <int>{}).add(msgId);
    _getMsgTimer?.cancel();
    _getMsgTimer = Timer(_getMsgBatchDelay, _flushGetMsg);
  }

  void _flushGetMsg() {
    _getMsgTimer = null;
    if (_pendingGetMsg.isEmpty) return;

    final snapshot = Map<int, Set<int>>.from(_pendingGetMsg);
    _pendingGetMsg.clear();

    for (final entry in snapshot.entries) {
      final parts = <String>['/getmsg', '${entry.key}'];
      for (final id in entry.value) {
        parts.add('$id');
      }
      try {
        widget.wsService.sendCommand(parts.join(' '));
      } catch (e) {
        print('[REPLY] Ошибка /getmsg: $e');
      }
    }
  }

  void _subscribeToMessages() {
    _subscription?.cancel();
    _subscription = widget.wsService.onMessage.listen(
      _handleIncomingMessage,
      onDone: _scheduleReconnect,
      onError: (_) => _scheduleReconnect(),
    );
  }

  Future<List<({String phone, String firstName, String lastName})>> _getPhoneContacts() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return [];
    }

    try {
      final status = await FlutterContacts.permissions.request(PermissionType.read);
      if (status != PermissionStatus.granted && status != PermissionStatus.limited) {
        print('>>> [SYNC] Разрешение на контакты не выдано: $status');
        return [];
      }

      final contacts = await FlutterContacts.getAll(
        properties: {ContactProperty.phone, ContactProperty.name},
      );

      final res = <({String phone, String firstName, String lastName})>[];
      for (final contact in contacts) {
        final fName = contact.name?.first ?? '';
        final lName = contact.name?.last ?? '';
        for (final phone in contact.phones) {
          final clean = phone.number.replaceAll(RegExp(r'[^\d+]'), '');
          if (clean.isNotEmpty) {
            res.add((phone: clean, firstName: fName, lastName: lName));
          }
        }
      }
      print('>>> [SYNC] Найдено номеров в телефонной книге: ${res.length}');
      return res;
    } catch (e) {
      print('>>> [SYNC] Ошибка чтения контактов: $e');
      return [];
    }
  }


  Future<void> _syncContactsIfNeeded() async {
    final localPhones = await _getPhoneContacts();

    _localContacts.clear();
    for (final p in localPhones) {
      _localContacts[p.phone] = (firstName: p.firstName, lastName: p.lastName);
    }

    final lastSync = await StorageService.getLastContactsSync();
    final now = DateTime.now().millisecondsSinceEpoch;
    const day = 24 * 60 * 60 * 1000;

    if (now - lastSync > day) {
      final phonesToSend = localPhones.map((p) => p.phone).toList();
      if (phonesToSend.isNotEmpty) {
        print('>>> [SYNC] Полная синхронизация контактов (${phonesToSend.length} шт.)');
        await widget.wsService.sendSyncContacts(phonesToSend);
        await StorageService.saveLastContactsSync(now);
      } else {
        print('>>> [SYNC] Телефонная книга пуста, запрашиваем существующие контакты');
      }
    } else {
      print('>>> [SYNC] Синхронизация не требуется, запрашиваем существующие контакты');
    }

    widget.wsService.sendCommand('/listusers contacts');
    widget.wsService.sendCommand('/listusers history');
    widget.wsService.sendCommand('/listgroups');
    widget.wsService.sendCommand('/channels');
    widget.wsService.sendCommand('/onlineusers');
  }

  void _refreshChats() {
    try {
      _syncContactsIfNeeded();
    } catch (e) {
      print('[ChatList] Ошибка при отправке команд: $e');
    }
  }

  void _scheduleReconnect() {
    if (!mounted ||
        _wasInBackground ||
        _reconnectTimer != null ||
        _isConnecting ||
        _reconnectInProgress)
      return;

    final delaySeconds = _getDelayForAttempt(_reconnectAttempts);
    setState(() => _isConnecting = true);

    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () {
      _reconnectTimer = null;
      _performReconnect();
    });
  }

  Future<void> _performReconnect() async {
    if (!mounted || _reconnectInProgress) return;
    _reconnectInProgress = true;

    _reconnectAttempts = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _isConnecting = false;

    try {
      await widget.wsService.reconnect();
      _reconnectAttempts = 0;

      setState(() {
        _fullyLoaded.clear();
        _historyLoading.clear();
        _onlineUsers.clear();
        _lastSeen.clear();
        _channelInfo.clear();
        _contacts.clear();
        _pendingGetMsg.clear();
        _requestedReplyIds.clear();
      });
      _getMsgTimer?.cancel();

      _subscribeToMessages();

      final token = await StorageService.getToken();
      if (token != null) {
        await widget.wsService.sendToken(token, fcmToken: FcmService.token);
      } else {
        _logout();
        return;
      }

      _refreshChats();

      if (mounted) setState(() => _isConnecting = false);

      _flushOutbox();
      _checkPendingReply();

      if (_selectedChat != null) {
        _fullyLoaded[_selectedChat!] = false;
        _historyLoading.remove(_selectedChat);
        _requestHistoryInitial(_selectedChat!);
      }
    } catch (e) {
      if (e.toString().contains('Токен не найден')) {
        _logout();
        return;
      }
      _reconnectAttempts++;
      if (mounted) setState(() => _isConnecting = false);
      _scheduleReconnect();
    } finally {
      _reconnectInProgress = false;
    }
  }

  void _handleIncomingMessage(Uint8List data) {
    try {
      final parsed = Protocol.parsePacket(data);
      final type = parsed.type;
      final payload = parsed.payload;

      if (type == Protocol.MSG_TYPE_LOGOUT) {
        final reason = Protocol.parseLogoutFromServer(payload);
        _reconnectTimer?.cancel();
        _periodicTimer?.cancel();
        _subscription?.cancel();
        StorageService.clearAll();
        DatabaseService.clearData();
        widget.wsService.disconnect();
        if (mounted)
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => const LoginScreen()),
          );
        return;
      }

      if (type == Protocol.MSG_TYPE_INVALIDATE_CACHE) {
        print('>>> [UI] Получена команда инвалидации кэша (0x0C). Сбрасываем Hive и перезапрашиваем историю.');
        DatabaseService.messagesBox.clear();
        if (mounted) {
          setState(() {
            _messages.clear();
            _contacts.clear();
            _groups.clear();
            _channels.clear();
          });
        }
        _refreshChats();
        return;
      }

      if (type == Protocol.MSG_TYPE_REACTION) {
        final p = Protocol.parseReactionPacket(payload);

        setState(() {
          for (final entry in _messages.entries) {
            final chatKey = entry.key;
            // Обновляем только тот чат, тип которого совпадает с kind из пакета,
            // иначе при коллизии id (личка/группа/канал имеют свои счётчики)
            // реакция может попасть в неправильный чат.
            if (_kindForChat(chatKey) != p.kind) continue;
            final list = entry.value;
            final idx = list.indexWhere((m) => m.id == p.msgId);
            if (idx >= 0) {
              final m = list[idx];
              final Map<String, dynamic> reacts = jsonDecode(m.reactionsJson);
              if (p.count == 0) {
                reacts.remove(p.symbol);
              } else {
                reacts[p.symbol] = p.who.split(',');
              }
              final newJson = jsonEncode(reacts);
              list[idx] = (
              id: m.id, clientMsgId: m.clientMsgId, sender: m.sender, text: m.text,
              isMe: m.isMe, timestamp: m.timestamp, replyToId: m.replyToId,
              readMe: m.readMe, readAny: m.readAny, views: m.views, edited: m.edited, reactionsJson: newJson
              );

              DatabaseService.saveMessage(
                  ChatMessage(
                    id: m.id, sender: m.sender, recipient: _recipientFor(m, chatKey),
                    text: m.text, isMe: m.isMe, timestamp: DateTime.fromMillisecondsSinceEpoch(m.timestamp),
                    replyToId: m.replyToId, readMe: m.readMe, readAny: m.readAny, views: m.views,
                    edited: m.edited, reactionsJson: newJson,
                  )
              );
              break;
            }
          }
        });
        return;
      }

      if (type == Protocol.MSG_TYPE_SYSTEM) {
        final text = Protocol.readString(payload, 0);

        // Ответ серверного /search парсится экраном поиска — здесь не показываем
        // и не обрабатываем как системное сообщение (иначе фразы из найденных
        // сообщений вроде «Неверный пароль» могли бы выкинуть на экран входа).
        if (text.startsWith('[Система] Найдено ') ||
            text.startsWith('[Система] По запросу ') ||
            text.contains(' ничего не найдено')) {
          return;
        }

        // Ответ серверного /pinned (закреплённые сообщения чата).
        if (text.startsWith('[Система] Закреплённые:') ||
            text.startsWith('[Система] Закреплённых сообщений нет')) {
          final chat = _pinnedRequestFor;
          _pinnedRequestFor = null;
          if (chat != null) {
            final parsed = <({int id, String sender, String text})>[];
            if (text.startsWith('[Система] Закреплённые:')) {
              final list = text
                  .substring('[Система] Закреплённые:'.length)
                  .trim();
              for (final item in list.split(';;')) {
                final parts = item.trim().split('|');
                // Формат: Тип|id|chat|sender|content
                if (parts.length >= 5) {
                  final id = int.tryParse(parts[1].trim());
                  if (id != null) {
                    parsed.add((
                      id: id,
                      sender: parts[3].trim(),
                      text: parts.sublist(4).join('|').trim(),
                    ));
                  }
                }
              }
            }
            if (mounted) {
              setState(() {
                _pinnedByChat[chat] = parsed;
              });
            }
          }
          return;
        }

        if (text.startsWith('Успех|')) {
          print('>>> [UI] Получен Успех при реконнекте');
          widget.wsService.markAuthenticated();

          if (mounted) {
            setState(() {
              _isConnecting = false;
            });
          }

          _flushOutbox();
          _checkPendingReply();

          return;
        }

        if (text.contains('Вы заблокированы')) {
          _logout();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(text), backgroundColor: Colors.red),
            );
          }
          return;
        }

        if (text.startsWith('[Система] history_done|')) {
          final rest = text.substring('[Система] history_done|'.length);
          final parts = rest.split('|');
          if (parts.length >= 2) {
            final chatKey = parts[0];
            final count = int.tryParse(parts[1]) ?? 0;
            if (mounted) {
              setState(() {
                _historyLoading.remove(chatKey);
                if (count < _historyPageSize) _fullyLoaded[chatKey] = true;
              });
              // Вся история пришла — чистим устаревший локальный кэш.
              if (count < _historyPageSize) _purgeUnconfirmed(chatKey);
            }
          }
          return;
        }

        if (text.contains('Недействительный токен') ||
            text.contains('Ошибка восстановления') ||
            text.contains('Неверный телефон') ||
            text.contains('Сессия не найдена')) {
          if (!mounted) return;
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Ошибка: $text')));
          _logout();
          return;
        }

        if (text.contains('Неверный пароль')) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Неверный пароль — аккаунт не удалён',
                style: TextStyle(color: Colors.white),
              ),
              backgroundColor: Colors.red,
              behavior: SnackBarBehavior.floating,
            ),
          );
          return;
        }

        if (text.startsWith('[Система] Пользователь ')) {
          final isOnline = text.endsWith(' подключился');
          final isOffline = text.endsWith(' отключился');
          if (isOnline || isOffline) {
            const prefix = '[Система] Пользователь ';
            final suffix = isOnline ? ' подключился' : ' отключился';
            final name = text
                .substring(prefix.length, text.length - suffix.length)
                .trim();
            if (name.isNotEmpty) {
              setState(() {
                if (isOnline) {
                  _onlineUsers.add(name);
                  _lastSeen.remove(name);
                } else {
                  _onlineUsers.remove(name);
                  _lastSeen[name] = DateTime.now().millisecondsSinceEpoch;
                }
              });
            }
            return;
          }
        }

        if (text.startsWith('[Система] Пользователей онлайн')) {
          if (!mounted) return;
          if (text.contains('Нет пользователей онлайн')) {
            setState(() => _onlineUsers.clear());
          } else {
            final colonIdx = text.indexOf(':');
            if (colonIdx != -1) {
              final names = text
                  .substring(colonIdx + 1)
                  .split(',')
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toList();
              setState(
                    () => _onlineUsers
                  ..clear()
                  ..addAll(names),
              );
            }
          }
          return;
        }

        if (text.startsWith('[Система] Пользователи:')) {
          final usersPart = text
              .replaceFirst('[Система] Пользователи:', '')
              .trim();
          if (!mounted) return;
          if (usersPart == 'Нет зарегистрированных пользователей') {
            // Ничего не делаем
          } else {
            final items = usersPart.split(',').map((s) => s.trim()).toList();
            final newLastSeen = <String, int>{};

            setState(() {
              final existingUsernames = _contacts.map((c) => c.username).toSet();

              for (final item in items) {
                final parts = item.split('|');
                if (parts.length >= 2) {
                  final phone = parts[0].trim();
                  final username = parts[1].trim();
                  if (username == 'system') continue;

                  final serverDisplayName = parts.length > 2 && parts[2].trim().isNotEmpty
                      ? parts[2].trim()
                      : username;
                  final lastSeen = parts.length > 3 ? int.tryParse(parts[3].trim()) : null;

                  final localInfo = _localContacts[phone];
                  final localFirst = localInfo?.firstName ?? '';
                  final localLast = localInfo?.lastName ?? '';

                  final finalDisplayName = (localFirst.isNotEmpty || localLast.isNotEmpty)
                      ? '$localFirst $localLast'.trim()
                      : serverDisplayName;

                  if (username.isNotEmpty && !existingUsernames.contains(username)) {
                    _contacts.add((
                    phone: phone,
                    username: username,
                    displayName: finalDisplayName,
                    firstName: localFirst,
                    lastName: localLast,
                    ));
                    existingUsernames.add(username);
                  }

                  if (lastSeen != null && lastSeen > 0) {
                    newLastSeen[username] = lastSeen;
                  }
                }
              }

              _lastSeen.addAll(newLastSeen);
            });
          }
          if (_isConnecting && mounted) setState(() => _isConnecting = false);
          return;
        }

        if (text.startsWith('[Система] Все группы') ||
            text.startsWith('[Система] Ваши группы:')) {
          if (!mounted) return;
          String groupsPart;
          if (text.startsWith('[Система] Все группы')) {
            final colonIdx = text.indexOf(':');
            groupsPart = colonIdx != -1
                ? text.substring(colonIdx + 1).trim()
                : '';
          } else {
            groupsPart = text.replaceFirst('[Система] Ваши группы:', '').trim();
          }
          if (groupsPart.isEmpty ||
              groupsPart == 'Вы не состоите ни в одной группе' ||
              groupsPart == 'Нет ни одной группы') {
            setState(() {
              _groups = [];
              _groupMembership.clear();
            });
          } else {
            final items = groupsPart.split(',').map((s) => s.trim()).toList();
            final keys = <String>[];
            final memberships = <String, bool>{};
            final displayNames = <String, String>{};
            for (final item in items) {
              final parts = item.split('|');
              // Сервер отдаёт: ссылка|название|создатель|участник.
              final key = parts[0].trim().replaceFirst(RegExp(r'^[#&]'), '');
              if (key.isEmpty) continue;
              final display = parts.length > 1 && parts[1].trim().isNotEmpty
                  ? parts[1].trim()
                  : key;
              final creator = parts.length > 2 ? parts[2].trim() : '';
              final isMember =
                  parts.length > 3 ? parts[3].trim() == '1' : true;

              keys.add(key);
              displayNames[key] = display;
              memberships[key] = isMember;
              _groupCreators[key] = creator;
            }
            setState(() {
              _groups = keys;
              _groupDisplayNames
                ..clear()
                ..addAll(displayNames);
              _groupMembership
                ..clear()
                ..addAll(memberships);
              // Названия групп пришли — сводим старые ключи к ссылкам,
              // иначе одна группа двоится в списке чатов.
              _normalizeGroupKeys();
            });
          }
          if (_isConnecting && mounted) setState(() => _isConnecting = false);
          return;
        }

        if (text.startsWith('[Система] Все каналы') ||
            text.startsWith('[Система] Ваши каналы:')) {
          final isNewFormat = text.startsWith('[Система] Все каналы');
          String channelsPart = isNewFormat
              ? (text.indexOf(':') != -1
              ? text.substring(text.indexOf(':') + 1).trim()
              : '')
              : text.replaceFirst('[Система] Ваши каналы:', '').trim();
          if (channelsPart.isEmpty ||
              channelsPart == 'Вы не подписаны ни на один канал' ||
              channelsPart == 'Нет ни одного канала') {
            setState(() {
              _channels = [];
              _channelInfo = {};
            });
          } else {
            final names = <String>[];
            final infoMap = <String, ({String creator, bool isSubscribed, String role, Set<String> permissions})>{};
            for (final item in channelsPart.split(',').map((s) => s.trim())) {
              final parts = item.split('|');
              final name = parts[0].trim();
              if (name.isNotEmpty) {
                final creator = parts.length > 1 ? parts[1].trim() : '';
                final isSub = isNewFormat
                    ? (parts.length > 2 && parts[2].trim() == '1')
                    : true;
                final role = parts.length > 3 ? parts[3].trim() : '';
                final perms = parts.length > 4
                    ? parts[4]
                        .split(',')
                        .map((e) => e.trim())
                        .where((e) => e.isNotEmpty)
                        .toSet()
                    : <String>{};
                names.add(name);
                infoMap[name] = (
                  creator: creator,
                  isSubscribed: isSub,
                  role: role,
                  permissions: perms,
                );
              }
            }
            setState(() {
              _channels = names;
              _channelInfo = infoMap;
            });
          }
          if (_isConnecting && mounted) setState(() => _isConnecting = false);
          return;
        }

        if (text.startsWith('[Система] Профиль|')) {
          // Профиль сильнее общего списка контактов.
          final parts =
              text.substring('[Система] Профиль|'.length).split('|');
          if (parts.length >= 5) {
            _applyUserProfile(parts[0], parts[4]);
          }
          return;
        }

        if (text.startsWith('[Система] Сессии:') ||
            text.startsWith('[Система] Пароль успешно изменен') ||
            text.startsWith('[Система] Настройки приватности обновлены') ||
            text.startsWith('[Система] Профиль успешно обновлен') ||
            text.startsWith('[Система] Устройство успешно отключено') ||
            (text.startsWith('[Система] Пользователь ') && text.endsWith(' добавлен в контакты'))) {
          return;
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(text)),
          );
        }

      } else if (type == Protocol.MSG_TYPE_READ) {
        _handleReadIncoming(payload);
        return;
      } else if (type == Protocol.MSG_TYPE_USER) {
        final p = Protocol.parseUserPacket(payload);
        final key = widget.wsService.sessionKey;
        if (key == null) return;

        CryptoService.decryptAesGcm(p.encrypted, key, p.nonce)
            .then((plaintext) {
          final text = utf8.decode(plaintext, allowMalformed: true);
          final isMe = p.sender == widget.username;
          if (!mounted) return;
          final chatKey = _chatKeyFor(p.sender, p.recipient, isMe);
          if (_typingUsers[chatKey] != null) {
            setState(() {
              _typingUsers[chatKey]?.remove(p.sender);
              if (_typingUsers[chatKey]!.isEmpty)
                _typingUsers.remove(chatKey);
            });
            _typingTimers['${chatKey}_${p.sender}']?.cancel();
          }
          setState(() {
            _mergeMessage(
              p.msgId,
              p.clientMsgId,
              p.sender,
              p.recipient,
              text,
              isMe,
              p.timestamp,
              p.replyToId,
              p.flagMe,
              p.flagAny,
              p.views,
              p.edited,
            );

            if (p.msgId != 0) {
              _replyCache[p.msgId] = (
              sender: p.sender,
              text: text,
              isMe: isMe,
              );
              _requestedReplyIds.remove(p.msgId);
            }

            if (isMe && p.msgId > 0 && !p.edited) {
              final chatKey = _chatKeyFor(p.sender, p.recipient, isMe);
              final idx = _outbox.indexWhere(
                    (it) =>
                it.chatKey == chatKey &&
                    it.clientMsgId == p.clientMsgId,
              );
              if (idx >= 0) {
                _outbox.removeAt(idx);
              }
            }
          });

          if (p.replyToId != 0) {
            final chatKey = _chatKeyFor(p.sender, p.recipient, isMe);
            if (!_hasMessageById(chatKey, p.replyToId) &&
                !_replyCache.containsKey(p.replyToId)) {
              _scheduleGetMsg(_kindForChat(chatKey), p.replyToId);
            }
          }
        })
            .catchError((e) => print('Ошибка расшифровки: $e'));
      } else if (type == Protocol.MSG_TYPE_DELETE) {
        if (payload.length < 9) return;
        final msgId = ByteData.sublistView(
          payload,
          0,
          8,
        ).getInt64(0, Endian.big);

        if (msgId == 0 && payload.length >= 14) {
          final kind = payload[8];
          final dtype = payload[9];
          final nameLen = ByteData.sublistView(
            payload,
            10,
            14,
          ).getUint32(0, Endian.big);
          if (payload.length >= 14 + nameLen) {
            final name = utf8.decode(
              payload.sublist(14, 14 + nameLen),
              allowMalformed: true,
            );
            String chatKey = name;
            if (kind == Protocol.MSG_KIND_GROUP) chatKey = '#$name';
            if (kind == Protocol.MSG_KIND_CHANNEL) chatKey = '&$name';
            _deleteChatLocally(chatKey);
          }
          return;
        }

        setState(() {
          for (final entry in _messages.entries) {
            entry.value.removeWhere((m) => m.id == msgId);
          }
          for (final entry in _messages.entries) {
            final list = entry.value;
            for (var i = 0; i < list.length; i++) {
              final m = list[i];
              if (m.replyToId == msgId) {
                list[i] = (
                id: m.id,
                clientMsgId: m.clientMsgId,
                sender: m.sender,
                text: m.text,
                isMe: m.isMe,
                timestamp: m.timestamp,
                replyToId: 0,
                readMe: m.readMe,
                readAny: m.readAny,
                views: m.views,
                edited: m.edited,
                reactionsJson: m.reactionsJson,
                );
              }
            }
          }
          _replyCache.remove(msgId);
          _replyToMsgId.removeWhere((_, id) => id == msgId);
        });
        DatabaseService.deleteMessage(msgId);
      } else if (type == Protocol.MSG_TYPE_TYPING) {
        final typing = Protocol.parseTypingPacket(payload);

        if (typing.sender.isEmpty) return;

        final chatKey = typing.recipient.startsWith('#')
            ? typing.recipient
            : typing.sender;
        setState(() {
          _typingUsers.putIfAbsent(chatKey, () => {}).add(typing.sender);
        });
        _typingTimers['${chatKey}_${typing.sender}']?.cancel();
        _typingTimers['${chatKey}_${typing.sender}'] = Timer(
          const Duration(seconds: 5),
              () {
            if (mounted) {
              setState(() {
                _typingUsers[chatKey]?.remove(typing.sender);
                if (_typingUsers[chatKey]!.isEmpty) {
                  _typingUsers.remove(chatKey);
                }
              });
            }
          },
        );
        return;
      } else if (type == Protocol.MSG_TYPE_GROUP_STATE) {
        final state = GroupState.parse(payload);
        if (!mounted) return;
        setState(() {
          final key = state.group;
          // Данные отдельной группы сильнее общего списка: обновляем
          // название и членство, а при смене ссылки переносим ключ.
          final stale = _groupDisplayNames.entries
              .where((e) =>
                  e.key.toLowerCase() != key.toLowerCase() &&
                  e.value.toLowerCase() == state.groupName.toLowerCase())
              .map((e) => e.key)
              .toList();
          for (final old in stale) {
            final moved = _messages.remove(old);
            if (moved != null) {
              _messages.putIfAbsent(key, () => []).addAll(moved);
            }
            _groups.remove(old);
            _groupDisplayNames.remove(old);
            _groupMembership.remove(old);
          }
          if (!_groups.contains(key)) _groups.add(key);
          _groupDisplayNames[key] = state.groupName;
          _groupMembership[key] = state.myRole.isNotEmpty;
          _normalizeGroupKeys();
        });
        return;
      }
    } catch (e) {
      print('Ошибка обработки пакета: $e');
    }
  }

  void _requestHistoryInitial(String chatKey) {
    if (_fullyLoaded[chatKey] == true || _historyLoading.contains(chatKey))
      return;
    _historyLoading.add(chatKey);
    try {
      widget.wsService.sendCommand('/history $chatKey');
    } catch (e) {
      _historyLoading.remove(chatKey);
    }
  }

  void _requestHistoryOlder(String chatKey) {
    if (_fullyLoaded[chatKey] == true || _historyLoading.contains(chatKey))
      return;
    final msgs = _messages[chatKey];
    if (msgs == null || msgs.isEmpty) return;
    final oldestId = msgs.first.id;
    if (oldestId == 0) return;
    _historyLoading.add(chatKey);
    try {
      widget.wsService.sendCommand('/history $chatKey $oldestId');
    } catch (e) {
      _historyLoading.remove(chatKey);
    }
  }

  void _onScroll(String chatKey, ScrollController sc) {
    if (!sc.hasClients ||
        _fullyLoaded[chatKey] == true ||
        _historyLoading.contains(chatKey))
      return;
    final pos = sc.position;
    if (pos.maxScrollExtent <= 0) return;
    if (pos.pixels >= pos.maxScrollExtent - _scrollTopThreshold)
      _requestHistoryOlder(chatKey);
  }

  void _deleteMessage(String chatKey, int msgId) {
    if (msgId == 0) return;

    // Удаляем локально сразу: сервер подтвердит рассылкой, но на этом
    // устройстве сообщение не должно оставаться видимым.
    setState(() {
      for (final entry in _messages.entries) {
        entry.value.removeWhere((m) => m.id == msgId);
      }
      for (final entry in _messages.entries) {
        final list = entry.value;
        for (var i = 0; i < list.length; i++) {
          final m = list[i];
          if (m.replyToId == msgId) {
            list[i] = (
              id: m.id,
              clientMsgId: m.clientMsgId,
              sender: m.sender,
              text: m.text,
              isMe: m.isMe,
              timestamp: m.timestamp,
              replyToId: 0,
              readMe: m.readMe,
              readAny: m.readAny,
              views: m.views,
              edited: m.edited,
              reactionsJson: m.reactionsJson,
            );
          }
        }
      }
      _replyToMsgId.removeWhere((_, id) => id == msgId);
    });
    _replyCache.remove(msgId);
    DatabaseService.deleteMessage(msgId);

    try {
      widget.wsService.sendDeleteMessage(msgId, _kindForChat(chatKey), type: 0);
    } catch (e) {
      print('[ChatList] Ошибка отправки delete: $e');
    }
  }

  /// Массовое удаление: чистит локально все [msgIds] и отправляет их одним
  /// батч-пакетом MSG_TYPE_DELETE_BATCH на сервер.
  void _deleteMessagesBatch(String chatKey, List<int> msgIds) {
    final ids = msgIds.where((id) => id != 0).toList();
    if (ids.isEmpty) return;

    final idSet = ids.toSet();

    setState(() {
      for (final entry in _messages.entries) {
        entry.value.removeWhere((m) => idSet.contains(m.id));
      }
      for (final entry in _messages.entries) {
        final list = entry.value;
        for (var i = 0; i < list.length; i++) {
          final m = list[i];
          if (idSet.contains(m.replyToId)) {
            list[i] = (
              id: m.id,
              clientMsgId: m.clientMsgId,
              sender: m.sender,
              text: m.text,
              isMe: m.isMe,
              timestamp: m.timestamp,
              replyToId: 0,
              readMe: m.readMe,
              readAny: m.readAny,
              views: m.views,
              edited: m.edited,
              reactionsJson: m.reactionsJson,
            );
          }
        }
      }
      _replyToMsgId.removeWhere((_, id) => idSet.contains(id));
    });

    for (final id in ids) {
      _replyCache.remove(id);
      DatabaseService.deleteMessage(id);
    }

    try {
      widget.wsService.sendDeleteMessages(ids, _kindForChat(chatKey), type: 0);
    } catch (e) {
      print('[ChatList] Ошибка отправки батч-delete: $e');
    }
  }

  void _hideMessageForMe(String chatKey, int msgId) {
    if (msgId == 0) return;

    setState(() {
      for (final entry in _messages.entries) {
        entry.value.removeWhere((m) => m.id == msgId);
      }
      _replyToMsgId.removeWhere((_, id) => id == msgId);
    });
    DatabaseService.deleteMessage(msgId);
    try {
      widget.wsService.sendDeleteMessage(msgId, _kindForChat(chatKey), type: 1);
    } catch (e) {
      print('[ChatList] Ошибка отправки hide: $e');
    }
  }

  void _deleteChatLocally(String chatKey) {
    setState(() {
      _messages.remove(chatKey);

      if (chatKey.startsWith('&')) {
        final name = chatKey.substring(1);
        _channels.remove(name);
        _channelInfo.remove(name);
      }
      else if (chatKey.startsWith('#')) {
        final name = chatKey.substring(1);
        _groups.remove(name);
        _groupMembership.remove(name);
        _groupCreators.remove(name);
      }

      if (_selectedChat == chatKey) _closeChat();
      _disposeScrollController(chatKey);
    });

    final all = DatabaseService.getAllMessages();
    for (final m in all) {
      if (_chatKeyFor(m.sender, m.recipient, m.isMe) == chatKey) {
        DatabaseService.deleteMessage(m.id);
      }
    }
  }

  void _sendMessage(String chatKey, String text) {
    // Локальная команда: очистить кэш (сообщения и чаты) на устройстве.
    final trimmedCmd = text.trim().toLowerCase();
    if (trimmedCmd == '/clearcache') {
      _clearLocalCache();
      return;
    }
    final replyToId = _replyToMsgId[chatKey] ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final clientMsgId = DateTime.now().microsecondsSinceEpoch;

    setState(() {
      _mergeMessage(
        0,
        clientMsgId,
        widget.username,
        chatKey,
        text,
        true,
        now,
        replyToId,
        true,
        false,
        null,
        false,
      );
      if (replyToId != 0) _replyToMsgId.remove(chatKey);
    });
    _getController(chatKey).clear();

    final item = (
    chatKey: chatKey,
    text: text,
    replyToId: replyToId,
    timestamp: now,
    clientMsgId: clientMsgId,
    );
    _outbox.add(item);
    _trySendOutboxItem(item);
  }

  /// Команда /clearcache: очищает локальный кэш сообщений и чатов на устройстве.
  Future<void> _clearLocalCache() async {
    try {
      await DatabaseService.clearData();
    } catch (e) {
      print('[CACHE] Ошибка очистки Hive: $e');
    }
    setState(() {
      _messages.clear();
      _pinnedByChat.clear();
      _serverConfirmedIds.clear();
      _fullyLoaded.clear();
      _historyLoading.clear();
      _typingUsers.clear();
      _typingTimers.clear();
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Кэш очищен')),
      );
    }
    // Перезагружаем списки чатов, чтобы UI синхронизировался с пустым кэшем.
    if (mounted) setState(() {});
    // Как при входе, запрашиваем свежую историю последних сообщений всех чатов.
    _reloadHistoriesAfterClear();
  }

  void _reloadHistoriesAfterClear() {
    final keys = <String>{
      for (final c in _contacts) c.username,
      for (final g in _groups) '#$g',
      for (final ch in _channels) '&$ch',
    };
    for (final key in keys) {
      _fullyLoaded[key] = false;
      _historyLoading.remove(key);
      _requestHistoryInitial(key);
    }
    if (_selectedChat != null) {
      _requestPinnedFor(_selectedChat!, force: true);
    }
  }

  void _editMessage(String chatKey, int msgId, String newText) {
    if (msgId == 0) return;
    final list = _messages[chatKey];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.id == msgId);
    if (idx < 0) return;
    final old = list[idx];
    if (old.text == newText) return;

    setState(() {
      final updated = (
      id: old.id,
      clientMsgId: old.clientMsgId,
      sender: old.sender,
      text: newText,
      isMe: old.isMe,
      timestamp: old.timestamp,
      replyToId: old.replyToId,
      readMe: old.readMe,
      readAny: old.readAny,
      views: old.views,
      edited: true,
      reactionsJson: old.reactionsJson,
      );
      list[idx] = updated;
      DatabaseService.saveMessage(
        ChatMessage(
          id: old.id,
          sender: old.sender,
          recipient: _recipientFor(old, chatKey),
          text: newText,
          isMe: old.isMe,
          timestamp: DateTime.fromMillisecondsSinceEpoch(old.timestamp),
          replyToId: old.replyToId,
          readMe: old.readMe,
          readAny: old.readAny,
          views: old.views,
          edited: true,
          reactionsJson: old.reactionsJson,
        ),
      );
    });

    try {
      widget.wsService.sendEditMessage(msgId, _kindForChat(chatKey), newText);
    } catch (e) {
      print('[EDIT] Ошибка отправки: $e');
    }
  }

  void _trySendOutboxItem(_OutboxItem item) {
    if (!widget.wsService.isConnected) return;
    try {
      widget.wsService.sendEncryptedMessage(
        item.chatKey,
        item.text,
        replyToId: item.replyToId,
        timestamp: item.timestamp,
        clientMsgId: item.clientMsgId,
      );
    } catch (e) {
      print('[OUTBOX] не ушло: $e');
    }
  }

  void _flushOutbox() {
    if (_outbox.isEmpty || !widget.wsService.isConnected) return;
    final copy = List<_OutboxItem>.from(_outbox);
    for (final item in copy) {
      _trySendOutboxItem(item);
    }
  }

  void _setReplyTo(String chatKey, int msgId) =>
      setState(() => _replyToMsgId[chatKey] = msgId);

  void _cancelReply(String chatKey) =>
      setState(() => _replyToMsgId.remove(chatKey));

  String _displayNameFor(String username) {
    if (username == 'system') return 'VartChat System';
    if (username == widget.username) return 'Избранное';
    for (final c in _contacts) {
      if (c.username == username) return c.displayName;
    }
    return username;
  }

  ChannelRole _getChannelRole(String chatKey) {
    if (!chatKey.startsWith('&')) return ChannelRole.subscriber;
    final info = _channelInfo[chatKey.substring(1)];
    if (info == null) return ChannelRole.subscriber;
    if (info.creator == widget.username || info.role == 'owner') {
      return ChannelRole.creator;
    }
    if (info.role == 'admin') return ChannelRole.subscriber;
    return info.isSubscribed ? ChannelRole.subscriber : ChannelRole.guest;
  }

  void _subscribeToChannel(String channelName) {
    widget.wsService.sendCommand('/subscribe $channelName');
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Подписка на канал "$channelName"...')),
      );
    Future.delayed(
      const Duration(seconds: 1),
          () => mounted ? _refreshChats() : null,
    );
  }

  void _joinGroup(String groupName) {
    widget.wsService.sendCommand('/joingroup $groupName');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Вступление в группу "$groupName"...')),
    );
    Future.delayed(const Duration(seconds: 1), () {
      if (mounted) _refreshChats();
    });
  }

  Future<void> _logout() async {
    _reconnectTimer?.cancel();
    _reconnectAttempts = 0;
    _outbox.clear();
    try {
      final token = await StorageService.getToken();
      if (token != null) await widget.wsService.sendLogout(token);
    } catch (e) {}
    await widget.wsService.resetSession();
    if (mounted)
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const LoginScreen()),
      );
  }

  Future<void> _showDeleteAccountDialog() async {
    final step1 = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить аккаунт?'),
        content: const Text(
          'Аккаунт и все ваши сообщения будут удалены безвозвратно через 7 дней.\n\nВы точно хотите удалить аккаунт?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (step1 != true || !mounted) return;

    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => const _PasswordPromptDialog(),
    );
    if (password == null || password.isEmpty || !mounted) return;

    try {
      final token = await StorageService.getToken();
      if (token != null)
        await widget.wsService.sendDeleteAccount(token, password);
      await Future.delayed(const Duration(milliseconds: 600));
    } catch (e) {
      print('[UI] Ошибка отправки delete_account: $e');
    }
  }

  void _showChatActions(String chatKey) {
    final isGroup = chatKey.startsWith('#');
    final isChannel = chatKey.startsWith('&');
    final kind = _kindForChat(chatKey);
    final rawName = chatKey.replaceFirst(RegExp(r'^[#&]'), '');

    bool isOwner = false;
    if (isChannel) {
      isOwner = _channelInfo[rawName]?.creator == widget.username;
    } else if (isGroup) {
      isOwner = _groupCreators[rawName] == widget.username;
    } else {
      isOwner = true;
    }

    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isGroup)
              ListTile(
                leading: const Icon(Icons.exit_to_app),
                title: const Text('Выйти из группы'),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteChatLocally(chatKey);
                  widget.wsService.sendDeleteChat(kind, rawName, type: 1);
                },
              ),

            if (isChannel)
              ListTile(
                leading: const Icon(Icons.exit_to_app),
                title: const Text('Отписаться от канала'),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteChatLocally(chatKey);
                  widget.wsService.sendDeleteChat(kind, rawName, type: 1);
                },
              ),

            if (!isGroup && !isChannel)
              ListTile(
                leading: const Icon(Icons.delete_forever, color: Colors.red),
                title: const Text('Удалить у всех'),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteChatLocally(chatKey);
                  widget.wsService.sendDeleteChat(kind, rawName, type: 0);
                },
              )
            else if (isOwner)
              ListTile(
                leading: const Icon(Icons.delete_forever, color: Colors.red),
                title: Text(isGroup ? 'Распустить группу' : 'Удалить канал'),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteChatLocally(chatKey);
                  widget.wsService.sendDeleteChat(kind, rawName, type: 0);
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showCreateGroupDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Создать группу'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: 'Название группы'),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () {
              final name = controller.text.trim();
              if (name.isNotEmpty) {
                widget.wsService.sendCommand('/creategroup $name');
                Navigator.pop(context);
                Future.delayed(
                  const Duration(seconds: 1),
                      () => mounted ? _refreshChats() : null,
                );
              }
            },
            child: const Text('Создать'),
          ),
        ],
      ),
    );
  }

  void _showCreateChannelDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Создать канал'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: 'Название канала'),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () {
              final name = controller.text.trim();
              if (name.isNotEmpty) {
                widget.wsService.sendCommand('/createchannel $name');
                Navigator.pop(context);
                Future.delayed(
                  const Duration(seconds: 1),
                      () => mounted ? _refreshChats() : null,
                );
              }
            },
            child: const Text('Создать'),
          ),
        ],
      ),
    );
  }

  void _initSharingListener() async {
    try {
      final initialMedia = await ReceiveSharingIntent.instance.getInitialMedia();
      if (initialMedia.isNotEmpty) {
        final text = initialMedia.map((m) => m.path ?? '').join('\n');
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _handleSharedText(text);
        });
        ReceiveSharingIntent.instance.reset();
      }

      _sharingSub = ReceiveSharingIntent.instance.getMediaStream().listen(
            (List<SharedMediaFile> value) {
          if (value.isNotEmpty) {
            final text = value.map((m) => m.path ?? '').join('\n');
            _handleSharedText(text);
          }
        },
        onError: (err) {
          print('[SHARE] Ошибка: $err');
        },
      );
    } catch (e) {
      // receive_sharing_intent не реализован на всех платформах (например, Windows).
      // Игнорируем, чтобы не сыпать исключениями при старте.
      print('[SHARE] SharingListener не доступен на этой платформе: $e');
    }
  }

  void _handleSharedText(String text) {
    if (text.isEmpty || !mounted) return;

    if (_messages.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Подождите, чаты загружаются... Попробуйте еще раз через секунду.')),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16.0),
              child: Text(
                'Отправить в...',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: _messages.keys.map((chatKey) {
                  final isGroup = chatKey.startsWith('#');
                  final isChannel = chatKey.startsWith('&');
                  final displayName = isGroup || isChannel
                      ? chatKey.substring(1)
                      : _displayNameFor(chatKey);

                  return ListTile(
                    leading: Icon(
                      isGroup ? Icons.group : (isChannel ? Icons.campaign : Icons.person),
                    ),
                    title: Text(displayName),
                    onTap: () {
                      Navigator.pop(ctx);
                      _sendMessage(chatKey, text);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Отправлено в $displayName')),
                      );
                    },
                  );
                }).toList(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAvatarWithStatus(String username, IconData icon) {
    final isOnline =
        username != widget.username && _onlineUsers.contains(username);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        CircleAvatar(radius: 20, child: Icon(icon, size: 20)),
        if (isOnline)
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                color: Colors.green,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  width: 2,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCurrentList() {
    switch (_currentView) {
      case ViewMode.contacts:
        if (_contacts.isEmpty) {
          return const Center(
            child: Text('Нет зарегистрированных пользователей'),
          );
        }
        return ListView.builder(
          itemCount: _contacts.length,
          itemBuilder: (context, index) {
            final contact = _contacts[index];
            final titleText = contact.displayName.isNotEmpty
                ? contact.displayName
                : contact.username;

            return ListTile(
              leading: _buildAvatarWithStatus(contact.username, Icons.person),
              title: Text(titleText),
              subtitle: Text(contact.phone),
              onTap: () {
                if (!_messages.containsKey(contact.username)) {
                  _messages[contact.username] = [];
                }
                setState(() => _currentView = ViewMode.chats);
                _openChat(contact.username);
              },
            );
          },
        );
      case ViewMode.groups:
        if (_groups.isEmpty) {
          return const Center(child: Text('Нет ни одной группы'));
        }
        return ListView.builder(
          itemCount: _groups.length,
          itemBuilder: (context, index) {
            final groupKey = _groups[index];
            final groupTitle = _groupDisplayNames[groupKey] ?? groupKey;
            final isMember = _groupMembership[groupKey] ?? false;

            return ListTile(
              leading: const Icon(Icons.group),
              title: Text(groupTitle),
              subtitle: Text('ссылка: $groupKey'),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => GroupProfileScreen(
                    wsService: widget.wsService,
                    group: groupKey,
                    myUsername: widget.username,
                    onState: _applyGroupState,
                  ),
                ),
              ),
              onLongPress: () => _showChatActions('#$groupKey'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Открыть чат',
                    icon: const Icon(Icons.chat_bubble_outline),
                    onPressed: () => _openGroupChat(groupKey),
                  ),
                  if (isMember)
                    IconButton(
                      tooltip: 'Покинуть группу',
                      icon: const Icon(Icons.exit_to_app),
                      onPressed: () {
                        widget.wsService
                            .sendCommand('/leavegroup $groupKey');
                        Future.delayed(
                          const Duration(seconds: 1),
                          () => mounted ? _refreshChats() : null,
                        );
                      },
                    ),
                ],
              ),
            );
          },
        );

      case ViewMode.channels:
        if (_channels.isEmpty)
          return const Center(child: Text('Нет ни одного канала'));
        return ListView.builder(
          itemCount: _channels.length,
          itemBuilder: (context, index) {
            final channelName = _channels[index];
            final info = _channelInfo[channelName];
            final isOwner = info?.creator == widget.username;
            final isAdmin = info?.role == 'admin';
            final isSubscribed = info?.isSubscribed ?? false;
            final String subtitle = isOwner
                ? 'Ваш канал'
                : (isAdmin
                    ? 'Админ канала'
                    : (isSubscribed ? 'Вы подписаны' : 'Не подписан'));

            return ListTile(
              leading: const Icon(Icons.campaign),
              title: Text(channelName),
              subtitle: Text(subtitle),
              onTap: () {
                final chatKey = '&$channelName';
                if (!_messages.containsKey(chatKey)) _messages[chatKey] = [];
                setState(() => _currentView = ViewMode.chats);
                _openChat(chatKey);
              },
              onLongPress: () => _showChatActions('&$channelName'),
              trailing: isSubscribed
                  ? IconButton(
                icon: const Icon(Icons.exit_to_app),
                onPressed: () {
                  widget.wsService.sendCommand(
                    '/unsubscribe $channelName',
                  );
                  Future.delayed(
                    const Duration(seconds: 1),
                        () => mounted ? _refreshChats() : null,
                  );
                },
              )
                  : IconButton(
                icon: const Icon(Icons.add),
                onPressed: () => _subscribeToChannel(channelName),
              ),
            );
          },
        );

      case ViewMode.chats:
      default:
        final mergedChats = <String, List<ChatMsg>>{};
        for (final entry in _messages.entries) {
          if (entry.value.isEmpty) continue;
          final key = _canonicalGroupKey(entry.key);
          mergedChats.putIfAbsent(key, () => []).addAll(entry.value);
        }
        final chatEntries = mergedChats.entries.toList()
          ..sort(
                (a, b) =>
                b.value.last.timestamp.compareTo(a.value.last.timestamp),
          );
        if (chatEntries.isEmpty) {
          return const Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.chat_bubble_outline, size: 64, color: Colors.grey),
                SizedBox(height: 16),
                Text('Нет чатов. Начните общение!'),
              ],
            ),
          );
        }
        return ListView.builder(
          itemCount: chatEntries.length,
          itemBuilder: (context, index) {
            final entry = chatEntries[index];
            final chatKey = entry.key;
            final lastMessage = entry.value.last;
            final bool isGroup = chatKey.startsWith('#');
            final bool isSystem = (chatKey == 'system');
            final bool isChannel = chatKey.startsWith('&');
            final bool isPersonal = !isGroup && !isChannel;
            final String displayName = isPersonal
                ? _displayNameFor(chatKey)
                : isGroup
                    ? (_groupDisplayNames[chatKey.substring(1)] ??
                        chatKey.substring(1))
                    : chatKey.replaceFirst(RegExp(r'^[#&]'), '');
            final IconData icon = (chatKey == widget.username)
                ? Icons.bookmark_outlined :
            isGroup
                ? Icons.group
                : (isChannel ? Icons.campaign : isSystem ? Icons.verified_user_rounded :Icons.person);
            final leading = isPersonal
                ? _buildAvatarWithStatus(chatKey, icon)
                : Icon(icon);
            final unread = _unreadFor(chatKey);

            return ListTile(
              leading: leading,
              title: Text(displayName),
              subtitle: Text(
                lastMessage.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    DateFormat('HH:mm').format(
                      DateTime.fromMillisecondsSinceEpoch(
                        lastMessage.timestamp,
                      ),
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      color: unread > 0 ? Colors.green : Colors.grey,
                    ),
                  ),
                  if (unread > 0) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).primaryColor,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        unread > 99 ? '99+' : '$unread',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              onTap: () => _openChat(chatKey),
              onLongPress: () => _showChatActions(chatKey),
            );
          },
        );
    }
  }

  Future<void> _openEntitySearch() async {
    final users = <SearchHit>[
      for (final c in _contacts)
        (
          kind: 'user',
          key: c.username,
          title: c.displayName.isNotEmpty ? c.displayName : c.username,
          subtitle: '@${c.username}',
        ),
    ];
    final groups = <SearchHit>[
      for (final key in _groups)
        (
          kind: 'group',
          key: '#$key',
          title: _groupDisplayNames[key] ?? key,
          subtitle: 'группа · $key',
        ),
    ];
    final channels = <SearchHit>[
      for (final name in _channels)
        (
          kind: 'channel',
          key: '&$name',
          title: name,
          subtitle: 'канал · $name',
        ),
    ];
    final chosen = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => EntitySearchScreen(
          users: users,
          groups: groups,
          channels: channels,
          messages: _messages,
          ws: widget.wsService,
        ),
      ),
    );
    if (!mounted || chosen == null) return;
    // Переход из поиска к конкретному сообщению: "msg:<chat>:<id>".
    if (chosen.startsWith('msg:')) {
      final body = chosen.substring(4);
      final sep = body.lastIndexOf(':');
      if (sep > 0) {
        final chat = body.substring(0, sep);
        final id = int.tryParse(body.substring(sep + 1));
        if (chat.isNotEmpty && id != null) {
          if (!_messages.containsKey(chat)) _messages[chat] = [];
          if (id != 0 && !_messages[chat]!.any((m) => m.id == id)) {
            // Сообщение нашлось на сервере, но его нет в локальной
            // истории — догружаем его по id, чтобы прокрутить к нему.
            _scheduleGetMsg(_kindForChat(chat), id);
          }
          _pendingScrollToMsgId = id;
          setState(() => _currentView = ViewMode.chats);
          _openChat(chat);
          return;
        }
      }
    }
    if (chosen.startsWith('#')) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => GroupProfileScreen(
            wsService: widget.wsService,
            group: chosen.substring(1),
            myUsername: widget.username,
            onState: _applyGroupState,
          ),
        ),
      );
      return;
    }
    if (!_messages.containsKey(chosen)) _messages[chosen] = [];
    setState(() => _currentView = ViewMode.chats);
    _openChat(chosen);
  }

  void _openGroupChat(String groupName) {
    final chatKey = '#$groupName';
    if (!_messages.containsKey(chatKey)) _messages[chatKey] = [];
    setState(() => _currentView = ViewMode.chats);
    _openChat(chatKey);
  }

  void _initDeepLinkListener() {
    _deepLinkSub?.cancel();
    _deepLinkSub = DeepLinkService.instance.targets.listen(
      _openDeepLinkTarget,
    );
    final pending = DeepLinkService.instance.takePending();
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openDeepLinkTarget(pending);
      });
    }
  }

  void _openDeepLinkTarget(String chatKey) {
    if (!mounted) return;
    print('[DEEPLINK] Открываю чат $chatKey');
    if (!_messages.containsKey(chatKey)) _messages[chatKey] = [];
    setState(() => _currentView = ViewMode.chats);
    _openChat(chatKey);
  }

  void _openChat(String chatKey) {
    if (_selectedChat == chatKey) return;
    if (_selectedChat != null) _disposeScrollController(_selectedChat!);

    FcmService.activeChatKey = chatKey;

    setState(() {
      _selectedChat = chatKey;
      _lastRenderedChat = chatKey;
      _chatOpen = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _chatOpen = true);
      final sc = _scrollControllers[chatKey];
      if (sc != null && sc.hasClients) sc.jumpTo(0);
      _requestHistoryInitial(chatKey);
      _requestPinnedFor(chatKey);
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted && _selectedChat == chatKey) _sendReadForChat(chatKey);
      });
    });
  }

  /// Запрашивает список закреплённых сообщений чата.
  /// [force] — перезапросить, даже если уже получено (после pin/unpin).
  void _requestPinnedFor(String chatKey, {bool force = false}) {
    if (!force && _pinnedByChat.containsKey(chatKey)) return;
    final String kind;
    if (chatKey.startsWith('#')) {
      kind = 'g';
    } else if (chatKey.startsWith('&')) {
      kind = 'c';
    } else {
      kind = 'p';
    }
    _pinnedRequestFor = chatKey;
    try {
      widget.wsService.sendCommand('/pinned $kind $chatKey');
    } catch (_) {
      _pinnedRequestFor = null;
    }
  }

  void _closeChat() {
    if (_selectedChat == null) return;
    final chatKey = _selectedChat!;

    FcmService.activeChatKey = null;

    setState(() {
      _chatOpen = false;
      _selectedChat = null;
    });
    Future.delayed(const Duration(milliseconds: 320), () {
      if (mounted && _selectedChat == null) {
        setState(() => _lastRenderedChat = null);
        _disposeScrollController(chatKey);
      }
    });
  }

  Widget _buildChatScreen(String chatKey, {required bool isWide}) {
    final isChannel = chatKey.startsWith('&');
    final isGroup = chatKey.startsWith('#');

    final groupName = isGroup ? chatKey.substring(1) : null;
    final isMember = isGroup ? (_groupMembership[groupName] ?? true) : true;

    final role = isChannel ? _getChannelRole(chatKey) : null;
    final channelName = isChannel ? chatKey.substring(1) : null;
    final activeReply = _getReplyData(chatKey);

    // Переход из поиска: прокрутить к конкретному сообщению.
    // Передаём id один раз, после построения сбрасываем, чтобы повторный
    // поиск в том же чате снова давал прокрутку.
    final targetInitialMsg = _pendingScrollToMsgId;
    if (targetInitialMsg != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pendingScrollToMsgId == targetInitialMsg) {
          setState(() => _pendingScrollToMsgId = null);
        }
      });
    }

    return ChatScreen(
      key: ValueKey('chat_$chatKey'),
      wsService: widget.wsService,
      chatName: chatKey,
      username: widget.username,
      messages: _messages[chatKey] ?? [],
      pinnedMessages: _pinnedByChat[chatKey],
      initialMessageId: targetInitialMsg,
      controller: _getController(chatKey),
      focusNode: _chatFocusNode,
      scrollController: _getScrollController(chatKey),
      onSendMessage: (text) => _sendMessage(chatKey, text),
      onDeleteMessage: (msgId) => _deleteMessage(chatKey, msgId),
      onDeleteMessages: (ids) => _deleteMessagesBatch(chatKey, ids),
      onHideForMe: (msgId) => _hideMessageForMe(chatKey, msgId),
      onEditMessage: (msgId, newText) => _editMessage(chatKey, msgId, newText),
      onMarkRead: (ids) => _markRead(chatKey, ids),
      resolveDisplayName: _resolveDisplayName,
      isWide: isWide,
      onBack: _closeChat,
      titleOverride: isGroup
          ? (_groupDisplayNames[chatKey.substring(1)] ??
              chatKey.substring(1))
          : (!isChannel ? _displayNameFor(chatKey) : null),
      isOnline: _onlineUsers.contains(chatKey),
      lastSeen: _lastSeen[chatKey],
      channelRole: role,
      channelPermissions: isChannel
          ? (_channelInfo[chatKey.substring(1)]?.permissions ?? const <String>{})
          : null,
      onSubscribe: channelName != null
          ? () => _subscribeToChannel(channelName)
          : null,

      isGroupMember: isMember,
      onJoinGroup: groupName != null ? () => _joinGroup(groupName) : null,

      typingUsers: _typingUsers[chatKey]?.toList() ?? [],

      activeReply: activeReply,
      onSetReply: (msgId) => _setReplyTo(chatKey, msgId),
      onCancelReply: () => _cancelReply(chatKey),
      resolveReply: (replyToId) => _resolveReplyFor(chatKey, replyToId),
      onReaction: (msgId, emoji) => widget.wsService.sendReaction(msgId, _kindForChat(chatKey), emoji),
      onPinChanged: () => _requestPinnedFor(chatKey, force: true),
    );
  }

  Widget _buildDrawer() {
    return Drawer(
      child: Column(
        children: [
          DrawerHeader(
            decoration: BoxDecoration(color: Theme.of(context).primaryColor),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                const Text(
                  'VartChat',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.username,
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ],
            ),
          ),
          ListTile(
            leading: Icon(
              Icons.chat,
              color: _currentView == ViewMode.chats
                  ? Theme.of(context).primaryColor
                  : null,
            ),
            title: const Text('Чаты'),
            selected: _currentView == ViewMode.chats,
            onTap: () {
              setState(() => _currentView = ViewMode.chats);
              Navigator.pop(context);
            },
          ),
          ListTile(
            leading: Icon(
              Icons.contacts,
              color: _currentView == ViewMode.contacts
                  ? Theme.of(context).primaryColor
                  : null,
            ),
            title: const Text('Контакты'),
            selected: _currentView == ViewMode.contacts,
            onTap: () {
              setState(() => _currentView = ViewMode.contacts);
              Navigator.pop(context);
            },
          ),
          ListTile(
            leading: Icon(
              Icons.group,
              color: _currentView == ViewMode.groups
                  ? Theme.of(context).primaryColor
                  : null,
            ),
            title: const Text('Группы'),
            selected: _currentView == ViewMode.groups,
            onTap: () {
              setState(() => _currentView = ViewMode.groups);
              Navigator.pop(context);
            },
          ),
          ListTile(
            leading: Icon(
              Icons.campaign,
              color: _currentView == ViewMode.channels
                  ? Theme.of(context).primaryColor
                  : null,
            ),
            title: const Text('Каналы'),
            selected: _currentView == ViewMode.channels,
            onTap: () {
              setState(() => _currentView = ViewMode.channels);
              Navigator.pop(context);
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.settings),
            title: const Text('Настройки'),
            onTap: () {
              Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(
                    wsService: widget.wsService,
                    username: widget.username,
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Выйти'),
            onTap: () {
              Navigator.pop(context);
              _logout();
            },
          ),
        ],
      ),
    );
  }

  void _showEditMenu() {
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.group_add),
              title: const Text('Создать группу'),
              onTap: () {
                Navigator.pop(context);
                _showCreateGroupDialog();
              },
            ),
            ListTile(
              leading: const Icon(Icons.rss_feed),
              title: const Text('Создать канал'),
              onTap: () {
                Navigator.pop(context);
                _showCreateChannelDialog();
              },
            ),
            ListTile(
              leading: const Icon(Icons.contacts),
              title: const Text('Все пользователи'),
              onTap: () {
                Navigator.pop(context);
                setState(() => _currentView = ViewMode.contacts);
              },
            ),
            ListTile(
              leading: const Icon(Icons.person_add),
              title: const Text('Пригласить в VartChat'),
              onTap: () {
                Navigator.pop(context);
                _shareInvite();
              },
            ),
          ],
        ),
      ),
    );
  }

  void _shareInvite() async {
    const String appLink = 'https://www.rustore.ru/catalog/app/com.vartrusdata.vartchat.vartchat';

    final String text =
        'Присоединяйся ко мне в VartChat! Мой ник: ${widget.username}.\n\n'
        'Скачать приложение можно по ссылке: $appLink';

    final result = await SharePlus.instance.share(
      ShareParams(text: text),
    );

    if (result.status == ShareResultStatus.success) {
      debugPrint('>>> [SHARE] Пользователь успешно поделился приглашением');
    }
  }

  Widget _connectionIndicator({required bool isWide}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      color: Colors.grey[200],
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.wsService.isConnected ? Colors.green : Colors.red,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _isConnecting
                ? (isWide ? 'Подключение...' : 'Соединение...')
                : (widget.wsService.isConnected ? 'Подключено' : 'Отключено'),
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(width: 16),
          Text(
            'Сервер: $_serverAddress',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  /// Кнопки поиска: по людям/группам/каналам и по сообщениям.
  /// Общие для узкого и широкого AppBar.
  List<Widget> _listActions() {
    return [
      IconButton(
        tooltip: 'Поиск: люди, группы, каналы и сообщения',
        icon: const Icon(Icons.search),
        onPressed: _openEntitySearch,
      ),
    ];
  }

  Widget _buildListScaffold({required bool isWide}) {
    return Scaffold(
      key: const ValueKey('__list__'),
      appBar: AppBar(
        title: Text('VartChat — ${widget.username}'),
        actions: _listActions(),
        bottom: isWide
            ? null
            : PreferredSize(
          preferredSize: const Size.fromHeight(30),
          child: _connectionIndicator(isWide: isWide),
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _showEditMenu,
        tooltip: 'Управление',
        child: const Icon(Icons.edit),
      ),
      drawer: _buildDrawer(),
      drawerEnableOpenDragGesture: _selectedChat == null,
      body: _buildCurrentList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 600;

        if (isWide) {
          return Scaffold(
            appBar: AppBar(
              title: Text('VartChat — ${widget.username}'),
              actions: _listActions(),
            ),
            drawer: _buildDrawer(),
            body: Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      SizedBox(
                        width: 280,
                        child: Stack(
                          children: [
                            _buildCurrentList(),
                            Positioned(
                              right: 16,
                              bottom: 16,
                              child: FloatingActionButton(
                                onPressed: _showEditMenu,
                                tooltip: 'Управление',
                                child: const Icon(Icons.edit),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: _selectedChat != null
                            ? _buildChatScreen(_selectedChat!, isWide: true)
                            : const Center(child: Text('Выберите чат')),
                      ),
                    ],
                  ),
                ),
                _connectionIndicator(isWide: true),
              ],
            ),
          );
        }

        final width = constraints.maxWidth;
        return PopScope(
          canPop: _selectedChat == null,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            if (_selectedChat != null) _closeChat();
          },
          child: Stack(
            children: [
              _buildListScaffold(isWide: false),
              if (_lastRenderedChat != null)
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  left: _chatOpen ? 0 : width,
                  top: 0,
                  bottom: 0,
                  width: width,
                  child: _buildChatScreen(_lastRenderedChat!, isWide: false),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _PasswordPromptDialog extends StatefulWidget {
  const _PasswordPromptDialog();

  @override
  State<_PasswordPromptDialog> createState() => _PasswordPromptDialogState();
}

class _PasswordPromptDialogState extends State<_PasswordPromptDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Подтверждение'),
      content: TextField(
        controller: _ctrl,
        obscureText: true,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Пароль'),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _ctrl.text.trim()),
          child: const Text('Подтвердить'),
        ),
      ],
    );
  }
}