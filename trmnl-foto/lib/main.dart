import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'board_api.dart';
import 'eink.dart';

void main() => runApp(const TrmnlFotoApp());

class TrmnlFotoApp extends StatelessWidget {
  const TrmnlFotoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TRMNL Foto',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.blueGrey, useMaterial3: true),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

enum Stage { idle, processing, waiting, sending, done, error }

class _HomePageState extends State<HomePage> {
  Uint8List? _source;
  EinkResult? _result;
  FitMode _fit = FitMode.crop;
  DitherMode _dither = DitherMode.atkinson;
  double _white = 248;
  bool _sleepAfter = true;
  String _host = 'trmnl.local';

  Stage _stage = Stage.idle;
  String _status = 'Izaberi fotografiju';
  bool _cancel = false;
  int _processRun = 0;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) => setState(() {
          _host = p.getString('host') ?? 'trmnl.local';
          _sleepAfter = p.getBool('sleepAfter') ?? true;
        }));
  }

  Future<void> _pick() async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null) return;
    _source = await file.readAsBytes();
    await _process();
  }

  Future<void> _process() async {
    final src = _source;
    if (src == null) return;
    final run = ++_processRun;
    setState(() {
      _stage = Stage.processing;
      _status = 'Pripremam sliku...';
    });
    try {
      final r = await compute(
        processImage,
        EinkParams(sourceBytes: src, fit: _fit, dither: _dither, white: _white.round()),
      );
      if (run != _processRun) return; // u međuvremenu promenjena podešavanja
      setState(() {
        _result = r;
        _stage = Stage.idle;
        _status = r.portrait
            ? 'Uspravna slika: ploču okreni uspravno'
            : 'Spremno za slanje';
      });
    } catch (e) {
      setState(() {
        _stage = Stage.error;
        _status = 'Greška pri obradi: $e';
      });
    }
  }

  Future<void> _send() async {
    final r = _result;
    if (r == null) return;
    _cancel = false;
    final api = BoardApi(_host);
    try {
      setState(() {
        _stage = Stage.waiting;
        _status = 'Pritisni D1 na ploči...';
      });
      await api.waitForBoard(cancelled: () => _cancel);

      setState(() {
        _stage = Stage.sending;
        _status = 'Šaljem sliku...';
      });
      await api.sendImage(r.packed);
      if (_sleepAfter) await api.sleep();

      setState(() {
        _stage = Stage.done;
        _status = 'Poslato! Ploča crta sliku.';
      });
    } catch (e) {
      setState(() {
        _stage = _cancel ? Stage.idle : Stage.error;
        _status = _cancel ? 'Otkazano' : 'Nije uspelo: $e';
      });
    }
  }

  Future<void> _settings() async {
    final hostCtl = TextEditingController(text: _host);
    var sleepAfter = _sleepAfter;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Podešavanja'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: hostCtl,
              decoration: const InputDecoration(
                labelText: 'Adresa ploče',
                helperText: 'trmnl.local ili IP adresa sa ekrana ploče',
              ),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Uspavaj ploču posle slanja'),
              value: sleepAfter,
              onChanged: (v) => setD(() => sleepAfter = v),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Otkaži')),
            FilledButton(
              onPressed: () async {
                final p = await SharedPreferences.getInstance();
                await p.setString('host', hostCtl.text.trim());
                await p.setBool('sleepAfter', sleepAfter);
                setState(() {
                  _host = hostCtl.text.trim();
                  _sleepAfter = sleepAfter;
                });
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Sačuvaj'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = _stage == Stage.processing || _stage == Stage.waiting || _stage == Stage.sending;
    return Scaffold(
      appBar: AppBar(
        title: const Text('TRMNL Foto'),
        actions: [IconButton(onPressed: _settings, icon: const Icon(Icons.settings))],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            AspectRatio(
              aspectRatio: _result?.portrait == true ? 3 / 5 : 5 / 3,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFD6D3CA),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.black26),
                ),
                clipBehavior: Clip.antiAlias,
                child: _result == null
                    ? const Center(child: Icon(Icons.photo, size: 64, color: Colors.black38))
                    : Image.memory(_result!.previewPng,
                        fit: BoxFit.contain, filterQuality: FilterQuality.none, gaplessPlayback: true),
              ),
            ),
            const SizedBox(height: 8),
            Row(children: [
              if (busy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              if (busy) const SizedBox(width: 8),
              Expanded(
                child: Text(_status,
                    style: TextStyle(color: _stage == Stage.error ? Colors.red : null)),
              ),
            ]),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              onPressed: busy ? null : _pick,
              icon: const Icon(Icons.photo_library),
              label: const Text('Izaberi fotografiju'),
            ),
            const SizedBox(height: 16),
            const Text('Uklapanje'),
            SegmentedButton<FitMode>(
              segments: const [
                ButtonSegment(value: FitMode.crop, label: Text('Popuni ekran')),
                ButtonSegment(value: FitMode.pad, label: Text('Cela slika')),
              ],
              selected: {_fit},
              onSelectionChanged: busy
                  ? null
                  : (s) {
                      setState(() => _fit = s.first);
                      _process();
                    },
            ),
            const SizedBox(height: 12),
            const Text('Tačkice (dithering)'),
            SegmentedButton<DitherMode>(
              segments: const [
                ButtonSegment(value: DitherMode.atkinson, label: Text('Čisto')),
                ButtonSegment(value: DitherMode.floydSteinberg, label: Text('Fino')),
                ButtonSegment(value: DitherMode.none, label: Text('Bez')),
              ],
              selected: {_dither},
              onSelectionChanged: busy
                  ? null
                  : (s) {
                      setState(() => _dither = s.first);
                      _process();
                    },
            ),
            const SizedBox(height: 12),
            Text('Belina: ${_white.round()}'),
            Slider(
              min: 200,
              max: 255,
              divisions: 55,
              value: _white,
              onChanged: busy ? null : (v) => setState(() => _white = v),
              onChangeEnd: (_) => _process(),
            ),
            const SizedBox(height: 8),
            if (_stage == Stage.waiting)
              OutlinedButton(
                onPressed: () => _cancel = true,
                child: const Text('Otkaži'),
              )
            else
              FilledButton.icon(
                onPressed: (_result == null || busy) ? null : _send,
                icon: const Icon(Icons.send),
                label: const Text('Pošalji na ploču'),
              ),
          ],
        ),
      ),
    );
  }
}
