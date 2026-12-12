import 'dart:convert';

const List<String> kGroupPermissions = <String>[
  'write_message',
  'pin',
  'profile',
  'delete',
  'promote',
];

const Map<String, String> kGroupPermissionTitles = <String, String>{
  'write_message': 'Писать',
  'pin': 'Закреплять',
  'profile': 'Профиль',
  'delete': 'Удалять',
  'promote': 'Админы',
};

/// Права, которые разрешено выдавать только участникам с ролью admin/owner.
const Set<String> kAdminOnlyPermissions = <String>{
  'pin',
  'profile',
  'delete',
  'promote',
};

class GroupMemberState {
  final String username;
  final String role;
  final bool personal;
  final Set<String> permissions;

  const GroupMemberState({
    required this.username,
    required this.role,
    required this.personal,
    required this.permissions,
  });

  bool get isOwner => role == 'owner';
  bool get isAdmin => role == 'admin' || role == 'owner';

  bool has(String permission) => permissions.contains(permission);

  factory GroupMemberState.fromJson(Map<String, dynamic> json) {
    final perms = (json['permissions'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toSet();
    return GroupMemberState(
      username: json['username']?.toString() ?? '',
      role: json['role']?.toString() ?? 'member',
      personal: json['personal'] == true,
      permissions: perms,
    );
  }
}

class GroupSummary {
  final String group;
  final String name;
  final String role;

  const GroupSummary({
    required this.group,
    required this.name,
    required this.role,
  });

  String get title => name.isNotEmpty ? name : group;

  factory GroupSummary.fromJson(Map<String, dynamic> json) => GroupSummary(
        group: json['group']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        role: json['role']?.toString() ?? '',
      );
}

class GroupState {
  final String group;
  final String groupName;
  final String description;
  final String creator;
  final bool membersVisible;
  final String myRole;
  final bool canManage;
  final List<GroupSummary> groups;
  final Set<String> roleAdminPermissions;
  final Set<String> roleUserPermissions;
  final List<GroupMemberState> members;

  const GroupState({
    required this.group,
    required this.groupName,
    required this.description,
    required this.creator,
    required this.membersVisible,
    required this.myRole,
    required this.canManage,
    required this.groups,
    required this.roleAdminPermissions,
    required this.roleUserPermissions,
    required this.members,
  });

  bool get isOwner => myRole == 'owner';
  bool get isAdmin => myRole == 'owner' || myRole == 'admin';

  /// Участники с ролью админа или владельца.
  List<GroupMemberState> get staff =>
      members.where((m) => m.role == 'owner' || m.role == 'admin').toList();

  /// Обычные участники.
  List<GroupMemberState> get regularMembers =>
      members.where((m) => m.role != 'owner' && m.role != 'admin').toList();

  static GroupState parse(List<int> bytes) {
    var body = bytes;
    if (body.length >= 4) {
      final len = (body[0] << 24) | (body[1] << 16) | (body[2] << 8) | body[3];
      if (len > 0 && body.length >= 4 + len) {
        body = body.sublist(4, 4 + len);
      }
    }
    final json =
        jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    final roles = (json['roles'] as Map<String, dynamic>? ?? const {});

    Set<String> roleSet(String key) =>
        (roles[key] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toSet();

    return GroupState(
      group: json['group']?.toString() ?? '',
      groupName: json['group_name']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      creator: json['creator']?.toString() ?? '',
      membersVisible: json['members_visible'] != false,
      myRole: json['my_role']?.toString() ?? '',
      canManage: json['can_manage'] == true,
      groups: (json['groups'] as List<dynamic>? ?? const [])
          .map((e) => GroupSummary.fromJson(e as Map<String, dynamic>))
          .toList(),
      roleAdminPermissions: roleSet('admin'),
      roleUserPermissions: roleSet('user'),
      members: (json['members'] as List<dynamic>? ?? const [])
          .map((e) => GroupMemberState.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
