import 'dart:convert';
import 'dart:io';

import 'package:backend/services/internal_command_service.dart';
import 'package:crypto/crypto.dart';

/// Provisions virtual email domains & mailboxes on Postfix + Dovecot.
///
/// Uses file-backed Postfix virtual maps and Dovecot passwd-file (`/etc/dovecot/users`)
/// so mailboxes work cleanly without requiring manual Linux user accounts per email.
class MailProvisioningService {
  MailProvisioningService({
    this.vmailRoot = '/var/mail/vhosts',
    this.postfixDomainsFile = '/etc/postfix/virtual_mailbox_domains',
    this.postfixMailboxesFile = '/etc/postfix/virtual_mailbox_maps',
    this.postfixAliasesFile = '/etc/postfix/virtual_alias_maps',
    this.dovecotUsersFile = '/etc/dovecot/users',
    this.vmailUid = '5000',
    this.vmailGid = '5000',
    InternalCommandService commands = const InternalCommandService(),
  }) : _commands = commands;

  final String vmailRoot;
  final String postfixDomainsFile;
  final String postfixMailboxesFile;
  final String postfixAliasesFile;
  final String dovecotUsersFile;
  final String vmailUid;
  final String vmailGid;
  final InternalCommandService _commands;

  bool get _isMailServerAvailable {
    return Platform.isLinux &&
        (File('/usr/sbin/postmap').existsSync() ||
            File('/usr/bin/doveadm').existsSync());
  }

  Future<Map<String, dynamic>> createMailbox({
    required String email,
    required String domain,
    required String password,
    String? forwardTo,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanDomain = domain.trim().toLowerCase();
    final localPart = cleanEmail.split('@').first;
    _validateAddress(cleanEmail, cleanDomain);

    if (!_isMailServerAvailable) {
      return {
        'provisioned': false,
        'warning': 'Postfix/Dovecot not installed on this host (DB record saved only).',
      };
    }

    final maildirPath = '$vmailRoot/$cleanDomain/$localPart';
    await Directory('$maildirPath/Maildir').create(recursive: true);
    await _commands.run(
      'chown',
      ['-R', '$vmailUid:$vmailGid', '$vmailRoot/$cleanDomain'],
      throwOnError: false,
    );

    await _upsertLine(
      postfixDomainsFile,
      key: cleanDomain,
      line: '$cleanDomain OK',
    );
    await _upsertLine(
      postfixMailboxesFile,
      key: cleanEmail,
      line: '$cleanEmail $cleanDomain/$localPart/Maildir/',
    );
    if (forwardTo != null && forwardTo.trim().isNotEmpty) {
      await _upsertLine(
        postfixAliasesFile,
        key: cleanEmail,
        line: '$cleanEmail ${forwardTo.trim().toLowerCase()}',
      );
    }

    final passwordHash = await _hashDovecotPassword(password);
    await _upsertDovecotUser(
      email: cleanEmail,
      passwordHash: passwordHash,
      homeDir: maildirPath,
    );

    await _reloadMailServices();

    return {
      'provisioned': true,
      'email': cleanEmail,
      'domain': cleanDomain,
      'maildir': '$maildirPath/Maildir',
    };
  }

  Future<Map<String, dynamic>> updateMailboxPassword({
    required String email,
    required String password,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final parts = cleanEmail.split('@');
    if (parts.length != 2) {
      throw ArgumentError('Invalid email address: $email');
    }
    final localPart = parts[0];
    final cleanDomain = parts[1];
    _validateAddress(cleanEmail, cleanDomain);

    if (!_isMailServerAvailable) {
      return {
        'provisioned': false,
        'warning': 'Postfix/Dovecot not installed on this host (DB password updated only).',
      };
    }

    final passwordHash = await _hashDovecotPassword(password);
    await _upsertDovecotUser(
      email: cleanEmail,
      passwordHash: passwordHash,
      homeDir: '$vmailRoot/$cleanDomain/$localPart',
    );
    await _commands.run(
      'systemctl',
      ['reload', 'dovecot'],
      throwOnError: false,
    );

    return {'provisioned': true, 'email': cleanEmail};
  }

  Future<Map<String, dynamic>> deleteMailbox({
    required String email,
    required String domain,
    bool purgeFiles = false,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanDomain = domain.trim().toLowerCase();
    final localPart = cleanEmail.split('@').first;

    if (!_isMailServerAvailable) {
      return {'provisioned': false};
    }

    await _removeLineByKey(postfixMailboxesFile, cleanEmail);
    await _removeLineByKey(postfixAliasesFile, cleanEmail);
    await _removeDovecotUser(cleanEmail);

    if (purgeFiles) {
      final dir = Directory('$vmailRoot/$cleanDomain/$localPart');
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }

    await _reloadMailServices();
    return {'provisioned': true, 'email': cleanEmail};
  }

  Future<String> _hashDovecotPassword(String password) async {
    if (File('/usr/bin/doveadm').existsSync()) {
      final res = await _commands.run(
        '/usr/bin/doveadm',
        ['pw', '-s', 'SHA512-CRYPT', '-p', password],
        throwOnError: false,
      );
      final out = res.stdout.trim();
      if (res.succeeded && out.isNotEmpty) return out;
    }
    final digest = sha256.convert(utf8.encode(password)).toString();
    return '{SHA256-HEX}$digest';
  }

  Future<void> _upsertLine(
    String filePath, {
    required String key,
    required String line,
  }) async {
    final file = File(filePath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    final lines = await file.exists()
        ? (await file.readAsLines())
            .where((l) => l.trim().isNotEmpty)
            .toList()
        : <String>[];
    final prefix = '$key ';
    lines.removeWhere((l) => l.trim().toLowerCase().startsWith(prefix));
    lines.add(line);
    await file.writeAsString('${lines.join('\n')}\n');
  }

  Future<void> _removeLineByKey(String filePath, String key) async {
    final file = File(filePath);
    if (!await file.exists()) return;
    final prefix = '$key ';
    final lines = (await file.readAsLines())
        .where((l) =>
            l.trim().isNotEmpty && !l.trim().toLowerCase().startsWith(prefix))
        .toList();
    await file.writeAsString(lines.isEmpty ? '' : '${lines.join('\n')}\n');
  }

  Future<void> _upsertDovecotUser({
    required String email,
    required String passwordHash,
    required String homeDir,
  }) async {
    final file = File(dovecotUsersFile);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    final lines = await file.exists()
        ? (await file.readAsLines())
            .where((l) => l.trim().isNotEmpty)
            .toList()
        : <String>[];
    final prefix = '$email:';
    lines.removeWhere((l) => l.trim().toLowerCase().startsWith(prefix));
    lines.add('$email:$passwordHash:$vmailUid:$vmailGid::$homeDir::');
    await file.writeAsString('${lines.join('\n')}\n');
    await _commands.run('chmod', ['640', dovecotUsersFile], throwOnError: false);
  }

  Future<void> _removeDovecotUser(String email) async {
    final file = File(dovecotUsersFile);
    if (!await file.exists()) return;
    final prefix = '$email:';
    final lines = (await file.readAsLines())
        .where((l) =>
            l.trim().isNotEmpty && !l.trim().toLowerCase().startsWith(prefix))
        .toList();
    await file.writeAsString(lines.isEmpty ? '' : '${lines.join('\n')}\n');
  }

  Future<void> _reloadMailServices() async {
    for (final mapFile in [
      postfixDomainsFile,
      postfixMailboxesFile,
      postfixAliasesFile,
    ]) {
      if (await File(mapFile).exists()) {
        await _commands.run('/usr/sbin/postmap', [mapFile], throwOnError: false);
      }
    }
    await _commands.run(
      'systemctl',
      ['reload', 'postfix'],
      throwOnError: false,
    );
    await _commands.run(
      'systemctl',
      ['reload', 'dovecot'],
      throwOnError: false,
    );
  }

  void _validateAddress(String email, String domain) {
    final validEmail = RegExp(r'^[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}$');
    final validDomain = RegExp(r'^[a-z0-9.\-]+\.[a-z]{2,}$');
    if (!validEmail.hasMatch(email) || !validDomain.hasMatch(domain)) {
      throw ArgumentError('Invalid email or domain format.');
    }
  }
}
