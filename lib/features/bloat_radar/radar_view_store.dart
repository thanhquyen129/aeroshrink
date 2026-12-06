import '../../l10n/locale_controller.dart';

/// Bloat Radar layout. Persisted with the existing locale preference channel.
enum RadarViewMode { list, thumb }

abstract class RadarViewStore {
  Future<RadarViewMode> read();
  Future<void> write(RadarViewMode mode);
}

class MethodChannelRadarViewStore implements RadarViewStore {
  const MethodChannelRadarViewStore();

  static const String listValue = 'list';
  static const String thumbValue = 'thumb';

  @override
  Future<RadarViewMode> read() async {
    try {
      final saved =
          await kLocaleChannel.invokeMethod<String>('getRadarViewMode');
      return _parse(saved);
    } catch (_) {
      return RadarViewMode.list;
    }
  }

  @override
  Future<void> write(RadarViewMode mode) async {
    try {
      await kLocaleChannel.invokeMethod<void>(
        'setRadarViewMode',
        mode == RadarViewMode.thumb ? thumbValue : listValue,
      );
    } catch (_) {}
  }

  static RadarViewMode _parse(String? raw) {
    return raw == thumbValue ? RadarViewMode.thumb : RadarViewMode.list;
  }
}

class MemoryRadarViewStore implements RadarViewStore {
  MemoryRadarViewStore([this.mode = RadarViewMode.list]);

  RadarViewMode mode;

  @override
  Future<RadarViewMode> read() async => mode;

  @override
  Future<void> write(RadarViewMode next) async {
    mode = next;
  }
}
