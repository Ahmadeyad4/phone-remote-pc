import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() => runApp(const RemoteApp());

class RemoteApp extends StatelessWidget {
  const RemoteApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'ريموت الابتوب',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          colorSchemeSeed: const Color(0xFF4CC38A),
        ),
        builder: (c, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: const ConnectPage(),
      );
}

/// اتصال WebSocket مع خادم الابتوب
class Remote {
  WebSocketChannel? _ch;
  Future<void> connect(String hostPort, String token) async {
    final ch = WebSocketChannel.connect(
        Uri.parse('ws://$hostPort/ws?k=${Uri.encodeQueryComponent(token)}'));
    await ch.ready;
    _ch = ch;
  }

  Stream<dynamic>? get stream => _ch?.stream;
  void send(Map<String, dynamic> m) => _ch?.sink.add(jsonEncode(m));
  void close() => _ch?.sink.close();
}

/// ---------------- البحث التلقائي عن الابتوب ----------------
class Laptop {
  final String ip, name;
  final int port;
  Laptop(this.ip, this.name, this.port);
}

Future<List<Laptop>> discoverLaptops() async {
  final sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  sock.broadcastEnabled = true;
  final found = <String, Laptop>{};
  sock.listen((ev) {
    if (ev != RawSocketEvent.read) return;
    final d = sock.receive();
    if (d == null) return;
    try {
      final m = jsonDecode(utf8.decode(d.data));
      found[d.address.address] =
          Laptop(d.address.address, '${m['name']}', (m['port'] ?? 8765) as int);
    } catch (_) {}
  });
  for (var i = 0; i < 3; i++) {
    sock.send(utf8.encode('PHONE_REMOTE_DISCOVER'),
        InternetAddress('255.255.255.255'), 8766);
    await Future.delayed(const Duration(milliseconds: 500));
  }
  await Future.delayed(const Duration(milliseconds: 500));
  sock.close();
  return found.values.toList();
}

/// ---------------- شاشة الاتصال ----------------
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  List<Laptop> _laptops = [];
  bool _searching = true;
  String? _msg;

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _msg = null;
    });
    List<Laptop> found = [];
    try {
      found = await discoverLaptops();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _laptops = found;
      _searching = false;
    });
    // ابتوب واحد وكود محفوظ: اتصل مباشرة بدون أي ضغطة
    final pin = (await SharedPreferences.getInstance()).getString('pin');
    if (found.length == 1 && pin != null && mounted) _open(found.first);
  }

  Future<String?> _askPin({bool wrong = false}) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('كود الاقتران'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            hintText: 'الكود الظاهر على شاشة الابتوب',
            errorText: wrong ? 'الكود غير صحيح' : null,
          ),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(context, c.text),
              child: const Text('اتصال')),
        ],
      ),
    );
  }

  Future<void> _open(Laptop l) async {
    final prefs = await SharedPreferences.getInstance();
    var pin = prefs.getString('pin');
    var wrong = false;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (pin == null || wrong) {
        pin = (await _askPin(wrong: wrong))?.trim();
        if (pin == null || pin.isEmpty) return;
      }
      try {
        final r = Remote();
        await r
            .connect('${l.ip}:${l.port}', pin)
            .timeout(const Duration(seconds: 5));
        await prefs.setString('pin', pin);
        if (!mounted) return;
        await Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => PadPage(remote: r)));
        return;
      } catch (_) {
        wrong = true; // غالباً الكود خطأ
        if (!mounted) return;
      }
    }
    if (mounted) setState(() => _msg = 'تعذّر الاتصال. تأكد من الكود ومن أن البرنامج يعمل على الابتوب.');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.touch_app_rounded, size: 56),
                const SizedBox(height: 16),
                Text('ريموت الابتوب',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 24),
                if (_searching) ...[
                  const Center(child: CircularProgressIndicator()),
                  const SizedBox(height: 16),
                  const Text('جارٍ البحث عن الابتوب…', textAlign: TextAlign.center),
                ] else if (_laptops.isEmpty) ...[
                  const Text(
                    'لم أجد أي ابتوب.\nتأكد أن البرنامج يعمل على الابتوب وأن الهاتف على نفس الواي فاي.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _search, child: const Text('بحث مرة أخرى')),
                ] else ...[
                  const Text('اختر الابتوب:', textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  for (final l in _laptops)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.laptop),
                        title: Text(l.name),
                        subtitle: Text(l.ip, textDirection: TextDirection.ltr),
                        onTap: () => _open(l),
                      ),
                    ),
                  TextButton(onPressed: _search, child: const Text('تحديث')),
                ],
                if (_msg != null) ...[
                  const SizedBox(height: 12),
                  Text(_msg!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ],
            ),
          ),
        ),
      );
}

/// ---------------- شاشة التحكم ----------------
class PadPage extends StatefulWidget {
  final Remote remote;
  const PadPage({super.key, required this.remote});
  @override
  State<PadPage> createState() => _PadPageState();
}

class _PadPageState extends State<PadPage> {
  Remote get r => widget.remote;

  // إعدادات
  static const double speed = 1.6;
  static const tapTime = Duration(milliseconds: 220);
  static const tapSlop = 8.0;

  // حالة اللمس
  final Map<int, Offset> _p = {};
  DateTime _down = DateTime.now();
  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);
  double _moved = 0, _rx = 0, _ry = 0, _scrollAcc = 0;
  int _maxFingers = 0;
  bool _drag = false, _touching = false;

  // الكتابة
  final _txt = TextEditingController();
  final _focus = FocusNode();
  String _prev = '';
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _sub = r.stream?.listen((_) {}, onDone: () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    r.close();
    _txt.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onDown(PointerDownEvent e) {
    _p[e.pointer] = e.position;
    _maxFingers = max(_maxFingers, _p.length);
    setState(() => _touching = true);
    if (_p.length == 1) {
      _down = DateTime.now();
      _moved = 0;
      _maxFingers = 1;
      if (DateTime.now().difference(_lastTap) < const Duration(milliseconds: 300)) {
        _drag = true;
        r.send({'t': 'down', 'b': 'left'});
      }
    }
  }

  void _onMove(PointerMoveEvent e) {
    final prev = _p[e.pointer];
    if (prev == null) return;
    final d = e.position - prev;
    _p[e.pointer] = e.position;
    if (_p.length == 1) {
      _moved += d.distance;
      final accel = 1 + min(d.distance / 12, 2);
      _rx += d.dx * speed * accel;
      _ry += d.dy * speed * accel;
      final ix = _rx.truncate(), iy = _ry.truncate();
      if (ix != 0 || iy != 0) {
        r.send({'t': 'move', 'dx': ix, 'dy': iy});
        _rx -= ix;
        _ry -= iy;
      }
    } else if (_p.length == 2) {
      _moved += 99;
      _scrollAcc += d.dy / 2; // كل إصبع يساهم بنصف الحركة
      final steps = (_scrollAcc / 6).truncate();
      if (steps != 0) {
        r.send({'t': 'scroll', 'dx': 0, 'dy': -steps});
        _scrollAcc -= steps * 6;
      }
    }
  }

  void _onUp(PointerEvent e) {
    _p.remove(e.pointer);
    if (_p.isNotEmpty) return;
    setState(() => _touching = false);
    final quick = DateTime.now().difference(_down) < tapTime && _moved < tapSlop;
    if (_drag) {
      r.send({'t': 'up', 'b': 'left'});
      _drag = false;
    } else if (quick) {
      HapticFeedback.selectionClick();
      r.send({'t': 'click', 'b': _maxFingers == 2 ? 'right' : 'left'});
      _lastTap = DateTime.now();
    }
    _maxFingers = 0;
    _scrollAcc = 0;
    _rx = _ry = 0;
  }

  void _onText(String cur) {
    if (cur.length > _prev.length && cur.startsWith(_prev)) {
      r.send({'t': 'text', 's': cur.substring(_prev.length)});
    } else if (cur.length < _prev.length) {
      for (var i = 0; i < _prev.length - cur.length; i++) {
        r.send({'t': 'key', 'k': 'backspace'});
      }
    } else if (cur != _prev) {
      r.send({'t': 'text', 's': cur});
    }
    _prev = cur;
    if (cur.length > 40) {
      _txt.clear();
      _prev = '';
    }
  }

  Widget _key(String label, {String? k, String? combo}) => FilledButton.tonal(
        style: FilledButton.styleFrom(minimumSize: const Size(56, 44)),
        onPressed: () {
          HapticFeedback.selectionClick();
          if (k != null) r.send({'t': 'key', 'k': k});
          if (combo != null) {
            final parts = combo.split('+');
            final key = parts.removeLast();
            r.send({'t': 'combo', 'mods': parts, 'k': key});
          }
        },
        child: Text(label),
      );

  Widget _mouseBtn(String label, String b) => Expanded(
        child: Listener(
          onPointerDown: (_) {
            HapticFeedback.selectionClick();
            r.send({'t': 'down', 'b': b});
          },
          onPointerUp: (_) => r.send({'t': 'up', 'b': b}),
          onPointerCancel: (_) => r.send({'t': 'up', 'b': b}),
          child: Container(
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(label),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('متصل'),
        leading: IconButton(
          icon: const Icon(Icons.link_off),
          tooltip: 'قطع الاتصال',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            children: [
              Expanded(
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onDown,
                  onPointerMove: _onMove,
                  onPointerUp: _onUp,
                  onPointerCancel: _onUp,
                  child: Container(
                    width: double.infinity,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainer,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: _touching ? cs.primary : cs.outlineVariant,
                          width: 1.5),
                    ),
                    child: Text(
                      'اسحب بإصبع للتحريك\nنقرة = كليك · إصبعان = تمرير\nنقرتان ثم سحب = سحب وإفلات',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: cs.onSurfaceVariant, height: 1.6),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                textDirection: TextDirection.ltr,
                children: [
                  _mouseBtn('يسار', 'left'),
                  const SizedBox(width: 8),
                  _mouseBtn('وسط', 'middle'),
                  const SizedBox(width: 8),
                  _mouseBtn('يمين', 'right'),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: [
                  _key('Esc', k: 'esc'),
                  _key('Tab', k: 'tab'),
                  _key('⌫', k: 'backspace'),
                  _key('←', k: 'left'),
                  _key('↑', k: 'up'),
                  _key('↓', k: 'down'),
                  _key('→', k: 'right'),
                  _key('نسخ', combo: 'ctrl+c'),
                  _key('لصق', combo: 'ctrl+v'),
                  _key('تبديل', combo: 'alt+tab'),
                  _key('Win', k: 'win'),
                  _key('🔉', k: 'voldown'),
                  _key('🔊', k: 'volup'),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _txt,
                focusNode: _focus,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: 'اضغط هنا للكتابة على الابتوب',
                ),
                onChanged: _onText,
                onSubmitted: (_) {
                  r.send({'t': 'key', 'k': 'enter'});
                  _txt.clear();
                  _prev = '';
                  _focus.requestFocus();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
