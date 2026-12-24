import 'dart:convert';

class ChannelMemberState {
  final String username;
  final String role;

  const ChannelMemberState({required this.username, required this.role});

  bool get isOwner => role == 'owner';

  factory ChannelMemberState.fromJson(Map<String, dynamic> json) =>
      ChannelMemberState(
        username: json['username']?.toString() ?? '',
        role: json['role']?.toString() ?? 'subscriber',
      );
}

/// Состояние канала для экрана профиля (приходит пакетом 0x0F).
class ChannelState {
  final String channel;
  final String creator;
  final String myRole;
  final bool canManage;
  final bool isSubscribed;
  final int membersCount;
  final List<ChannelMemberState> members;

  const ChannelState({
    required this.channel,
    required this.creator,
    required this.myRole,
    required this.canManage,
    required this.isSubscribed,
    required this.membersCount,
    required this.members,
  });

  bool get isOwner => myRole == 'owner';

  static ChannelState parse(List<int> bytes) {
    var body = bytes;
    if (body.length >= 4) {
      final len = (body[0] << 24) | (body[1] << 16) | (body[2] << 8) | body[3];
      if (len > 0 && body.length >= 4 + len) {
        body = body.sublist(4, 4 + len);
      }
    }
    final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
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
    );
  }
}
