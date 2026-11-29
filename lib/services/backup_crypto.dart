// 备份加密（v0.48.0）。
//
// 外层是自定义信封，内层仍是原来的 zip。这样：
// - 没设密码的备份跟以前一样，是普通 zip，旧版本也能打开；
// - 设了密码的备份不以 PK 开头，解压软件打不开，必须用密码解出内层 zip。
//
// 算法：PBKDF2-HMAC-SHA256 派生 256 位密钥，AES-GCM 加密。
// 迭代次数写在文件头里，打开时按文件头走，不靠当前默认值。
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 加密 / 解密失败（文案可直接给用户看）。
class BackupSealException implements Exception {
  const BackupSealException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 把整库 zip 封进密码信封，或从信封里取出 zip。
class BackupSeal {
  BackupSeal._();

  /// 文件头魔数：`LTB` + 版本字节 `1`。
  static const List<int> magic = [0x4C, 0x54, 0x42, 0x31];

  static const int kdfPbkdf2Sha256 = 1;

  /// 出厂默认。测试可以传更小的次数，避免用例跑太久。
  static const int defaultIterations = 120000;

  /// 低于这个次数的文件拒绝打开，避免被人把迭代次数改成 1。
  static const int minIterations = 1000;

  /// 高于这个次数的文件拒绝打开，避免恶意包把解密拖死。
  static const int maxIterations = 500000;

  static const int saltLength = 16;
  static const int nonceLength = 12;
  static const int macLength = 16;

  static final AesGcm _aes = AesGcm.with256bits();

  /// 以 `LTB` 开头即视为加密备份（含本应用还不认识的后续版本）。
  static bool looksSealed(List<int> bytes) {
    if (bytes.length < 4) return false;
    return bytes[0] == 0x4C && bytes[1] == 0x54 && bytes[2] == 0x42;
  }

  /// 当前代码能解的版本（第 4 字节是 `1`）。
  static bool isSupported(List<int> bytes) =>
      looksSealed(bytes) && bytes[3] == 0x31;

  static Uint8List randomBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256), growable: false),
    );
  }

  /// 加密 [plain]（通常是未加密的备份 zip）。
  static Future<Uint8List> seal(
    Uint8List plain, {
    required String password,
    int iterations = defaultIterations,
    Uint8List? salt,
    Uint8List? nonce,
  }) async {
    final pass = _checkPassword(password);
    if (iterations < minIterations || iterations > maxIterations) {
      throw const BackupSealException('加密参数不正确');
    }
    final saltBytes = salt ?? randomBytes(saltLength);
    final nonceBytes = nonce ?? randomBytes(nonceLength);
    if (saltBytes.length != saltLength || nonceBytes.length != nonceLength) {
      throw const BackupSealException('加密参数不正确');
    }
    final box = await _aes.encrypt(
      plain,
      secretKey: await _derive(pass, saltBytes, iterations),
      nonce: nonceBytes,
    );
    final mac = box.mac.bytes;
    if (mac.length != macLength) {
      throw const BackupSealException('加密失败');
    }
    final out = BytesBuilder(copy: false);
    out.add(magic);
    out.addByte(kdfPbkdf2Sha256);
    out.add(_u32(iterations));
    out.addByte(saltBytes.length);
    out.add(saltBytes);
    out.addByte(nonceBytes.length);
    out.add(nonceBytes);
    out.addByte(mac.length);
    out.add(mac);
    out.add(box.cipherText);
    return out.toBytes();
  }

  /// 解开信封，返回内层 zip 字节。密码错或文件被改过都会失败。
  static Future<Uint8List> open(
    Uint8List sealed, {
    required String password,
    int maxCipherBytes = 1024 * 1024 * 1024,
  }) async {
    if (!looksSealed(sealed)) {
      throw const BackupSealException('这不是加密备份');
    }
    if (!isSupported(sealed)) {
      throw const BackupSealException('这份备份的加密格式太新，当前版本打不开');
    }
    if (sealed.length > maxCipherBytes) {
      throw const BackupSealException('这份备份太大，已拒绝打开');
    }
    final pass = _checkPassword(password);
    final header = _readHeader(sealed);
    final cipher = sealed.sublist(header.cipherOffset);
    try {
      final clear = await _aes.decrypt(
        SecretBox(
          cipher,
          nonce: header.nonce,
          mac: Mac(header.mac),
        ),
        secretKey: await _derive(pass, header.salt, header.iterations),
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const BackupSealException('密码不对，或者文件已损坏');
    } on BackupSealException {
      rethrow;
    } catch (_) {
      throw const BackupSealException('密码不对，或者文件已损坏');
    }
  }

  static String _checkPassword(String password) {
    if (password.isEmpty) {
      throw const BackupSealException('请输入密码');
    }
    if (password.length < 4) {
      throw const BackupSealException('密码至少 4 位');
    }
    if (password.length > 200) {
      throw const BackupSealException('密码太长');
    }
    return password;
  }

  static Future<SecretKey> _derive(
    String password,
    List<int> salt,
    int iterations,
  ) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(password: password, nonce: salt);
  }

  static _SealHeader _readHeader(Uint8List bytes) {
    // magic(4) + kdf(1) + iterations(4) + saltLen(1) = 10，后面还有盐。
    if (bytes.length < 10) {
      throw const BackupSealException('加密备份不完整，可能传输出了问题');
    }
    final kdf = bytes[4];
    if (kdf != kdfPbkdf2Sha256) {
      throw const BackupSealException('这份备份的加密方式当前版本不支持');
    }
    final iterations = _readU32(bytes, 5);
    if (iterations < minIterations || iterations > maxIterations) {
      throw const BackupSealException('这份备份的加密参数异常，已拒绝打开');
    }
    var offset = 9;
    final saltLen = bytes[offset];
    offset += 1;
    if (saltLen != saltLength || offset + saltLen > bytes.length) {
      throw const BackupSealException('加密备份不完整，可能传输出了问题');
    }
    final salt = bytes.sublist(offset, offset + saltLen);
    offset += saltLen;
    if (offset >= bytes.length) {
      throw const BackupSealException('加密备份不完整，可能传输出了问题');
    }
    final nonceLen = bytes[offset];
    offset += 1;
    if (nonceLen != nonceLength || offset + nonceLen > bytes.length) {
      throw const BackupSealException('加密备份不完整，可能传输出了问题');
    }
    final nonce = bytes.sublist(offset, offset + nonceLen);
    offset += nonceLen;
    if (offset >= bytes.length) {
      throw const BackupSealException('加密备份不完整，可能传输出了问题');
    }
    final macLen = bytes[offset];
    offset += 1;
    if (macLen != macLength || offset + macLen > bytes.length) {
      throw const BackupSealException('加密备份不完整，可能传输出了问题');
    }
    final mac = bytes.sublist(offset, offset + macLen);
    offset += macLen;
    if (offset >= bytes.length) {
      throw const BackupSealException('加密备份不完整，可能传输出了问题');
    }
    return _SealHeader(
      iterations: iterations,
      salt: salt,
      nonce: nonce,
      mac: mac,
      cipherOffset: offset,
    );
  }

  static Uint8List _u32(int value) => Uint8List(4)
    ..[0] = (value >> 24) & 0xff
    ..[1] = (value >> 16) & 0xff
    ..[2] = (value >> 8) & 0xff
    ..[3] = value & 0xff;

  static int _readU32(Uint8List bytes, int offset) =>
      (bytes[offset] << 24) |
      (bytes[offset + 1] << 16) |
      (bytes[offset + 2] << 8) |
      bytes[offset + 3];
}

class _SealHeader {
  const _SealHeader({
    required this.iterations,
    required this.salt,
    required this.nonce,
    required this.mac,
    required this.cipherOffset,
  });

  final int iterations;
  final List<int> salt;
  final List<int> nonce;
  final List<int> mac;
  final int cipherOffset;
}
