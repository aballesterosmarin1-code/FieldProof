/// A handwritten sign-off, stored as the text value of a `signature` event.
///
/// Points are normalized to a 0–1000 grid on both axes, so the drawing does
/// not depend on the pad's size in pixels. The text form is
/// `x,y x,y …;x,y …` (strokes separated by `;`, points by spaces), which is
/// compact and can be size-limited by the security rules.
final class Signature {
  Signature(List<List<SignaturePoint>> strokes)
    : strokes = List.unmodifiable([
        for (final stroke in strokes)
          if (stroke.isNotEmpty) List<SignaturePoint>.unmodifiable(stroke),
      ]);

  /// Builds a signature from pad coordinates in a [width] × [height] box.
  /// Points outside the box are clamped to its edge.
  factory Signature.fromPad(
    List<List<(double, double)>> strokes, {
    required double width,
    required double height,
  }) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('The pad must have a positive size.');
    }
    int scale(double value, double size) =>
        (value / size * grid).round().clamp(0, grid);
    return Signature([
      for (final stroke in strokes)
        [
          for (final (x, y) in stroke)
            SignaturePoint(scale(x, width), scale(y, height)),
        ],
    ]);
  }

  /// Parses the stored text form. Throws [FormatException].
  factory Signature.decode(String text) {
    if (text.isEmpty) throw const FormatException('Empty signature.');
    final strokes = <List<SignaturePoint>>[];
    for (final strokeText in text.split(';')) {
      final points = <SignaturePoint>[];
      for (final pointText in strokeText.split(' ')) {
        final parts = pointText.split(',');
        final x = parts.length == 2 ? int.tryParse(parts[0]) : null;
        final y = parts.length == 2 ? int.tryParse(parts[1]) : null;
        if (x == null || y == null || x < 0 || x > grid || y < 0 || y > grid) {
          throw FormatException('Invalid signature point "$pointText".');
        }
        points.add(SignaturePoint(x, y));
      }
      strokes.add(points);
    }
    return Signature(strokes);
  }

  /// Size of the normalized grid.
  static const grid = 1000;

  /// Longest text form the rules accept.
  static const maxEncodedLength = 20000;

  final List<List<SignaturePoint>> strokes;

  /// Total number of points.
  int get pointCount => strokes.fold(0, (sum, s) => sum + s.length);

  /// Whether this looks like a real sign-off rather than a tap: at least
  /// [minPoints] points in total.
  bool isPlausible({int minPoints = 10}) => pointCount >= minPoints;

  /// The stored text form.
  String encode() => strokes
      .map((stroke) => stroke.map((p) => '${p.x},${p.y}').join(' '))
      .join(';');

  /// A copy with consecutive duplicate points removed and, if the text form
  /// is still too long, every other point dropped until it fits.
  Signature compact() {
    var current = Signature([
      for (final stroke in strokes)
        [
          for (var i = 0; i < stroke.length; i++)
            if (i == 0 || stroke[i] != stroke[i - 1]) stroke[i],
        ],
    ]);
    while (current.encode().length > maxEncodedLength) {
      current = Signature([
        for (final stroke in current.strokes)
          [
            for (var i = 0; i < stroke.length; i++)
              if (i.isEven || i == stroke.length - 1) stroke[i],
          ],
      ]);
    }
    return current;
  }
}

/// One point on the 0–1000 grid.
final class SignaturePoint {
  const SignaturePoint(this.x, this.y);

  final int x;
  final int y;

  @override
  bool operator ==(Object other) =>
      other is SignaturePoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => '($x, $y)';
}
