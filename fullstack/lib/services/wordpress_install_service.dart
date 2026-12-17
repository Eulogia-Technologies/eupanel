import 'dart:io';

import 'package:backend/services/internal_command_service.dart';
import 'package:backend/services/mysql_provisioning_service.dart';
import 'package:backend/services/password_generator_service.dart';

/// 1-click WordPress installer using WP-CLI (`wp`) and MySQL provisioning.
class WordPressInstallService {
  WordPressInstallService({
    InternalCommandService commands = const InternalCommandService(),
    MysqlProvisioningService? mysql,
  })  : _commands = commands,
        _mysql = mysql ?? MysqlProvisioningService(commands: commands);

  final InternalCommandService _commands;
  final MysqlProvisioningService _mysql;

  Future<Map<String, dynamic>> install({
    required String domain,
    required String systemUsername,
    required String docRoot,
    required String siteTitle,
    required String adminUser,
    required String adminEmail,
    String? adminPassword,
  }) async {
    final wpBin = File('/usr/local/bin/wp').existsSync()
        ? '/usr/local/bin/wp'
        : (File('/usr/bin/wp').existsSync() ? '/usr/bin/wp' : 'wp');
    final cleanPass = (adminPassword != null && adminPassword.trim().isNotEmpty)
        ? adminPassword.trim()
        : PasswordGeneratorService().generate(length: 16);

    final slug = systemUsername.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final suffix = (DateTime.now().millisecondsSinceEpoch % 10000).toString();
    final dbName = '${slug}_wp$suffix';
    final dbUser = '${slug}_u$suffix';
    final dbPass = PasswordGeneratorService().generate(length: 18);

    if (!Platform.isLinux) {
      return {
        'installed': false,
        'warning': 'WP-CLI installation requires a Linux host.',
        'adminUser': adminUser,
        'adminEmail': adminEmail,
        'adminPassword': cleanPass,
      };
    }

    await Directory(docRoot).create(recursive: true);

    await _mysql.createDatabaseAndUser(
      database: dbName,
      username: dbUser,
      password: dbPass,
    );

    await _commands.run(
      wpBin,
      ['core', 'download', '--path=$docRoot', '--allow-root', '--force'],
      timeout: const Duration(minutes: 2),
    );

    await _commands.run(
      wpBin,
      [
        'config',
        'create',
        '--path=$docRoot',
        '--dbname=$dbName',
        '--dbuser=$dbUser',
        '--dbpass=$dbPass',
        '--dbhost=localhost',
        '--allow-root',
        '--force',
      ],
    );

    await _commands.run(
      wpBin,
      [
        'core',
        'install',
        '--path=$docRoot',
        '--url=https://$domain',
        '--title=$siteTitle',
        '--admin_user=$adminUser',
        '--admin_password=$cleanPass',
        '--admin_email=$adminEmail',
        '--skip-email',
        '--allow-root',
      ],
    );

    await _commands.run(
      'chown',
      ['-R', '$systemUsername:$systemUsername', docRoot],
      throwOnError: false,
    );

    return {
      'installed': true,
      'domain': domain,
      'url': 'https://$domain',
      'adminUrl': 'https://$domain/wp-admin',
      'adminUser': adminUser,
      'adminEmail': adminEmail,
      'adminPassword': cleanPass,
      'dbName': dbName,
      'dbUser': dbUser,
    };
  }
}
