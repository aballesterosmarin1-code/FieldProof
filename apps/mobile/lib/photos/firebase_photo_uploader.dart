import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:firebase_storage/firebase_storage.dart';

import 'photo_queue.dart';

/// [PhotoUploader] on Cloud Storage. The SDK uploads in resumable chunks and
/// resumes within an attempt; a new attempt starts the file again at the
/// same path.
final class FirebasePhotoUploader implements PhotoUploader {
  FirebasePhotoUploader(this._storage, this._firestore);

  final FirebaseStorage _storage;
  final FirebaseFirestore _firestore;

  /// Attempts before an `unauthorized` answer counts as a refusal.
  static const _unconfirmedAttempts = 3;

  @override
  Future<void> upload(PendingPhoto photo) async {
    try {
      await _storage
          .ref(photo.uploadPath)
          .putFile(
            File(photo.localPath),
            SettableMetadata(
              contentType: 'image/jpeg',
              customMetadata: {
                'questionId': photo.questionId,
                'uploadedBy': photo.uploaderUid,
              },
            ),
          );
    } on FirebaseException catch (e) {
      if (e.code != 'unauthorized') rethrow;
      // The rules accept a photo ID once, so a retry after an upload whose
      // acknowledgement was lost is refused too. The photo record shows
      // whether the server has it.
      final record = await _firestore
          .doc(
            'orgs/${photo.orgId}/inspections/${photo.inspectionId}'
            '/photos/${photo.photoId}',
          )
          .get(const GetOptions(source: Source.server));
      if (record.exists) return;
      // The function may still be processing it; refuse only after a few
      // attempts (the inspection was submitted or reassigned).
      if (photo.attempts < _unconfirmedAttempts) {
        throw const _Unconfirmed();
      }
      throw const PhotoUploadRefusedException('unauthorized');
    }
  }
}

final class _Unconfirmed implements Exception {
  const _Unconfirmed();

  @override
  String toString() => 'UploadUnconfirmed';
}
