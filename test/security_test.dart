import 'package:flutter_test/flutter_test.dart';
import 'package:offline_medical_assistant/core/security/password_hasher.dart';

void main() {
  group('PasswordHasher (PBKDF2-HMAC-SHA256)', () {
    test('createSalt returns distinct, non-empty salts', () {
      final a = PasswordHasher.createSalt();
      final b = PasswordHasher.createSalt();
      expect(a, isNotEmpty);
      expect(b, isNotEmpty);
      expect(a, isNot(equals(b)));
    });

    test('hash is deterministic for the same salt', () {
      final salt = PasswordHasher.createSalt();
      final h1 = PasswordHasher.hash('secret-password', salt);
      final h2 = PasswordHasher.hash('secret-password', salt);
      expect(h1, equals(h2));
      expect(h1, isNot(equals(PasswordHasher.hash('other', salt))));
    });

    test('different salts produce different hashes', () {
      final saltA = PasswordHasher.createSalt();
      final saltB = PasswordHasher.createSalt();
      expect(
        PasswordHasher.hash('secret', saltA),
        isNot(equals(PasswordHasher.hash('secret', saltB))),
      );
    });

    test('verify accepts the correct password and rejects wrong ones', () {
      final salt = PasswordHasher.createSalt();
      final hash = PasswordHasher.hash('correct-horse', salt);
      expect(PasswordHasher.verify('correct-horse', salt, hash), isTrue);
      expect(PasswordHasher.verify('wrong-horse', salt, hash), isFalse);
      expect(PasswordHasher.verify('', salt, hash), isFalse);
    });

    test('verify rejects a corrupted expected hash safely', () {
      final salt = PasswordHasher.createSalt();
      expect(
        PasswordHasher.verify('pw', salt, 'not-a-real-hash'),
        isFalse,
      );
    });
  });
}
