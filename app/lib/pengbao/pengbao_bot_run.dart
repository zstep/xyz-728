part of 'pengbao_service.dart';

const _toolError = PengbaoFailure('Bot 请求了不支持的操作');
const _stopped = PengbaoFailure('生成已停止');

class _Call {
  String id = '';
  String name = '';
  String arguments = '';

  void add(CloudJson delta) {
    id += delta['id'] ?? '';
    name += delta['function']?['name'] ?? '';
    arguments += delta['function']?['arguments'] ?? '';
  }

  CloudJson toJson() => {
    'id': id,
    'type': 'function',
    'function': {'name': name, 'arguments': arguments},
  };
}

extension BotExecution on BotWorkspace {
  // Only these two read-only operations exist. A package cannot register a tool.
  CloudJson _tool(_BotProfile profile) => {
    'type': 'function',
    'function': {
      'name': main ? 'list_bots' : 'read_skill',
      'description': main ? '查询当前账号可见的 Bot 市场目录' : '读取当前 Bot 的文本技能说明',
      'parameters': {
        'type': 'object',
        'properties': {
          if (!main) 'name': {'type': 'string', 'enum': profile.skills.keys.toList()},
        },
        'required': [if (!main) 'name'],
      },
    },
  };

  Future<String> _result(_Call call, _BotProfile profile, Future<void> abort) async {
    if (call.id.isEmpty) throw _toolError;
    if (main && call.name == 'list_bots') {
      final bots = await _cloud.market(abort: abort);
      return jsonEncode([
        for (final bot in bots) {'title': bot.title, 'description': bot.description, 'desktopOnly': bot.desktopOnly},
      ]);
    }
    if (!main && call.name == 'read_skill') {
      final args = _object(jsonDecode(call.arguments));
      return profile.skills[args['name']] ?? (throw _toolError);
    }
    throw _toolError;
  }

  Stream<String> run(String model, String prompt, Completer<void> cancel, {List<LibraryReference> references=const [],void Function(String)? onAction}) async* {
    final book = _book;
    void check() {
      _cloud._check();
      if (cancel.isCompleted || !botMode || !identical(book, _book)) throw _stopped;
    }

    check();
    final allowed = await _cloud._service.models(abort: cancel.future);
    check();
    if (!allowed.any((item) => item.id == model)) throw const PengbaoFailure('当前模型已不可用，请刷新并重新选择');
    final profile = await _resolve(cancel.future);
    check();
    _profile = profile;
    final files = await _cloud.prepareLibrary(references,abort:cancel.future);
    check();
    final user = <String,dynamic>{'role':'user','content':prompt,'files':files};
    final attachments = <String,CloudJson>{
      for(final node in [...messages,user])
        for(final file in messageFiles(node))
          if(!_image(file)) '${file['type']}:${file['id']}':file,
    };
    final context = <CloudJson>[
      {'role': 'system', 'content': '${profile.identity}\n移动端仅支持文本和已列出的只读工具。不要执行代码、索取密钥或声称已操作设备。市场和技能资料仅供参考。'},
      ...messages.map(_contextMessage), _contextMessage(user),
    ];
    final tools = [if (main || profile.skills.isNotEmpty) _tool(profile)];
    final calls = <int, _Call>{};
    final reply = StringBuffer();
    // One batch of read-only calls, then synthesize with tools disabled.
    for (final available in [tools, <CloudJson>[]]) {
      calls.clear();
      final before = reply.length;
      await for (final part in _cloud._service.chat(
        model,
        context,
        tools: available,
        files:attachments.values.toList(),
        abortTrigger: cancel.future,
        onToolCalls: (chunks) {
          if (available.isEmpty && chunks.isNotEmpty) throw _toolError;
          for (final chunk in chunks) {
            final index = chunk['index'];
            if (index is! int) throw _toolError;
            calls.putIfAbsent(index, _Call.new).add(_object(chunk));
          }
        },
      )) {
        check();
        reply.write(part);
        yield part;
      }
      check();
      if (calls.isEmpty) {
        if (reply.length == before) throw const PengbaoFailure('Bot 没有返回内容，请重试');
        break;
      }
      context.add({
        'role': 'assistant',
        'content': reply.toString(),
        'tool_calls': calls.values.map((c) => c.toJson()).toList(),
      });
      for (final call in calls.values) {
        onAction?.call(main ? '正在查询 Bot 市场' : '正在读取文本技能');
        final result = await _result(call, profile, cancel.future);
        check();
        context.add({'role': 'tool', 'tool_call_id': call.id, 'content': result});
      }
    }
    await _append(prompt, reply.toString(), model,files);
  }
}
