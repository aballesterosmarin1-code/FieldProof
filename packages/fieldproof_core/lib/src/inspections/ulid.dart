import 'dart:math';

/// Crockford base32 alphabet used by ULIDs (no I, L, O or U).
const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// A ULID: 26 Crockford base32 characters, 48-bit millisecond time followed
/// by 80 random bits. Kept identical to the pattern in `firestore.rules`.
final RegExp ulidPattern = RegExp(r'^[0-7][0-9A-HJKMNP-TV-Z]{25}$');

/// Generates ULIDs for client-created event IDs.
///
/// IDs from one generator sort in creation order even within the same
/// millisecond (the random part is incremented), so a device's own events
/// keep their order. The server never relies on this order: it orders
/// events by `receivedAt`.
final class UlidGenerator {
  UlidGenerator({DateTime Function()? clock, Random? random})
    : _clock = clock ?? DateTime.now,
      _random = random ?? Random.secure();

  final DateTime Function() _clock;
  final Random _random;

  int _lastTime = -1;
  List<int> _lastRandom = const [];

  /// The next ULID.
  String next() {
    var time = _clock().toUtc().millisecondsSinceEpoch;
    if (time < 0 || time >= 1 << 48) {
      throw StateError('Clock is outside the ULID time range.');
    }
    List<int> randomPart;
    if (time <= _lastTime) {
      // Same millisecond, or the clock went backwards: stay monotonic.
      time = _lastTime;
      randomPart = _increment(_lastRandom);
    } else {
      randomPart = [for (var i = 0; i < 16; i++) _random.nextInt(32)];
    }
    _lastTime = time;
    _lastRandom = randomPart;

    final buffer = StringBuffer();
    for (var shift = 45; shift >= 0; shift -= 5) {
      buffer.write(_alphabet[(time >> shift) & 31]);
    }
    for (final digit in randomPart) {
      buffer.write(_alphabet[digit]);
    }
    return buffer.toString();
  }

  static List<int> _increment(List<int> digits) {
    final next = [...digits];
    for (var i = next.length - 1; i >= 0; i--) {
      if (next[i] < 31) {
        next[i]++;
        return next;
      }
      next[i] = 0;
    }
    throw StateError('ULID random part overflowed within one millisecond.');
  }
}
