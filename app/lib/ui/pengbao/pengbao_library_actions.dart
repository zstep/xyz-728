import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../pengbao/pengbao_service.dart';
import '../../state/attachments.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import 'pengbao_library_preview.dart';
import 'pengbao_library_reader.dart';
import 'pengbao_library_sharing.dart';
import 'pengbao_session.dart';
import 'pengbao_widgets.dart';

String visibilityLabel(LibraryItem item) {
  if (item.isSet) {
    final visibility = item.metadata['visibility'];
    if (visibility == 'private') return '仅自己';
    if (visibility == 'team' || visibility == 'organization') return '团队共享';
    if (visibility == 'selected') return '指定同事';
    if (item.principals.any((p) => p['type'] == 'organization' && p['id'] == '*')) return '团队共享';
    return item.principals.isEmpty ? '仅自己' : '指定同事';
  }
  return switch (item.metadata['visibility']) {
    'private' => '仅自己',
    'team' => '团队',
    'shared' || 'selected' => '指定成员',
    'public' => '公开',
    _ =>
      item.local
          ? '仅自己'
          : item.manageable
          ? '可管理'
          : '已授权',
  };
}

Future<void> libraryActions(
  BuildContext context,
  PengbaoCloud cloud,
  LibraryItem item, {
  required ValueChanged<LibraryReference> add,
  required ValueChanged<String> openChat,
}) async {
  final artifact = cloud
      .taskArtifacts()
      .where((a) => a.onPhone && (item.local ? a.id == item.artifactId : a.remoteItemId == item.key))
      .firstOrNull;
  final update = artifact?.remoteItemId != null;
  final shareable = item.local || item.manageable;
  final action = await showAppSheet<String>(
    context,
    isScrollControlled: true,
    builder: (sheet) {
      Widget row(String id, IconData icon, String label) => ListTile(
        dense: true,
        key: ValueKey('library-action-$id'),
        leading: Icon(icon),
        title: Text(label),
        onTap: () => Navigator.pop(sheet, id),
      );
      return SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            SheetTitleBar(item.title),
            row('pin', item.pinned ? AppIcons.pinActive : AppIcons.pin, item.pinned ? '取消固定' : '固定资料'),
            if (item.pinned) row('first', AppIcons.scrollToTop, '移到最上方'),
            row('attach', AppIcons.chat, '添加到会话'),
            if (item.originChat != null) row('origin', AppIcons.history, item.web ? '查看网页端原会话' : '查看任务对话'),
            const Divider(),
            if (!item.isSet && item.canDownload) row('system', AppIcons.openWith, '用系统默认程序打开'),
            row('info', AppIcons.info, '资料信息'),
            if (artifact != null) row('upload', AppIcons.uploadToHost, update ? '更新云端版本' : '上传到鹏宝数智'),
            if (item.isSet && item.manageable) row('access', AppIcons.lock, '管理可见范围'),
            if (shareable) row('share', AppIcons.share, '分享') else row('permissions', AppIcons.lock, '查看权限'),
          ],
        ),
      );
    },
  );
  if (action == null || !context.mounted) return;
  try {
    switch (action) {
      case 'pin':
      case 'first':
        await cloud.pinLibraryItem(item, moveFirst: action == 'first');
      case 'attach':
        add(LibraryReference.of(cloud.account, item));
      case 'origin':
        openChat(item.originChat!);
      case 'info':
      case 'permissions':
        await showAppSheet<void>(
          context,
          isScrollControlled: true,
          builder: (_) => SafeArea(
            top: false,
            child: ListView(
              shrinkWrap: true,
              children: [
                SheetTitleBar(item.title),
                for (final (key, value) in [
                  ('所有者', item.local ? '我' : item.metadata['owner_name'] ?? item.metadata['owner_id'] ?? '—'),
                  ('来源', item.taskTitle ?? librarySourceLabel(item)),
                  ('存储位置', libraryStorageLabel(item)),
                  ('权限', visibilityLabel(item)),
                  if (item.access != null) ('我的角色', roleLabel(item.access!)),
                  if (item.version != null) ('版本', item.version!),
                  ('更新时间', formatLibraryTime(item.updatedAt)),
                  if (artifact != null) ('本机原件', '${artifact.uploadBytes.length} 字节'),
                ])
                  ListTile(
                    dense: true,
                    leading: Text(key),
                    title: Text('$value', textAlign: TextAlign.end),
                  ),
              ],
            ),
          ),
        );
      case 'system':
        final detail = item.local ? item : await cloud.libraryDetail(item.key);
        final raw = await cloud.original(detail, download: true);
        if (!context.mounted) return;
        await openLibraryFile(detail, raw);
        await cloud.markViewed(detail);
      case 'access':
        await editLibrarySet(context, cloud, item: item);
      case 'share':
      case 'upload':
        var target = item;
        if (action == 'upload' || item.local) {
          final id = await _upload(context, cloud, artifact!, share: action == 'share');
          if (id == null || !context.mounted) return;
          showPengbaoBrief(context, update ? '已更新云端版本' : '已上传到我的资料');
          if (action == 'upload') return;
          target = await cloud.libraryDetail(id);
        }
        if (context.mounted) await showLibraryLinks(context, cloud, item: target);
    }
  } catch (error) {
    if (context.mounted) {
      showPengbaoBrief(context, error is PengbaoFailure ? libraryError(error) : pengbaoFileErrorText(error));
    }
  }
}

Future<String?> _upload(BuildContext context, PengbaoCloud cloud, TaskArtifact artifact, {required bool share}) async {
  final update = artifact.remoteItemId != null;
  Uint8List? replacement;
  var name = artifact.name;
  if (update) {
    final picker = PengbaoSession.of(context)!.picker ?? createAttachmentPicker();
    final selected = await picker.pickFiles(limit: 1);
    if (selected.problem != null) throw PengbaoFailure(selected.problem!);
    if (!context.mounted || selected.attachments.isEmpty) return null;
    final file = selected.attachments.single;
    if (libraryExtension(file.name) != libraryExtension(name)) throw const PengbaoFailure('请选择相同格式的新版本');
    name = file.name;
    replacement = file.bytes;
  }
  final confirmed = await showAppSheet<bool>(
    context,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          SheetTitleBar(
            update
                ? '更新云端版本'
                : share
                ? '分享前需要上传'
                : '上传到鹏宝数智',
          ),
          ListTile(
            leading: const Icon(AppIcons.file),
            title: Text(name),
            subtitle: Text('${(replacement ?? artifact.uploadBytes).length} 字节 · 我的资料'),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              update
                  ? '此文件将替换「${artifact.name}」的当前版本。原链接和权限保持不变，已获授权的同事将看到新版。'
                  : '仅上传这一份原件和任务名称，默认仅自己可见。后续修改需要主动更新。${share ? '上传后再选择分享范围。' : ''}',
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: FilledButton(
              key: const ValueKey('library-confirm-upload'),
              onPressed: () => Navigator.pop(sheet, true),
              child: Text(
                update
                    ? '确认更新'
                    : share
                    ? '上传并设置分享'
                    : '确认上传',
              ),
            ),
          ),
          TextButton(onPressed: () => Navigator.pop(sheet, false), child: const Text('取消')),
        ],
      ),
    ),
  );
  if (confirmed != true || !context.mounted) return null;
  return cloud.uploadArtifact(artifact.id, replacement: replacement);
}
