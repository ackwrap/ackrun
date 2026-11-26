import 'dart:async';
import 'dart:math';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException, RealtimeEvent;
import '../library_node_actions.dart';
import '../node_inspections_api.dart';

part 'source_node_trace.dart';

typedef ShareTarget = ({int id, String name});

class SourceNodeShares extends StatefulWidget {
  const SourceNodeShares({super.key, required this.targets, required this.api});

  final List<ShareTarget> targets;
  final NodeInspectionsApi api;

  @override
  State<SourceNodeShares> createState() => _SourceNodeSharesState();
}

class _SourceNodeSharesState extends State<SourceNodeShares> {
  final _links = <String>[];
  final _failures = <String>[];
  bool _loading = true;
  bool _copying = false;
  bool _copied = false;
  bool _copyFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _links.clear();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _copied = false;
      _copyFailed = false;
      _links.clear();
      _failures.clear();
    });
    for (var offset = 0; offset < widget.targets.length; offset += 5) {
      if (!mounted) return;
      final batch = widget.targets.skip(offset).take(5);
      final results = await Future.wait(
        batch.map((node) async {
          try {
            return (name: node.name, link: await widget.api.share(node.id));
          } catch (_) {
            return (name: node.name, link: null);
          }
        }),
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      setState(() {
        for (final result in results) {
          if (result.link case final link?) {
            _links.add(link);
          } else {
            _failures.add(result.name);
          }
        }
      });
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _copy() async {
    if (_copying || _loading || _links.isEmpty) return;
    setState(() {
      _copying = true;
      _copyFailed = false;
    });
    try {
      await Clipboard.setData(ClipboardData(text: _links.join('\n')));
      if (mounted) setState(() => _copied = true);
    } catch (_) {
      if (mounted) setState(() => _copyFailed = true);
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    panelKey: const ValueKey('node-share-dialog'),
    title: Text('批量分享节点 (${widget.targets.length})'),
    size: AckwrapDialogSize.large,
    focusClose: true,
    reserveScrollbarSpace: true,
    content: Column(
      spacing: 16,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _InspectionBox(
          warning: true,
          child: Text('分享链接包含节点连接密码，请仅发送给可信任的人。每行一个链接，可直接用于批量导入。'),
        ),
        Semantics(
          liveRegion: true,
          child: Text(
            _loading
                ? '正在生成分享链接：${_links.length + _failures.length} / ${widget.targets.length}'
                : '生成完成：成功 ${_links.length}，失败 ${_failures.length}',
          ),
        ),
        if (_failures.isNotEmpty)
          _InspectionBox(
            error: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                const Text('以下节点分享失败，可重试或仅复制成功的链接：'),
                for (final name in _failures) AckwrapFlagText(name),
              ],
            ),
          ),
        if (_links.isNotEmpty)
          _InspectionBox(
            child: Text('分享链接（${_links.length}）已隐藏。点击「复制」可写入剪贴板。'),
          ),
        if (_copyFailed)
          const AckwrapNotice(message: '无法写入系统剪贴板，请重试。', isError: true),
      ],
    ),
    actions: [
      _InspectionButton('关闭', onPressed: () => Navigator.of(context).pop()),
      _InspectionButton(
        '重新生成',
        icon: Icons.refresh,
        onPressed: _loading || _copying ? null : _load,
      ),
      _InspectionButton(
        _copied
            ? '已复制'
            : _failures.isEmpty
            ? '复制全部链接'
            : '复制成功链接 (${_links.length})',
        icon: Icons.copy_outlined,
        onPressed: _loading || _copying || _links.isEmpty ? null : _copy,
      ),
    ],
  );
}

class SourceNodeExit extends StatefulWidget {
  const SourceNodeExit({
    super.key,
    required this.name,
    required this.uid,
    this.api,
  });
  final String name, uid;
  final NodeInspectionsApi? api;

  @override
  State<SourceNodeExit> createState() => _SourceNodeExitState();
}

class _SourceNodeExitState extends State<SourceNodeExit> {
  NodeExitResult? _result;
  String? _failure, _geoError, _provider;
  bool _running = false;
  bool _geo = false;
  bool _geoRunning = false;
  bool _loadingProviders = false;
  List<NodeGeoOption>? _providers;

  bool get _usable =>
      widget.api != null && LibraryNodeActions.supportsUid(widget.uid);

  Future<void> _check({bool geo = false}) async {
    if (!_usable ||
        _running ||
        _geoRunning ||
        (geo && (_provider == null || _result == null))) {
      return;
    }
    setState(() {
      if (geo) {
        _geoRunning = true;
        _geoError = null;
      } else {
        _running = true;
        _failure = null;
        _result = null;
      }
    });
    try {
      final result = await widget.api!.exitIp(
        widget.uid,
        provider: geo ? _provider! : NodeInspectionsApi.geoDisabled,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        setState(() {
          _result = result;
          if (geo && result.geoFailed) _geoError = 'Geo 查询未返回归属结果。';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (geo) {
            _geoError = '无法查询 Geo 归属，请重试。';
          } else {
            _failure = switch (error) {
              ApiException(statusCode: 404) => '节点不存在或未载入，请刷新列表并检查活动配置。',
              ApiException(statusCode: 504) => '后端检测超时，请稍后重试。',
              _ => '无法获得出口 IP，请检查内嵌核心和当前节点是否在活动配置中。',
            };
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _geoRunning = false;
        });
      }
    }
  }

  Future<void> _loadProviders() async {
    if (_providers != null || _loadingProviders) return;
    setState(() {
      _loadingProviders = true;
      _geoError = null;
    });
    try {
      final providers = await widget.api!.geoOptions();
      if (!mounted) return;
      setState(() {
        _providers = providers;
        _provider =
            providers.where((p) => p.preferred).firstOrNull?.key ??
            providers.firstOrNull?.key;
      });
    } catch (_) {
      if (mounted) setState(() => _geoError = '无法读取 Geo 服务列表。');
    } finally {
      if (mounted) setState(() => _loadingProviders = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final t = AckwrapTokens.of(context);
    return AckwrapDialog(
      panelKey: const ValueKey('node-exit-dialog'),
      size: AckwrapDialogSize.large,
      focusClose: true,
      reserveScrollbarSpace: true,
      title: AckwrapFlagText(
        '出口 IP · ${widget.name}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: Column(
        spacing: 16,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_running)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 64),
              child: AckwrapEmptyState(
                message: '正在通过该节点访问出口 IP 服务…',
                loading: true,
              ),
            )
          else if (result == null)
            _InspectionBox(
              error: _failure != null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  Text(
                    _failure == null ? '出口 IP 检测' : '检测失败',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(
                    _failure ??
                        (_usable
                            ? '后端内嵌核心将通过此节点访问出口 IP 服务，不切换当前策略组。'
                            : '当前连接不支持此节点的出口 IP 检测。'),
                  ),
                  _InspectionButton(
                    _failure == null ? '开始检测' : '重新检测',
                    icon: Icons.refresh,
                    onPressed: _usable ? _check : null,
                  ),
                ],
              ),
            )
          else ...[
            _InspectionBox(
              warning: !result.matched,
              success: result.matched,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    result.matched ? '入口 IP 与出口 IP 一致' : '入口 IP 与出口 IP 不一致',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(
                    result.matched ? '该节点对外访问使用相同的地址。' : '可能存在中转、NAT 或独立出口。',
                  ),
                ],
              ),
            ),
            _InspectionTiles([
              ('节点 IP', '已隐藏'),
              ('实际出口 IP', result.exitIp),
              ('节点地址解析', result.resolution),
              ('检测路径', '内嵌核心 → Cloudflare Trace'),
            ], columns: 2),
            _InspectionBox(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      setState(() => _geo = !_geo);
                      if (_geo) unawaited(_loadProviders());
                    },
                    icon: Icon(_geo ? Icons.expand_less : Icons.expand_more),
                    label: const Text('出口 IP 归属详情（可选）'),
                  ),
                  if (_geo) ...[
                    const Text('查询会将此次出口 IP 交由后端使用所选 Geo 服务。'),
                    if (_loadingProviders)
                      const Text('正在读取 Geo 服务…')
                    else if (_providers?.isNotEmpty == true)
                      AckwrapSelect<String>(
                        label: 'Geo API',
                        value: _provider,
                        items: [
                          for (final p in _providers!)
                            DropdownMenuItem(
                              value: p.key,
                              child: Text(p.label),
                            ),
                        ],
                        onChanged: _geoRunning
                            ? null
                            : (key) => setState(() {
                                _provider = key;
                                _geoError = null;
                              }),
                      )
                    else
                      const Text('暂无可用 Geo 服务。'),
                    if (_geoError case final error?)
                      AckwrapNotice(
                        message: error,
                        isError: true,
                        actionLabel: _providers == null ? '重试' : null,
                        onAction: _providers == null ? _loadProviders : null,
                      ),
                    if (result.geo case final details?)
                      _InspectionTiles([
                        ('国家 / 地区', details.location),
                        ('ASN', details.asn),
                        ('运营商 / 组织', details.owner),
                        ('网段 / Whois', details.prefix),
                        (
                          '坐标',
                          details.lat == null || details.lng == null
                              ? ''
                              : '${details.lat!.toStringAsFixed(4)}, ${details.lng!.toStringAsFixed(4)}',
                        ),
                        ('数据来源', details.source),
                      ], columns: 2),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: _InspectionButton(
                        _geoRunning ? '正在查询…' : '查询归属',
                        onPressed: _geoRunning || _provider == null
                            ? null
                            : () => _check(geo: true),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Text(
              '检测不会切换当前 Selector。出口服务会看到本次请求的出口 IP。',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: t.tertiary),
            ),
          ],
        ],
      ),
      actions: [
        if (result != null)
          _InspectionButton(
            '重新检测',
            icon: Icons.refresh,
            onPressed: _geoRunning ? null : _check,
          ),
        _InspectionButton('关闭', onPressed: () => Navigator.of(context).pop()),
      ],
    );
  }
}

class _InspectionButton extends StatelessWidget {
  const _InspectionButton(this.text, {this.icon, required this.onPressed});
  final String text;
  final IconData? icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final style = ackwrapButtonStyle(context, size: AckwrapButtonSize.action);
    return icon == null
        ? OutlinedButton(style: style, onPressed: onPressed, child: Text(text))
        : OutlinedButton.icon(
            style: style,
            onPressed: onPressed,
            icon: Icon(icon, size: 13),
            label: Text(text),
          );
  }
}

class _InspectionBox extends StatelessWidget {
  const _InspectionBox({
    required this.child,
    this.error = false,
    this.warning = false,
    this.success = false,
  });
  final Widget child;
  final bool error, warning, success;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final tone = error
        ? t.error
        : warning
        ? t.warning
        : success
        ? t.success
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tone?.withValues(alpha: .12) ?? t.base,
        borderRadius: BorderRadius.circular(t.radiusLarge),
        border: Border.all(color: tone?.withValues(alpha: .35) ?? t.border),
      ),
      child: Padding(padding: const EdgeInsets.all(13), child: child),
    );
  }
}

class _InspectionTiles extends StatelessWidget {
  const _InspectionTiles(this.items, {required this.columns});
  final List<(String, String)> items;
  final int columns;

  @override
  Widget build(BuildContext context) => AckwrapFormColumns(
    columns: columns,
    minColumnWidth: 132,
    minViewportWidth: 640,
    children: [
      for (final (label, value) in items)
        _InspectionBox(
          child: AckwrapTableField(label, Text(value.isEmpty ? '--' : value)),
        ),
    ],
  );
}
