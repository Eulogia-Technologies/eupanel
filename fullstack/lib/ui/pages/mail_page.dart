import 'package:flint_dart/ui.dart';

import '../components/enterprise_records_view.dart';

class MailPage extends StatelessComponent {
  MailPage({required this.mail});

  final ResourceController<List<FlintModelRecord>> mail;

  @override
  View build() {
    return EnterpriseRecordsView(
      title: 'Mail Accounts',
      subtitle: 'Mailbox identities and forwarding status for hosted domains',
      resource: mail,
      columns: _columns,
      rowBuilder: _row,
      emptyTitle: 'No mail accounts',
      emptyMessage: 'Mailboxes created for hosted domains will appear here.',
    );
  }

  static const _columns = [
    TableColumn(key: 'email', label: 'Email'),
    TableColumn(key: 'domain', label: 'Domain'),
    TableColumn(key: 'forwardTo', label: 'Forward To'),
    TableColumn(key: 'status', label: 'Status'),
    TableColumn(key: 'webmail', label: 'Webmail'),
  ];

  TableRowData _row(FlintModelRecord record) {
    final domain = record.string('domain') ?? '';
    final webmailUrl = record.string('webmailUrl') ??
        (domain.isNotEmpty ? 'https://webmail.$domain' : '');
    return TableRowData(cells: {
      'email': record.string('email') ?? '-',
      'domain': domain.isNotEmpty ? domain : '-',
      'forwardTo': record.string('forwardTo') ?? '-',
      'status': StatusPill(status: record.string('status') ?? 'active'),
      'webmail': webmailUrl.isNotEmpty
          ? Link(
              href: webmailUrl,
              target: '_blank',
              dartStyle: const DartStyle(
                color: '#0ea5e9',
                fontWeight: 600,
                textDecoration: 'none',
              ),
              child: Text.span('Open Webmail'),
            )
          : '-',
    });
  }
}
