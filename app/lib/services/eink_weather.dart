import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

class EinkWeatherLocation {
  final String city;
  final double lat;
  final double lon;

  const EinkWeatherLocation({
    required this.city,
    required this.lat,
    required this.lon,
  });
}

class EinkWeatherDay {
  final String date;
  final double minC;
  final double maxC;
  final int weatherCode;
  final int precipProb;

  const EinkWeatherDay({
    required this.date,
    required this.minC,
    required this.maxC,
    required this.weatherCode,
    required this.precipProb,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'date': date,
        'minC': minC,
        'maxC': maxC,
        'weatherCode': weatherCode,
        'precipProb': precipProb,
      };

  static EinkWeatherDay? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final date = raw['date']?.toString() ?? '';
    final minC = (raw['minC'] as num?)?.toDouble();
    final maxC = (raw['maxC'] as num?)?.toDouble();
    final code = (raw['weatherCode'] as num?)?.toInt();
    if (date.isEmpty || minC == null || maxC == null || code == null) {
      return null;
    }
    return EinkWeatherDay(
      date: date,
      minC: minC,
      maxC: maxC,
      weatherCode: code,
      precipProb: (raw['precipProb'] as num?)?.toInt() ?? 0,
    );
  }
}

class EinkWeatherData {
  final String city;
  final double lat;
  final double lon;
  final double tempC;
  final double apparentC;
  final int weatherCode;
  final int humidity;
  final double windKmh;
  final List<EinkWeatherDay> days;
  final int updatedAtMs;

  const EinkWeatherData({
    required this.city,
    required this.lat,
    required this.lon,
    required this.tempC,
    required this.apparentC,
    required this.weatherCode,
    required this.humidity,
    required this.windKmh,
    required this.days,
    required this.updatedAtMs,
  });

  String get condition => EinkWeatherService.conditionZh(weatherCode);

  String get compactLine {
    final t = tempC.toStringAsFixed(1);
    if (days.isNotEmpty) {
      final d = days.first;
      return '$city · $condition $t°C · ${d.minC.round()}°~${d.maxC.round()}°';
    }
    return '$city · $condition $t°C';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'city': city,
        'lat': lat,
        'lon': lon,
        'tempC': tempC,
        'apparentC': apparentC,
        'weatherCode': weatherCode,
        'humidity': humidity,
        'windKmh': windKmh,
        'days': days.map((d) => d.toJson()).toList(),
        'updatedAtMs': updatedAtMs,
      };

  static EinkWeatherData? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final city = raw['city']?.toString() ?? '';
    final lat = (raw['lat'] as num?)?.toDouble();
    final lon = (raw['lon'] as num?)?.toDouble();
    final tempC = (raw['tempC'] as num?)?.toDouble();
    final code = (raw['weatherCode'] as num?)?.toInt();
    final updatedAtMs = (raw['updatedAtMs'] as num?)?.toInt();
    if (city.isEmpty ||
        lat == null ||
        lon == null ||
        tempC == null ||
        code == null ||
        updatedAtMs == null) {
      return null;
    }
    final daysRaw = raw['days'] is List ? raw['days'] as List : const [];
    final days = daysRaw
        .map(EinkWeatherDay.fromJson)
        .whereType<EinkWeatherDay>()
        .toList();
    return EinkWeatherData(
      city: city,
      lat: lat,
      lon: lon,
      tempC: tempC,
      apparentC: (raw['apparentC'] as num?)?.toDouble() ?? tempC,
      weatherCode: code,
      humidity: (raw['humidity'] as num?)?.toInt() ?? 0,
      windKmh: (raw['windKmh'] as num?)?.toDouble() ?? 0.0,
      days: days,
      updatedAtMs: updatedAtMs,
    );
  }
}

class EinkWeatherSearchResult {
  final String label;
  final String displayName;
  final double lat;
  final double lon;

  const EinkWeatherSearchResult({
    required this.label,
    required this.displayName,
    required this.lat,
    required this.lon,
  });
}

/// Ultra-low-power weather fetcher for the E-ink desk dashboard.
///
/// - Zero GPS / location permission.
/// - Zero background service or wake locks.
/// - Fetches a <1 KB Open-Meteo JSON only while the dashboard is open and
///   either forced manually or older than [minRefreshInterval].
class EinkWeatherService {
  EinkWeatherService._();

  static const Duration minRefreshInterval = Duration(minutes: 45);
  static const String _kCity = 'eink_weather_city_v1';
  static const String _kLat = 'eink_weather_lat_v1';
  static const String _kLon = 'eink_weather_lon_v1';
  static const String _kCache = 'eink_weather_cache_v1';

  static String conditionZh(int code) {
    if (code == 0) return '晴';
    if (code == 1) return '大部晴';
    if (code == 2) return '多云';
    if (code == 3) return '阴';
    if (code == 45 || code == 48) return '雾';
    if (code >= 51 && code <= 55) return '毛毛雨';
    if (code == 56 || code == 57) return '冻毛毛雨';
    if (code == 61) return '小雨';
    if (code == 63) return '中雨';
    if (code == 65) return '大雨';
    if (code == 66 || code == 67) return '冻雨';
    if (code == 71) return '小雪';
    if (code == 73) return '中雪';
    if (code == 75 || code == 77) return '大雪';
    if (code >= 80 && code <= 82) return '阵雨';
    if (code == 85 || code == 86) return '阵雪';
    if (code >= 95) return '雷雨';
    return '未知';
  }

  static Future<EinkWeatherLocation?> loadLocation() async {
    final prefs = await SharedPreferences.getInstance();
    final city = prefs.getString(_kCity)?.trim() ?? '';
    final lat = prefs.getDouble(_kLat);
    final lon = prefs.getDouble(_kLon);
    if (city.isEmpty || lat == null || lon == null) return null;
    return EinkWeatherLocation(city: city, lat: lat, lon: lon);
  }

  static Future<void> saveLocation(EinkWeatherLocation loc) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCity, loc.city.trim());
    await prefs.setDouble(_kLat, loc.lat);
    await prefs.setDouble(_kLon, loc.lon);
    await prefs.remove(_kCache);
  }

  static Future<EinkWeatherData?> loadCached() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kCache);
    if (raw == null || raw.isEmpty) return null;
    try {
      return EinkWeatherData.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  static Future<EinkWeatherData?> fetchIfNeeded({bool force = false}) async {
    final loc = await loadLocation();
    if (loc == null) return null;
    final cached = await loadCached();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final sameLoc = cached != null &&
        cached.city == loc.city &&
        (cached.lat - loc.lat).abs() < 0.001 &&
        (cached.lon - loc.lon).abs() < 0.001;
    if (!force &&
        sameLoc &&
        nowMs - cached.updatedAtMs < minRefreshInterval.inMilliseconds) {
      return cached;
    }

    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', <String, String>{
      'latitude': loc.lat.toStringAsFixed(4),
      'longitude': loc.lon.toStringAsFixed(4),
      'current':
          'temperature_2m,apparent_temperature,weather_code,relative_humidity_2m,wind_speed_10m',
      'daily':
          'temperature_2m_max,temperature_2m_min,weather_code,precipitation_probability_max',
      'timezone': 'Asia/Shanghai',
      'forecast_days': '3',
    });

    final body = await _getJson(uri);
    if (body == null) return sameLoc ? cached : null;

    final current = body['current'];
    if (current is! Map) return sameLoc ? cached : null;
    final tempC = (current['temperature_2m'] as num?)?.toDouble();
    final code = (current['weather_code'] as num?)?.toInt();
    if (tempC == null || code == null) return sameLoc ? cached : null;

    final days = <EinkWeatherDay>[];
    final daily = body['daily'];
    if (daily is Map) {
      final times = daily['time'] is List ? daily['time'] as List : const [];
      final maxes = daily['temperature_2m_max'] is List
          ? daily['temperature_2m_max'] as List
          : const [];
      final mins = daily['temperature_2m_min'] is List
          ? daily['temperature_2m_min'] as List
          : const [];
      final codes = daily['weather_code'] is List
          ? daily['weather_code'] as List
          : const [];
      final probs = daily['precipitation_probability_max'] is List
          ? daily['precipitation_probability_max'] as List
          : const [];
      for (var i = 0; i < times.length; i++) {
        final maxV = i < maxes.length ? (maxes[i] as num?)?.toDouble() : null;
        final minV = i < mins.length ? (mins[i] as num?)?.toDouble() : null;
        final cV = i < codes.length ? (codes[i] as num?)?.toInt() : null;
        final pV = i < probs.length ? (probs[i] as num?)?.toInt() : 0;
        if (maxV != null && minV != null && cV != null) {
          days.add(
            EinkWeatherDay(
              date: times[i].toString(),
              minC: minV,
              maxC: maxV,
              weatherCode: cV,
              precipProb: pV ?? 0,
            ),
          );
        }
      }
    }

    final data = EinkWeatherData(
      city: loc.city,
      lat: loc.lat,
      lon: loc.lon,
      tempC: tempC,
      apparentC: (current['apparent_temperature'] as num?)?.toDouble() ?? tempC,
      weatherCode: code,
      humidity: (current['relative_humidity_2m'] as num?)?.toInt() ?? 0,
      windKmh: (current['wind_speed_10m'] as num?)?.toDouble() ?? 0.0,
      days: days,
      updatedAtMs: nowMs,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCache, jsonEncode(data.toJson()));
    return data;
  }

  static final RegExp _cjkRe = RegExp(r'[\u4e00-\u9fff]');

  static Future<List<EinkWeatherSearchResult>> searchCity(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final isCjk = _cjkRe.hasMatch(q);
    final out = <EinkWeatherSearchResult>[];
    final seen = <String>{};

    void addUnique(EinkWeatherSearchResult r) {
      final key = '${(r.lat * 100).round()}:${(r.lon * 100).round()}';
      if (seen.add(key)) out.add(r);
    }

    if (isCjk) {
      for (final r in await _searchNominatim(q)) {
        addUnique(r);
      }
      if (out.isEmpty) {
        for (final r in await _searchOpenMeteo(q)) {
          addUnique(r);
        }
      }
    } else {
      for (final r in await _searchOpenMeteo(q)) {
        addUnique(r);
      }
      if (out.length < 2) {
        for (final r in await _searchNominatim(q)) {
          addUnique(r);
        }
      }
    }
    return out;
  }

  static Future<List<EinkWeatherSearchResult>> _searchOpenMeteo(
    String q,
  ) async {
    final uri = Uri.https(
      'geocoding-api.open-meteo.com',
      '/v1/search',
      <String, String>{'name': q, 'count': '6', 'language': 'zh'},
    );
    final body = await _getJson(uri);
    final results = body?['results'];
    if (results is! List) return const [];
    final out = <EinkWeatherSearchResult>[];
    for (final item in results) {
      if (item is! Map) continue;
      final name = item['name']?.toString().trim() ?? '';
      final lat = (item['latitude'] as num?)?.toDouble();
      final lon = (item['longitude'] as num?)?.toDouble();
      if (name.isEmpty || lat == null || lon == null) continue;
      final admin1 = item['admin1']?.toString().trim() ?? '';
      final admin2 = item['admin2']?.toString().trim() ?? '';
      final country = item['country']?.toString().trim() ?? '';
      final parts = <String>[
        name,
        if (admin2.isNotEmpty && admin2 != name) admin2,
        if (admin1.isNotEmpty && admin1 != admin2) admin1,
        if (country.isNotEmpty) country,
      ];
      out.add(
        EinkWeatherSearchResult(
          label: parts.join(' · '),
          displayName: name,
          lat: lat,
          lon: lon,
        ),
      );
    }
    return out;
  }

  static Future<List<EinkWeatherSearchResult>> _searchNominatim(
    String q,
  ) async {
    final uri = Uri.https(
      'nominatim.openstreetmap.org',
      '/search',
      <String, String>{
        'q': q,
        'format': 'json',
        'addressdetails': '1',
        'limit': '6',
        'accept-language': 'zh-CN',
      },
    );
    final body = await _getJsonAny(
      uri,
      headers: const <String, String>{
        'User-Agent': 'VibeHub-EinkWeather/1.0',
      },
    );
    if (body is! List) return const [];
    final out = <EinkWeatherSearchResult>[];
    for (final item in body) {
      if (item is! Map) continue;
      final lat = double.tryParse(item['lat']?.toString() ?? '');
      final lon = double.tryParse(item['lon']?.toString() ?? '');
      if (lat == null || lon == null) continue;
      final name = item['name']?.toString().trim() ?? '';
      final addr = item['address'] is Map ? item['address'] as Map : const {};
      final rawParts = <String>[];
      void pushUnique(dynamic v) {
        final s = v?.toString().trim() ?? '';
        if (s.isNotEmpty && !rawParts.contains(s)) {
          rawParts.add(s);
        }
      }

      if (name.isNotEmpty) pushUnique(name);
      final display = item['display_name']?.toString() ?? '';
      for (final seg in display.split(',')) {
        pushUnique(seg);
        if (rawParts.length >= 4) break;
      }
      if (rawParts.isEmpty) {
        pushUnique(addr['city']);
        pushUnique(addr['county']);
        pushUnique(addr['state']);
        pushUnique(addr['country']);
      }
      if (rawParts.isEmpty) continue;
      out.add(
        EinkWeatherSearchResult(
          label: rawParts.join(' · '),
          displayName: rawParts.first,
          lat: lat,
          lon: lon,
        ),
      );
    }
    return out;
  }

  static Future<Map<String, dynamic>?> _getJson(Uri uri) async {
    final decoded = await _getJsonAny(uri);
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  static Future<dynamic> _getJsonAny(
    Uri uri, {
    Map<String, String>? headers,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 6));
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      headers?.forEach(req.headers.set);
      final resp = await req.close().timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) return null;
      final text = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 6));
      return jsonDecode(text);
    } catch (_) {
      return null;
    } finally {
      client.close(force: false);
    }
  }
}
