import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

/// The public half of the key that signs Auvy's desktop updates: the
/// uncompressed P-256 point (`04 || X || Y`) as 130 hex characters, printed by
/// `tool/make_update_signing_key.sh --public`. Never change it: installed
/// copies only accept updates signed by this key (an empty value refuses
/// every update).
///
/// Why: the Windows app installs updates without asking. The release's
/// `.sha256` only proves the download is intact, and the installer's
/// VersionInfo can say anything, so whoever controlled the GitHub release or
/// the Worker could otherwise have every Windows copy run their file. With
/// this, only a file signed by the release key (kept on the publishing Mac,
/// never in the repo) is installed.
const String kUpdateSigningPublicKeyHex =
    '04f5e3aec55eda18f3e7c51f548d5dd00c5e1596970ae2d8be9a1253336f97de8dc14a5890b8505e88df2b24a8c1e1c4420300eecf104b5e3d63cd5b75bf834446';

/// Signatures are tiny (a DER ECDSA signature is at most 72 bytes; base64
/// ~100); anything bigger is not one.
const int kMaxSignatureAssetBytes = 1024;

class UpdateSignature {
  UpdateSignature._();

  /// Whether [file] carries a valid signature [signatureText] (base64 of the
  /// DER signature `openssl dgst -sha256 -sign` writes) by the key
  /// [publicKeyHex] (defaults to the pinned one). Never throws: anything
  /// malformed is simply not a valid signature.
  static Future<bool> verifyFile(
    File file,
    String signatureText, {
    String publicKeyHex = kUpdateSigningPublicKeyHex,
  }) async {
    try {
      final digest = await sha256.bind(file.openRead()).first;
      return verifyDigest(
        Uint8List.fromList(digest.bytes),
        signatureText,
        publicKeyHex: publicKeyHex,
      );
    } catch (_) {
      return false;
    }
  }

  /// [verifyFile] for an already computed SHA-256 [digest].
  static bool verifyDigest(
    Uint8List digest,
    String signatureText, {
    String publicKeyHex = kUpdateSigningPublicKeyHex,
  }) {
    try {
      if (digest.length != 32) return false;
      final key = _publicKey(publicKeyHex);
      if (key == null) return false;
      final text = signatureText.trim();
      if (text.isEmpty || text.length > kMaxSignatureAssetBytes) return false;
      final sig = _parseDer(base64.decode(text));
      if (sig == null) return false;
      // No digest in the signer: [digest] already is SHA-256 of the file,
      // exactly what `openssl dgst -sha256 -sign` signed.
      final verifier = ECDSASigner()..init(false, PublicKeyParameter<ECPublicKey>(key));
      return verifier.verifySignature(digest, sig);
    } catch (_) {
      return false;
    }
  }

  static ECPublicKey? _publicKey(String hex) {
    if (!RegExp(r'^04[0-9a-f]{128}$').hasMatch(hex)) return null;
    final bytes = Uint8List(65);
    for (var i = 0; i < 65; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    final params = ECCurve_prime256v1();
    final q = params.curve.decodePoint(bytes);
    // decodePoint checks the point is on the curve; infinity is no key.
    if (q == null || q.isInfinity) return null;
    return ECPublicKey(q, params);
  }

  /// Strict DER: SEQUENCE { INTEGER r, INTEGER s } with short-form lengths
  /// (a P-256 signature never needs more), minimal integers, nothing after.
  static ECSignature? _parseDer(List<int> der) {
    var i = 0;
    int? byte() => i < der.length ? der[i++] : null;
    if (byte() != 0x30) return null;
    final seqLen = byte();
    if (seqLen == null || seqLen > 0x7f || seqLen != der.length - 2) return null;
    BigInt? integer() {
      if (byte() != 0x02) return null;
      final len = byte();
      if (len == null || len == 0 || len > 33 || i + len > der.length) return null;
      final body = der.sublist(i, i + len);
      i += len;
      if (body[0] & 0x80 != 0) return null; // negative
      if (len > 1 && body[0] == 0 && body[1] & 0x80 == 0) return null; // not minimal
      var v = BigInt.zero;
      for (final b in body) {
        v = (v << 8) | BigInt.from(b);
      }
      return v;
    }

    final r = integer();
    final s = integer();
    if (r == null || s == null || i != der.length) return null;
    return ECSignature(r, s);
  }
}
