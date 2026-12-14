import 'dart:typed_data';
import 'package:archive/archive.dart';

/// Thrown when decompressing an archive entry exceeds its allowed byte budget,
/// even if the untrusted ZIP header claimed a smaller uncompressed size.
class ArchiveSizeLimitException implements Exception {
  final int maxBytes;
  const ArchiveSizeLimitException(this.maxBytes);

  @override
  String toString() => 'ArchiveSizeLimitException(maxBytes: $maxBytes)';
}

/// An [OutputMemoryStream] that refuses to allocate or write more than
/// [maxBytes] of actual decompressed data.
///
/// Checking `ArchiveFile.size` alone trusts the ZIP header, which a crafted
/// archive (ZIP bomb) can spoof. Passing this stream to
/// `ArchiveFile.writeContent` enforces the cap on every byte and LZ77
/// back-reference emitted by the inflater.
class BoundedOutputMemoryStream extends OutputMemoryStream {
  final int maxBytes;

  BoundedOutputMemoryStream({required this.maxBytes, super.size})
      : super();

  void _check(int additional) {
    if (additional < 0 || length + additional > maxBytes) {
      throw ArchiveSizeLimitException(maxBytes);
    }
  }

  @override
  void reserve(int total) {
    if (total > maxBytes) {
      throw ArchiveSizeLimitException(maxBytes);
    }
    super.reserve(total);
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final n = length ?? bytes.length;
    _check(n);
    super.writeBytes(bytes, length: n);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _check(count);
    super.writeBackReference(distance, count);
  }
}

/// Decompresses [entry] into memory while enforcing a hard cap of [maxBytes]
/// on the actual inflated output. Returns `null` if the header or actual stream
/// exceeds [maxBytes], or the entry can't be inflated.
Uint8List? readArchiveFileBounded(ArchiveFile entry, {required int maxBytes}) {
  if (maxBytes <= 0) return null;
  // Fast reject when the header already claims more than allowed.
  if (entry.size > maxBytes) return null;
  final initial = entry.size > 0 && entry.size < OutputMemoryStream.defaultBufferSize
      ? entry.size
      : OutputMemoryStream.defaultBufferSize;
  final out = BoundedOutputMemoryStream(maxBytes: maxBytes, size: initial);
  try {
    entry.writeContent(out);
    return out.getBytes();
  } on ArchiveSizeLimitException {
    return null;
  } catch (e) {
    // A corrupt entry, or one that inflates past its own header (the archive
    // package's own limit): skip it like an oversized one. Rethrown, it failed
    // a whole multi-file import over one bad entry.
    print('WARN: archive entry "${entry.name}" unreadable: $e');
    return null;
  }
}
