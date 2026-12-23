import 'package:material_ui/material_ui.dart';

import '../ackwrap_api.dart' show RealtimeEvent;
import '../library_options_api.dart';
import '../management_api.dart';
import 'desktop_session.dart';
import 'source_nodes.dart';
import 'source_subscriptions.dart';

/// Keeps the two library pages' state while switching between sidebar entries.
class SourcesPage extends StatefulWidget {
  const SourcesPage({
    super.key,
    required this.api,
    required this.showNodes,
    this.session,
    this.optionsApi,
    this.onOpenNodes,
    this.refreshRevision = 0,
    this.groupRevision = 0,
    this.realtimeEvents,
    this.realtimeReady,
  });

  final LibraryApi api;
  final DesktopSession? session;
  final bool showNodes;
  final LibraryOptionsApi? optionsApi;
  final VoidCallback? onOpenNodes;
  final int refreshRevision;
  final int groupRevision;
  final Stream<RealtimeEvent>? realtimeEvents;
  final bool Function()? realtimeReady;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  late bool _visitedNodes = widget.showNodes;
  late bool _visitedSubscriptions = !widget.showNodes;
  int? _nodeSubscription;
  int _nodeNavigation = 0;

  void _openSubscriptionNodes(int id) {
    final open = widget.onOpenNodes;
    if (open == null) return;
    setState(() {
      _nodeSubscription = id;
      _nodeNavigation++;
    });
    open();
  }

  @override
  void didUpdateWidget(covariant SourcesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _visitedNodes |= widget.showNodes;
    _visitedSubscriptions |= !widget.showNodes;
  }

  @override
  Widget build(BuildContext context) {
    final showNodes = widget.showNodes;
    return IndexedStack(
      sizing: StackFit.expand,
      index: showNodes ? 1 : 0,
      children: [
        if (_visitedSubscriptions)
          ExcludeFocus(
            excluding: showNodes,
            child: TickerMode(
              enabled: !showNodes,
              child: SourceSubscriptions(
                api: widget.api,
                optionsApi: widget.optionsApi,
                onOpenNodes: widget.onOpenNodes == null
                    ? null
                    : _openSubscriptionNodes,
                active: !showNodes,
                refreshRevision: widget.refreshRevision,
              ),
            ),
          )
        else
          const SizedBox.shrink(),
        if (_visitedNodes)
          ExcludeFocus(
            excluding: !showNodes,
            child: TickerMode(
              enabled: showNodes,
              child: SourceNodes(
                key: ValueKey(_nodeNavigation),
                session: widget.session,
                api: widget.api,
                optionsApi: widget.optionsApi,
                initialSubscriptionId: _nodeSubscription,
                active: showNodes,
                refreshRevision: widget.refreshRevision,
                groupRevision: widget.groupRevision,
                realtimeEvents: widget.realtimeEvents,
                realtimeReady: widget.realtimeReady,
              ),
            ),
          )
        else
          const SizedBox.shrink(),
      ],
    );
  }
}
