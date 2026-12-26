// Komunikacija sa pločom (firmver trmnl_photo_server).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:multicast_dns/multicast_dns.dart';

class BoardInfo {
  final double battery;
  final bool hasImage;
  const BoardInfo(this.battery, this.hasImage);
}

class BoardApi {
  final String host; // "trmnl.local" ili IP adresa
  BoardApi(this.host);

  String? _resolved;

  /// iOS sam razrešava .local adrese; na Android-u ih tražimo preko mDNS-a.
  Future<String> _address() async {
    if (_resolved != null) return _resolved!;
    final h = host.trim();
    if (InternetAddress.tryParse(h) != null || !h.endsWith('.local') || !Platform.isAndroid) {
      return _resolved = h;
    }
    final client = MDnsClient(rawDatagramSocketFactory: (dynamic host, int port,
        {bool? reuseAddress, bool? reusePort, int? ttl}) {
      return RawDatagramSocket.bind(host, port,
          reuseAddress: true, reusePort: false, ttl: ttl ?? 1);
    });
    try {
      await client.start();
      await for (final rec in client
          .lookup<IPAddressResourceRecord>(ResourceRecordQuery.addressIPv4(h))
          .timeout(const Duration(seconds: 2))) {
        return _resolved = rec.address.address;
      }
    } catch (_) {
      // nije nađena - pokušaćemo ponovo
    } finally {
      client.stop();
    }
    throw const SocketException('Ploča nije pronađena');
  }

  Future<Uri> _uri(String path) async => Uri.parse('http://${await _address()}$path');

  Future<BoardInfo> info() async {
    final r = await http.get(await _uri('/api/info')).timeout(const Duration(seconds: 3));
    if (r.statusCode != 200) throw HttpException('info: ${r.statusCode}');
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    return BoardInfo((j['battery'] as num).toDouble(), j['has_image'] == true);
  }

  /// Čeka da se ploča probudi (pritisak na D1) i javi.
  Future<BoardInfo> waitForBoard({
    Duration limit = const Duration(seconds: 120),
    bool Function()? cancelled,
  }) async {
    final end = DateTime.now().add(limit);
    while (DateTime.now().isBefore(end)) {
      if (cancelled?.call() == true) throw const SocketException('Otkazano');
      try {
        return await info();
      } catch (_) {
        _resolved = null; // IP se možda promenio, razreši ponovo
        await Future.delayed(const Duration(milliseconds: 800));
      }
    }
    throw TimeoutException('Ploča se nije javila');
  }

  Future<void> sendImage(Uint8List packed) async {
    final req = http.MultipartRequest('POST', await _uri('/api/image'))
      ..files.add(http.MultipartFile.fromBytes('file', packed, filename: 'image.bin'));
    final resp = await req.send().timeout(const Duration(seconds: 30));
    final body = await resp.stream.bytesToString();
    if (resp.statusCode != 200) throw HttpException('Slanje: $body');
  }

  Future<void> sleep() async {
    try {
      await http.post(await _uri('/api/sleep')).timeout(const Duration(seconds: 20));
    } catch (_) {
      // ploča je možda već zaspala - nije greška
    }
  }
}
