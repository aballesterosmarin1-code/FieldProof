import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:image_picker/image_picker.dart';

import 'photo_queue.dart';

/// [PhotoCapture] with the system camera. The picker scales and compresses
/// to JPEG on the device; location and other metadata are removed by the
/// server (`docs/photos/pipeline.md`), and the upload itself is never
/// readable.
final class ImagePickerCapture implements PhotoCapture {
  ImagePickerCapture([ImagePicker? picker]) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  @override
  Future<String?> capture() async {
    final file = await _picker.pickImage(
      source: ImageSource.camera,
      maxWidth: photoCaptureMaxSide.toDouble(),
      maxHeight: photoCaptureMaxSide.toDouble(),
      imageQuality: photoCaptureQuality,
      // No photo-library permission or metadata request on iOS.
      requestFullMetadata: false,
    );
    return file?.path;
  }
}
