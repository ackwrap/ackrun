import 'package:flutter/material.dart';

import '../management_api.dart';
import 'source_nodes.dart';
import 'source_subscriptions.dart';

enum _SourceTab { subscriptions, nodes }

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, required this.api, this.refreshRevision = 0});

  final LibraryApi api;
  final int refreshRevision;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  _SourceTab _tab = _SourceTab.subscriptions;
  bool _visitedNodes = false;

  @override
  Widget build(BuildContext context) {
    final showNodes = _tab == _SourceTab.nodes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<_SourceTab>(
              segments: const [
                ButtonSegment(
                  value: _SourceTab.subscriptions,
                  icon: Icon(Icons.rss_feed, size: 17),
                  label: Text('订阅'),
                ),
                ButtonSegment(
                  value: _SourceTab.nodes,
                  icon: Icon(Icons.hub_outlined, size: 17),
                  label: Text('节点'),
                ),
              ],
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              selected: {_tab},
              onSelectionChanged: (selection) => setState(() {
                _tab = selection.single;
                _visitedNodes |= _tab == _SourceTab.nodes;
              }),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            // Keep the inactive pane's search/page and in-flight actions.
            child: IndexedStack(
              sizing: StackFit.expand,
              index: _tab.index,
              children: [
                ExcludeFocus(
                  excluding: showNodes,
                  child: TickerMode(
                    enabled: !showNodes,
                    child: SourceSubscriptions(
                      api: widget.api,
                      active: !showNodes,
                      refreshRevision: widget.refreshRevision,
                    ),
                  ),
                ),
                if (_visitedNodes)
                  ExcludeFocus(
                    excluding: !showNodes,
                    child: TickerMode(
                      enabled: showNodes,
                      child: SourceNodes(
                        api: widget.api,
                        active: showNodes,
                        refreshRevision: widget.refreshRevision,
                      ),
                    ),
                  )
                else
                  const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
