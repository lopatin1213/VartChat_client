import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/protocol.dart';
import '../services/websocket_service.dart';
import 'chat_screen.dart';

/// Одна находка поиска по людям/группам/каналам.
typedef SearchHit = ({String kind, String key, String title, String subtitle});

/// Результат поиска сообщения с сервера.
typedef RemoteMsg = ({String kind, String chat, int id, String sender, String text});

/// Единый поиск: люди, группы, каналы и сообщения (локально + сервер).
/// По людям/группам/каналам возвращает ключ чата (`@user`, `#группа`,
/// `&канал`); по сообщению — `msg:<чат>:<id>`.
class EntitySearchScreen extends StatefulWidget {
  final List<SearchHit> users;
  final List<SearchHit> groups;
  final List<SearchHit> channels;
  final Map<String, List<ChatMsg>> messages;
  final WebSocketService ws;

  const EntitySearchScreen({
    super.key,
    required this.users,
    required this.groups,
    required this.channels,
    required this.messages,
    required this.ws,
  });

  @override
  State<EntitySearchScreen> createState() => _EntitySearchScreenState();
}

class _EntitySearchScreenState extends State<EntitySearchScreen> {
  final _controller = TextEditingController();
  String _query = '';
  int _tab = 0;

  // Серверный поиск.
  StreamSubscription<Uint8List>? _sub;
  Timer? _debounce;
  bool _searching = false;
  List<RemoteMsg> _remote = const [];
  List<SearchHit> _remoteUsers = const [];

  static const _tabs = ['Все', 'Люди', 'Группы', 'Каналы', 'Сообщения'];

  @override
  void initState() {
    super.initState();
    _sub = widget.ws.onMessage.listen(_onPacket);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _sub?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onPacket(Uint8List data) {
    try {
      final parsed = Protocol.parsePacket(data);
      if (parsed.type != Protocol.MSG_TYPE_SYSTEM) return;
      final text = Protocol.readString(parsed.payload, 0);
      _handleRemoteResponse(text);
    } catch (_) {
      // Чужие пакеты не относятся к поиску.
    }
  }

  /// Парсит системный ответ `/search` и показывает результаты.
  void _handleRemoteResponse(String text) {
    if (_debounce?.isActive ?? false) return; // старый запрос ещё в пути
    String content = text;
    if (content.startsWith('[Система] ')) content = content.substring(10);
    if (!mounted) return;

    if (content.startsWith('Найдено ')) {
      final idx = content.indexOf(':');
      final list = idx >= 0 ? content.substring(idx + 1) : content;
      final parsed = <RemoteMsg>[];
      final users = <SearchHit>[];
      for (final item in list.split(';;')) {
        final parts = item.trim().split('|');
        if (parts.isEmpty) continue;
        if (parts[0] == 'Пользователь') {
          // Формат: Пользователь|0|@username|display_name|display_name
          final chatPart = parts.length > 2 ? parts[2] : '';
          final title = parts.length > 3 ? parts[3] : '';
          final uname = chatPart.startsWith('@') ? chatPart.substring(1) : chatPart;
          users.add((
            kind: 'user',
            key: uname,
            title: title.isEmpty ? uname : title,
            subtitle: '@$uname',
          ));
        } else if (parts.length >= 4) {
          parsed.add((
            kind: parts[0],
            chat: parts[2],
            id: int.tryParse(parts[1]) ?? 0,
            sender: parts.length > 3 ? parts[3] : '',
            text: parts.length > 4 ? parts.sublist(4).join('|') : '',
          ));
        }
      }
      setState(() {
        _remote = parsed;
        _remoteUsers = users;
        _searching = false;
      });
    } else if (content.contains('ничего не найдено')) {
      setState(() {
        _remote = const [];
        _remoteUsers = const [];
        _searching = false;
      });
    }
  }

  /// Запускает серверный поиск, отменяя предыдущий необработанный запрос.
  void _triggerRemote(String q) {
    _debounce?.cancel();
    setState(() {
      _searching = true;
      _remote = const [];
      _remoteUsers = const [];
    });
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      widget.ws.sendCommand('/search $_query');
    });
  }

  bool _entityMatches(SearchHit hit, String q) {
    if (q.isEmpty) return true;
    return hit.title.toLowerCase().contains(q) ||
        hit.subtitle.toLowerCase().contains(q) ||
        hit.key.toLowerCase().contains(q);
  }

  List<SearchHit> _entities() {
    final q = _query.trim().toLowerCase();
    final seen = <String>{};
    final all = <SearchHit>[];
    // Локальные сущности первыми — они приоритетнее (дубли сервера пропускаем).
    for (final h in [
      ...widget.users.map((u) => (kind: 'user', key: u.key, title: u.title, subtitle: u.subtitle)),
      ...widget.groups.map((g) => (kind: 'group', key: g.key, title: g.title, subtitle: g.subtitle)),
      ...widget.channels.map((c) => (kind: 'channel', key: c.key, title: c.title, subtitle: c.subtitle)),
    ]) {
      final dedupKey = '${h.kind}:${h.key}';
      if (seen.add(dedupKey)) all.add(h);
    }
    // Серверные сущности — только те, которых ещё нет локально.
    for (final ru in _remoteUsers) {
      final h = (kind: 'user', key: ru.key, title: ru.title, subtitle: ru.subtitle);
      if (seen.add('${h.kind}:${h.key}')) all.add(h);
    }
    return all.where((h) => _entityMatches(h, q)).toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(
            b.title.toLowerCase(),
          ));
  }

  List<({String chat, ChatMsg msg})> _messages() {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final found = <({String chat, ChatMsg msg})>[];
    widget.messages.forEach((chat, list) {
      for (final m in list) {
        if (m.text.toLowerCase().contains(q)) {
          found.add((chat: chat, msg: m));
        }
      }
    });
    found.sort((a, b) => b.msg.timestamp.compareTo(a.msg.timestamp));
    return found.take(200).toList();
  }

  /// Единый список сообщений: локальные + серверные, без дублей по id,
  /// отсортированный по времени (новые сверху). Серверный ответ свежее
  /// локального, поэтому дубли отсекаем по локальному id.
  List<RemoteMsg> _allMessages(List<({String chat, ChatMsg msg})> local) {
    final seen = <int>{};
    final all = <RemoteMsg>[];
    for (final l in local) {
      seen.add(l.msg.id);
      all.add((
        kind: l.chat.startsWith('#')
            ? 'Группа'
            : (l.chat.startsWith('&') ? 'Канал' : 'Личное'),
        chat: l.chat,
        id: l.msg.id,
        sender: l.msg.sender,
        text: l.msg.text,
      ));
    }
    for (final r in _remote) {
      if (!seen.add(r.id)) continue;
      all.add(r);
    }
    all.sort((a, b) => b.id.compareTo(a.id));
    return all;
  }

  String _chatTitle(String chat) => chat.replaceFirst(RegExp(r'^[#&]'), '');

  String _remoteSubtitle(RemoteMsg r) => '${_chatTitle(r.chat)} · ${r.sender}';

  @override
  Widget build(BuildContext context) {
    final tabLabel = _tabs[_tab];
    final entities = _entities();
    final messages = _messages();
    final searching = _query.trim().isNotEmpty && (_searching || _debounce?.isActive == true);

    final searchInput = Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          hintText: 'Имя, ссылка, название или текст сообщения',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: searching
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : null,
          filled: true,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        onChanged: (v) {
          setState(() => _query = v);
          if (v.trim().isNotEmpty) {
            _triggerRemote(v.trim());
          } else {
            _debounce?.cancel();
            setState(() {
              _remote = const [];
              _remoteUsers = const [];
              _searching = false;
            });
          }
        },
      ),
    );

    return DefaultTabController(
      length: _tabs.length,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Поиск'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(128),
            child: Column(
              children: [
                searchInput,
                TabBar(
                  isScrollable: true,
                  onTap: (i) => setState(() => _tab = i),
                  tabs: _tabs.map((t) => Tab(text: t)).toList(),
                ),
              ],
            ),
          ),
        ),
        body: _buildBody(tabLabel, entities, messages),
      ),
    );
  }

  Widget _buildBody(
    String tab,
    List<SearchHit> entities,
    List<({String chat, ChatMsg msg})> messages,
  ) {
    if (tab == 'Все') {
      final showEntities = entities.isNotEmpty;
      final shownMsgs = _allMessages(messages);
      final showMsgs = _query.trim().isNotEmpty && shownMsgs.isNotEmpty;
      if (!showEntities && !showMsgs) {
        return _emptyHint();
      }
      final children = <Widget>[
        if (showEntities) ..._entitySection(entities, showUsers: true),
        if (showMsgs) ..._messageSection(shownMsgs),
      ];
      return ListView(children: children);
    }

    if (tab == 'Сообщения') {
      if (_query.trim().isEmpty) return _emptyHint();
      final all = _allMessages(messages);
      if (all.isEmpty && !_searching) {
        return const Center(child: Text('Ничего не найдено'));
      }
      if (all.isEmpty) {
        return const Center(child: CircularProgressIndicator());
      }
      return ListView.separated(
        itemCount: all.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final r = all[i];
          return ListTile(
            dense: true,
            title: Text(r.text, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(_remoteSubtitle(r)),
            onTap: () => Navigator.pop(context, 'msg:${r.chat}:${r.id}'),
          );
        },
      );
    }

    final List<SearchHit> items;
    final IconData icon;
    if (tab == 'Люди') {
      items = entities.where((e) => e.kind == 'user').toList();
      icon = Icons.person;
    } else if (tab == 'Группы') {
      items = entities.where((e) => e.kind == 'group').toList();
      icon = Icons.group;
    } else {
      items = entities.where((e) => e.kind == 'channel').toList();
      icon = Icons.campaign;
    }
    if (items.isEmpty) {
      return const Center(child: Text('Ничего не найдено'));
    }
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final hit = items[i];
        return ListTile(
          leading: CircleAvatar(child: Icon(icon, size: 20)),
          title: Text(hit.title),
          subtitle: Text(hit.subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.pop(context, hit.key),
        );
      },
    );
  }

  Widget _emptyHint() {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Ищите людей, группы, каналы и сообщения. '
          'Результат с сервера появится здесь же.',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  List<Widget> _entitySection(List<SearchHit> items, {required bool showUsers}) {
    if (items.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(
          'Люди · группы · каналы · ${items.length}',
          style: Theme.of(context).textTheme.labelLarge,
        ),
      ),
      ...items.map(
        (hit) => ListTile(
          leading: CircleAvatar(
            child: Icon(
              hit.kind == 'user'
                  ? Icons.person
                  : (hit.kind == 'group' ? Icons.group : Icons.campaign),
              size: 20,
            ),
          ),
          title: Text(hit.title),
          subtitle: Text(hit.subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.pop(context, hit.key),
        ),
      ),
      const Divider(height: 1),
    ];
  }

  List<Widget> _messageSection(List<RemoteMsg> messages) {
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(
          'Сообщения · ${messages.length}',
          style: Theme.of(context).textTheme.labelLarge,
        ),
      ),
      ...messages.map(
        (r) => ListTile(
          dense: true,
          title: Text(r.text, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(_remoteSubtitle(r)),
          onTap: () => Navigator.pop(context, 'msg:${r.chat}:${r.id}'),
        ),
      ),
      const Divider(height: 1),
    ];
  }
}