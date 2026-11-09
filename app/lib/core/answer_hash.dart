import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Mirrors the server's `cell_hash`: first 16 hex chars of
/// SHA-256("{salt}:{index}:{LETTER}").
String cellHash(String salt, int index, String letter) {
  final digest = sha256.convert(utf8.encode('$salt:$index:${letter.toUpperCase()}'));
  return digest.toString().substring(0, 16);
}

bool letterMatches(String salt, int index, String letter, String? expectedHash) =>
    expectedHash != null && letter.isNotEmpty && cellHash(salt, index, letter) == expectedHash;

const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

/// Offline fallback for Reveal when the server can't be reached: finds the
/// single character whose hash matches.
String? solveCellOffline(String salt, int index, String? expectedHash) {
  if (expectedHash == null) return null;
  for (final ch in _alphabet.split('')) {
    if (cellHash(salt, index, ch) == expectedHash) return ch;
  }
  return null;
}
