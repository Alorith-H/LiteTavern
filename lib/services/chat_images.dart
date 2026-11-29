// 相册图片进对话（v0.49.0）。
//
// 复制到 `conversations/images/`，消息里只留引用。发给支持看图的模型时，
// 按 OpenAI 兼容格式拼成 data URL；文字模型不带这一段。
import 'dart:convert';
import 'dart:io';

import '../models/chat_image.dart';

/// 图片怎么发给模型。
enum ImageInputMode {
  /// 按模型名判断（deepseek-flash 等会看图，GLM / Kimi / MiMo 预设默认不看）。
  auto,

  /// 总是把图片放进请求。
  on,

  /// 只在气泡里显示，请求里不带图片。
  off,
}

ImageInputMode imageInputModeFromName(String raw) => switch (raw) {
      'on' => ImageInputMode.on,
      'off' => ImageInputMode.off,
      _ => ImageInputMode.auto,
    };

/// 这个模型名是不是官方标过「能看图、只回文字」的一类。
///
/// DeepSeek-V4.1-Flash（`deepseek-flash`，以及已路由到它的 `deepseek-chat`）
/// 输入是文字和图片，输出只有文字。GLM / Kimi / MiMo 的现役文字预设返回 false。
bool modelLikelyAcceptsImages(String model) {
  final m = model.trim().toLowerCase();
  if (m.isEmpty) return false;
  if (m.contains('deepseek-flash') ||
      m.contains('deepseek-v4') ||
      m == 'deepseek-chat' ||
      m == 'deepseek-reasoner') {
    return true;
  }
  if (m.contains('gpt-4o') ||
      m.contains('gpt-4.1') ||
      m.startsWith('gpt-5') ||
      m.startsWith('gpt-6')) {
    return true;
  }
  if (m.startsWith('o1') || m.startsWith('o3') || m.startsWith('o4')) {
    return true;
  }
  if (m.contains('gemini') || m.contains('claude')) return true;
  // glm-4.6v / glm-4v / qwen-vl 这类名字才算能看图，避免误伤普通型号。
  if (m.contains('vision') ||
      m.contains('vl') ||
      RegExp(r'\d+v').hasMatch(m)) {
    return true;
  }
  return false;
}

bool shouldAttachImages({
  required String model,
  required ImageInputMode mode,
}) =>
    switch (mode) {
      ImageInputMode.on => true,
      ImageInputMode.off => false,
      ImageInputMode.auto => modelLikelyAcceptsImages(model),
    };

/// `data:image/jpeg;base64,...`
String imageDataUrl(String mime, List<int> bytes) =>
    'data:$mime;base64,${base64Encode(bytes)}';

class ChatImages {
  ChatImages._();

  static const int maxBytes = 2 * 1024 * 1024;

  static String? mimeForExtension(String ext) => switch (ext.toLowerCase()) {
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        'gif' => 'image/gif',
        'webp' => 'image/webp',
        _ => null,
      };

  /// 扩展名和文件头都对，且不超过 2MB，才复制进文档目录。
  static ChatImageRef? importBytes({
    required Directory docs,
    required String filename,
    required List<int> bytes,
    String? id,
  }) {
    final dot = filename.lastIndexOf('.');
    final ext = dot < 0 ? '' : filename.substring(dot + 1).toLowerCase();
    final mime = mimeForExtension(ext);
    if (mime == null || bytes.isEmpty || bytes.length > maxBytes) return null;
    if (!_magicOk(ext, bytes)) return null;
    final imageId = (id == null || id.isEmpty)
        ? DateTime.now().microsecondsSinceEpoch.toRadixString(36)
        : id;
    final safeExt = ext == 'jpeg' ? 'jpg' : ext;
    final relative = 'conversations/images/$imageId.$safeExt';
    final file = File(
      '${docs.path}${Platform.pathSeparator}${relative.replaceAll('/', Platform.pathSeparator)}',
    );
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
    return ChatImageRef(id: imageId, relativePath: relative, mime: mime);
  }

  /// 读出 data URL。文件丢了或过大就返回 null，调用方跳过这张图。
  static String? dataUrlOf(Directory docs, ChatImageRef image) {
    if (image.relativePath.contains('..')) return null;
    final file = File(
      '${docs.path}${Platform.pathSeparator}'
      '${image.relativePath.replaceAll('/', Platform.pathSeparator)}',
    );
    if (!file.existsSync()) return null;
    final bytes = file.readAsBytesSync();
    if (bytes.isEmpty || bytes.length > maxBytes) return null;
    return imageDataUrl(image.mime, bytes);
  }

  static bool _magicOk(String ext, List<int> bytes) {
    bool starts(List<int> sig) {
      if (bytes.length < sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (bytes[i] != sig[i]) return false;
      }
      return true;
    }

    switch (ext) {
      case 'jpg':
      case 'jpeg':
        return starts(const [0xFF, 0xD8, 0xFF]);
      case 'png':
        return starts(const [0x89, 0x50, 0x4E, 0x47]);
      case 'gif':
        return starts(const [0x47, 0x49, 0x46, 0x38]);
      case 'webp':
        return bytes.length > 12 &&
            starts(const [0x52, 0x49, 0x46, 0x46]) &&
            bytes[8] == 0x57 &&
            bytes[9] == 0x45 &&
            bytes[10] == 0x42 &&
            bytes[11] == 0x50;
      default:
        return false;
    }
  }
}
