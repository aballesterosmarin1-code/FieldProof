import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:material_ui/material_ui.dart';

/// A box to sign in with a finger or stylus. Reports the drawing as pad
/// coordinates; the caller normalizes it with [Signature.fromPad].
class SignaturePad extends StatefulWidget {
  const SignaturePad({super.key, required this.onSave, this.height = 180});

  final void Function(Signature signature) onSave;
  final double height;

  @override
  State<SignaturePad> createState() => _SignaturePadState();
}

class _SignaturePadState extends State<SignaturePad> {
  final List<List<(double, double)>> _strokes = [];
  Size _size = Size.zero;

  void _add(Offset p) => setState(() => _strokes.last.add((p.dx, p.dy)));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: 'Signature box. Sign with your finger.',
          child: LayoutBuilder(
            builder: (context, constraints) {
              _size = Size(constraints.maxWidth, widget.height);
              // Raw pointer events record every point; the drag handlers
              // claim the gesture so strokes never scroll the page.
              return Listener(
                key: const Key('signature-pad'),
                onPointerDown: (e) => setState(
                  () =>
                      _strokes.add([(e.localPosition.dx, e.localPosition.dy)]),
                ),
                onPointerMove: (e) => _add(e.localPosition),
                child: GestureDetector(
                  onVerticalDragStart: (_) {},
                  onHorizontalDragStart: (_) {},
                  child: Container(
                    height: widget.height,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLowest,
                      border: Border.all(color: scheme.outline, width: 2),
                    ),
                    child: CustomPaint(
                      painter: StrokePainter(_strokes, scheme.onSurface),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: _strokes.isEmpty
                  ? null
                  : () => setState(_strokes.clear),
              child: const Text('Clear'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _strokes.isEmpty
                  ? null
                  : () {
                      widget.onSave(
                        Signature.fromPad(
                          _strokes,
                          width: _size.width,
                          height: _size.height,
                        ),
                      );
                      setState(_strokes.clear);
                    },
              child: const Text('Save signature'),
            ),
          ],
        ),
      ],
    );
  }
}

/// Paints pad strokes, or a stored [Signature] scaled to the box.
class StrokePainter extends CustomPainter {
  StrokePainter(this.strokes, this.color);

  /// Paints a normalized signature.
  factory StrokePainter.signature(Signature signature, Color color) =>
      _NormalizedPainter(signature, color);

  final List<List<(double, double)>> strokes;
  final Color color;

  Paint get _paint => Paint()
    ..color = color
    ..strokeWidth = 3
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = _paint;
    for (final stroke in strokes) {
      if (stroke.length == 1) {
        canvas.drawCircle(Offset(stroke[0].$1, stroke[0].$2), 1.5, paint);
        continue;
      }
      final path = Path()..moveTo(stroke[0].$1, stroke[0].$2);
      for (final (x, y) in stroke.skip(1)) {
        path.lineTo(x, y);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(StrokePainter oldDelegate) => true;
}

class _NormalizedPainter extends StrokePainter {
  _NormalizedPainter(this.signature, Color color) : super(const [], color);

  final Signature signature;

  @override
  void paint(Canvas canvas, Size size) {
    const grid = Signature.grid;
    final scaled = StrokePainter([
      for (final stroke in signature.strokes)
        [
          for (final p in stroke)
            (p.x / grid * size.width, p.y / grid * size.height),
        ],
    ], color);
    scaled.paint(canvas, size);
  }
}
