import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'quiz_server.dart';

void main() => runApp(const QuizApp());

const bg = Color(0xFF10192E), gold = Color(0xFFF5A524);
// Phones show the quiz inside the app. Windows opens it in the default browser.
final bool useWebView = Platform.isAndroid || Platform.isIOS;

Future<void> openQuiz(BuildContext context, String url, {required bool hosting, QuizServer? server}) async {
  if (useWebView) {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => QuizWebPage(url: url, hosting: hosting, server: server)));
  } else {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }
}

// Host picks .json or .csv question files from the device.
Future<void> importQuestions(BuildContext context, QuizServer server) async {
  final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json', 'csv'], withData: true, allowMultiple: true);
  if (r == null) return;
  final msgs = <String>[];
  for (final f in r.files) {
    try {
      final bytes = f.bytes;
      if (bytes == null) throw const FormatException('Could not read this file.');
      final n = await server.importQuestions(f.name, utf8.decode(bytes, allowMalformed: true));
      msgs.add('${f.name}: $n questions added');
    } on FormatException catch (e) {
      msgs.add('${f.name}: ${e.message}');
    } catch (_) {
      msgs.add('${f.name}: could not be imported');
    }
  }
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msgs.join('\n'))));
}

class QuizApp extends StatelessWidget {
  const QuizApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Quiz night',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(useMaterial3: true, scaffoldBackgroundColor: bg, colorScheme: ColorScheme.fromSeed(seedColor: gold, brightness: Brightness.dark)),
        home: const HomePage(),
      );
}

// ---------------- Home: Host or Join ----------------
class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool busy = false;

  Future<void> _host() async {
    setState(() => busy = true);
    final server = QuizServer();
    try {
      await server.start();
      if (!mounted) return;
      if (useWebView) {
        await openQuiz(context, 'http://127.0.0.1:${server.port}/host', hosting: true, server: server);
      } else {
        await launchUrl(Uri.parse('http://localhost:${server.port}/host'), mode: LaunchMode.externalApplication);
        if (!mounted) return;
        await Navigator.push(context, MaterialPageRoute(builder: (_) => DesktopHostPage(server: server)));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not start hosting: $e')));
    } finally {
      await server.stop();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const Text('Quiz night', textAlign: TextAlign.center, style: TextStyle(fontSize: 38, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  const Text('Works on any Wi-Fi or hotspot, even with no internet.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
                  const SizedBox(height: 36),
                  FilledButton(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56), backgroundColor: gold, foregroundColor: bg),
                    onPressed: busy ? null : _host,
                    child: Text(busy ? 'Starting…' : 'Host a quiz', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: busy ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => const JoinPage())),
                    child: const Text('Join a quiz', style: TextStyle(fontSize: 18)),
                  ),
                ]),
              ),
            ),
          ),
        ),
      );
}

// ---------------- Windows host screen ----------------
class DesktopHostPage extends StatefulWidget {
  final QuizServer server;
  const DesktopHostPage({super.key, required this.server});
  @override
  State<DesktopHostPage> createState() => _DesktopHostPageState();
}

class _DesktopHostPageState extends State<DesktopHostPage> {
  List<String> urls = [];

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    widget.server.lanUrls().then((u) { if (mounted) setState(() => urls = u); });
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    super.dispose();
  }

  Future<void> _open(String path) => launchUrl(Uri.parse('http://localhost:${widget.server.port}$path'), mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('You are hosting'), backgroundColor: bg),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: ListView(children: [
            const Text('Players on the same Wi-Fi open one of these addresses:', style: TextStyle(fontSize: 16)),
            const SizedBox(height: 10),
            if (urls.isEmpty) const Text('No Wi-Fi address found. Connect this computer to the Wi-Fi or hotspot.', style: TextStyle(color: Colors.white70)),
            for (final u in urls) SelectableText(u, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: gold)),
            const SizedBox(height: 8),
            const Text('Or they can use the Join button in this app on their phone or laptop.', style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 24),
            Wrap(spacing: 12, runSpacing: 12, children: [
              FilledButton(onPressed: () => _open('/host'), child: const Text('Open host panel')),
              FilledButton.tonal(onPressed: () => _open('/board'), child: const Text('Open big screen')),
              FilledButton.tonal(onPressed: () => importQuestions(context, widget.server), child: const Text('Import questions')),
              OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Stop hosting')),
            ]),
            const SizedBox(height: 20),
            const Text('Keep this window open while the quiz runs. If Windows asks about the firewall, allow Private networks.', style: TextStyle(color: Colors.white70)),
          ]),
        ),
      );
}

// ---------------- Join: find hosts on the Wi-Fi, or type the address ----------------
class JoinPage extends StatefulWidget {
  const JoinPage({super.key});
  @override
  State<JoinPage> createState() => _JoinPageState();
}

class _JoinPageState extends State<JoinPage> {
  final Map<String, DateTime> seen = {};
  final ctl = TextEditingController();
  RawDatagramSocket? sock;
  Timer? prune;

  @override
  void initState() {
    super.initState();
    _listen();
    prune = Timer.periodic(const Duration(seconds: 3), (_) {
      final before = seen.length;
      seen.removeWhere((_, t) => DateTime.now().difference(t).inSeconds > 8);
      if (mounted && before != seen.length) setState(() {});
    });
  }

  Future<void> _listen() async {
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort, reuseAddress: true);
      sock!.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final d = sock?.receive();
        if (d == null) return;
        final p = utf8.decode(d.data, allowMalformed: true).split('|');
        if (p.length >= 3 && p[0] == 'QUIZHOST' && mounted) {
          setState(() => seen['${d.address.address}:${p[1]}'] = DateTime.now());
        }
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    prune?.cancel();
    sock?.close();
    ctl.dispose();
    super.dispose();
  }

  void _open(String addr) {
    var a = addr.trim();
    if (a.isEmpty) return;
    if (!a.startsWith('http')) a = 'http://$a';
    if (!RegExp(r':\d+$').hasMatch(a)) a = '$a:3000';
    openQuiz(context, a, hosting: false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Join a quiz'), backgroundColor: bg),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: ListView(children: [
            const Text('Quizzes found on this Wi-Fi', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            if (seen.isEmpty) const Text('Looking… make sure you are on the same Wi-Fi as the host.', style: TextStyle(color: Colors.white70)),
            for (final a in seen.keys)
              Card(child: ListTile(title: Text(a), subtitle: const Text('Tap to join'), trailing: const Icon(Icons.chevron_right), onTap: () => _open(a))),
            const SizedBox(height: 28),
            const Text('Or type the host address', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            TextField(
              controller: ctl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '192.168.43.1:3000'),
              onSubmitted: _open,
            ),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => _open(ctl.text), child: const Text('Join')),
          ]),
        ),
      );
}

// ---------------- The quiz screens inside the phone app ----------------
class QuizWebPage extends StatefulWidget {
  final String url;
  final bool hosting;
  final QuizServer? server;
  const QuizWebPage({super.key, required this.url, required this.hosting, this.server});
  @override
  State<QuizWebPage> createState() => _QuizWebPageState();
}

class _QuizWebPageState extends State<QuizWebPage> {
  late final WebViewController c;

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable(); // keep the screen on so the host server stays alive
    c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(bg)
      ..loadRequest(Uri.parse(widget.url));
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(widget.hosting ? 'Stop hosting?' : 'Leave the quiz?'),
              content: Text(widget.hosting ? 'The quiz ends for everyone.' : 'You can join again later.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay')),
                TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(widget.hosting ? 'Stop' : 'Leave')),
              ],
            ),
          );
          if (ok == true && context.mounted) Navigator.of(context).pop();
        },
        child: Scaffold(
          body: SafeArea(child: WebViewWidget(controller: c)),
          bottomNavigationBar: (widget.hosting && widget.server != null)
              ? SafeArea(child: TextButton.icon(onPressed: () => importQuestions(context, widget.server!), icon: const Icon(Icons.upload_file), label: const Text('Import questions')))
              : null,
        ),
      );
}
