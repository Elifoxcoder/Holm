// The account and relay code against values made by Holm.Core (C#): AccountKeys.Derive, AccountVault, an identity
// section as Holm on the PC seals it, and ShareCode's key and relay token.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:holm_mobile/app_state.dart';
import 'package:holm_mobile/net/account.dart';
import 'package:holm_mobile/net/crypto.dart';
import 'package:holm_mobile/net/friends.dart';
import 'package:holm_mobile/net/relay.dart';
import 'package:holm_mobile/ui/account_page.dart';
import 'package:holm_mobile/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointycastle/export.dart';

const email = ' Elias@Example.CH ';
const password = 'pässwort'; // "ä" as a + combining dots: must make the same keys as "ä"
const signIn = 'oF8jpgWSDBIYDjpTkoS1lA6PPJVImmFfsUKliDbFHlU';
const vault = 'c10434dfcfd0b7ceb22e6fc68133235df2be6feee626ddfdffa6a117f713f417';
const wrapped = 'v1.qSr4wDs0peaCbRVipXyeuXzou-CjVr2LnqN94jCt3PGJsHkhlKp_tigBXr5BDYwakTAVNU3saYrVNODz';
const identity =
    'v1.NfJc8TZ5ttGPwnZ3ADwP1e-VGkjcctb3q6kp6hAqAjoU2Sl0PvB4R0zmRhLVWVRjE2cZSD6VNnOMfldt3OGk2tTPhnYRHtmAq2AVZ7biOIzR8sl_nkEmy9xIwPzK6CezRd7z6Fh7WqMiTFVs9o1xjUWCLLq8XrjSEbmx00n_QNkB74O5rHNGZNqJ52zJSLP2X-_kyc07dqJ6d4i7iuKze20X6zV1yZhf6Yg2mChLin_J1Rshsq1SAArjZDfOHOiyXyB4BNry9y329yIamsAQot6iCxY7SGiIuL9MEjA4UlR_mOLG9EYdbp0DBVLjS_oIZWIwFZkY9Iedykca8JUaV3DMaghofPSpFLm9R4qZQBxNhh3_ZeENVIIWeBGx1zdgB0qoEidGu_Iki54kNntXBtskS9cPlpI';
const identityPublic =
    'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEJbz2Eaw18Ks4p4semb0a5YBV9roCa1jSlKZnN1j09PBDXz8uacXFTuoDPB-aIabWJPLGb0VWQg-3coQ2aPFFAQ';

void main() {
  test('PBKDF2 matches the general implementation', () {
    final mac = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))..init(Pbkdf2Parameters(Uint8List.fromList(utf8.encode('salt')), 1000, 32));
    expect(toHex(pbkdf2Sha256(utf8.encode('password'), utf8.encode('salt'), 1000, 32)),
        toHex(mac.process(Uint8List.fromList(utf8.encode('password')))));
  });

  test('keys from email and password match AccountKeys.Derive', () async {
    final watch = Stopwatch()..start();
    final keys = await AccountKeys.derive(email, password);
    // ignore: avoid_print
    print('600 000 rounds took ${watch.elapsedMilliseconds} ms (JIT; a release build is faster)');
    expect(keys.signInSecret, signIn);
    expect(toHex(keys.vaultKey), vault);
  });

  test('the vault and an identity section open as Holm on the PC sealed them', () {
    final keys = AccountKeys(signIn, Uint8List.fromList(List.generate(32, (i) => int.parse(vault.substring(i * 2, i * 2 + 2), radix: 16))));
    final dataKey = AccountVault.unwrapDataKey(keys, 'uid123', wrapped);
    expect(dataKey, List.generate(32, (i) => i));
    expect(() => AccountVault.unwrapDataKey(keys, 'someone-else', wrapped), throwsA(isA<AccountException>()));

    final payload = jsonDecode(utf8.decode(AccountVault.openSection(dataKey, 'uid123', 'identity', identity))) as Map<String, dynamic>;
    expect(payload['Topic'], 'wnf-abcdefghijklmnopqrstuvwxyz');
    final key = EcKey.fromPrivate(ecPrivateKeyFromPkcs8(base64Decode(payload['Key'] as String)));
    expect(base64Url(key.spki()), identityPublic);
    expect(() => AccountVault.openSection(dataKey, 'uid123', 'friends', identity), throwsA(anything));
  });

  test('share secrets give the key and relay channel of ShareCode.cs', () {
    final secret = List.generate(16, (i) => 200 + i);
    expect(toHex(ShareSecret.key(secret)), '484fdaa2e312f82fd91a11f1508bccd84d23b8a858760785e0d6de714160106f');
    expect(toHex(ShareSecret.relayToken(secret)), '4e640f12cfad415f89f121f5209ee840417200b3b9bd4d55e70f123dbc275773');
  });

  test('newDataKey, wrapDataKey, and sealSection round-trip and bind context', () {
    final keys = AccountKeys(signIn, Uint8List.fromList(List.generate(32, (i) => int.parse(vault.substring(i * 2, i * 2 + 2), radix: 16))));
    final dataKey = AccountVault.newDataKey();
    expect(dataKey.length, 32);
    final wrappedKey = AccountVault.wrapDataKey(keys, 'uid-new', dataKey);
    expect(wrappedKey, startsWith('v1.'));
    expect(AccountVault.unwrapDataKey(keys, 'uid-new', wrappedKey), dataKey);
    expect(() => AccountVault.unwrapDataKey(keys, 'uid-other', wrappedKey), throwsA(isA<AccountException>()));

    final sealed = AccountVault.sealSection(dataKey, 'uid-new', 'identity', utf8.encode('{"Topic":"wnf-test"}'));
    expect(sealed, startsWith('v1.'));
    expect(utf8.decode(AccountVault.openSection(dataKey, 'uid-new', 'identity', sealed)), '{"Topic":"wnf-test"}');
    expect(() => AccountVault.openSection(dataKey, 'uid-new', 'friends', sealed), throwsA(anything));
  });

  test('Firebase error descriptions cover sign-up, sign-in, and reset error codes', () {
    expect(Firebase.describeError('EMAIL_EXISTS'), contains('Sign in instead'));
    expect(Firebase.describeError('WEAK_PASSWORD'), contains('8 characters'));
    expect(Firebase.describeError('INVALID_RECOVERY_CODE'), contains('recovery code'));
    expect(Firebase.describeError('INVALID_RESET_CODE'), contains('reset code'));
    expect(Firebase.describeError('RESET_CODE_EXPIRED'), contains('expired'));
    expect(Firebase.describeError('SMTP_NOT_CONFIGURED'), contains('recovery code'));
    expect(Firebase.describeError('INVALID_RECOVERY_DATA'), contains('rejected'));
    expect(Firebase.describeError('INVALID_VAULT'), contains('rejected'));
    expect(Firebase.describeError('OPERATION_NOT_ALLOWED'), contains('switched on'));
    expect(Firebase.describeError('TOO_MANY_ATTEMPTS_TRY_LATER'), contains('Too many tries'));
    expect(Firebase.describeError('INVALID_EMAIL'), contains('email address'));
  });

  test('RecoveryCode generates, formats, normalizes, and rejects invalid codes', () {
    final generated = RecoveryCode.generate();
    expect(generated, matches(RegExp(r'^HN-REC-[23456789A-HJ-NP-Z]{4}(-[23456789A-HJ-NP-Z]{4}){4}$')));
    final norm = RecoveryCode.tryNormalize(generated);
    expect(norm, isNotNull);
    expect(norm!.length, RecoveryCode.length);
    expect(RecoveryCode.format(norm), generated);

    expect(RecoveryCode.tryNormalize('hn rec 2345-6789 abcd efgh jklm'), '23456789ABCDEFGHJKLM');
    expect(RecoveryCode.tryNormalize('23456789abcdefghjklm'), '23456789ABCDEFGHJKLM');
    expect(RecoveryCode.tryNormalize('HN-REC-0000-1111-IIII-OOOO-2222'), isNull); // ambiguous chars 0/1/I/O
    expect(RecoveryCode.tryNormalize('HN-REC-2345-6789'), isNull); // too short
    expect(() => RecoveryCode.normalize('bad'), throwsA(isA<FormatException>()));
  });

  test('RecoveryKeys.derive matches the #57 parity test vector byte-for-byte', () async {
    final keys = await RecoveryKeys.derive('lena@example.com', 'HN-REC-2345-6789-ABCD-EFGH-JKLM');
    expect(keys.recoveryAuth, 'ig1pba0NlcWybDqqI1McmMJkHwhOU_cbqQkhJeISoNU');
    expect(base64Url(keys.vaultKey), 'wU-C5yoDBVa5GH3RqdS97yqgJiUssq3vtARh6XUOW7A');
  });

  test('AccountVault.wrapRecoveryKey and unwrapRecoveryKey round-trip and bind email, code, and uid', () async {
    final keys = await RecoveryKeys.derive('lena@example.com', 'HN-REC-2345-6789-ABCD-EFGH-JKLM');
    final otherCode = await RecoveryKeys.derive('lena@example.com', 'HN-REC-2345-6789-ABCD-EFGH-JKLP');
    final otherEmail = await RecoveryKeys.derive('other@example.com', 'HN-REC-2345-6789-ABCD-EFGH-JKLM');
    final dataKey = AccountVault.newDataKey();

    final wrappedRecovery = AccountVault.wrapRecoveryKey(keys, 'uid-lena', dataKey);
    expect(wrappedRecovery, startsWith('v1.'));
    expect(AccountVault.unwrapRecoveryKey(keys, 'uid-lena', wrappedRecovery), dataKey);
    expect(() => AccountVault.unwrapRecoveryKey(keys, 'uid-other', wrappedRecovery), throwsA(isA<AccountException>()));
    expect(() => AccountVault.unwrapRecoveryKey(otherCode, 'uid-lena', wrappedRecovery), throwsA(isA<AccountException>()));
    expect(() => AccountVault.unwrapRecoveryKey(otherEmail, 'uid-lena', wrappedRecovery), throwsA(isA<AccountException>()));
  });

  test('AppState validates email, codes, and minimum 8-character password locally', () async {
    final state = AppState();
    expect(await state.signUp('not-an-email', 'longenough1'), 'Type your email address.');
    expect(state.lastAccountErrorCode, 'INVALID_EMAIL');
    expect(await state.signUp('user@example.com', 'short77'), 'The password needs at least 8 characters.');
    expect(state.lastAccountErrorCode, 'WEAK_PASSWORD');

    expect(await state.resetWithRecovery('user@example.com', 'invalid', 'validpass8'), contains('recovery code'));
    expect(state.lastAccountErrorCode, 'INVALID_RECOVERY_CODE');
    expect(await state.resetWithRecovery('user@example.com', 'HN-REC-2345-6789-ABCD-EFGH-JKLM', 'short77'),
        'The password needs at least 8 characters.');
    expect(state.lastAccountErrorCode, 'WEAK_PASSWORD');

    expect(await state.resetWithEmailCode('user@example.com', '12ab', 'validpass8'), contains('6-digit'));
    expect(state.lastAccountErrorCode, 'INVALID_RESET_CODE');
    expect(await state.resetWithEmailCode('user@example.com', '123456', 'short77'),
        'The password needs at least 8 characters.');
    expect(state.lastAccountErrorCode, 'WEAK_PASSWORD');
  });

  testWidgets('account sheet switches between Sign in, Create account, and Forgot password keeping email', (tester) async {
    final state = AppState();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAccount(context, state),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Sign in'), findsWidgets);
    expect(find.text('Create account'), findsOneWidget);
    expect(find.text('Forgot password?'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Email'), 'alex@example.ch');

    await tester.tap(find.text('Create account'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Email'), findsOneWidget);
    expect(tester.widget<TextField>(find.widgetWithText(TextField, 'Email')).controller!.text, 'alex@example.ch');
    expect(find.widgetWithText(TextField, 'Confirm password'), findsOneWidget);
    expect(find.text('At least 8 characters'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Password (at least 8 characters)'), 'short');
    await tester.pump();
    expect(find.text('5 of 8 characters'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Password (at least 8 characters)'), 'goodpass');
    await tester.enterText(find.widgetWithText(TextField, 'Confirm password'), 'different');
    await tester.pump();
    expect(find.text('Password length looks good'), findsOneWidget);
    expect(find.text('Passwords do not match.'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Confirm password'), 'goodpass');
    await tester.pump();
    expect(find.text('Passwords match'), findsOneWidget);

    // Must require privacy checkbox in Create account mode.
    final createBtn = find.widgetWithText(PillButton, 'Create account');
    await tester.ensureVisible(createBtn);
    await tester.pumpAndSettle();
    await tester.tap(createBtn);
    await tester.pump();
    expect(find.text("Tick the box once you've read what the account keeps."), findsOneWidget);

    // Switch back to Sign in and open Forgot password view.
    final signInLink = find.text('Already have an account? Sign in');
    await tester.ensureVisible(signInLink);
    await tester.pumpAndSettle();
    await tester.tap(signInLink);
    await tester.pumpAndSettle();
    final forgotLink = find.text('Forgot password?');
    await tester.ensureVisible(forgotLink);
    await tester.pumpAndSettle();
    await tester.tap(forgotLink);
    await tester.pumpAndSettle();
    expect(find.text('Reset password'), findsWidgets);
    expect(find.text('Recovery code'), findsOneWidget);
    expect(find.text('Email code'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Recovery code (HN-REC-…)'), findsOneWidget);

    await tester.tap(find.text('Email code'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(PillButton, 'Send code'), findsOneWidget);
    expect(find.textContaining('cloud sync data'), findsWidgets);
  });

  testWidgets('signed-in sheet displays and dismisses pending recovery code and toggles Change password', (tester) async {
    final state = AppState()
      ..account = AccountInfo('lena@example.com', 'uid1', 'refresh1', AccountVault.newDataKey())
      ..pendingRecoveryCode = 'HN-REC-2345-6789-ABCD-EFGH-JKLM';
    state.me = Identity.create('Pixel');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAccount(context, state),
            child: const Text('Open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Save your recovery code'), findsOneWidget);
    expect(find.text('HN-REC-2345-6789-ABCD-EFGH-JKLM'), findsOneWidget);
    await tester.tap(find.text('I saved it'));
    await tester.pumpAndSettle();
    expect(state.pendingRecoveryCode, isNull);
    expect(find.text('Save your recovery code'), findsNothing);

    await tester.tap(find.widgetWithText(PillButton, 'Change password'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Current password'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'New password (at least 8 characters)'), findsOneWidget);
    await tester.tap(find.widgetWithText(PillButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Current password'), findsNothing);
  });
}
