import 'package:cloud_functions/cloud_functions.dart';

import 'submission.dart';

List<String> _strings(Object? value) => [
  for (final v in value is List ? value : const []) '$v',
];

/// [SubmissionService] on the `submitInspection` callable.
final class FirebaseSubmissionService implements SubmissionService {
  FirebaseSubmissionService(this._functions);

  final FirebaseFunctions _functions;

  @override
  Future<SubmitResult> submit({
    required String inspectionId,
    required int revision,
  }) async {
    try {
      final response = await _functions
          .httpsCallable('submitInspection')
          .call<Map<String, Object?>>({
            'inspectionId': inspectionId,
            'revision': revision,
          });
      final data = response.data;
      return SubmitResult(
        result: '${data['result']}',
        reinspectionDue: data['reinspectionDue'] as String?,
        created: data['created'] == true,
      );
    } on FirebaseFunctionsException catch (error) {
      if (error.code == 'unavailable' || error.code == 'deadline-exceeded') {
        throw const SubmitRefused(SubmitRefusalReason.offline);
      }
      final details = error.details is Map
          ? Map<String, Object?>.from(error.details as Map)
          : const <String, Object?>{};
      throw SubmitRefused(
        SubmitRefusalReason.fromWire(details['reason']),
        missingRequired: _strings(details['missingRequired']),
        missingPhotos: _strings(details['missingPhotos']),
      );
    }
  }
}
