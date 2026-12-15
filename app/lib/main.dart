import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:androidtv_direct/androidtv_direct.dart' as atv;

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
    _events = ch.stream.asBroadcastStream();
  }

  Stream<dynamic>? _events;
  Stream<dynamic>? get stream => _events;
  void send(Map<String, dynamic> m) => _ch?.sink.add(jsonEncode(m));
  void close() => _ch?.sink.close();
}


/// ---------------- اتصال مباشر من الهاتف بالتلفزيون (بروتوكول Android TV الرسمي) ----------------
/// يحاكي نفس رسائل خادم الابتوب (tv_scan / tv_connect / tv_code / tv_key ...) حتى تعمل صفحة TvPage كما هي،
/// لكن الأوامر تذهب مباشرة للتلفزيون بدون ابتوب وبدون أي تطبيق أو خدمة على التلفزيون.
class DirectTvRemote extends Remote {
  final StreamController<dynamic> _ctl = StreamController<dynamic>.broadcast();
  atv.TvPairing? _pairing;
  atv.TvRemote? _tv;
  atv.TvClientIdentity? _id;
  String? _host;
  bool _closed = false;

  @override
  Stream<dynamic>? get stream => _ctl.stream;

  static final Map<String, atv.TvKey> _keyMap = {
    'UP': atv.TvKey.dpadUp,
    'DOWN': atv.TvKey.dpadDown,
    'LEFT': atv.TvKey.dpadLeft,
    'RIGHT': atv.TvKey.dpadRight,
    'OK': atv.TvKey.dpadCenter,
    'BACK': atv.TvKey.back,
    'HOME': atv.TvKey.home,
    'MENU': atv.TvKey.menu,
    'POWER': atv.TvKey.power,
    'VOLUP': atv.TvKey.volumeUp,
    'VOLDOWN': atv.TvKey.volumeDown,
    'MUTE': atv.TvKey.volumeMute,
    'PLAY': atv.TvKey.mediaPlayPause,
    'NEXT': atv.TvKey.mediaNext,
    'PREV': atv.TvKey.mediaPrevious,
    'ENTER': atv.TvKey.enter,
    'DEL': atv.TvKey.del,
    'CHUP': atv.TvKey.channelUp,
    'CHDOWN': atv.TvKey.channelDown,
  };

  Set<atv.TvFeature> get _features => {...atv.TvFeature.defaults, atv.TvFeature.ime};

  void _emit(Map<String, dynamic> m) {
    if (!_ctl.isClosed) _ctl.add(jsonEncode(m));
  }

  Future<atv.TvClientIdentity> _identity() async {
    final cached = _id;
    if (cached != null) return cached;
    final p = await SharedPreferences.getInstance();
    final pem = p.getString('gtv_identity');
    if (pem != null) {
      try {
        final id = atv.TvClientIdentity.fromPem(pem);
        _id = id;
        return id;
      } catch (_) {}
    }
    final id = await atv.TvClientIdentity.generate(now: DateTime.now());
    await p.setString('gtv_identity', id.toPem());
    _id = id;
    return id;
  }

  String _errText(Object e) {
    if (e is atv.TvUnreachableException || e is atv.TvTimeoutException) {
      return 'تعذّر الوصول للتلفزيون. تأكد أنه شغّال وعلى نفس الواي فاي وأن العنوان صحيح.';
    }
    if (e is atv.TvNoServiceException) {
      return 'التلفزيون لا يقبل الاتصال. شغّله بالكامل (ليس وضع الاستعداد) وجرّب مرة ثانية.';
    }
    if (e is atv.TvOutdatedServiceException) {
      return 'خدمة الريموت في هذا التلفزيون قديمة ولا تدعم هذه الطريقة.';
    }
    return 'تعذّر الاتصال بالتلفزيون: $e';
  }

  Future<void> _open(String host, String fingerprint) async {
    _tv = await atv.TvRemote.connect(
      host,
      identity: await _identity(),
      fingerprint: fingerprint,
      features: _features,
    );
  }

  Future<void> _startPairing(String host) async {
    _pairing = await atv.TvPairing.start(host,
        identity: await _identity(), clientName: 'Phone Remote');
    _emit({'t': 'tv_state', 'state': 'need_code'});
  }

  Future<void> _connectTo(String host) async {
    final p = await SharedPreferences.getInstance();
    final fp = p.getString('gtv_fp_$host');
    if (fp != null) {
      try {
        await _open(host, fp);
        _emit({'t': 'tv_state', 'state': 'connected'});
        return;
      } on atv.TvNotPairedException catch (_) {
        // التلفزيون نسي هذا الهاتف: نعيد الاقتران
      } on atv.TvWrongTvException catch (_) {
        // جهاز آخر أخذ نفس العنوان: نعيد الاقتران
      }
    }
    await _startPairing(host);
  }

  Future<void> _finishPairing(String code) async {
    final pairing = _pairing;
    final host = _host;
    if (pairing == null || host == null) return;
    try {
      final res = await pairing.finish(code.trim().toUpperCase());
      final p = await SharedPreferences.getInstance();
      await p.setString('gtv_fp_$host', res.fingerprint);
      _pairing = null;
      await _open(host, res.fingerprint);
      _emit({'t': 'tv_state', 'state': 'connected'});
    } on atv.TvWrongCodeException catch (_) {
      _emit({'t': 'tv_state', 'state': 'need_code', 'msg': 'الكود غير صحيح، جرّب مرة ثانية'});
    } on atv.TvPairingRefusedException catch (_) {
      await _startPairing(host);
      _emit({
        't': 'tv_state',
        'state': 'need_code',
        'msg': 'انتهت المحاولة، اكتب الكود الجديد الظاهر على الشاشة'
      });
    }
  }

  Future<void> _press(atv.TvKey key) async {
    for (var i = 0; i < 2; i++) {
      try {
        if (_tv == null) {
          final host = _host;
          if (host == null || _closed) return;
          final fp = (await SharedPreferences.getInstance()).getString('gtv_fp_$host');
          if (fp == null) return;
          await _open(host, fp);
        }
        _tv?.press(key);
        return;
      } catch (_) {
        _tv = null;
      }
    }
  }

  atv.TvKey? _charKey(String ch) {
    if (RegExp(r'^[a-z]$').hasMatch(ch)) return atv.TvKey.values.byName(ch);
    if (RegExp(r'^[0-9]$').hasMatch(ch)) return atv.TvKey.values.byName('digit$ch');
    switch (ch) {
      case ' ':
        return atv.TvKey.space;
      case '.':
        return atv.TvKey.period;
      case ',':
        return atv.TvKey.comma;
      case '-':
        return atv.TvKey.minus;
      case '@':
        return atv.TvKey.at;
      case '/':
        return atv.TvKey.slash;
    }
    return null;
  }

  Future<void> _text(Map<String, dynamic> m) async {
    final all = m['all'] == null ? null : '${m['all']}';
    final tf = _tv?.textField;
    if (tf != null && all != null) {
      await tf.setText(all);
      return;
    }
    // لا يوجد حقل كتابة نشط: نكتب الأحرف الإنجليزية والأرقام كأزرار
    for (final ch in '${m['s'] ?? ''}'.toLowerCase().split('')) {
      final k = _charKey(ch);
      if (k != null) await _press(k);
    }
  }

  Future<void> _handle(Map<String, dynamic> m) async {
    final t = '${m['t']}';
    try {
      switch (t) {
        case 'tv_scan':
          _emit({'t': 'tv_list', 'tvs': <dynamic>[]});
          break;
        case 'tv_connect':
          _host = '${m['host']}'.trim();
          await _connectTo(_host!);
          break;
        case 'tv_code':
          await _finishPairing('${m['code']}');
          break;
        case 'tv_key':
          final k = _keyMap['${m['k']}'];
          if (k != null) await _press(k);
          break;
        case 'tv_text':
          await _text(m);
          break;
        case 'tv_app':
          try {
            _tv?.openLink('${m['link']}');
          } catch (_) {
            _tv = null;
          }
          break;
      }
    } catch (e) {
      if (t == 'tv_connect' || t == 'tv_code') {
        _emit({'t': 'tv_state', 'state': 'error', 'msg': _errText(e)});
      }
    }
  }

  @override
  void send(Map<String, dynamic> m) {
    _handle(m);
  }

  @override
  void close() {
    _closed = true;
    try {
      _tv?.close();
    } catch (_) {}
    _tv = null;
    if (!_ctl.isClosed) _ctl.close();
  }
}

/// ---------------- التحديث الذاتي ----------------
const String kVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.0.0.0');
const String kRepo =
    String.fromEnvironment('REPO', defaultValue: 'Ahmadeyad4/phone-remote-pc');
const MethodChannel _updateChannel = MethodChannel('pr/update');

class UpdateInfo {
  final String version, url;
  UpdateInfo(this.version, this.url);
}

/// هل الإصدار a أحدث من b؟ (مثال: 1.2.3.5 مقابل 1.2.3.4)
bool isNewer(String a, String b) {
  List<int> parts(String v) =>
      v.split('.').map((e) => int.tryParse(e.trim()) ?? 0).toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < max(x.length, y.length); i++) {
    final xi = i < x.length ? x[i] : 0;
    final yi = i < y.length ? y[i] : 0;
    if (xi != yi) return xi > yi;
  }
  return false;
}

Future<UpdateInfo?> checkUpdate() async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  try {
    final req = await c.getUrl(Uri.parse(
        'https://github.com/$kRepo/releases/download/latest/version.json'));
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final body = await res.transform(utf8.decoder).join();
    final v = '${jsonDecode(body)['version']}';
    if (isNewer(v, kVersion)) {
      return UpdateInfo(v,
          'https://github.com/$kRepo/releases/download/latest/PhoneRemote.apk');
    }
  } catch (_) {
  } finally {
    c.close();
  }
  return null;
}

Future<String> downloadApk(String url, void Function(double) onProgress) async {
  final c = HttpClient();
  try {
    // أحياناً يكون الملف قيد الرفع على GitHub فيرجع 404 لحظياً، فنعيد المحاولة
    HttpClientResponse? ok;
    for (var attempt = 0; attempt < 3; attempt++) {
      final req = await c.getUrl(Uri.parse(url));
      final r = await req.close();
      if (r.statusCode == 200) {
        ok = r;
        break;
      }
      await r.drain<void>();
      if (r.statusCode != 404 || attempt == 2) {
        throw r.statusCode == 404
            ? 'HTTP 404 (الملف لسا ينرفع، جرّب بعد دقيقة)'
            : 'HTTP ${r.statusCode}';
      }
      await Future.delayed(const Duration(seconds: 4));
    }
    final res = ok!;
    final file = File('${Directory.systemTemp.path}/PhoneRemote-update.apk');
    final sink = file.openWrite();
    final total = res.contentLength;
    var got = 0, lastPct = -1;
    await for (final chunk in res) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) {
        final pct = (got * 100 ~/ total);
        if (pct != lastPct) {
          lastPct = pct;
          onProgress(got / total);
        }
      }
    }
    await sink.close();
    if (total > 0 && got != total) throw 'التحميل ناقص';
    return file.path;
  } finally {
    c.close();
  }
}

/// ---------------- البحث التلقائي عن الابتوب ----------------
class Laptop {
  final String ip, name, type; // type: pc أو tv
  final int port;
  Laptop(this.ip, this.name, this.port, [this.type = 'pc']);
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
          Laptop(d.address.address, '${m['name']}', (m['port'] ?? 8765) as int,
              '${m['type'] ?? 'pc'}');
    } catch (_) {}
  });
  final targets = <String>{'255.255.255.255'};
  try {
    for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in ni.addresses) {
        final p = a.address.split('.');
        if (p.length == 4 && !a.isLoopback) targets.add('${p[0]}.${p[1]}.${p[2]}.255');
      }
    }
  } catch (_) {}
  for (var i = 0; i < 3; i++) {
    for (final t in targets) {
      try {
        sock.send(utf8.encode('PHONE_REMOTE_DISCOVER'), InternetAddress(t), 8766);
      } catch (_) {}
    }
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
  bool _searching = false;
  String? _mode; // null = شاشة الاختيار، 'pc' = ابتوب، 'tv' = شاشة
  String? _msg;
  UpdateInfo? _update;
  double? _progress;
  String? _updMsg;

  @override
  void initState() {
    super.initState();
    _checkUpdate();
  }

  Future<void> _checkUpdate({bool manual = false}) async {
    final u = await checkUpdate();
    if (!mounted) return;
    setState(() {
      _update = u;
      _updMsg = null;
    });
    if (manual && u == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('أنت على آخر إصدار')));
    }
  }

  Future<void> _doUpdate() async {
    final u = _update;
    if (u == null) return;
    setState(() {
      _progress = 0;
      _updMsg = null;
    });
    try {
      final path = await downloadApk(u.url, (p) {
        if (mounted) setState(() => _progress = p);
      });
      final r = await _updateChannel.invokeMethod<String>('install', {'path': path});
      if (!mounted) return;
      setState(() {
        _progress = null;
        _updMsg = r == 'need_permission'
            ? 'اسمح لهذا التطبيق بتثبيت التحديثات من الإعدادات، ثم ارجع واضغط «تحديث الآن» مرة ثانية.'
            : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _progress = null;
        _updMsg = 'تعذّر التحديث: $e';
      });
    }
  }

  Widget _updateCard() => Card(
        color: Theme.of(context).colorScheme.primaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('يوجد تحديث جديد: ${_update!.version}',
                  textAlign: TextAlign.center),
              const SizedBox(height: 8),
              if (_progress != null)
                LinearProgressIndicator(value: _progress)
              else
                FilledButton(
                    onPressed: _doUpdate, child: const Text('تحديث الآن')),
              if (_updMsg != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_updMsg!, textAlign: TextAlign.center),
                ),
            ],
          ),
        ),
      );

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _msg = null;
    });
    List<Laptop> found = [];
    try {
      found = await discoverLaptops();
    } catch (_) {}
    found = found.where((l) => l.type == _mode).toList();
    if (!mounted) return;
    setState(() {
      _laptops = found;
      _searching = false;
    });
    // جهاز واحد وكود محفوظ: اتصل مباشرة بدون أي ضغطة
    if (found.length != 1) return;
    final pin = (await SharedPreferences.getInstance())
        .getString('pin_${found.first.ip}');
    if (pin != null && mounted) _open(found.first);
  }

  final _manualIp = TextEditingController();

  Future<void> _openTvDirect() async {
    final r = DirectTvRemote();
    await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => TvPage(remote: r)));
    r.close();
  }

  Future<void> _openManual() async {
    final ip = _manualIp.text.trim();
    if (ip.isEmpty) return;
    final type = _mode ?? 'tv';
    await _open(Laptop(ip, ip, 8765, type));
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
    final key = 'pin_${l.ip}';
    var pin = prefs.getString(key);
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
        await prefs.setString(key, pin);
        if (!mounted) return;
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => l.type == 'tv'
                ? TvPage(remote: r, direct: true)
                : PadPage(remote: r)));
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
            child: Center(child: SingleChildScrollView(child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_update != null) _updateCard(),
                const Icon(Icons.touch_app_rounded, size: 56),
                const SizedBox(height: 16),
                Text(_mode == 'tv' ? 'ريموت الشاشة' : _mode == 'pc' ? 'ريموت الابتوب' : 'Phone Remote',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 24),
                if (_mode == null) ...[
                  FilledButton.icon(
                    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 22)),
                    onPressed: () {
                      setState(() => _mode = 'pc');
                      _search();
                    },
                    icon: const Icon(Icons.laptop),
                    label: const Text('ربط الابتوب', style: TextStyle(fontSize: 18)),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 22)),
                    onPressed: () {
                      setState(() => _mode = 'tv');
                      _search();
                    },
                    icon: const Icon(Icons.tv),
                    label: const Text('ربط الشاشة', style: TextStyle(fontSize: 18)),
                  ),
                ] else ...[
                TextButton.icon(
                  onPressed: () => setState(() {
                    _mode = null;
                    _msg = null;
                  }),
                  icon: const Icon(Icons.arrow_forward),
                  label: const Text('رجوع'),
                ),
                if (_searching) ...[
                  const Center(child: CircularProgressIndicator()),
                  const SizedBox(height: 16),
                  Text(_mode == 'tv' ? 'جارٍ البحث عن الشاشة…' : 'جارٍ البحث عن الابتوب…', textAlign: TextAlign.center),
                ] else if (_laptops.isEmpty) ...[
                  Text(
                    _mode == 'tv'
                        ? 'لم أجد أي شاشة.\nتأكد أن تطبيق التلفزيون مفتوح وخدمة Phone Remote مفعّلة وأن الهاتف على نفس الواي فاي.'
                        : 'لم أجد أي ابتوب.\nتأكد أن البرنامج يعمل على الابتوب وأن الهاتف على نفس الواي فاي.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _search, child: const Text('بحث مرة أخرى')),
                ] else ...[
                  Text(_mode == 'tv' ? 'اختر الشاشة:' : 'اختر الابتوب:', textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  for (final l in _laptops)
                    Card(
                      child: ListTile(
                        leading: Icon(l.type == 'tv' ? Icons.tv : Icons.laptop),
                        title: Text(l.name),
                        subtitle: Text(l.ip, textDirection: TextDirection.ltr),
                        onTap: () => _open(l),
                      ),
                    ),
                  TextButton(onPressed: _search, child: const Text('تحديث')),
                ],
                if (!_searching && _mode != null) ...[
                  const SizedBox(height: 20),
                  Text(_mode == 'tv' ? 'أو اكتب عنوان IP يدوياً (يظهر على شاشة التلفزيون):' : 'أو اكتب عنوان IP الابتوب يدوياً:',
                      textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _manualIp,
                    keyboardType: TextInputType.number,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                        hintText: '192.168.1.50', border: OutlineInputBorder()),
                    onSubmitted: (_) => _openManual(),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(onPressed: _openManual, child: const Text('اتصال بهذا العنوان')),
                  if (_mode == 'tv') ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: _openTvDirect,
                      icon: const Icon(Icons.tv),
                      label: const Text('ريموت أندرويد تي في العادي (بدون ماوس)'),
                    ),
                  ],
                ],
                if (_msg != null) ...[
                  const SizedBox(height: 12),
                  Text(_msg!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
                ],
                const SizedBox(height: 24),
                Text('الإصدار $kVersion',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Theme.of(context).colorScheme.outline)),
                TextButton(
                    onPressed: () => _checkUpdate(manual: true),
                    child: const Text('التحقق من التحديثات')),
              ],
            ))),
          ),
        ),
      );
}

/// ---------------- شاشة التحكم ----------------
class PadPage extends StatefulWidget {
  final Remote remote;
  final bool ownsRemote; // false عند فتحها من شاشة التلفزيون
  const PadPage({super.key, required this.remote, this.ownsRemote = true});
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
    if (widget.ownsRemote) r.close();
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
        actions: [
          if (widget.ownsRemote)
            IconButton(
            icon: const Icon(Icons.tv),
            tooltip: 'التحكم بالتلفزيون',
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => TvPage(remote: r))),
          ),
        ],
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


/// ---------------- التحكم بشاشة Android TV ----------------
enum TvStage { scanning, list, connecting, needCode, ready }

class HoldButton extends StatefulWidget {
  final Widget child;
  final VoidCallback onTrigger;
  final bool repeat;
  final double size;
  const HoldButton({
    super.key,
    required this.child,
    required this.onTrigger,
    this.repeat = false,
    this.size = 64,
  });
  @override
  State<HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<HoldButton> {
  Timer? _t;
  bool _down = false;

  void _press() {
    setState(() => _down = true);
    HapticFeedback.selectionClick();
    widget.onTrigger();
    if (widget.repeat) {
      _t = Timer(const Duration(milliseconds: 400), () {
        _t = Timer.periodic(
            const Duration(milliseconds: 120), (_) => widget.onTrigger());
      });
    }
  }

  void _release() {
    _t?.cancel();
    _t = null;
    if (mounted) setState(() => _down = false);
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = _down ? cs.onPrimary : cs.onSurface;
    return Listener(
      onPointerDown: (_) => _press(),
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: Container(
        width: widget.size,
        height: widget.size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _down ? cs.primary : cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(widget.size / 3),
        ),
        child: IconTheme(
          data: IconThemeData(color: fg),
          child: DefaultTextStyle(
            style: TextStyle(color: fg, fontWeight: FontWeight.w600),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class TvPage extends StatefulWidget {
  final Remote remote;
  final bool direct; // true = متصل مباشرة ببرنامج التلفزيون
  const TvPage({super.key, required this.remote, this.direct = false});
  @override
  State<TvPage> createState() => _TvPageState();
}

class _TvPageState extends State<TvPage> {
  Remote get r => widget.remote;
  TvStage _stage = TvStage.scanning;
  List<Map<String, dynamic>> _tvs = [];
  String? _msg;
  StreamSubscription? _sub;
  final _ip = TextEditingController();
  final _code = TextEditingController();
  final _txt = TextEditingController();
  String _prev = '';
  bool _mouse = false; // false = أزرار، true = ماوس

  @override
  void initState() {
    super.initState();
    _sub = r.stream?.listen(_onMsg, onDone: () {
      if (mounted && widget.direct) Navigator.of(context).maybePop();
    });
    if (widget.direct) {
      _stage = TvStage.ready;
    } else {
      _init();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    if (widget.direct) r.close();
    _ip.dispose();
    _code.dispose();
    _txt.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final last = (await SharedPreferences.getInstance()).getString('tv_ip');
    if (!mounted) return;
    if (last != null && last.isNotEmpty) {
      _ip.text = last;
      _connect(last); // آخر تلفزيون استخدمته: اتصل مباشرة
    } else {
      _scan();
    }
  }

  void _scan() {
    setState(() {
      _stage = TvStage.scanning;
      _msg = null;
    });
    r.send({'t': 'tv_scan'});
  }

  Future<void> _connect(String ip) async {
    final host = ip.trim();
    if (host.isEmpty) return;
    (await SharedPreferences.getInstance()).setString('tv_ip', host);
    if (!mounted) return;
    setState(() {
      _stage = TvStage.connecting;
      _msg = null;
    });
    r.send({'t': 'tv_connect', 'host': host});
  }

  void _onMsg(dynamic raw) {
    Map<String, dynamic> m;
    try {
      m = Map<String, dynamic>.from(jsonDecode(raw as String));
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final t = m['t'];
    if (t == 'tv_list') {
      setState(() {
        _tvs = (m['tvs'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _stage = TvStage.list;
      });
    } else if (t == 'tv_state') {
      final s = m['state'];
      setState(() {
        if (s == 'connected') {
          _stage = TvStage.ready;
        } else if (s == 'need_code') {
          _stage = TvStage.needCode;
          _msg = m['msg'] as String?;
          _code.clear();
        } else {
          _stage = TvStage.list;
          _msg = m['msg'] as String? ?? 'حدث خطأ';
        }
      });
    }
  }

  void _key(String k) => r.send({'t': 'tv_key', 'k': k});

  Widget _k(Widget child, String k, {bool repeat = false, double size = 64}) =>
      HoldButton(
        size: size,
        repeat: repeat,
        onTrigger: () => _key(k),
        child: child,
      );

  Widget _center(String text) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(text),
          ],
        ),
      );

  Widget _listView() => ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (_msg != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_msg!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (_tvs.isEmpty)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text(
                'لم أجد تلفزيون. تأكد أنه شغّال وعلى نفس الواي فاي، أو اكتب عنوانه (IP) أدناه.',
                textAlign: TextAlign.center,
              ),
            ),
          for (final tv in _tvs)
            Card(
              child: ListTile(
                leading: const Icon(Icons.tv),
                title: Text('${tv['name']}'),
                subtitle: Text('${tv['ip']}', textDirection: TextDirection.ltr),
                onTap: () {
                  _ip.text = '${tv['ip']}';
                  _connect('${tv['ip']}');
                },
              ),
            ),
          const SizedBox(height: 8),
          TextButton.icon(
              onPressed: _scan,
              icon: const Icon(Icons.refresh),
              label: const Text('بحث مرة أخرى')),
          const SizedBox(height: 16),
          TextField(
            controller: _ip,
            keyboardType: TextInputType.number,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              labelText: 'عنوان التلفزيون (IP)',
              hintText: '192.168.1.20',
            ),
            onSubmitted: _connect,
          ),
          const SizedBox(height: 8),
          FilledButton(
              onPressed: () => _connect(_ip.text), child: const Text('اتصال')),
        ],
      );

  Widget _codeView() => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.tv, size: 48),
            const SizedBox(height: 12),
            const Text(
              'اكتب الكود الظاهر الآن على شاشة التلفزيون (مرة واحدة فقط).',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _code,
              autofocus: true,
              maxLength: 6,
              textCapitalization: TextCapitalization.characters,
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 28, letterSpacing: 6),
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                errorText: _msg,
              ),
              onSubmitted: _sendCode,
            ),
            const SizedBox(height: 8),
            FilledButton(
                onPressed: () => _sendCode(_code.text),
                child: const Text('تأكيد')),
          ],
        ),
      );

  void _sendCode(String c) {
    if (c.trim().isEmpty) return;
    setState(() {
      _stage = TvStage.connecting;
      _msg = null;
    });
    r.send({'t': 'tv_code', 'code': c.trim()});
  }

  void _onText(String cur) {
    if (cur.length > _prev.length && cur.startsWith(_prev)) {
      r.send({'t': 'tv_text', 's': cur.substring(_prev.length), 'all': cur});
    } else if (cur.length < _prev.length) {
      for (var i = 0; i < _prev.length - cur.length; i++) {
        _key('DEL');
      }
    } else if (cur != _prev) {
      r.send({'t': 'tv_text', 's': cur, 'all': cur});
    }
    _prev = cur;
    if (cur.length > 40) {
      _txt.clear();
      _prev = '';
    }
  }

  Widget _remoteView() {
    const gap = SizedBox(width: 10, height: 10);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // أزرار الاتجاهات
        Center(child: _k(const Icon(Icons.keyboard_arrow_up, size: 34), 'UP', repeat: true, size: 72)),
        gap,
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          textDirection: TextDirection.ltr,
          children: [
            _k(const Icon(Icons.keyboard_arrow_left, size: 34), 'LEFT', repeat: true, size: 72),
            const SizedBox(width: 10),
            _k(const Text('OK', style: TextStyle(fontSize: 18)), 'OK', size: 84),
            const SizedBox(width: 10),
            _k(const Icon(Icons.keyboard_arrow_right, size: 34), 'RIGHT', repeat: true, size: 72),
          ],
        ),
        gap,
        Center(child: _k(const Icon(Icons.keyboard_arrow_down, size: 34), 'DOWN', repeat: true, size: 72)),
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          textDirection: TextDirection.ltr,
          children: [
            _k(const Icon(Icons.arrow_back), 'BACK'),
            _k(const Icon(Icons.home_outlined), 'HOME'),
            _k(const Icon(Icons.menu), 'MENU'),
            _k(const Icon(Icons.power_settings_new), 'POWER'),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          textDirection: TextDirection.ltr,
          children: [
            _k(const Icon(Icons.volume_down), 'VOLDOWN', repeat: true),
            _k(const Icon(Icons.volume_off), 'MUTE'),
            _k(const Icon(Icons.volume_up), 'VOLUP', repeat: true),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          textDirection: TextDirection.ltr,
          children: [
            _k(const Icon(Icons.skip_previous), 'PREV'),
            _k(const Icon(Icons.play_arrow), 'PLAY'),
            _k(const Icon(Icons.skip_next), 'NEXT'),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FilledButton.tonal(
              onPressed: () =>
                  r.send({'t': 'tv_app', 'link': 'https://www.youtube.com'}),
              child: const Text('YouTube'),
            ),
            const SizedBox(width: 10),
            FilledButton.tonal(
              onPressed: () =>
                  r.send({'t': 'tv_app', 'link': 'https://www.netflix.com'}),
              child: const Text('Netflix'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _txt,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'اكتب هنا ليظهر النص في حقل البحث على التلفزيون',
          ),
          onChanged: _onText,
          onSubmitted: (_) {
            _key('ENTER');
            _txt.clear();
            _prev = '';
          },
        ),
      ],
    );
  }

  Widget _directBody() => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                    value: false,
                    icon: Icon(Icons.gamepad_outlined),
                    label: Text('الأزرار')),
                ButtonSegment(
                    value: true,
                    icon: Icon(Icons.mouse),
                    label: Text('الماوس')),
              ],
              selected: {_mouse},
              onSelectionChanged: (v) => setState(() => _mouse = v.first),
            ),
          ),
          Expanded(
              child: _mouse ? TvMouseView(remote: r) : _remoteView()),
        ],
      );

  @override
  Widget build(BuildContext context) {
    Widget body;
    switch (_stage) {
      case TvStage.scanning:
        body = _center('جارٍ البحث عن التلفزيون…');
        break;
      case TvStage.connecting:
        body = _center('جارٍ الاتصال بالتلفزيون…');
        break;
      case TvStage.list:
        body = _listView();
        break;
      case TvStage.needCode:
        body = _codeView();
        break;
      case TvStage.ready:
        body = widget.direct ? _directBody() : _remoteView();
        break;
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('ريموت التلفزيون'),
        actions: [
          if (_stage == TvStage.ready && !widget.direct)
            IconButton(
              icon: const Icon(Icons.swap_horiz),
              tooltip: 'تغيير التلفزيون',
              onPressed: _scan,
            ),
        ],
      ),
      body: SafeArea(child: body),
    );
  }
}


/// ---------------- ماوس التلفزيون: مساحة تحريك + كليك يسار/يمين + حلقة تمرير ----------------
class TvMouseView extends StatefulWidget {
  final Remote remote;
  const TvMouseView({super.key, required this.remote});
  @override
  State<TvMouseView> createState() => _TvMouseViewState();
}

class _TvMouseViewState extends State<TvMouseView> {
  Remote get r => widget.remote;

  static const double speed = 1.8;
  static const tapTime = Duration(milliseconds: 220);
  static const tapSlop = 8.0;

  final Map<int, Offset> _p = {};
  DateTime _down = DateTime.now();
  DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);
  double _moved = 0, _rx = 0, _ry = 0, _scrollAcc = 0;
  double _wheelAcc = 0, _wheelPos = 0;
  bool _drag = false, _touching = false, _wheelOn = false;

  void _onDown(PointerDownEvent e) {
    _p[e.pointer] = e.position;
    setState(() => _touching = true);
    if (_p.length == 1) {
      _down = DateTime.now();
      _moved = 0;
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
      _scrollAcc += d.dy / 2;
      final steps = (_scrollAcc / 6).truncate();
      if (steps != 0) {
        r.send({'t': 'scroll', 'dx': 0, 'dy': -steps});
        _scrollAcc -= steps * 6;
      }
    }
  }

  void _onUp(PointerEvent e) {
    final wasTwo = _p.length >= 2;
    _p.remove(e.pointer);
    if (_p.isNotEmpty) return;
    setState(() => _touching = false);
    final quick = DateTime.now().difference(_down) < tapTime && _moved < tapSlop;
    if (_drag) {
      r.send({'t': 'up', 'b': 'left'});
      _drag = false;
    } else if (quick) {
      HapticFeedback.selectionClick();
      r.send({'t': 'click', 'b': wasTwo ? 'right' : 'left'});
      _lastTap = DateTime.now();
    }
    _scrollAcc = 0;
    _rx = _ry = 0;
  }

  void _wheelMove(PointerMoveEvent e) {
    _wheelAcc += e.delta.dy;
    setState(() => _wheelPos = (_wheelPos + e.delta.dy) % 16);
    final steps = (_wheelAcc / 8).truncate();
    if (steps != 0) {
      HapticFeedback.selectionClick();
      r.send({'t': 'scroll', 'dx': 0, 'dy': -steps});
      _wheelAcc -= steps * 8;
    }
  }

  Widget _wheel(ColorScheme cs) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => setState(() => _wheelOn = true),
        onPointerMove: _wheelMove,
        onPointerUp: (_) => setState(() {
          _wheelOn = false;
          _wheelAcc = 0;
        }),
        onPointerCancel: (_) => setState(() {
          _wheelOn = false;
          _wheelAcc = 0;
        }),
        child: Container(
          width: 64,
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(32),
            border: Border.all(
                color: _wheelOn ? cs.primary : cs.outlineVariant, width: 1.5),
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Icon(Icons.keyboard_arrow_up, color: cs.onSurfaceVariant),
              Expanded(
                child: ClipRect(
                  child: CustomPaint(
                    size: Size.infinite,
                    painter: _WheelPainter(_wheelPos, cs.onSurfaceVariant),
                  ),
                ),
              ),
              Icon(Icons.keyboard_arrow_down, color: cs.onSurfaceVariant),
              const SizedBox(height: 10),
            ],
          ),
        ),
      );

  Widget _btn(String label, String b) => Expanded(
        child: Listener(
          onPointerDown: (_) {
            HapticFeedback.selectionClick();
            r.send({'t': 'down', 'b': b});
          },
          onPointerUp: (_) => r.send({'t': 'up', 'b': b}),
          onPointerCancel: (_) => r.send({'t': 'up', 'b': b}),
          child: Container(
            height: 68,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(label, style: const TextStyle(fontSize: 16)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Expanded(
            child: Row(
              textDirection: TextDirection.ltr,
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
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainer,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                            color: _touching ? cs.primary : cs.outlineVariant,
                            width: 1.5),
                      ),
                      child: Text(
                        'اسحب لتحريك المؤشر\nنقرة = كليك · نقرتان ثم سحب = سحب\nإصبعان = تمرير',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: cs.onSurfaceVariant, height: 1.6),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                _wheel(cs),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            textDirection: TextDirection.ltr,
            children: [
              _btn('كليك يسار', 'left'),
              const SizedBox(width: 10),
              _btn('كليك يمين (رجوع)', 'right'),
            ],
          ),
        ],
      ),
    );
  }
}

class _WheelPainter extends CustomPainter {
  final double pos;
  final Color color;
  _WheelPainter(this.pos, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withOpacity(0.55)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (double y = pos - 16; y < size.height; y += 16) {
      canvas.drawLine(Offset(size.width * 0.28, y), Offset(size.width * 0.72, y), paint);
    }
  }

  @override
  bool shouldRepaint(_WheelPainter o) => o.pos != pos;
}
