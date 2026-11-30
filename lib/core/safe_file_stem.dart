import 'dart:convert';

import 'package:crypto/crypto.dart';

final RegExp _plainId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// The file-name stem for a song or video id.
///
/// Ids reach file names from outside the app too: a Listen Together guest's
/// track, an imported backup. One like `../../x` would put a file (or delete
/// one) outside the cache folder. A plain id (letters, digits, `_`, `-`, as
/// every YouTube id is) is used as it is, so existing cache files keep their
/// names; anything else becomes `h_` and the first 32 hex digits of its
/// SHA-256. The same rule is in TrackFetcher.kt and AuvyStreamLoader.swift.
String safeFileStem(String id) => _plainId.hasMatch(id)
    ? id
    : 'h_${sha256.convert(utf8.encode(id)).toString().substring(0, 32)}';
