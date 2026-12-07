// The quiz server that runs INSIDE the host phone. Same rules as the web version:
// first correct answer wins the point for that player's group.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

const int discoveryPort = 41234;

class Question {
  final String q;
  final List<String> options;
  final int answer;
  Question(this.q, this.options, this.answer);
}

class Section {
  final String title;
  final List<Question> questions;
  Section(this.title, this.questions);
}

class Player {
  final String id, ref, name;
  String group;
  num score = 0;
  Player(this.id, this.ref, this.name, this.group);
}

class ApiError implements Exception {
  final int status;
  final String message;
  ApiError(this.status, this.message);
}

class QuizServer {
  QuizServer({this.preferredPort = 3000});
  final int preferredPort;
  int port = 0;
  HttpServer? _server;
  String _html = '';
  Map<String, Section> bank = {};
  int bankVersion = 0;
  final Random _rng = Random.secure();
  final Set<HttpResponse> _clients = {};
  Timer? _timer, _ping, _beacon;
  RawDatagramSocket? _udp;

  // ---- game state ----
  String phase = 'lobby'; // lobby | question | reveal | finished
  List<String> groups = ['Group A', 'Group B'];
  int timeSec = 20;
  final Map<String, Player> players = {};
  Map<String, num> scores = {};
  List<Question> queue = [];
  int idx = -1, total = 0, startedAt = 0, endsAt = 0;
  Question? q;
  List<Map<String, dynamic>> answers = [];
  Map<String, dynamic>? winner;

  // ---- team mode state ----
  String mode = 'race'; // race (fastest finger) | team (groups discuss, host picks questions)
  Map<String, int> caps = {}; // group -> max members (0 = no limit)
  int mainSec = 30, bonusSec = 15, turnPtr = 0, curIdx = -1;
  num pts = 1;
  String turnGroup = '';
  final Set<int> used = {};
  final Map<String, Map<String, dynamic>> gAns = {};
  Map<String, dynamic>? awarded;
  static const palette = ['#d9363e', '#2f6fdd', '#1f9d68', '#c77d0a', '#8a4fe0', '#d6478a', '#0f93a3', '#6b7785'];

  // ---- lifecycle ----
  Future<void> start() async {
    _html = await rootBundle.loadString('assets/index.html');
    await loadBank();
    for (var p = preferredPort; p < preferredPort + 20; p++) {
      try {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, p);
        port = p;
        break;
      } catch (_) {}
    }
    if (_server == null) throw StateError('Could not open a network port.');
    _server!.listen((r) => _handle(r));
    _ping = Timer.periodic(const Duration(seconds: 15), (_) => _broadcast(': ping\n\n'));
    await _startBeacon();
  }

  Future<void> stop() async {
    _timer?.cancel();
    _ping?.cancel();
    _beacon?.cancel();
    _udp?.close();
    for (final c in _clients.toList()) {
      try { await c.close(); } catch (_) {}
    }
    _clients.clear();
    await _server?.close(force: true);
  }

  List<Question> _toQuestions(List raw) {
    final qs = <Question>[];
    for (final x in raw) {
      if (x is! Map) continue;
      final opts = (x['options'] as List?)?.map((e) => e.toString()).toList();
      final ans = x['answer'];
      if (x['q'] != null && opts != null && opts.length >= 2 && ans is int && ans >= 0 && ans < opts.length) {
        qs.add(Question(x['q'].toString(), opts, ans));
      }
    }
    return qs;
  }

  Future<Directory> _userDir() async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/quiz_questions');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<void> loadBank() async {
    final out = <String, Section>{};
    try {
      final index = jsonDecode(await rootBundle.loadString('assets/questions/index.json')) as List;
      for (final f in index) {
        try {
          final d = jsonDecode(await rootBundle.loadString('assets/questions/$f')) as Map<String, dynamic>;
          final qs = _toQuestions(d['questions'] as List? ?? []);
          if (qs.isNotEmpty) out[f.toString()] = Section((d['title'] ?? f).toString(), qs);
        } catch (_) {}
      }
    } catch (_) {}
    try {
      final dir = await _userDir();
      for (final e in dir.listSync()) {
        if (e is! File || !e.path.endsWith('.json')) continue;
        try {
          final d = jsonDecode(await e.readAsString()) as Map<String, dynamic>;
          final qs = _toQuestions(d['questions'] as List? ?? []);
          final name = e.uri.pathSegments.last;
          if (qs.isNotEmpty) out['mine:$name'] = Section((d['title'] ?? name).toString(), qs);
        } catch (_) {}
      }
    } catch (_) {}
    bank = out;
  }

  // Host uploads a .json or .csv file. It is saved on the phone/laptop and appears in the host panel.
  Future<int> importQuestions(String fileName, String content) async {
    final base = fileName.replaceAll(RegExp(r'\.[^.]*$'), '');
    final safe = base.replaceAll(RegExp(r'[^A-Za-z0-9_\-]+'), '_');
    var title = base;
    List<Question> qs;
    if (fileName.toLowerCase().endsWith('.csv')) {
      qs = _parseCsv(content);
    } else {
      final d = jsonDecode(content);
      if (d is Map && d['title'] != null) title = d['title'].toString();
      qs = _toQuestions((d is Map ? d['questions'] : d) as List? ?? []);
    }
    if (qs.isEmpty) throw const FormatException('No valid questions found in this file.');
    final dir = await _userDir();
    await File('${dir.path}/$safe.json').writeAsString(jsonEncode({
      'title': title,
      'questions': qs.map((x) => {'q': x.q, 'options': x.options, 'answer': x.answer}).toList(),
    }));
    await loadBank();
    bankVersion++;
    _push();
    return qs.length;
  }

  // CSV columns: question, option A, option B, ..., correct answer (A-F or 1-6)
  List<Question> _parseCsv(String text) {
    final out = <Question>[];
    for (final r in _csvRows(text)) {
      if (r.length < 4 || r[0].isEmpty) continue;
      final ansRaw = r.last.toUpperCase();
      final opts = r.sublist(1, r.length - 1).where((x) => x.isNotEmpty).toList();
      int? a;
      if (ansRaw.length == 1 && ansRaw.codeUnitAt(0) >= 65 && ansRaw.codeUnitAt(0) <= 70) {
        a = ansRaw.codeUnitAt(0) - 65;
      } else {
        final n = int.tryParse(ansRaw);
        if (n != null) a = n - 1;
      }
      if (a == null || opts.length < 2 || a < 0 || a >= opts.length) continue; // also skips a header row
      out.add(Question(r[0], opts, a));
    }
    return out;
  }

  List<List<String>> _csvRows(String text) {
    final rows = <List<String>>[];
    var row = <String>[];
    final f = StringBuffer();
    var inQ = false;
    final s = text.replaceFirst('\uFEFF', '');
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (inQ) {
        if (c == '"') {
          if (i + 1 < s.length && s[i + 1] == '"') { f.write('"'); i++; } else { inQ = false; }
        } else { f.write(c); }
      } else if (c == '"') {
        inQ = true;
      } else if (c == ',') {
        row.add(f.toString().trim());
        f.clear();
      } else if (c == '\n' || c == '\r') {
        if (c == '\r' && i + 1 < s.length && s[i + 1] == '\n') i++;
        row.add(f.toString().trim());
        f.clear();
        if (row.any((x) => x.isNotEmpty)) rows.add(row);
        row = <String>[];
      } else { f.write(c); }
    }
    row.add(f.toString().trim());
    if (row.any((x) => x.isNotEmpty)) rows.add(row);
    return rows;
  }

  // ---- state -> json (the correct answer is only included after time is up) ----
  Map<String, dynamic> pub() => {
        'now': DateTime.now().millisecondsSinceEpoch,
        'phase': phase,
        'bankV': bankVersion,
        'timeSec': timeSec,
        'n': idx + 1,
        'total': total,
        'endsAt': endsAt,
        'groups': List.generate(groups.length, (i) {
          final g = groups[i];
          return {
            'name': g,
            'score': scores[g] ?? 0,
            'members': players.values.where((p) => p.group == g).length,
            'cap': caps[g] ?? 0,
            'color': palette[i % palette.length],
          };
        }),
        'players': players.values.map((p) => {'ref': p.ref, 'name': p.name, 'group': p.group, 'score': p.score}).toList(),
        'question': (q != null && (phase == 'question' || phase == 'reveal' || phase == 'bonus')) ? {'q': q!.q, 'options': q!.options} : null,
        'correct': (q != null && phase == 'reveal') ? q!.answer : null,
        'answers': answers,
        'winner': winner,
        'mode': mode,
        'pts': pts,
        'mainSec': mainSec,
        'bonusSec': bonusSec,
        'turn': turnGroup,
        'next': groups.isEmpty ? '' : groups[turnPtr % groups.length],
        'gstat': mode == 'team' && (phase == 'question' || phase == 'bonus' || phase == 'reveal') ? _gstat() : [],
        'board': mode == 'team' && phase != 'lobby' ? List.generate(queue.length, (i) => {'n': i + 1, 'used': used.contains(i)}) : [],
        'awarded': phase == 'reveal' ? awarded : null,
      };

  void _broadcast(String data) {
    for (final c in _clients.toList()) {
      try { c.write(data); } catch (_) { _clients.remove(c); }
    }
  }

  void _push() => _broadcast('data: ${jsonEncode(pub())}\n\n');

  void _endQuestion() {
    _timer?.cancel();
    if (phase != 'question') return;
    phase = 'reveal';
    _push();
  }

  void _nextQuestion() {
    idx++;
    if (idx >= queue.length) {
      phase = 'finished';
      q = null;
      endsAt = 0;
      _push();
      return;
    }
    q = queue[idx];
    answers = [];
    winner = null;
    phase = 'question';
    startedAt = DateTime.now().millisecondsSinceEpoch;
    endsAt = startedAt + timeSec * 1000;
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: timeSec * 1000 + 150), _endQuestion);
    _push();
  }

  // ---- team mode ----
  List<Map<String, dynamic>> _gstat() => groups.map((g) {
        final a = gAns[g];
        return <String, dynamic>{
          'name': g,
          'answered': a != null,
          'by': a?['name'],
          'correct': a?['correct'],
          'choice': phase == 'reveal' ? a?['choice'] : null,
        };
      }).toList();

  void _award(Player p, num points, String kind) {
    p.score += points;
    scores[p.group] = (scores[p.group] ?? 0) + points;
    awarded = {'group': p.group, 'name': p.name, 'points': points, 'kind': kind};
  }

  // Host picks a question number. The group in turn gets the first chance.
  void _pickQuestion(int i, String? g) {
    if (phase != 'board') throw ApiError(409, 'Finish the current question first.');
    if (i < 0 || i >= queue.length || used.contains(i)) throw ApiError(409, 'Pick a question number that is still free.');
    used.add(i);
    curIdx = i;
    idx = i;
    q = queue[i];
    gAns.clear();
    awarded = null;
    turnGroup = (g != null && groups.contains(g)) ? g : groups[turnPtr % groups.length];
    turnPtr = groups.indexOf(turnGroup) + 1;
    phase = 'question';
    startedAt = DateTime.now().millisecondsSinceEpoch;
    endsAt = startedAt + mainSec * 1000;
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: mainSec * 1000 + 150), _startBonus);
    _push();
  }

  // The group in turn missed it (wrong or no answer): the other groups may answer for half points.
  void _startBonus() {
    _timer?.cancel();
    if (phase != 'question') return;
    final others = groups.where((x) => x != turnGroup && players.values.any((p) => p.group == x));
    if (others.isEmpty) {
      _teamReveal();
      return;
    }
    phase = 'bonus';
    startedAt = DateTime.now().millisecondsSinceEpoch;
    endsAt = startedAt + bonusSec * 1000;
    _timer = Timer(Duration(milliseconds: bonusSec * 1000 + 150), _teamReveal);
    _push();
  }

  void _teamReveal() {
    _timer?.cancel();
    if (phase != 'question' && phase != 'bonus') return;
    phase = 'reveal';
    endsAt = 0;
    _push();
  }

  // One answer per group: the first member to lock in decides it, and earns the individual points.
  Map<String, dynamic> _teamAnswer(Player p, dynamic choice) {
    if ((phase != 'question' && phase != 'bonus') || q == null) throw ApiError(409, 'This question is closed.');
    if (choice is! int || choice < 0 || choice >= q!.options.length) throw ApiError(400, 'Pick one of the options.');
    final g = p.group;
    if (phase == 'question' && g != turnGroup) throw ApiError(409, '$turnGroup is answering. Wait for the bonus round.');
    if (phase == 'bonus' && g == turnGroup) throw ApiError(409, 'Your group already had its turn.');
    final by = gAns[g]?['name'];
    if (by != null) throw ApiError(409, '$by already locked in the answer for your group.');
    final correct = choice == q!.answer;
    gAns[g] = {'ref': p.ref, 'name': p.name, 'choice': choice, 'correct': correct, 'ms': DateTime.now().millisecondsSinceEpoch - startedAt};
    if (phase == 'question') {
      if (correct) {
        _award(p, pts, 'main');
        _teamReveal();
      } else {
        _startBonus();
      }
    } else if (correct) {
      _award(p, pts / 2, 'bonus');
      _teamReveal();
    } else if (groups.where((x) => x != turnGroup && players.values.any((m) => m.group == x)).every((x) => gAns.containsKey(x))) {
      _teamReveal();
    } else {
      _push();
    }
    return {'correct': correct};
  }

  // ---- network helpers ----
  Future<List<String>> lanUrls() async {
    final out = <String>[];
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false)) {
        for (final a in i.addresses) { out.add('http://${a.address}:$port'); }
      }
    } catch (_) {}
    return out;
  }

  // Only requests coming from this phone itself count as the host.
  Future<bool> _isHost(HttpRequest req) async {
    final addr = req.connectionInfo?.remoteAddress;
    if (addr == null) return false;
    if (addr.isLoopback) return true;
    try {
      for (final i in await NetworkInterface.list()) {
        for (final a in i.addresses) { if (a.address == addr.address) return true; }
      }
    } catch (_) {}
    return false;
  }

  // Tell other phones on the Wi-Fi that a quiz is available (UDP broadcast every 2 s).
  Future<void> _startBeacon() async {
    try {
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _udp!.broadcastEnabled = true;
      _beacon = Timer.periodic(const Duration(seconds: 2), (_) => _beaconOnce());
    } catch (_) {}
  }

  Future<void> _beaconOnce() async {
    final s = _udp;
    if (s == null) return;
    final msg = utf8.encode('QUIZHOST|$port|Quiz host');
    final targets = <String>{'255.255.255.255'};
    for (final u in await lanUrls()) {
      final ip = Uri.parse(u).host.split('.');
      if (ip.length == 4) targets.add('${ip[0]}.${ip[1]}.${ip[2]}.255');
    }
    for (final t in targets) {
      try { s.send(msg, InternetAddress(t), discoveryPort); } catch (_) {}
    }
  }

  String _hex(int n) => List.generate(n, (_) => _rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  Future<void> _json(HttpResponse res, int code, Object? d) async {
    res.statusCode = code;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(d));
    await res.close();
  }

  // ---- request handling ----
  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    final url = req.uri.path;
    try {
      if (req.method == 'GET' && ['/', '/host', '/board'].contains(url)) {
        res.headers.contentType = ContentType.html;
        res.write(_html);
        await res.close();
        return;
      }
      if (req.method == 'GET' && url == '/api/info') {
        final host = await _isHost(req);
        await _json(res, 200, {
          'isHost': host,
          'urls': await lanUrls(),
          'bank': host ? bank.entries.map((e) => {'file': e.key, 'title': e.value.title, 'count': e.value.questions.length}).toList() : [],
        });
        return;
      }
      if (req.method == 'GET' && url == '/api/events') {
        res.headers.set('Content-Type', 'text/event-stream');
        res.headers.set('Cache-Control', 'no-cache');
        res.bufferOutput = false;
        res.write('data: ${jsonEncode(pub())}\n\n');
        _clients.add(res);
        res.done.catchError((_) {}).whenComplete(() => _clients.remove(res));
        return;
      }
      if (req.method != 'POST') {
        await _json(res, 404, {'error': 'Not found'});
        return;
      }
      final raw = await utf8.decoder.bind(req).join();
      Map<String, dynamic> b = {};
      if (raw.isNotEmpty) {
        try { b = jsonDecode(raw) as Map<String, dynamic>; } catch (_) { throw ApiError(400, 'Bad request.'); }
      }
      if (url.startsWith('/api/host/') && !await _isHost(req)) throw ApiError(403, 'Only the host device can do this.');

      switch (url) {
        case '/api/join':
          {
            var name = (b['name'] ?? '').toString().trim();
            if (name.length > 20) name = name.substring(0, 20);
            if (name.isEmpty) throw ApiError(400, 'Enter your name.');
            if (players.values.any((p) => p.name.toLowerCase() == name.toLowerCase())) {
              throw ApiError(409, 'That name is taken. Pick another.');
            }
            final g = b['group'];
            final group = (g is String && groups.contains(g)) ? g : groups.first;
            final cap = caps[group] ?? 0;
            if (cap > 0 && players.values.where((x) => x.group == group).length >= cap) {
              throw ApiError(409, 'That group is full. Pick another group.');
            }
            final id = _hex(8), ref = _hex(3);
            players[id] = Player(id, ref, name, group);
            _push();
            await _json(res, 200, {'id': id, 'ref': ref});
            return;
          }
        case '/api/answer':
          {
            final p = players[b['id']];
            if (p == null) throw ApiError(404, 'Join the game first.');
            if (mode == 'team') {
              await _json(res, 200, _teamAnswer(p, b['choice']));
              return;
            }
            if (phase != 'question' || q == null) throw ApiError(409, 'This question is closed.');
            if (answers.any((a) => a['ref'] == p.ref)) throw ApiError(409, 'You already answered.');
            final choice = b['choice'];
            final correct = choice is int && choice == q!.answer;
            answers.add({'ref': p.ref, 'name': p.name, 'group': p.group, 'correct': correct, 'ms': DateTime.now().millisecondsSinceEpoch - startedAt});
            if (correct && winner == null) {
              winner = {'ref': p.ref, 'name': p.name, 'group': p.group};
              p.score++;
              scores[p.group] = (scores[p.group] ?? 0) + 1;
            }
            if (answers.length >= players.length) { _endQuestion(); } else { _push(); }
            await _json(res, 200, {'correct': correct});
            return;
          }
        case '/api/host/config':
          {
            if (phase != 'lobby') throw ApiError(409, 'Settings can only change in the lobby.');
            final names = <String>[];
            final newCaps = <String, int>{};
            for (final item in (b['groups'] as List? ?? [])) {
              var name = item.toString().trim();
              var cap = 0;
              final m = RegExp(r'^(.*?)\s*:\s*(\d+)$').firstMatch(name);
              if (m != null) {
                name = m.group(1)!.trim();
                cap = int.parse(m.group(2)!);
              }
              if (name.length > 20) name = name.substring(0, 20);
              if (name.isEmpty || names.contains(name)) continue;
              names.add(name);
              newCaps[name] = cap;
              if (names.length >= 8) break;
            }
            if (names.isEmpty) throw ApiError(400, 'Add at least one group.');
            groups = names;
            caps = newCaps;
            scores = {};
            mode = b['mode'] == 'team' ? 'team' : 'race';
            timeSec = min(120, max(5, int.tryParse('${b['timeSec']}') ?? 20));
            mainSec = min(300, max(5, int.tryParse('${b['mainSec']}') ?? 30));
            bonusSec = min(300, max(5, int.tryParse('${b['bonusSec']}') ?? 15));
            pts = min(100, max(1, int.tryParse('${b['pts']}') ?? 1));
            for (final p in players.values) {
              p.score = 0;
              if (!groups.contains(p.group)) p.group = groups.first;
            }
            _push();
            await _json(res, 200, {});
            return;
          }
        case '/api/host/start':
          {
            if (phase != 'lobby') throw ApiError(409, 'A game is already running.');
            final pool = <Question>[];
            for (final c in (b['cats'] as List? ?? [])) {
              final s = bank[c.toString()];
              if (s != null) pool.addAll(s.questions);
            }
            if (pool.isEmpty) throw ApiError(400, 'Pick at least one question section.');
            pool.shuffle(Random());
            final n = min(pool.length, max(1, int.tryParse('${b['count']}') ?? pool.length));
            queue = pool.take(n).toList();
            total = n;
            idx = -1;
            scores = {};
            for (final p in players.values) { p.score = 0; }
            if (mode == 'team') {
              used.clear();
              turnPtr = 0;
              turnGroup = '';
              gAns.clear();
              awarded = null;
              q = null;
              phase = 'board';
              _push();
            } else {
              _nextQuestion();
            }
            await _json(res, 200, {});
            return;
          }
        case '/api/host/skip':
          if (mode == 'team') { _teamReveal(); } else { _endQuestion(); }
          await _json(res, 200, {});
          return;
        case '/api/host/next':
          if (mode == 'team') {
            if (phase == 'reveal') {
              q = null;
              idx = -1;
              phase = used.length >= queue.length ? 'finished' : 'board';
              _push();
            }
          } else if (phase == 'reveal') {
            _nextQuestion();
          }
          await _json(res, 200, {});
          return;
        case '/api/host/pick':
          if (mode != 'team') throw ApiError(409, 'This is only for team mode.');
          _pickQuestion((int.tryParse('${b['n']}') ?? 0) - 1, b['group']?.toString());
          await _json(res, 200, {});
          return;
        case '/api/host/pass':
          if (mode == 'team') _startBonus();
          await _json(res, 200, {});
          return;
        case '/api/host/finish':
          if (mode == 'team' && phase != 'lobby') {
            _timer?.cancel();
            q = null;
            idx = -1;
            phase = 'finished';
            _push();
          }
          await _json(res, 200, {});
          return;
        case '/api/host/peek': // only the host device can see the answer
          if (q == null) throw ApiError(409, 'No question is open.');
          await _json(res, 200, {'n': idx + 1, 'answer': q!.answer, 'options': q!.options});
          return;
        case '/api/host/reset':
          _timer?.cancel();
          phase = 'lobby';
          queue = [];
          idx = -1;
          total = 0;
          q = null;
          endsAt = 0;
          answers = [];
          winner = null;
          scores = {};
          used.clear();
          curIdx = -1;
          turnPtr = 0;
          turnGroup = '';
          gAns.clear();
          awarded = null;
          for (final p in players.values) { p.score = 0; }
          _push();
          await _json(res, 200, {});
          return;
        case '/api/host/reload':
          await loadBank();
          await _json(res, 200, {});
          return;
        default:
          await _json(res, 404, {'error': 'Not found'});
          return;
      }
    } on ApiError catch (e) {
      await _json(res, e.status, {'error': e.message});
    } catch (_) {
      try { await _json(res, 400, {'error': 'Bad request.'}); } catch (_) {}
    }
  }
}
