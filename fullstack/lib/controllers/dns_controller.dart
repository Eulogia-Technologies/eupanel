import 'package:backend/models/dns_record_model.dart';
import 'package:backend/models/dns_zone_model.dart';
import 'package:backend/services/job_service.dart';
import 'package:backend/services/powerdns_service.dart';
import 'package:flint_dart/flint_dart.dart';

class DnsController extends Controller {
  final PowerDnsService _powerDns = PowerDnsService();

  Future<Response> listZones() async {
    final zones = await DnsZone().all();
    return res.json({'status': 'success', 'data': zones.map((z) => z.toMap()).toList()});
  }

  Future<Response> createZone() async {
    try {
      final body = await req.json();
      await Validator.validate(body, {'domain': 'required|string|min:3|max:255'});
      final domain = body['domain'].toString().trim().toLowerCase();

      final zone = await DnsZone().create({'domain': domain, 'status': 'active'});
      final pdnsResult = await _powerDns.createZone(domain);
      final job = await JobService.enqueue(
        type: 'create_dns_zone',
        targetType: 'dns_zone',
        targetId: zone?.getAttribute<String>('id'),
        payload: {'domain': domain},
      );

      return res.status(201).json({
        'status': 'success',
        'data': {
          'zone': zone?.toMap(),
          'powerdns': pdnsResult,
          'job': job?.toMap(),
        }
      });
    } on ValidationException catch (e) {
      return res.status(422).json({'status': 'errors', 'errors': e.errors});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  Future<Response> listRecords() async {
    final zoneId = req.params['zoneId'];
    if (zoneId == null) {
      return res.status(400).json({'status': 'error', 'message': 'Missing zone id'});
    }

    final records = await DnsRecord().whereSimple('zoneId', zoneId);
    return res.json({'status': 'success', 'data': records.map((r) => r.toMap()).toList()});
  }

  Future<Response> listRecordsByDomain() async {
    final domain = (req.params['domain'] ?? '').trim().toLowerCase();
    if (domain.isEmpty) {
      return res.status(400).json({'status': 'error', 'message': 'Missing domain'});
    }
    final zones = await DnsZone().whereSimple('domain', domain);
    if (zones.isEmpty) {
      return res.json({'status': 'success', 'data': const []});
    }
    final zoneId = zones.first.getAttribute<String>('id') ?? '';
    final records = await DnsRecord().whereSimple('zoneId', zoneId);
    return res.json({
      'status': 'success',
      'zone': zones.first.toMap(),
      'data': records.map((r) => r.toMap()).toList(),
    });
  }

  Future<Response> createRecord() async {
    try {
      final zoneId = req.params['zoneId'];
      if (zoneId == null) {
        return res.status(400).json({'status': 'error', 'message': 'Missing zone id'});
      }

      final body = await req.json();
      await Validator.validate(body, {
        'name': 'required|string',
        'type': 'required|string',
        'content': 'required|string',
        'ttl': 'integer',
        'priority': 'integer',
      });

      final record = await DnsRecord().create({
        'zoneId': zoneId,
        'name': body['name'],
        'type': body['type'].toString().toUpperCase(),
        'content': body['content'],
        'ttl': body['ttl'] ?? 3600,
        'priority': body['priority'],
      });

      final pdnsResult = await _syncZoneToPowerDns(zoneId);

      return res.status(201).json({
        'status': 'success',
        'data': record?.toMap(),
        'powerdns': pdnsResult,
      });
    } on ValidationException catch (e) {
      return res.status(422).json({'status': 'errors', 'errors': e.errors});
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  Future<Response> updateRecord() async {
    try {
      final zoneId = req.params['zoneId'];
      final recordId = req.params['recordId'];
      if (zoneId == null || recordId == null) {
        return res.status(400).json({
          'status': 'error',
          'message': 'Missing zoneId or recordId',
        });
      }

      final existing = await DnsRecord().find(recordId);
      if (existing == null) {
        return res.status(404).json({
          'status': 'error',
          'message': 'DNS record not found',
        });
      }

      final body = await req.json();
      final updateData = <String, dynamic>{
        if (body['name'] != null) 'name': body['name'].toString(),
        if (body['type'] != null) 'type': body['type'].toString().toUpperCase(),
        if (body['content'] != null) 'content': body['content'].toString(),
        if (body['ttl'] != null) 'ttl': body['ttl'],
        if (body.containsKey('priority')) 'priority': body['priority'],
      };

      final updated = await existing.update(id: recordId, data: updateData);
      final pdnsResult = await _syncZoneToPowerDns(zoneId);

      return res.json({
        'status': 'success',
        'data': (updated ?? existing).toMap(),
        'powerdns': pdnsResult,
      });
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  Future<Response> deleteRecord() async {
    try {
      final zoneId = req.params['zoneId'];
      final recordId = req.params['recordId'];
      if (zoneId == null || recordId == null) {
        return res.status(400).json({
          'status': 'error',
          'message': 'Missing zoneId or recordId',
        });
      }

      final existing = await DnsRecord().find(recordId);
      if (existing == null) {
        return res.status(404).json({
          'status': 'error',
          'message': 'DNS record not found',
        });
      }

      final oldName = (existing.getAttribute<String>('name') ?? '@');
      final oldType = (existing.getAttribute<String>('type') ?? '');
      await existing.delete(recordId);

      final zone = await DnsZone().find(zoneId);
      final domain = zone?.getAttribute<String>('domain') ?? '';
      Map<String, dynamic> pdnsResult = const {'synced': false};
      if (domain.isNotEmpty) {
        final remaining = await DnsRecord().whereSimple('zoneId', zoneId);
        final stillHasType = remaining.any(
          (r) =>
              (r.getAttribute<String>('name') ?? '') == oldName &&
              (r.getAttribute<String>('type') ?? '').toUpperCase() ==
                  oldType.toUpperCase(),
        );
        if (stillHasType) {
          pdnsResult = await _powerDns.syncZoneRecords(
            domain,
            remaining.map((r) => r.toMap()).toList(),
          );
        } else if (oldType.isNotEmpty) {
          pdnsResult = await _powerDns.deleteRecordSet(
            domain: domain,
            name: oldName,
            type: oldType,
          );
        }
      }

      return res.json({
        'status': 'success',
        'message': 'DNS record deleted',
        'powerdns': pdnsResult,
      });
    } catch (e) {
      return res.status(500).json({'status': 'error', 'message': e.toString()});
    }
  }

  Future<Map<String, dynamic>> _syncZoneToPowerDns(String zoneId) async {
    final zone = await DnsZone().find(zoneId);
    final domain = zone?.getAttribute<String>('domain') ?? '';
    if (domain.isEmpty) return const {'synced': false};
    final records = await DnsRecord().whereSimple('zoneId', zoneId);
    return _powerDns.syncZoneRecords(
      domain,
      records.map((r) => r.toMap()).toList(),
    );
  }
}
