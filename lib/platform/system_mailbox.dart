import 'package:flutter/services.dart';

import '../l10n/locale_controller.dart';

class DeviceSummary {
  const DeviceSummary({
    required this.version,
    required this.os,
    required this.model,
  });

  final String version;
  final String os;
  final String model;

  static const unknown = DeviceSummary(
    version: 'unknown',
    os: 'unknown',
    model: 'unknown',
  );
}

abstract class Mailbox {
  Future<bool> openMailto({
    required String recipient,
    required String subject,
    required String body,
  });

  Future<DeviceSummary> deviceSummary();
}

class SystemMailbox implements Mailbox {
  const SystemMailbox({MethodChannel? channel}) : _channel = channel ?? kLocaleChannel;

  final MethodChannel _channel;

  @override
  Future<bool> openMailto({
    required String recipient,
    required String subject,
    required String body,
  }) async {
    try {
      final opened = await _channel.invokeMethod<bool>('openMailto', <String, String>{
        'recipient': recipient,
        'subject': subject,
        'body': body,
      });
      return opened == true;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<DeviceSummary> deviceSummary() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('getDeviceSummary');
      if (raw is! Map) return DeviceSummary.unknown;
      String field(String key) {
        final value = raw[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
        return 'unknown';
      }

      return DeviceSummary(
        version: field('version'),
        os: field('os'),
        model: field('model'),
      );
    } catch (_) {
      return DeviceSummary.unknown;
    }
  }
}
