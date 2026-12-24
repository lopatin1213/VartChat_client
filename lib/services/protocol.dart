import 'dart:typed_data';
import 'dart:convert';

class Protocol {
  static const int MIN_PROTO_VERSION = 3;
  static const int CURRENT_PROTO_VERSION = 10;

  static const int HANDSHAKE_OK = 0x00;
  static const int HANDSHAKE_REJECT = 0xFF;

  static const int MSG_TYPE_USER = 0x01;
  static const int MSG_TYPE_SYSTEM = 0x02;
  static const int MSG_TYPE_COMMAND = 0x03;
  static const int MSG_TYPE_AUTH = 0x04;
  static const int MSG_TYPE_DELETE = 0x05;
  static const int MSG_TYPE_LOGOUT = 0x06;
  static const int MSG_TYPE_READ = 0x07;
  static const int MSG_TYPE_EDIT = 0x08;
  static const int MSG_TYPE_TYPING = 0x09;
  static const int MSG_TYPE_SECURE_COMMAND = 0x0A;
  static const int MSG_TYPE_REACTION = 0x0B;
  static const int MSG_TYPE_INVALIDATE_CACHE = 0x0C;
  static const int MSG_TYPE_GROUP_STATE = 0x0D;
  static const int MSG_TYPE_DELETE_BATCH = 0x0E;
  static const int MSG_TYPE_CHANNEL_STATE = 0x0F;

  static const int LOGOUT_TYPE_EXIT = 0;
  static const int LOGOUT_TYPE_DELETE_ACCOUNT = 1;
  static const int LOGOUT_TYPE_KILL_SESSION = 2;

  static const int MSG_KIND_PERSONAL = 1;
  static const int MSG_KIND_GROUP = 2;
  static const int MSG_KIND_CHANNEL = 3;

  static const int MSG_DELETE_FOR_ALL = 0;
  static const int MSG_DELETE_FOR_ME = 1;

  static Uint8List buildEncryptedAuthPacket(Uint8List nonce, Uint8List encrypted, bool isBackground) {
    final totalLen = 1 + 12 + 4 + encrypted.length + 1;
    final packet = Uint8List(totalLen);
    var offset = 0;
    packet[offset++] = MSG_TYPE_AUTH;
    packet.setAll(offset, nonce);
    offset += 12;
    _writeUint32(packet, offset, encrypted.length);
    offset += 4;
    packet.setAll(offset, encrypted);
    offset += encrypted.length;
    packet[offset] = isBackground ? 1 : 0;
    return packet;
  }

  static Uint8List buildEncryptedLogoutPacket(Uint8List nonce, Uint8List encrypted) {
    final totalLen = 1 + 12 + 4 + encrypted.length;
    final packet = Uint8List(totalLen);
    var offset = 0;
    packet[offset++] = MSG_TYPE_LOGOUT;
    packet.setAll(offset, nonce);
    offset += 12;
    _writeUint32(packet, offset, encrypted.length);
    offset += 4;
    packet.setAll(offset, encrypted);
    return packet;
  }

  static Uint8List buildUserPacket(
      String sender,
      String recipient,
      Uint8List encrypted,
      Uint8List nonce,
      int timestamp,
      int clientMsgId,
      {int replyToId = 0}) {
    final senderBytes = Uint8List.fromList(utf8.encode(sender));
    final recipientBytes = Uint8List.fromList(utf8.encode(recipient));
    final totalLen = 1 + 4 + senderBytes.length + 4 + recipientBytes.length + 12 + 4 + encrypted.length + 8 + 8 + 8;
    final packet = Uint8List(totalLen);
    var offset = 0;
    packet[offset++] = MSG_TYPE_USER;
    _writeUint32(packet, offset, senderBytes.length);
    offset += 4;
    packet.setAll(offset, senderBytes);
    offset += senderBytes.length;
    _writeUint32(packet, offset, recipientBytes.length);
    offset += 4;
    packet.setAll(offset, recipientBytes);
    offset += recipientBytes.length;
    packet.setAll(offset, nonce);
    offset += 12;
    _writeUint32(packet, offset, encrypted.length);
    offset += 4;
    packet.setAll(offset, encrypted);
    offset += encrypted.length;
    final tsBytes = Uint8List(8);
    ByteData.sublistView(tsBytes).setInt64(0, timestamp, Endian.big);
    packet.setAll(offset, tsBytes);
    offset += 8;
    final idBytes = Uint8List(8);
    ByteData.sublistView(idBytes).setInt64(0, clientMsgId, Endian.big);
    packet.setAll(offset, idBytes);
    offset += 8;
    final replyBytes = Uint8List(8);
    ByteData.sublistView(replyBytes).setInt64(0, replyToId, Endian.big);
    packet.setAll(offset, replyBytes);
    return packet;
  }

  static ({
  String sender, String recipient, Uint8List encrypted, Uint8List nonce, int timestamp,
  int msgId, int replyToId, bool flagMe, bool flagAny, int? views, bool edited, int clientMsgId,
  }) parseUserPacket(Uint8List payload) {
    var offset = 0;
    final senderLen = _readUint32(payload, offset); offset += 4;
    final sender = utf8.decode(payload.sublist(offset, offset + senderLen)); offset += senderLen;
    final recipientLen = _readUint32(payload, offset); offset += 4;
    final recipient = utf8.decode(payload.sublist(offset, offset + recipientLen)); offset += recipientLen;
    final nonce = payload.sublist(offset, offset + 12); offset += 12;
    final encLen = _readUint32(payload, offset); offset += 4;
    final encrypted = payload.sublist(offset, offset + encLen); offset += encLen;
    final tsBytes = payload.sublist(offset, offset + 8);
    final timestamp = ByteData.sublistView(tsBytes).getInt64(0, Endian.big); offset += 8;

    int msgId = 0;
    if (payload.length >= offset + 8) { msgId = ByteData.sublistView(payload, offset, offset + 8).getInt64(0, Endian.big); offset += 8; }
    int replyToId = 0;
    if (payload.length >= offset + 8) { replyToId = ByteData.sublistView(payload, offset, offset + 8).getInt64(0, Endian.big); offset += 8; }
    bool flagMe = false;
    if (payload.length >= offset + 1) { flagMe = payload[offset] != 0; offset += 1; }
    bool flagAny = false;
    if (payload.length >= offset + 1) { flagAny = payload[offset] != 0; offset += 1; }
    int? views;
    if (payload.length >= offset + 4) { views = ByteData.sublistView(payload, offset, offset + 4).getUint32(0, Endian.big); offset += 4; }
    bool edited = false;
    if (payload.length >= offset + 1) { edited = payload[offset] != 0; offset += 1; }

    int clientMsgId = 0;
    if (payload.length >= offset + 8) { clientMsgId = ByteData.sublistView(payload, offset, offset + 8).getInt64(0, Endian.big); offset += 8; }

    return (
    sender: sender, recipient: recipient, encrypted: encrypted, nonce: nonce, timestamp: timestamp,
    msgId: msgId, replyToId: replyToId, flagMe: flagMe, flagAny: flagAny, views: views, edited: edited, clientMsgId: clientMsgId,
    );
  }

  static Uint8List buildEditPacket(int msgId, int kind, Uint8List nonce, Uint8List encrypted) {
    final totalLen = 1 + 8 + 1 + 12 + 4 + encrypted.length;
    final packet = Uint8List(totalLen);
    var offset = 0;
    packet[offset++] = MSG_TYPE_EDIT;
    ByteData.sublistView(packet, offset, offset + 8).setInt64(0, msgId, Endian.big); offset += 8;
    packet[offset++] = kind;
    packet.setAll(offset, nonce); offset += 12;
    _writeUint32(packet, offset, encrypted.length); offset += 4;
    packet.setAll(offset, encrypted);
    return packet;
  }

  static Uint8List buildReactionPacket(int msgId, int kind, String symbol) {
    final symBytes = Uint8List.fromList(utf8.encode(symbol));
    final totalLen = 1 + 8 + 1 + 4 + symBytes.length;
    final packet = Uint8List(totalLen);
    var offset = 0;
    packet[offset++] = MSG_TYPE_REACTION;
    ByteData.sublistView(packet, offset, offset + 8).setInt64(0, msgId, Endian.big); offset += 8;
    packet[offset++] = kind;
    _writeUint32(packet, offset, symBytes.length); offset += 4;
    packet.setAll(offset, symBytes);
    return packet;
  }

  static ({int msgId, int kind, String symbol, int count, String who}) parseReactionPacket(Uint8List payload) {
    var offset = 0;
    final msgId = ByteData.sublistView(payload, offset, offset + 8).getInt64(0, Endian.big); offset += 8;
    final kind = payload[offset]; offset += 1;
    final symLen = _readUint32(payload, offset); offset += 4;
    final symbol = utf8.decode(payload.sublist(offset, offset + symLen), allowMalformed: true); offset += symLen;
    final count = _readUint32(payload, offset); offset += 4;
    final whoLen = _readUint32(payload, offset); offset += 4;
    final who = utf8.decode(payload.sublist(offset, offset + whoLen), allowMalformed: true);

    return (msgId: msgId, kind: kind, symbol: symbol, count: count, who: who);
  }

  static Uint8List buildDeleteChatPacket(int kind, String name, {int type = 0}) {
    final nameBytes = Uint8List.fromList(utf8.encode(name));
    final totalLen = 1 + 8 + 1 + 1 + 4 + nameBytes.length;
    final packet = Uint8List(totalLen);
    var offset = 0;
    packet[offset++] = MSG_TYPE_DELETE;
    ByteData.sublistView(packet, offset, offset + 8).setInt64(0, 0, Endian.big);
    offset += 8;
    packet[offset++] = kind;
    packet[offset++] = type;
    _writeUint32(packet, offset, nameBytes.length);
    offset += 4;
    packet.setAll(offset, nameBytes);
    return packet;
  }

  static Uint8List buildDeletePacket(int msgId, int kind, {int type = 0}) {
    final size = (type == 0) ? 10 : 11;
    final packet = Uint8List(size);
    packet[0] = MSG_TYPE_DELETE;
    ByteData.sublistView(packet, 1, 9).setInt64(0, msgId, Endian.big);
    packet[9] = kind;
    if (type != 0) packet[10] = type;
    return packet;
  }

  static Uint8List buildDeleteBatchPacket(
      int kind, List<int> msgIds, {int type = 0}) {
    final ids = msgIds.where((id) => id != 0).toList();
    final size = 1 + 1 + 1 + 2 + ids.length * 8;
    final packet = Uint8List(size);
    var off = 0;
    packet[off++] = MSG_TYPE_DELETE_BATCH;
    packet[off++] = kind;
    packet[off++] = type;
    packet[off++] = (ids.length >> 8) & 0xFF;
    packet[off++] = ids.length & 0xFF;
    for (final id in ids) {
      ByteData.sublistView(packet, off, off + 8).setInt64(0, id, Endian.big);
      off += 8;
    }
    return packet;
  }

  static Uint8List buildReadPacket(List<({int kind, int msgId})> items) {
    final size = 1 + 2 + items.length * 9;
    final packet = Uint8List(size);
    var off = 0;
    packet[off++] = MSG_TYPE_READ;
    packet[off++] = (items.length >> 8) & 0xFF;
    packet[off++] = items.length & 0xFF;
    for (final it in items) {
      packet[off++] = it.kind;
      ByteData.sublistView(packet, off, off + 8).setInt64(0, it.msgId, Endian.big);
      off += 8;
    }
    return packet;
  }

  static List<({int kind, int msgId})> parseReadPacket(Uint8List payload) {
    if (payload.length < 2) return [];
    final count = (payload[0] << 8) | payload[1];
    if (payload.length < 2 + count * 9) return [];
    final out = <({int kind, int msgId})>[];
    for (var i = 0; i < count; i++) {
      final off = 2 + i * 9;
      final kind = payload[off];
      final msgId = ByteData.sublistView(payload, off + 1, off + 9).getInt64(0, Endian.big);
      out.add((kind: kind, msgId: msgId));
    }
    return out;
  }

  static Uint8List buildStringPacket(int type, String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final packet = Uint8List(1 + 4 + bytes.length);
    packet[0] = type;
    _writeUint32(packet, 1, bytes.length);
    packet.setAll(5, bytes);
    return packet;
  }

  static Uint8List buildTypingPacket(int kind, String sender, String recipient) {
    final senderBytes = Uint8List.fromList(utf8.encode(sender));
    final recipientBytes = Uint8List.fromList(utf8.encode(recipient));
    final totalLen = 1 + 1 + 4 + senderBytes.length + 4 + recipientBytes.length;
    final packet = Uint8List(totalLen);
    var offset = 0;
    packet[offset++] = MSG_TYPE_TYPING;
    packet[offset++] = kind;
    _writeUint32(packet, offset, senderBytes.length);
    offset += 4;
    packet.setAll(offset, senderBytes);
    offset += senderBytes.length;
    _writeUint32(packet, offset, recipientBytes.length);
    offset += 4;
    packet.setAll(offset, recipientBytes);
    return packet;
  }

  static ({int kind, String sender, String recipient}) parseTypingPacket(Uint8List payload) {
    if (payload.length < 1 + 4 + 4) {
      return (kind: 0, sender: '', recipient: '');
    }
    var offset = 0;
    final kind = payload[offset]; offset += 1;
    final senderLen = _readUint32(payload, offset); offset += 4;
    final sender = utf8.decode(payload.sublist(offset, offset + senderLen), allowMalformed: true); offset += senderLen;
    final recipLen = _readUint32(payload, offset); offset += 4;
    final recipient = utf8.decode(payload.sublist(offset, offset + recipLen), allowMalformed: true);
    return (kind: kind, sender: sender, recipient: recipient);
  }

  static String readString(Uint8List data, int offset) {
    final len = _readUint32(data, offset);
    final bytes = data.sublist(offset + 4, offset + 4 + len);
    return utf8.decode(bytes);
  }

  static ({int type, Uint8List payload}) parsePacket(Uint8List packet) {
    if (packet.isEmpty) throw Exception('Empty packet');
    final type = packet[0];
    final payload = Uint8List.sublistView(packet, 1);
    return (type: type, payload: payload);
  }

  static String parseLogoutFromServer(Uint8List payload) {
    if (payload.length < 4) return 'Сессия завершена';
    final len = _readUint32(payload, 0);
    if (payload.length < 4 + len) return 'Сессия завершена';
    return utf8.decode(payload.sublist(4, 4 + len), allowMalformed: true);
  }

  static ({bool ok, int? agreedVersion, Uint8List? serverKey, String? reason}) parseHandshakeResponse(Uint8List data) {
    if (data.isEmpty) return (ok: false, agreedVersion: null, serverKey: null, reason: 'Пустой ответ');
    if (data[0] == HANDSHAKE_OK) {
      if (data.length < 3 + 32) return (ok: false, agreedVersion: null, serverKey: null, reason: 'Обрезан OK-ответ');
      final agreed = (data[1] << 8) | data[2];
      final key = data.sublist(3, 3 + 32);
      return (ok: true, agreedVersion: agreed, serverKey: key, reason: null);
    }
    if (data[0] == HANDSHAKE_REJECT) {
      if (data.length < 5) return (ok: false, agreedVersion: null, serverKey: null, reason: 'Несовместимая версия');
      final len = (data[1] << 24) | (data[2] << 16) | (data[3] << 8) | data[4];
      final reason = len > 0 && data.length >= 5 + len ? utf8.decode(data.sublist(5, 5 + len), allowMalformed: true) : 'Несовместимая версия';
      return (ok: false, agreedVersion: null, serverKey: null, reason: reason);
    }
    return (ok: false, agreedVersion: null, serverKey: null, reason: 'Неизвестный ответ');
  }

  static Uint8List buildHandshakeHello(Uint8List publicKey) {
    if (publicKey.length != 32) throw ArgumentError('Public key must be 32 bytes');
    final packet = Uint8List(2 + 32);
    packet[0] = (CURRENT_PROTO_VERSION >> 8) & 0xFF;
    packet[1] = CURRENT_PROTO_VERSION & 0xFF;
    packet.setAll(2, publicKey);
    return packet;
  }

  static int _readUint32(Uint8List data, int offset) {
    return (data[offset] << 24) | (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];
  }

  static void _writeUint32(Uint8List data, int offset, int value) {
    data[offset] = (value >> 24) & 0xFF;
    data[offset + 1] = (value >> 16) & 0xFF;
    data[offset + 2] = (value >> 8) & 0xFF;
    data[offset + 3] = value & 0xFF;
  }
}