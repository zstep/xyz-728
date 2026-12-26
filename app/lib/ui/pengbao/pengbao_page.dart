import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_icons.dart';
import '../../pengbao/pengbao_service.dart';

class PengbaoPage extends StatefulWidget {
  const PengbaoPage({super.key});

  @override
  State<PengbaoPage> createState() => _PengbaoPageState();
}

class _PengbaoPageState extends State<PengbaoPage> {
  final _service = PengbaoService();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _prompt = TextEditingController();
  final _scroll = ScrollController();
  final _messages = <Map<String, String>>[];
  List<PengbaoModel> _models = const [];
  String? _model;
  String? _error;
  bool _mfa = false;
  bool _recovery = false;
  bool _busy = false;
  Completer<void>? _cancel;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  Future<void> _restore() async {
    try {
      await _service.restore();
      if (_service.signedIn) await _loadModels();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadModels() async {
    final models = await _service.models();
    if (!mounted) return;
    setState(() {
      _models = models;
      if (_model == null || !models.any((item) => item.id == _model)) {
        _model = models.isEmpty ? null : models.first.id;
      }
    });
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final complete = await _service.signIn(
        _email.text.trim(),
        _password.text,
        code: _mfa ? _code.text.trim() : null,
        recovery: _recovery,
      );
      if (!mounted) return;
      if (complete) {
        _mfa = false;
        _code.clear();
        await _loadModels();
      } else {
        setState(() => _mfa = true);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    _cancelChat();
    await _service.signOut();
    if (mounted) {
      setState(() {
        _models = const [];
        _model = null;
        _messages.clear();
        _error = null;
      });
    }
  }

  void _cancelChat() {
    if (_cancel case final cancel?) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  Future<void> _send() async {
    final prompt = _prompt.text.trim();
    if (prompt.isEmpty || _model == null || _busy) return;
    _prompt.clear();
    final history = [
      ..._messages,
      {'role': 'user', 'content': prompt},
    ];
    setState(() {
      _messages.add(history.last);
      _messages.add({'role': 'assistant', 'content': ''});
      _busy = true;
      _error = null;
    });
    final cancel = Completer<void>();
    _cancel = cancel;
    try {
      await for (final part in _service.chat(_model!, history, abortTrigger: cancel.future)) {
        if (!mounted) return;
        setState(() => _messages.last['content'] = (_messages.last['content'] ?? '') + part);
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      }
    } catch (error) {
      if (mounted && !cancel.isCompleted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      if (identical(_cancel, cancel)) _cancel = null;
    }
  }

  @override
  void dispose() {
    _cancelChat();
    _service.close();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    _prompt.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('鹏宝 AI'),
      actions: [
        if (_service.signedIn) IconButton(tooltip: '退出登录', onPressed: _signOut, icon: const Icon(AppIcons.logout)),
      ],
    ),
    body: _service.signedIn ? _chatView() : _loginView(),
  );

  Widget _loginView() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const Text('使用鹏宝账号登录', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
      const SizedBox(height: 18),
      TextField(
        controller: _email,
        keyboardType: TextInputType.emailAddress,
        autofillHints: const [AutofillHints.username],
        decoration: const InputDecoration(labelText: '邮箱'),
      ),
      TextField(
        controller: _password,
        obscureText: true,
        autofillHints: const [AutofillHints.password],
        decoration: const InputDecoration(labelText: '密码'),
        onSubmitted: (_) => _signIn(),
      ),
      if (_mfa) ...[
        TextField(
          controller: _code,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: _recovery ? '恢复码' : 'MFA 验证码'),
        ),
        TextButton(
          onPressed: () => setState(() => _recovery = !_recovery),
          child: Text(_recovery ? '使用验证器验证码' : '使用恢复码'),
        ),
      ],
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _busy ? null : _signIn,
        child: Text(
          _busy
              ? '正在登录…'
              : _mfa
              ? '验证并登录'
              : '登录',
        ),
      ),
    ],
  );

  Widget _chatView() => Column(
    children: [
      if (_models.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: DropdownButtonFormField<String>(
            initialValue: _model,
            decoration: const InputDecoration(labelText: '模型'),
            items: [
              for (final item in _models)
                DropdownMenuItem(
                  value: item.id,
                  child: Text(item.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _busy ? null : (value) => setState(() => _model = value),
          ),
        )
      else
        const Padding(padding: EdgeInsets.all(16), child: Text('当前账号没有可用的文本模型')),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      Expanded(
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(16),
          itemCount: _messages.length,
          itemBuilder: (context, index) {
            final message = _messages[index];
            return Align(
              alignment: message['role'] == 'user' ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                constraints: const BoxConstraints(maxWidth: 620),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: SelectableText(message['content'] ?? ''),
              ),
            );
          },
        ),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _prompt,
                  minLines: 1,
                  maxLines: 5,
                  enabled: !_busy && _model != null,
                  decoration: const InputDecoration(hintText: '给鹏宝发消息', border: OutlineInputBorder()),
                  onSubmitted: (_) => _send(),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _busy ? _cancelChat : _send,
                tooltip: _busy ? '停止生成' : '发送',
                icon: Icon(_busy ? AppIcons.stopGenerating : AppIcons.send),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}
