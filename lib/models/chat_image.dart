/// 聊天里附上的一张本地图片（v0.49.0）。
///
/// 字节存在 `conversations/images/`，消息 JSON 只记相对路径，
/// 所以整库备份会把图一起带走。
class ChatImageRef {
  const ChatImageRef({
    required this.id,
    required this.relativePath,
    required this.mime,
  });

  final String id;

  /// 相对文档目录，例如 `conversations/images/abc.jpg`。
  final String relativePath;

  /// `image/jpeg` / `image/png` / `image/gif` / `image/webp`。
  final String mime;

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': relativePath,
        'mime': mime,
      };

  static ChatImageRef? tryParse(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString();
    final path = (json['path'] ?? '').toString();
    final mime = (json['mime'] ?? '').toString();
    if (id.isEmpty || path.isEmpty || mime.isEmpty) return null;
    if (path.contains('..') || path.startsWith('/') || path.contains('\\')) {
      return null;
    }
    return ChatImageRef(id: id, relativePath: path, mime: mime);
  }

  static List<ChatImageRef> listFromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <ChatImageRef>[];
    for (final item in raw) {
      if (item is Map) {
        final image = tryParse(Map<String, dynamic>.from(item));
        if (image != null) out.add(image);
      }
    }
    return out;
  }
}
