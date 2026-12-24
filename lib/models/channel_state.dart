import 'dart:convert';

const List<String> kChannelPermissions = <String>[
  'write_message',
  'pin',
  'delete',
  'promote',
];

const Map<String, String> kChannelPermissionTitles = <String, String>{
  'write_message': 'Писать',
  'pin': 'Закреплять',
  'delete': 'Удалять',
  'promote': 'Админы',
};

/// Права, которые разрешено выдавать только администрации канала.
const Set<String> kChannelAdminOnlyPermissions = <String>{
  'delete',
  'promote',
};

class ChannelMemberState {
  final String username;
  final String role;

  /// Персональные права участника (true — запись есть, а не набор роли).
  final bool personal;
  final Set<String> permissions;

  const ChannelMemberState({
    required this.username,
    required this.role,
    this.personal = false,
    this.permissions = const <String>{},
  });

  bool get isOwner => role == 'owner';
  bool get isAdmin => role == 'admin' || role == 'owner';
  bool has(String permission) => permissions.contains(permission);

  factory ChannelMemberState.fromJson(Map<String, dynamic> json) =>
      ChannelMemberState(
        username: json['username']?.toString() ?? '',
        role: json['role']?.toString() ?? 'subscriber',
        personal: json['personal'] == true,
        permissions: (json['permissions'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toSet(),
      );
}

/// Состояние канала для экрана профиля и настроек (приходит пакетом 0x0F).
class ChannelState {
  final String channel;
  final String creator;
  final String myRole;
  final bool canManage;
  final bool isSubscribed;
  final int membersCount;
  final List<ChannelMemberState> members;

  /// Базовые права обычного подписчика.
  final Set<String> roleUserPermissions;

  /// Базовые права админа канала.
  final Set<String> roleAdminPermissions;

  const ChannelState({
    required this.channel,
    required this.creator,
    required this.myRole,
    required this.canManage,
    required this.isSubscribed,
    required this.membersCount,
    required this.members,
    this.roleUserPermissions = const <String>{},
    this.roleAdminPermissions = const <String>{'write_message'},
  });

  bool get isOwner => myRole == 'owner';
  bool get isAdmin => myRole == 'owner' || myRole == 'admin';

  /// Администрация канала (владелец и админы).
  List<ChannelMemberState> get staff =>
      members.where((m) => m.role == 'owner' || m.role == 'admin').toList();

  /// Обычные подписчики.
  List<ChannelMemberState> get regularMembers =>
      members.where((m) => m.role != 'owner' && m.role != 'admin').toList();

  static ChannelState parse(List<int> bytes) {
    var body = bytes;
    if (body.length >= 4) {
      final len = (body[0] << 24) | (body[1] << 16) | (body[2] << 8) | body[3];
      if (len > 0 && body.length >= 4 + len) {
        body = body.sublist(4, 4 + len);
      }
    }
    final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    final roles = json['roles'] as Map<String, dynamic>? ?? const {};
    Set<String> roleSet(String key) =>
        (roles[key] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toSet();
    return ChannelState(
      channel: json['channel']?.toString() ?? '',
      creator: json['creator']?.toString() ?? '',
      myRole: json['my_role']?.toString() ?? '',
      canManage: json['can_manage'] == true,
      isSubscribed: json['is_subscribed'] == true,
      membersCount: int.tryParse(json['members_count']?.toString() ?? '') ?? 0,
      members: (json['members'] as List<dynamic>? ?? const [])
          .map((e) => ChannelMemberState.fromJson(e as Map<String, dynamic>))
          .toList(),
      roleUserPermissions: roleSet('user'),
      roleAdminPermissions: roleSet('admin'),
    );
  }
}
